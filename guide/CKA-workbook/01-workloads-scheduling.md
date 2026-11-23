# Module 1 walkthroughs: Workloads & Scheduling

Lab: **kind** (`kubectl config use-context kind-cka`), except drill 7 (Multipass).
Set these once per terminal:

```bash
alias k=kubectl
export do="--dry-run=client -o yaml"
```

---

## Drill 1: Rolling update to a bad image, then roll back

**Goal:** Deployment `web` with 3 nginx replicas. Push a broken image version, watch Kubernetes refuse to finish the update (your app stays up), then roll back.

### Concepts

- A Deployment's pods come from a **pod template**. Changing the template (for example the image) starts a **rolling update**: Kubernetes creates a new ReplicaSet and swaps pods over gradually.
- Each template version is a **revision**. `kubectl rollout history` lists them, and `rollout undo` goes back.
- A **"bad image tag"** is just a tag that doesn't exist, like `nginx:9.9.9-doesnotexist`. The node can't pull it, so the new pod sits in `ImagePullBackOff` and never becomes ready.
- Defaults are `maxSurge: 25%` and `maxUnavailable: 25%`. With 3 replicas that works out to **at most 1 extra pod** and **0 old pods removed** until a new one is ready. So a bad image creates one broken pod and stops. The 3 old pods keep serving traffic. That's the "stall".

```mermaid
sequenceDiagram
    participant D as Deployment web
    participant Old as ReplicaSet (nginx:1.28)<br/>3 pods Running
    participant New as ReplicaSet (bad tag)
    D->>New: create 1 pod (maxSurge = 1)
    New-->>D: pod stuck ImagePullBackOff, never Ready
    D--xOld: can't scale old down (maxUnavailable = 0)
    Note over D: rollout stalls, app still served by Old
    D->>Old: rollout undo → old template becomes current
    D->>New: scale to 0
```

### Steps

**1. Create the Deployment on a known-good version (revision 1).**

```bash
k create deployment web --image=nginx:1.27 --replicas=3
k rollout status deploy/web
```
```text
deployment "web" successfully rolled out
```

**2. Find the container name.** You need it for `set image`. `kubectl create deployment` names the container after the image (`nginx`), but check rather than assume:

```bash
k get deploy web -o jsonpath='{.spec.template.spec.containers[*].name}'; echo
```
```text
nginx
```

**3. Do a good update (revision 2).** This is what makes the history show 3 revisions at the end.

```bash
k set image deploy/web nginx=nginx:1.28
k annotate deploy/web kubernetes.io/change-cause="upgrade to 1.28" --overwrite
k rollout status deploy/web
```

`set image` syntax is `<container-name>=<new-image>`. The annotation is optional, but it fills in the `CHANGE-CAUSE` column in the history, which helps you see what each revision was.

**4. Push the bad tag (revision 3).**

```bash
k set image deploy/web nginx=nginx:9.9.9-doesnotexist
k annotate deploy/web kubernetes.io/change-cause="bad tag" --overwrite
k rollout status deploy/web --timeout=30s
```
```text
Waiting for deployment "web" rollout to finish: 1 out of 3 new replicas have been updated...
error: timed out waiting for the condition
```

Without `--timeout`, `rollout status` waits until the Deployment's `progressDeadlineSeconds` runs out (600s by default). Press Ctrl+C to stop waiting; that doesn't cancel anything.

**5. Watch it stall.**

```bash
k get pods -l app=web
```
```text
NAME                   READY   STATUS             RESTARTS   AGE
web-5d8f6c7b9-4hk2m    1/1     Running            0          3m     ← old (1.28)
web-5d8f6c7b9-9xq7c    1/1     Running            0          3m     ← old
web-5d8f6c7b9-tz8wd    1/1     Running            0          3m     ← old
web-7f4c9d6b8-plm3s    0/1     ImagePullBackOff   0          45s    ← new, broken
```

```bash
k get rs -l app=web          # two ReplicaSets: old one DESIRED 3, new one DESIRED 1
k describe pod -l app=web | grep -A3 "Failed"   # shows "manifest unknown" / "not found"
```

**6. Look at the history, then roll back.**

```bash
k rollout history deploy/web
```
```text
REVISION  CHANGE-CAUSE
1         <none>
2         upgrade to 1.28
3         bad tag
```

```bash
k rollout undo deploy/web            # back to the previous revision (2)
k rollout status deploy/web
```

