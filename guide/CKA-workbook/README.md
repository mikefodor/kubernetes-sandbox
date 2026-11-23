# CKA Workbook: step-by-step companion to the study guide

**What this is:** `../CKA-study-guide.md` is the **map**: what's on the exam, in what order, and what "done" looks like. This workbook is the **walkthrough**. It takes every drill in the guide, one at a time, and gives you the exact commands, what you should see after each one, why it works, and how to clean up.

| File | Covers | Lab |
|---|---|---|
| `README.md` (this file) | How to use the workbook + a **Kubernetes primer** (read this first) | — |
| `01-workloads-scheduling.md` | Module 1 drills 1–9 | kind (+ Multipass for drill 7) |
| `02-storage.md` | Module 2 drills 1–6 | kind |
| `03-services-networking.md` | Module 3 drills 1–9 | kind (Calico) |
| `04-cluster-architecture.md` | Module 4 drills 1–10 | Multipass (kubeadm) |
| `05-troubleshooting.md` | Module 5 break/fix rows 1–13 | Multipass (+ kind for row 10) |

---

## How to use it

```mermaid
flowchart LR
    A[Read the drill in<br/>CKA-study-guide.md] --> B{Can you start it<br/>on your own?}
    B -->|Yes| C[Try it for ~10 min]
    B -->|No| D[Follow the workbook<br/>walkthrough step by step]
    C -->|Stuck| D
    C -->|Done| E[Check with the<br/>workbook's Verify step]
    D --> F[Clean up, then redo it<br/>WITHOUT the workbook]
    F --> E
    E --> G[Next time: use only the<br/>'Exam-speed version']
```

The first pass through a drill is about **understanding**, so follow every step and read the "What just happened" notes. The second pass is about **recall**, so close the workbook. By the third pass you should only need the short "Exam-speed version" at the end of each drill.

Every drill uses the same layout:

- **Goal**: what you're building, in plain words
- **Concepts**: only the ideas you need for this drill
- **Steps**: commands, each followed by what you should see
- **Verify**: how you (and the exam grader) know it worked
- **What just happened**: the explanation
- **Snags**: the mistakes people usually make
- **Clean up**: get back to a blank cluster
- **Exam-speed version**: the minimum set of commands

> Output in this workbook is **illustrative**. Pod names have random suffixes (`web-7c5b8d9f4-x2k9p`), and ages, IPs and versions will differ on your machine. Compare the *shape* (columns, status words), not exact strings.

---

## Kubernetes primer (the 20% that makes the other 80% make sense)

### 1. The core idea: you declare, controllers make it so

You never tell Kubernetes "start a container". You hand it a **desired state** ("I want 3 copies of nginx:1.27") and the cluster keeps working to make reality match. If a pod dies, a controller notices that the count is 2, not 3, and creates another. Almost every drill is a version of this: change the desired state, then watch the cluster catch up.

```mermaid
flowchart LR
    You[You: kubectl] -->|desired state| API[kube-apiserver]
    API <--> ETCD[(etcd: stores<br/>desired + actual state)]
    CTRL[Controllers<br/>Deployment, ReplicaSet, ...] -->|watch & fix| API
    SCH[Scheduler] -->|pick a node| API
    KL[kubelet on each node] -->|run the pods,<br/>report status| API
```

### 2. The objects you'll use most

```mermaid
flowchart TB
    D[Deployment<br/>'3 replicas of nginx:1.27,<br/>roll out changes safely'] -->|creates/owns| RS[ReplicaSet<br/>'keep exactly 3 of THIS pod template']
    RS --> P1[Pod]
    RS --> P2[Pod]
    RS --> P3[Pod]
    S[Service 'web'<br/>stable IP + DNS name] -.selects pods by label app=web.-> P1
    S -.-> P2
    S -.-> P3
```