### Verify

```bash
k rollout history deploy/web
k get pods -l app=web
k get deploy web -o jsonpath='{.spec.template.spec.containers[0].image}'; echo
```
```text
REVISION  CHANGE-CAUSE
1         <none>
3         bad tag
4         upgrade to 1.28
```
All pods `1/1 Running` and the image is `nginx:1.28`. ✅

### What just happened

- **Undo doesn't add a copy; it renumbers.** Rolling back to revision 2 made it the newest, so it became **revision 4** and "2" disappeared from the list. That's why you need the good update in step 3. Without it you'd only ever see two revisions.
- To go back to a specific revision instead of "the previous one": `k rollout undo deploy/web --to-revision=1`. Use `k rollout history deploy/web --revision=3` to see what a revision contains.
- The app never went down, because Kubernetes doesn't remove old pods until new ones are Ready.

### Snags

- `error: unable to find container named "web"`: you used the deployment name instead of the **container** name in `set image`.
- `--record` appears in old tutorials. It's deprecated; use the `change-cause` annotation instead.

### Clean up
Keep `web` for drill 5 (HPA). Otherwise: `k delete deploy web`.

### Exam-speed version
```bash
k create deploy web --image=nginx:1.27 --replicas=3
k set image deploy/web nginx=nginx:1.28
k set image deploy/web nginx=nginx:bad
k rollout status deploy/web --timeout=20s; k get po
k rollout undo deploy/web && k rollout history deploy/web
```

---

## Drill 2: ConfigMap as files, Secret as an env var

**Goal:** a pod that sees ConfigMap `app-cfg` as files in `/etc/app`, and Secret `db`'s `PASSWORD` key as env var `DB_PASSWORD`.

### Concepts

- A **ConfigMap** mounted as a volume becomes a directory: **one file per key**, with the value as the file's content.
- A **Secret** works the same way but its values are base64-encoded. That's encoding, not encryption.
- `env[].valueFrom.secretKeyRef` takes **one** key and gives it any env var name you like. `envFrom` takes **all** keys and keeps their names.

### Steps

**1. Create the ConfigMap and Secret.**

```bash
k create configmap app-cfg --from-literal=MODE=prod --from-literal=LOG_LEVEL=debug
k create secret generic db --from-literal=PASSWORD=s3cr3t
k get cm app-cfg -o yaml          # data: shows plain values
k get secret db -o jsonpath='{.data.PASSWORD}' | base64 -d; echo    # s3cr3t
```

**2. Generate a pod skeleton.**

```bash
k run app --image=nginx:1.27 $do > app.yaml
```

**3. Edit `app.yaml`.** Add the `env` and `volumeMounts` under the container, and `volumes` under `spec`. The finished file:

```yaml
apiVersion: v1
kind: Pod
metadata:
  labels:
    run: app
  name: app
spec:
  containers:
  - image: nginx:1.27
    name: app
    env:                              # ← added
    - name: DB_PASSWORD               #   env var name inside the container
      valueFrom:
        secretKeyRef:
          name: db                    #   Secret name
          key: PASSWORD               #   key inside the Secret
    volumeMounts:                     # ← added: WHERE in the container
    - name: cfg                       #   must match a volume name below
      mountPath: /etc/app
  volumes:                            # ← added: WHAT the volume is (sibling of containers)
  - name: cfg
    configMap:
      name: app-cfg
  dnsPolicy: ClusterFirst
  restartPolicy: Always
```

Don't know where a field goes? `k explain pod.spec.containers.env.valueFrom` or open the docs page "Configure a Pod to Use a ConfigMap".

**4. Apply.**

```bash
k apply -f app.yaml
k get pod app            # Running
```

### Verify

```bash
k exec app -- ls /etc/app
k exec app -- sh -c 'for f in /etc/app/*; do echo "$f: $(cat $f)"; done'
k exec app -- env | grep DB
```
```text
LOG_LEVEL
MODE
/etc/app/LOG_LEVEL: debug
/etc/app/MODE: prod
DB_PASSWORD=s3cr3t
```

### What just happened

- The volume (`volumes:`) defines **what**, and the mount (`volumeMounts:`) defines **where**. They're linked by `name`.
- If you update the ConfigMap, the **mounted files** update within about a minute. **Env vars never update** until the pod restarts.

### Snags