| Object | What it is | Analogy |
|---|---|---|
| **Pod** | One or more containers that share an IP and storage. The smallest thing Kubernetes runs. | One running instance of your app |
| **ReplicaSet** | Keeps N identical pods running. You rarely touch it directly. | The headcount enforcer |
| **Deployment** | Manages ReplicaSets so you can do rolling updates and rollbacks. Each new pod template = a new ReplicaSet = a new **revision**. | The release manager |
| **Service** | A stable IP and DNS name in front of a changing set of pods, which it finds **by label**. | A load balancer with a fixed address |
| **Namespace** | A folder for objects. Names only have to be unique within a namespace. | A folder |
| **ConfigMap / Secret** | Key-value config you inject into pods as env vars or files. | `.env` file / password file |
| **Node** | A machine (VM, or a Docker container in kind) that runs pods. | A server |

### 3. Labels and selectors (this is how everything connects)

Labels are `key=value` tags on objects. Selectors are queries over those labels. A Service doesn't know pod names. It says "send traffic to anything labelled `app=web`". The same goes for Deployments→pods and NetworkPolicies→pods.

```bash
kubectl get pods --show-labels          # see the labels
kubectl get pods -l app=web             # filter by label
kubectl label pod mypod tier=frontend   # add a label
kubectl label pod mypod tier-           # remove a label (trailing dash)
```

**Half of all "my Service doesn't work" problems are a label/selector mismatch.**

### 4. Reading `kubectl get pods`

```text
NAME                   READY   STATUS             RESTARTS   AGE
web-7c5b8d9f4-x2k9p    1/1     Running            0          2m
web-6f9d7c8b5-q8m2n    0/1     ImagePullBackOff   0          40s
```

- **READY `1/1`**: containers ready / containers in the pod. `0/1` while Running means the readiness probe is failing.
- **RESTARTS**: if this keeps going up, the container keeps crashing.

| STATUS | Meaning | First thing to run |
|---|---|---|
| `Pending` | Not on a node yet (no room, taint, PVC not bound, quota…) | `kubectl describe pod <p>` → read **Events** at the bottom |
| `ContainerCreating` | On a node, still pulling the image or mounting volumes or setting up the network | `kubectl describe pod <p>` |
| `Running` | At least one container is running | — |
| `ErrImagePull` / `ImagePullBackOff` | The image name or tag is wrong, or it needs credentials | `describe` → look for the image name |
| `CrashLoopBackOff` | The container starts, exits, and Kubernetes waits longer before each retry | `kubectl logs <p> --previous` |
| `Completed` | The container exited 0 (normal for Jobs) | — |
| `Terminating` | Being deleted | Wait; if it's stuck, check finalizers |

**The golden rule: `kubectl describe` and read the Events at the bottom.** It's the answer most of the time.

### 5. The four ways to change things

| Way | Example | When to use it |
|---|---|---|
| **Imperative create** | `kubectl create deployment web --image=nginx` | Quick creation of standard objects |
| **Imperative modify** | `kubectl set image`, `scale`, `label`, `annotate`, `patch`, `expose` | Small targeted changes |
| **Edit live** | `kubectl edit deploy web` (opens vim, applies on save) | Changing a field that has no `set` command |
| **Declarative file** | `kubectl apply -f web.yaml` | Anything complex; anything you'll want to redo |

The exam pattern combines the first and last: **generate YAML with `--dry-run=client -o yaml`, edit the file, apply it.**

```bash
export do="--dry-run=client -o yaml"
kubectl create deployment web --image=nginx:1.27 --replicas=3 $do > web.yaml
vim web.yaml                 # add what the generator can't (probes, volumes, tolerations…)
kubectl apply -f web.yaml
```

> **Pods are mostly immutable.** You can't change a running pod's volumes, env, or most of its spec. `kubectl edit pod` will refuse and save your edit to `/tmp/kubectl-edit-xxxx.yaml`. The fix: `kubectl replace --force -f /tmp/kubectl-edit-xxxx.yaml` (deletes and recreates). Deployments don't have this problem: edit the Deployment and it rolls out new pods.

### 6. Anatomy of a YAML manifest