- Pod stuck in `CreateContainerConfigError`: the Secret or key name is wrong. `describe` will say which one.
- `volumes:` indented under the container instead of at `spec:` level. Run `k explain pod.spec.volumes` to confirm where it belongs.

### Variants to try
- All ConfigMap keys as env vars: under the container, add `envFrom: [{configMapRef: {name: app-cfg}}]`.
- Mount only one key at a custom filename: `configMap: {name: app-cfg, items: [{key: MODE, path: mode.txt}]}`.

### Clean up
`k delete pod app $now; k delete cm app-cfg; k delete secret db` (with `export now="--force --grace-period 0"`)

### Exam-speed version
`k create cm …` → `k create secret generic …` → `k run app --image=nginx $do > app.yaml` → add `env.valueFrom.secretKeyRef`, `volumeMounts`, `volumes.configMap` → apply → `k exec` to check.

---

## Drill 3: Taint a node, then force a pod onto it

**Goal:** taint `cka-worker`, then create a pod that is **allowed** on it (toleration) **and required** to go there (nodeSelector).

### Concepts

- A **taint** (`key=value:Effect`) on a node keeps pods away. `NoSchedule` = new pods without a matching toleration won't be placed there.
- A **toleration** on a pod means "I can put up with that taint". It **permits** the node; it doesn't **attract** the pod to it. A tolerating pod can still land anywhere.
- To **require** a node you need `nodeSelector` (simple label match) or `nodeAffinity` (more expressive). So the drill needs both.

```mermaid
flowchart LR
    P[Pod] -->|toleration: 'taint is OK'| T{cka-worker<br/>taint env=prod:NoSchedule}
    P -->|nodeSelector: 'must be cka-worker'| T
    P -.without toleration.-x T
```

### Steps

**1. Look at the nodes and their labels.**

```bash
k get nodes --show-labels | tr ',' '\n' | grep hostname
```
Every node already has `kubernetes.io/hostname=<node-name>`, which you can select on.

**2. Taint the node and confirm.**

```bash
k taint nodes cka-worker env=prod:NoSchedule
k describe node cka-worker | grep Taints
```
```text
Taints:             env=prod:NoSchedule
```

**3. Prove the taint works: a pod that targets the node without a toleration.**

```bash
k run no-tol --image=nginx $do > no-tol.yaml
```
Add under `spec:`:
```yaml
  nodeSelector:
    kubernetes.io/hostname: cka-worker
```
```bash
k apply -f no-tol.yaml
k get pod no-tol                  # Pending
k describe pod no-tol | tail -3
```
```text
Warning  FailedScheduling  ...  0/3 nodes are available: 1 node(s) had untolerated taint {env: prod},
2 node(s) didn't match Pod's node affinity/selector. ...
```

**4. Now the real pod: toleration + nodeSelector.**

```bash
k run tol --image=nginx $do > tol.yaml
```
Add under `spec:` (same level as `containers:`):
```yaml
  nodeSelector:
    kubernetes.io/hostname: cka-worker
  tolerations:
  - key: env
    operator: Equal
    value: prod
    effect: NoSchedule
```
```bash
k apply -f tol.yaml
```

### Verify

```bash
k get pods -o wide
```
```text
NAME     READY   STATUS    ...   NODE
no-tol   0/1     Pending   ...   <none>
tol      1/1     Running   ...   cka-worker
```

### What just happened
The toleration's `key`, `value` and `effect` must match the taint exactly. `operator: Exists` (with no `value`) matches any value for that key.

### Snags
- Tolerations must match the effect. A `NoSchedule` toleration doesn't cover a `NoExecute` taint.
- `NoExecute` taints also **evict** pods that are already running there. `NoSchedule` only affects new pods.

### Clean up (important: drill 4 needs this node untainted)
```bash
k delete pod no-tol tol --force --grace-period 0
k taint nodes cka-worker env=prod:NoSchedule-      # trailing "-" removes it
```

### Exam-speed version
`k taint nodes cka-worker env=prod:NoSchedule` → `k run tol --image=nginx $do > p.yaml` → add `tolerations` + `nodeSelector` → apply → `k get po -o wide`.

---

## Drill 4: DaemonSet that also runs on the control plane

**Goal:** a DaemonSet (one pod per node) that also covers `cka-control-plane`.

### Concepts