```yaml
apiVersion: apps/v1          # which API group/version (kubectl explain deploy shows it)
kind: Deployment             # what type of object
metadata:                    # identity
  name: web
  namespace: default
  labels: { app: web }
spec:                        # desired state; different for every kind
  replicas: 3
  selector:
    matchLabels: { app: web }     # which pods this Deployment owns...
  template:                       # ...and the pod blueprint it creates them from
    metadata:
      labels: { app: web }        # ...must match the selector above
    spec:
      containers:                 # a LIST: each item starts with "-"
      - name: nginx
        image: nginx:1.27
```

Rules that bite beginners:
- **Indentation is structure.** 2 spaces, never tabs. A field indented one level wrong goes to the wrong parent and gets silently ignored or rejected.
- `-` starts a list item. `containers:`, `volumes:`, `env:`, `tolerations:`, `ports:` are lists.
- When you don't know where a field goes, ask the cluster: `kubectl explain deploy.spec.template.spec.tolerations` or `kubectl explain pod.spec --recursive | less`.

### 7. Vim survival kit

| Keys | Does |
|---|---|
| `i` | Start typing (insert mode) |
| `Esc` | Stop typing (back to normal mode) |
| `:wq` Enter | Save and quit |
| `:q!` Enter | Quit **without** saving |
| `dd` / `u` | Delete line / undo |
| `yy` then `p` | Copy line / paste below |
| `/text` Enter, `n` | Search, next match |
| `:set paste` | Before pasting YAML, so vim doesn't auto-indent it into a mess |
| `V` + arrows, then `>` or `<` | Indent / un-indent a block of lines |

### 8. Where am I? (contexts and namespaces)

```bash
kubectl config get-contexts           # * marks the current one
kubectl config use-context kind-cka   # your kind cluster is named "cka", so its context is "kind-cka"
kubectl config set-context --current --namespace=dev   # change the default namespace
kubectl get pods -n dev               # or name the namespace per command
kubectl get pods -A                   # all namespaces
```

- **kind**: run `kubectl` on your Mac. Node names are `cka-control-plane`, `cka-worker`, `cka-worker2`.
- **Multipass**: run `kubectl` inside the control plane VM (`multipass shell cp`). Node names are `cp`, `w1`, `w2`. To run a command on a worker, open another terminal and run `multipass shell w1`.

### 9. Your two most-used helper pods

```bash
# A throwaway shell inside the cluster. Deleted when you exit.
kubectl run tmp --rm -it --image=busybox:1.36 --restart=Never -- sh
#   inside:  wget -qO- -T2 http://web        (HTTP test, 2s timeout)
#            nslookup web.default.svc.cluster.local

# A long-lived test pod you can exec into repeatedly
kubectl run client --image=busybox:1.36 -- sleep 3600
kubectl exec -it client -- sh
```

### 10. Cleaning up

```bash
kubectl delete deploy web                  # one object
kubectl delete -f web.yaml                 # everything in a file
kubectl delete pod web --force --grace-period 0   # don't wait 30s
kubectl delete ns drills                   # a namespace AND everything inside it
kind delete cluster --name cka             # nuclear option: rebuild kind from scratch (~1 min + Calico)
```

**Tip:** do drills in a scratch namespace (`kubectl create ns drills`, then `kubectl config set-context --current --namespace=drills`). Cleanup is then one `kubectl delete ns drills`. The workbook uses `default` unless a drill names a namespace, to keep commands short.

---

## Glossary of terms you'll see in the walkthroughs

| Term | Meaning |
|---|---|
| **Control plane** | apiserver + etcd + scheduler + controller-manager, the cluster's "brain" |
| **kubelet** | Agent on every node. Starts and stops containers and reports to the apiserver |
| **Static pod** | A pod the kubelet runs straight from a file in `/etc/kubernetes/manifests/`, with no apiserver involved. This is how the control plane itself runs on kubeadm clusters. |
| **CNI** | The network plugin (Calico on kind, Flannel on Multipass) that gives pods IPs |
| **Taint / toleration** | A taint on a node repels pods; a toleration on a pod lets it ignore that taint |
| **Revision** | A numbered snapshot of a Deployment's pod template, used for rollbacks |
| **Endpoints / EndpointSlice** | The live list of pod IPs behind a Service |
| **PV / PVC** | PersistentVolume (a piece of storage) / PersistentVolumeClaim (a pod's request for one) |