- A **DaemonSet** runs one copy of a pod on every eligible node. Log shippers, monitoring agents and CNI plugins are typical examples.
- Control plane nodes carry the taint `node-role.kubernetes.io/control-plane:NoSchedule`, so normal pods (and DaemonSet pods) skip them. Add a toleration to include them.
- There is **no** `kubectl create daemonset`. The trick is to generate a Deployment and convert it.

### Steps

**1. Check the control-plane taint.**

```bash
k describe node cka-control-plane | grep Taints
```
```text
Taints:             node-role.kubernetes.io/control-plane:NoSchedule
```

**2. Generate a Deployment, then turn it into a DaemonSet.**

```bash
k create deployment agent --image=busybox:1.36 $do -- sh -c 'while true; do echo "$(date) on $NODE"; sleep 30; done' > ds.yaml
vim ds.yaml
```

Edit:
1. `kind: Deployment` → `kind: DaemonSet`
2. Delete `replicas: 1`, `strategy: {}` and `status: {}` (DaemonSets don't have them)
3. Add the toleration under the **pod** spec (`spec.template.spec`)

Result:
```yaml
apiVersion: apps/v1
kind: DaemonSet
metadata:
  labels:
    app: agent
  name: agent
spec:
  selector:
    matchLabels:
      app: agent
  template:
    metadata:
      labels:
        app: agent
    spec:
      tolerations:
      - key: node-role.kubernetes.io/control-plane
        operator: Exists
        effect: NoSchedule
      containers:
      - name: busybox
        image: busybox:1.36
        command: ["sh", "-c", "while true; do echo \"$(date) on $NODE\"; sleep 30; done"]
        env:
        - name: NODE
          valueFrom:
            fieldRef:
              fieldPath: spec.nodeName     # bonus: the downward API injects the node name
```

**3. Apply.**

```bash
k apply -f ds.yaml
```

### Verify

```bash
k get ds agent
k get pods -l app=agent -o wide
```
```text
NAME    DESIRED   CURRENT   READY   ...
agent   3         3         3

NAME          READY   STATUS    NODE
agent-4mx8p   1/1     Running   cka-control-plane
agent-j9w2k   1/1     Running   cka-worker
agent-zq7tn   1/1     Running   cka-worker2
```

Remove the toleration and re-apply: `DESIRED` drops to 2. That's the proof.

### Snags
- `DESIRED 2` instead of 3: the toleration is in the wrong place (top-level `spec` instead of `spec.template.spec`), or a leftover taint from drill 3 is blocking a worker.
- `k apply` error about `replicas`: you didn't delete it.

### Clean up
`k delete ds agent`

### Exam-speed version
`k create deploy X --image=… $do > ds.yaml` → change kind, delete replicas/strategy/status → add control-plane toleration → apply → `k get po -o wide`.

---

## Drill 5: HorizontalPodAutoscaler (HPA)

**Goal:** autoscale `web` between 2 and 6 replicas at 50% CPU, generate load, and watch it scale.

### Concepts

- The HPA reads CPU usage from **metrics-server** and compares it to the pod's CPU **request**. "50%" means 50% of the request. **No request = no percentage = the HPA shows `<unknown>`**.
- It checks about every 15s. Scaling up is fast; scaling down waits ~5 minutes by default (a stabilization window) to avoid flapping.

### Steps

**1. Check metrics-server works** (installed in guide section 0.2).

```bash
k top nodes
```
If this errors, metrics-server isn't ready: `k -n kube-system get pods | grep metrics` and `k -n kube-system logs deploy/metrics-server`.

**2. Make sure `web` exists with a CPU request, and give it a Service so the load generator can reach it.**

```bash
k get deploy web || k create deploy web --image=nginx:1.27 --replicas=3
k set resources deploy web --requests=cpu=100m
k expose deploy web --port=80        # Service "web" → pods app=web
k rollout status deploy/web
```

**3. Create the HPA.**

```bash
k autoscale deploy web --cpu-percent=50 --min=2 --max=6
```
> Flag names change between kubectl versions (newer releases may use `--cpu=50%`). If `--cpu-percent` errors, check `k autoscale -h`.

```bash
k get hpa web
```
```text
NAME   REFERENCE        TARGETS              MINPODS   MAXPODS   REPLICAS
web    Deployment/web   cpu: <unknown>/50%   2         6         3
```
`<unknown>` for the first minute is normal. After that it should read something like `cpu: 0%/50%`, and replicas drift down toward 2 after ~5 minutes.

**4. Generate load.** Use a Deployment so you can add more load by scaling it.

```bash
k create deploy load --image=busybox:1.36 -- sh -c 'while true; do wget -qO- http://web >/dev/null; done'
```

**5. Watch** (in a second terminal):

```bash
k get hpa web -w
```
```text
web   Deployment/web   cpu: 2%/50%     2   6   2
web   Deployment/web   cpu: 137%/50%   2   6   2
web   Deployment/web   cpu: 137%/50%   2   6   4
web   Deployment/web   cpu: 71%/50%    2   6   6
```

If it doesn't climb past 50%, add load: `k scale deploy load --replicas=4`.

### Verify
`k get hpa web` shows REPLICAS > 2 under load. `k describe hpa web` shows `SuccessfulRescale` events.

### Then stop the load and watch it scale down

```bash
k delete deploy load
k get hpa web -w           # takes ~5 min to go back to 2
```

### Snags
- `<unknown>` that never goes away: missing CPU request, or metrics-server not working.
- Declarative version: `k autoscale … $do > hpa.yaml` gives you an `autoscaling/v2` HPA to edit.

### Clean up
`k delete hpa web; k delete svc web` (keep or delete `web` as you like)

### Exam-speed version
`k set resources deploy web --requests=cpu=100m` → `k autoscale deploy web --cpu-percent=50 --min=2 --max=6` → `k get hpa`.

---

## Drill 6: LimitRange + ResourceQuota in namespace `dev`

**Goal:** namespace `dev` with default CPU/memory for every container (LimitRange) and a cap of 3 pods (ResourceQuota). Try a 4th pod and read the error.

### Concepts

- **LimitRange**: per-container defaults and min/max. It fills in `resources` for pods that don't set them. It's applied when the pod is created, not afterwards.
- **ResourceQuota**: totals for the whole namespace (pod count, total CPU requests, …). Once a limit is used up, the API **rejects** new objects.
- Watch out: if a quota limits `requests.cpu` or `limits.memory`, **every** pod must declare those values or it's rejected. A LimitRange's defaults fix that.

### Steps

**1. Namespace + quota.**

```bash
k create ns dev
k create quota dev-quota -n dev --hard=pods=3
```

**2. LimitRange.** There's no `kubectl create` for it, so write it (docs: search "LimitRange" → "Configure Default Memory Requests and Limits"):

```yaml
# lr.yaml
apiVersion: v1
kind: LimitRange
metadata:
  name: dev-defaults
  namespace: dev
spec:
  limits:
  - type: Container
    defaultRequest:        # used for requests when the container sets none
      cpu: 100m
      memory: 64Mi
    default:               # used for limits when the container sets none
      cpu: 200m
      memory: 128Mi
```
```bash
k apply -f lr.yaml
k describe limitrange -n dev
```

**3. Create pods one by one.**

```bash
for i in 1 2 3 4; do k run p$i -n dev --image=nginx; done
```
```text
pod/p1 created
pod/p2 created
pod/p3 created
Error from server (Forbidden): pods "p4" is forbidden: exceeded quota: dev-quota,
requested: pods=1, used: pods=3, limited: pods=3
```

### Verify

```bash
k describe quota dev-quota -n dev                 # pods  3  3  (Used / Hard)
k get pod p1 -n dev -o jsonpath='{.spec.containers[0].resources}'; echo
```
```text
{"limits":{"cpu":"200m","memory":"128Mi"},"requests":{"cpu":"100m","memory":"64Mi"}}
```
You didn't set those values. The LimitRange injected them. ✅

### Bonus: the "silent" quota failure

```bash
k create deploy busy -n dev --image=nginx --replicas=2
k get deploy busy -n dev           # READY 0/2, and no pods appear
k describe rs -n dev -l app=busy | tail -3
```
With a Deployment, the quota error goes on the **ReplicaSet's** events, not on a pod (no pod was ever created). That's a common exam troubleshooting scenario.

### Clean up
`k delete ns dev`

### Exam-speed version
`k create ns dev` → `k create quota q -n dev --hard=pods=3` → LimitRange YAML from docs → apply → test.

---

## Drill 7: Static pod (Multipass)

**Goal:** make the **kubelet** on `w1` run a pod directly from a file, then see that `kubectl delete` can't get rid of it.

### Concepts

- The kubelet watches a directory (`staticPodPath`, usually `/etc/kubernetes/manifests`). Any pod manifest there is run directly, with **no apiserver or scheduler involved**. That's how kubeadm runs the apiserver, etcd and friends.
- So the API can see it, the kubelet creates a read-only **mirror pod** named `<pod-name>-<node-name>`.
- Deleting the mirror pod does nothing lasting. The only way to remove a static pod is to **delete the file**.

### Steps

**1. On the Mac, open a shell on the worker.**

```bash
multipass shell w1
```

**2. Find the static pod directory.** Don't assume it; the exam may have changed it.

```bash
sudo grep staticPodPath /var/lib/kubelet/config.yaml
```
```text
staticPodPath: /etc/kubernetes/manifests
```

**3. Write the manifest.** kubectl isn't set up on the workers, so type the YAML here. (Or on `cp`, run `kubectl run static-web --image=nginx --dry-run=client -o yaml` and copy the output.)

```bash
cat <<EOF | sudo tee /etc/kubernetes/manifests/static-web.yaml
apiVersion: v1
kind: Pod
metadata:
  name: static-web
  labels:
    app: static-web
spec:
  containers:
  - name: nginx
    image: nginx:1.27
    ports:
    - containerPort: 80
EOF
```

There's no `kubectl apply` step. The kubelet picks the file up by itself within seconds.

**4. In another Mac terminal, check from `cp`.**

```bash
multipass shell cp
kubectl get pods -o wide
```
```text
NAME             READY   STATUS    ...   NODE
static-web-w1    1/1     Running   ...   w1
```

### Verify: try to delete it

```bash
kubectl delete pod static-web-w1
kubectl get pods            # it's back immediately (new AGE)
```

Now remove it properly, on **w1**:
```bash
sudo rm /etc/kubernetes/manifests/static-web.yaml
```
On cp, `kubectl get pods`: it's gone within a few seconds. ✅

### What just happened
The control plane on `cp` works the same way: `ls /etc/kubernetes/manifests` on cp shows `etcd.yaml`, `kube-apiserver.yaml` and so on. Module 5 relies on this: when the apiserver is broken you fix **that file**, not a Deployment.

### Snags
- **Never** save backup copies inside the manifests directory (for example `kube-apiserver.yaml.bak`). The kubelet may try to run them too. Save backups to `/root/` or `~/`.

### Exam-speed version
`ssh node` → `grep staticPodPath /var/lib/kubelet/config.yaml` → put the YAML in that directory → check from the control plane.

---

## Drill 8: CronJob every minute with history limit + deadline

**Goal:** a CronJob that runs every minute, keeps only 2 successful Jobs, and kills any run lasting longer than 30 seconds.

### Concepts

```mermaid
flowchart LR
    CJ[CronJob<br/>schedule + history limits] -->|every minute creates| J[Job<br/>activeDeadlineSeconds, backoffLimit] --> P[Pod<br/>restartPolicy: Never/OnFailure]
```

The fields live at **different levels**, and that's the whole trick of this drill:
- `successfulJobsHistoryLimit` → CronJob `spec`
- `activeDeadlineSeconds` → **Job** spec, which inside a CronJob is `spec.jobTemplate.spec`

Cron syntax: `minute hour day-of-month month day-of-week`. `*/1 * * * *` (or `* * * * *`) = every minute.

### Steps

**1. Generate.**

```bash
k create cronjob tick --image=busybox:1.36 --schedule="*/1 * * * *" $do -- sh -c 'date; sleep 5' > cj.yaml
```

**2. Edit `cj.yaml`.** The two new lines are marked:

```yaml
apiVersion: batch/v1
kind: CronJob
metadata:
  name: tick
spec:
  schedule: '*/1 * * * *'
  successfulJobsHistoryLimit: 2          # ← CronJob level
  jobTemplate:
    metadata:
      name: tick
    spec:
      activeDeadlineSeconds: 30          # ← Job level
      template:
        spec:
          containers:
          - name: tick
            image: busybox:1.36
            command: ["sh", "-c", "date; sleep 5"]
          restartPolicy: OnFailure
```

```bash
k apply -f cj.yaml
```

**3. Don't want to wait a minute? Trigger it by hand.**

```bash
k create job tick-manual --from=cronjob/tick
k logs job/tick-manual
```

### Verify (wait about 4 minutes)

```bash
k get cronjob tick
k get jobs
```
```text
NAME            COMPLETIONS   DURATION   AGE
tick-29123457   1/1           8s         2m
tick-29123458   1/1           8s         61s
```
Never more than 2 finished `tick-…` Jobs. ✅
`k get cj tick -o yaml | grep -E 'successfulJobs|activeDeadline'` confirms both fields made it in.

**4. Test the deadline.** Change `sleep 5` to `sleep 60`, apply, and wait about a minute:

```bash
k get jobs
k describe job <newest-tick-job> | grep -i deadline
```
```text
Warning  DeadlineExceeded  ...  Job was active longer than specified deadline
```

### Snags
- `activeDeadlineSeconds` at CronJob level → `unknown field`. It belongs under `jobTemplate.spec`.
- In the pod template, `restartPolicy` must be `Never` or `OnFailure` (not `Always`).

### Clean up
`k delete cronjob tick; k delete job tick-manual`

### Exam-speed version
`k create cronjob … $do > cj.yaml` → add the two fields at the right levels → `k create job x --from=cronjob/tick` to test.

---

## Drill 9: Liveness + readiness probes

**Goal:** see the two probe types do different things. A failing **readiness** probe takes the pod out of the Service; a failing **liveness** probe restarts the container.

### Concepts

| Probe | Question it asks | When it fails |
|---|---|---|
| **readiness** | "Should this pod get traffic right now?" | Pod shows `0/1`, removed from Service endpoints, **not** restarted |
| **liveness** | "Is this container stuck or broken?" | Container is **restarted** (RESTARTS +1) |
| startup | "Has it finished starting?" | Holds off the other probes until it passes |

`httpGet` counts any status 200–399 as success and anything else (like 404) as failure.

The setup: the nginx image ships two HTML files. Readiness checks `/index.html` and liveness checks `/50x.html`, so you can break each one on its own by deleting a file.

### Steps

**1. Generate and edit.**

```bash
k create deploy probe-web --image=nginx:1.27 --replicas=2 $do > probe.yaml
```

Add under the container (same indent as `image:`):

```yaml
        readinessProbe:
          httpGet:
            path: /index.html
            port: 80
          periodSeconds: 3
          failureThreshold: 1
        livenessProbe:
          httpGet:
            path: /50x.html
            port: 80
          periodSeconds: 5
          failureThreshold: 2
```

```bash
k apply -f probe.yaml
k expose deploy probe-web --port=80
k get pods -l app=probe-web -o wide          # both 1/1
k get endpointslices -l kubernetes.io/service-name=probe-web
```
```text
NAME              ADDRESSTYPE   PORTS   ENDPOINTS
probe-web-abcde   IPv4          80      192.168.1.5,192.168.2.7
```

**2. Break readiness on one pod.**

```bash
POD=$(k get pods -l app=probe-web -o jsonpath='{.items[0].metadata.name}')
k exec $POD -- rm /usr/share/nginx/html/index.html
```

### Verify

```bash
k get pods -l app=probe-web
k get endpointslices -l kubernetes.io/service-name=probe-web
```
```text
NAME                        READY   STATUS    RESTARTS
probe-web-6d9c7b8f5-k2m4n   0/1     Running   0        ← not ready, NOT restarted
probe-web-6d9c7b8f5-x7p9q   1/1     Running   0

ENDPOINTS
192.168.2.7                                      ← only one IP left
```
`k describe pod $POD` → `Readiness probe failed: HTTP probe failed with statuscode: 404` (or 403).

**3. Break liveness on the same pod.**

```bash
k exec $POD -- rm /usr/share/nginx/html/50x.html
k get pods -l app=probe-web -w
```
Within about 10 seconds RESTARTS goes to 1, and then the pod becomes `1/1` again. Restarting the container gave it a fresh filesystem from the image, so **both** files are back. That's the point of liveness probes: restarting fixes a broken container.

### Snags
- Pod never becomes ready right after creation: the probe path or port is wrong. Check `describe`.
- A liveness probe that's too aggressive (short period, low threshold) on a slow-starting app kills it in a loop. That's what startup probes are for.

### Clean up
`k delete deploy probe-web; k delete svc probe-web`

### Exam-speed version
`k create deploy … $do` → add `readinessProbe`/`livenessProbe` blocks (copy from the docs page "Configure Liveness, Readiness and Startup Probes") → apply → `k get ep`/`endpointslices`.
