# Module 4 walkthroughs: Cluster Architecture, Installation & Configuration

Lab: **Multipass kubeadm cluster** (`cp`, `w1`, `w2`). Run `kubectl` on **cp** (`multipass shell cp`) unless a step says otherwise. Drill 6 (RBAC) and drills 7–9 (Helm/Kustomize/CRDs) also work on kind.

> **Snapshot before drills 2–5.** They change the cluster for real.
> ```bash
> multipass stop cp w1 w2
> multipass snapshot cp; multipass snapshot w1; multipass snapshot w2
> multipass list --snapshots
> multipass start cp w1 w2
> # roll back later: multipass stop <vm>; multipass restore <vm>.<snapshot-name>
> ```

**Placeholders.** I don't state Kubernetes, etcd or tool versions because I can't confirm the current ones. Wherever you see `1.OLD` / `1.NEW` / `<VERSION>`, use the real values. The steps below show how to look them up.

---

## Drill 1: Build the cluster from scratch, using only kubernetes.io

**Goal:** repeat guide section 0.3 without the guide, using the official docs, because that's what you'll have in the exam.

### The docs pages, in order
Search kubernetes.io for these titles:
1. **"Container Runtimes"**: kernel modules (`overlay`, `br_netfilter`), the sysctl settings, containerd and the `SystemdCgroup = true` setting.
2. **"Installing kubeadm"**: swap off, the pkgs.k8s.io apt repo, installing `kubelet kubeadm kubectl`, `apt-mark hold`.
3. **"Creating a cluster with kubeadm"**: `kubeadm init`, copying the kubeconfig, installing a pod network add-on, `kubeadm join`.

### Why each step exists
| Step | Why |
|---|---|
| `overlay`, `br_netfilter` modules | Container filesystems (overlay) and letting iptables see bridged pod traffic |
| `net.ipv4.ip_forward = 1` | The node must route packets between pods and nodes |
| `swapoff -a` | The kubelet refuses to start with swap on (by default) |
| `SystemdCgroup = true` | The kubelet and containerd must use the same cgroup driver (systemd), or pods behave oddly |
| `apt-mark hold` | Stops `apt upgrade` from changing Kubernetes versions behind your back |
| `--pod-network-cidr` | The pod IP range. It must match the CNI's config (Flannel's default is `10.244.0.0/16`) |
| CNI install | Until a CNI is installed, nodes stay `NotReady` and CoreDNS stays `Pending` |

### Steps
```bash
# From the Mac: fresh VMs
multipass delete --purge cp w1 w2
for n in cp w1 w2; do multipass launch 24.04 --name $n --cpus 2 --memory 2G --disk 15G; done
```
Then, with only the docs open, prepare all three nodes, `init` on cp, install Flannel, and join w1/w2. **Time yourself.**

### Verify
```bash
kubectl get nodes                   # 3 nodes, Ready
kubectl -n kube-system get pods     # coredns Running, kube-proxy x3, etcd/apiserver/... on cp
kubectl -n kube-flannel get pods    # one per node
```

### Snags
- `kubeadm init` preflight errors: read them. They tell you exactly what's missing (swap, ip_forward, …).
- Nodes `NotReady` after join: CNI not installed yet, or it hasn't started on that node. `kubectl describe node w1` → Conditions.
- Lost the join command: `kubeadm token create --print-join-command` (on cp) prints a fresh one.

---

## Drill 2: Remove `w2`, then re-join it

### Concepts
- **cordon** = mark the node unschedulable (no new pods). **drain** = cordon + evict the pods running there. DaemonSet pods can't be evicted, hence `--ignore-daemonsets`.
- `kubeadm reset` undoes `kubeadm join`/`init` on that machine.
- Join tokens expire (24h by default), so you usually need a fresh one.

### Steps

**On cp:**
```bash
kubectl drain w2 --ignore-daemonsets --delete-emptydir-data
kubectl get nodes                  # w2  Ready,SchedulingDisabled
kubectl delete node w2
kubectl get nodes                  # w2 gone
```

**On w2** (`multipass shell w2`):
```bash
sudo kubeadm reset -f
sudo rm -rf /etc/cni/net.d         # reset tells you it doesn't clean this up
```

**On cp, a fresh join command:**
```bash
kubeadm token list                         # old tokens and expiry
kubeadm token create --print-join-command
```
```text
kubeadm join 192.168.64.5:6443 --token abcdef.0123456789abcdef --discovery-token-ca-cert-hash sha256:...
```

**On w2:**
```bash
sudo kubeadm join 192.168.64.5:6443 --token … --discovery-token-ca-cert-hash sha256:…
```

### Verify
On cp: `kubectl get nodes -w` → w2 comes back and turns `Ready` within about a minute. ✅
It is **not** cordoned any more, because it registered as a new node.

---

## Drill 3: Upgrade the cluster by one minor version

### Concepts
- You upgrade **one minor at a time** (1.OLD → 1.NEW), **control plane first, then the workers**.
- On each node: upgrade **kubeadm** first, use it to upgrade the components, then upgrade **kubelet + kubectl** and restart the kubelet.
- The pkgs.k8s.io repo is **per minor version**, so you first switch the apt source to the new minor.

```mermaid
flowchart TB
    subgraph CP[On cp]
        A[Switch apt repo to v1.NEW] --> B[Install new kubeadm]
        B --> C[kubeadm upgrade plan]
        C --> D[kubeadm upgrade apply v1.NEW.x]
        D --> E[drain cp]
        E --> F[Install new kubelet + kubectl<br/>restart kubelet]
        F --> G[uncordon cp]
    end
    subgraph W[On each worker, one at a time]
        H[Switch apt repo, install new kubeadm] --> I[kubeadm upgrade node]
        I --> J[drain from cp]
        J --> K[new kubelet + kubectl, restart kubelet]
        K --> L[uncordon from cp]
    end
    G --> H
```

Docs page: **"Upgrading kubeadm clusters"**. Keep it open; it's allowed in the exam.

### Steps: control plane (on cp)

**1. Where are you now?**
```bash
kubectl get nodes                                  # VERSION column = kubelet versions
kubeadm version -o short
cat /etc/apt/sources.list.d/kubernetes.list        # shows .../stable:/v1.OLD/deb/
```

**2. Point apt at the next minor and see which patch versions exist.**
```bash
OLD=v1.OLD; NEW=v1.NEW        # e.g. the minor you have, and the one after it
sudo sed -i "s#$OLD#$NEW#" /etc/apt/sources.list.d/kubernetes.list
sudo apt-get update
apt-cache madison kubeadm | head -3
```
```text
   kubeadm | 1.NEW.2-1.1 | https://pkgs.k8s.io/core:/stable:/v1.NEW/deb  Packages
```
Note the exact version string (e.g. `1.NEW.2-1.1`). You'll need it below.

**3. Upgrade kubeadm.**
```bash
sudo apt-mark unhold kubeadm
sudo apt-get install -y kubeadm='1.NEW.2-*'
sudo apt-mark hold kubeadm
kubeadm version -o short                           # v1.NEW.2
```

**4. Plan, then apply.**
```bash
sudo kubeadm upgrade plan          # lists what will change and the exact apply command
sudo kubeadm upgrade apply v1.NEW.2
```
Answer `y`. It takes a few minutes and ends with:
```text
[upgrade/successful] SUCCESS! Your cluster was upgraded to "v1.NEW.2". Enjoy!
```
Now the control plane **components** are upgraded, but `kubectl get nodes` still shows the old version, because that column is the **kubelet's** version.

**5. Drain cp, upgrade the kubelet and kubectl, uncordon.**
```bash
kubectl drain cp --ignore-daemonsets --delete-emptydir-data
sudo apt-mark unhold kubelet kubectl
sudo apt-get install -y kubelet='1.NEW.2-*' kubectl='1.NEW.2-*'
sudo apt-mark hold kubelet kubectl
sudo systemctl daemon-reload && sudo systemctl restart kubelet
kubectl uncordon cp
kubectl get nodes                  # cp now shows v1.NEW.2
```

### Steps: each worker (w1, then w2)

**On the worker:**
```bash
OLD=v1.OLD; NEW=v1.NEW
sudo sed -i "s#$OLD#$NEW#" /etc/apt/sources.list.d/kubernetes.list
sudo apt-get update
sudo apt-mark unhold kubeadm && sudo apt-get install -y kubeadm='1.NEW.2-*' && sudo apt-mark hold kubeadm
sudo kubeadm upgrade node
```

**On cp:** `kubectl drain w1 --ignore-daemonsets --delete-emptydir-data`

**On the worker:**
```bash
sudo apt-mark unhold kubelet kubectl
sudo apt-get install -y kubelet='1.NEW.2-*' kubectl='1.NEW.2-*'
sudo apt-mark hold kubelet kubectl
sudo systemctl daemon-reload && sudo systemctl restart kubelet
```

**On cp:** `kubectl uncordon w1`

### Verify
```bash
kubectl get nodes
```
```text
NAME   STATUS   ROLES           VERSION
cp     Ready    control-plane   v1.NEW.2
w1     Ready    <none>          v1.NEW.2
w2     Ready    <none>          v1.NEW.2
```
All Ready, none `SchedulingDisabled`. ✅

### Snags
- `kubeadm upgrade apply` refuses: you tried to skip a minor, or the kubeadm binary isn't the new one.
- The exam often has you upgrade **only the control plane** or **only to a specific patch**. Read the task.
- Forgot to uncordon → node shows `SchedulingDisabled`. Easy points lost.

---

## Drill 4: etcd backup → change something → restore

### Concepts
- etcd holds **all** cluster state. A snapshot is a point-in-time copy of it.
- etcd only accepts clients with a TLS certificate, so every `etcdctl` command needs `--cacert/--cert/--key`. You read those paths from `/etc/kubernetes/manifests/etcd.yaml`.
- **Restore** = write the snapshot into a **new** data directory, then point the etcd static pod at that directory. The cluster jumps back in time, so anything created after the snapshot disappears.

### Steps (on cp)

**1. Get `etcdctl` and `etcdutl`.** The binaries should match your etcd version:
```bash
kubectl -n kube-system get pod etcd-cp -o jsonpath='{.spec.containers[0].image}'; echo
# e.g. registry.k8s.io/etcd:3.5.x-0  → etcd version v3.5.x
uname -m        # aarch64 → arm64 (Apple silicon), x86_64 → amd64
```
```bash
ETCD_VER=v3.5.x       # from the image tag above
ARCH=arm64            # or amd64
curl -L https://github.com/etcd-io/etcd/releases/download/${ETCD_VER}/etcd-${ETCD_VER}-linux-${ARCH}.tar.gz -o /tmp/etcd.tgz
tar xzf /tmp/etcd.tgz -C /tmp
sudo mv /tmp/etcd-${ETCD_VER}-linux-${ARCH}/etcd{ctl,utl} /usr/local/bin/
etcdctl version
```
(Quicker alternative: `sudo apt install etcd-client`. It may be an older version and may not include `etcdutl`; `etcdctl snapshot restore` still works but is deprecated.)

> On the exam `etcdctl` is usually already installed. This step is lab-only.

**2. Read the cert paths from the manifest** (don't memorise them):
```bash
sudo grep -E 'listen-client-urls|cert-file|key-file|trusted-ca-file' /etc/kubernetes/manifests/etcd.yaml
```
```text
    - --cert-file=/etc/kubernetes/pki/etcd/server.crt
    - --key-file=/etc/kubernetes/pki/etcd/server.key
    - --listen-client-urls=https://127.0.0.1:2379,https://192.168.64.5:2379
    - --trusted-ca-file=/etc/kubernetes/pki/etcd/ca.crt
```
Map them: `trusted-ca-file` → `--cacert`, `cert-file` → `--cert`, `key-file` → `--key`.

**3. Snapshot.**
```bash
sudo mkdir -p /opt/backup
sudo ETCDCTL_API=3 etcdctl --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key \
  snapshot save /opt/backup/etcd.db
sudo etcdutl snapshot status /opt/backup/etcd.db -w table     # sanity check: hash, revision, size
```

**4. Change something after the snapshot.**
```bash
kubectl create deploy canary --image=nginx
kubectl get deploy canary            # exists
```

**5. Restore into a new directory.**
```bash
sudo etcdutl snapshot restore /opt/backup/etcd.db --data-dir /var/lib/etcd-restored
sudo ls /var/lib/etcd-restored       # member/
```

**6. Point etcd at it.** Back up the manifest **outside** the manifests directory, then edit:
```bash
sudo cp /etc/kubernetes/manifests/etcd.yaml /root/etcd.yaml.bak
sudo vi /etc/kubernetes/manifests/etcd.yaml
```
Near the bottom, in `volumes:`, change **only** the `etcd-data` hostPath:
```yaml
  volumes:
  - hostPath:
      path: /var/lib/etcd-restored     # was /var/lib/etcd
      type: DirectoryOrCreate
    name: etcd-data
```
Leave `--data-dir=/var/lib/etcd` alone. That's the path **inside** the container, and it's still where the volume is mounted.

**7. Wait for etcd and the apiserver to restart.** This takes 1–2 minutes, and kubectl will error during it. That's normal.
```bash
watch -n2 'sudo crictl ps | grep -E "etcd|apiserver"'     # Ctrl+C when both are Running with a fresh age
```
(If `crictl` complains about the endpoint, see the crictl setup at the top of `05-troubleshooting.md`.)
If nothing restarts after ~2 min: `sudo systemctl restart kubelet`.

### Verify
```bash
kubectl get deploy canary
```
```text
Error from server (NotFound): deployments.apps "canary" not found
```
✅ The cluster went back to the snapshot. `kubectl get nodes` and `kubectl get pods -A` look healthy.

### Snags
- `context deadline exceeded` on `snapshot save`: wrong endpoint or certs. Re-read the manifest.
- Restored into the **existing** `/var/lib/etcd` → error "data-dir exists". Always use a new directory.
- etcd stuck `CrashLoopBackOff`: typo in the hostPath. `sudo crictl logs <etcd-id>`, or restore `/root/etcd.yaml.bak`.

---

## Drill 5: Certificate expiry and renewal

### Steps (on cp)
```bash
sudo kubeadm certs check-expiration
```
```text
CERTIFICATE                EXPIRES                  RESIDUAL TIME   CERTIFICATE AUTHORITY
admin.conf                 Nov 22, 2027 10:00 UTC   364d            ca
apiserver                  Nov 22, 2027 10:00 UTC   364d            ca
...
CERTIFICATE AUTHORITY   EXPIRES                  RESIDUAL TIME
ca                      Nov 20, 2036 10:00 UTC   9y
```
Component certs last 1 year; the CAs last 10.

```bash
sudo kubeadm certs renew all
```
The output ends with something like:
```text
Done renewing certificates. You must restart the kube-apiserver, kube-controller-manager,
kube-scheduler and etcd, so that they can use the new certificates.
```

**Restarting static pods.** They have no Deployment to `rollout restart`. Move the manifests out and back in:
```bash
cd /etc/kubernetes/manifests
sudo mkdir -p /root/manifests-tmp
sudo mv kube-apiserver.yaml kube-controller-manager.yaml kube-scheduler.yaml etcd.yaml /root/manifests-tmp/
sleep 20                                          # kubelet stops them
sudo mv /root/manifests-tmp/*.yaml .              # kubelet starts them again
```
`admin.conf` was renewed too, so refresh your kubeconfig:
```bash
sudo cp /etc/kubernetes/admin.conf ~/.kube/config && sudo chown $(id -u):$(id -g) ~/.kube/config
```

### Verify
`sudo kubeadm certs check-expiration` shows ~365d residual time for everything; `kubectl get nodes` works.

**The answer to "which components need a restart":** kube-apiserver, kube-controller-manager, kube-scheduler, etcd. (The kubelet rotates its own client cert automatically on kubeadm clusters.)

---

## Drill 6: RBAC, a ServiceAccount (namespaced) + user `jane` (cluster-wide)

### Concepts

```mermaid
flowchart LR
    S1[ServiceAccount dev/app-sa] --> RB[RoleBinding<br/>ns: dev] --> R[Role deploy-reader<br/>get,list deployments<br/>ns: dev]
    U[User jane<br/>cert CN=jane] --> CRB[ClusterRoleBinding] --> CR[ClusterRole node-reader<br/>get,list,watch nodes]
```

| | Namespaced | Cluster-wide |
|---|---|---|
| Permission set | **Role** | **ClusterRole** |
| Grant | **RoleBinding** | **ClusterRoleBinding** |

- **Nodes** (and PVs, namespaces, StorageClasses…) aren't namespaced, so access to them **must** be a ClusterRole + ClusterRoleBinding. `k api-resources --namespaced=false` lists these resources.
- "Users" don't exist as objects in Kubernetes. A user is whoever presents a cert signed by the cluster CA. The cert's CN is the username and O is the group.

### Steps

**Part A: ServiceAccount**
```bash
kubectl create ns dev
kubectl create sa app-sa -n dev
kubectl create role deploy-reader -n dev --verb=get,list --resource=deployments
kubectl create rolebinding app-sa-deploy-reader -n dev --role=deploy-reader --serviceaccount=dev:app-sa
```
```bash
kubectl auth can-i list deployments -n dev     --as=system:serviceaccount:dev:app-sa   # yes
kubectl auth can-i delete deployments -n dev   --as=system:serviceaccount:dev:app-sa   # no
kubectl auth can-i list deployments -n default --as=system:serviceaccount:dev:app-sa   # no (other namespace)
kubectl auth can-i list pods -n dev            --as=system:serviceaccount:dev:app-sa   # no (other resource)
```
Note the `--as` format for ServiceAccounts: `system:serviceaccount:<ns>:<name>`.

**Part B: user `jane`.** Create the cert and kubeconfig entry exactly as in guide section 4.5 (the `openssl` + CSR + `certificate approve` block). Then:
```bash
kubectl create clusterrole node-reader --verb=get,list,watch --resource=nodes
kubectl create clusterrolebinding jane-node-reader --clusterrole=node-reader --user=jane
```

### Verify
```bash
kubectl auth can-i list nodes --as=jane              # yes
kubectl auth can-i delete nodes --as=jane            # no
kubectl auth can-i list pods --as=jane               # no

# Actually use jane's identity:
kubectl --context=jane@kubernetes get nodes          # works
kubectl --context=jane@kubernetes get pods           # Forbidden
kubectl auth whoami --context=jane@kubernetes        # Username: jane, Groups: [dev-team …]
```
(`--cluster=kubernetes` in guide 4.5 matches the kubeadm cluster name. On kind the cluster is `kind-cka`; check with `kubectl config get-clusters`.)

### Snags
- `--serviceaccount` takes `ns:name`; `--user` takes the plain name.
- A RoleBinding **can** reference a ClusterRole. That grants the ClusterRole's permissions, but only inside the RoleBinding's namespace. Exams like this one.
- `k describe rolebinding -n dev` / `k describe role -n dev deploy-reader` show what's granted.

### Clean up
`kubectl delete ns dev; kubectl delete clusterrolebinding jane-node-reader; kubectl delete clusterrole node-reader`

---

## Drill 7: Helm: install, upgrade, roll back

### Concepts
- A **chart** is a package of templated YAML. A **release** is one installed copy of a chart, with a name and a namespace. Each install/upgrade/rollback is a numbered **revision** of the release (like Deployment revisions).
- **Values** are the chart's settings. `helm show values` lists them, and `--set key=value` or `-f my-values.yaml` overrides them.

> **Why podinfo?** Bitnami changed how it distributes its free images in 2025, and some of its charts may now fail to pull images. **podinfo** is a small chart built for demos. The commands are the same for any chart.

### Steps
Install Helm on the node first if needed (`sudo snap install helm --classic` on Ubuntu; `brew install helm` on the Mac for kind).

```bash
helm repo add podinfo https://stefanprodan.github.io/podinfo
helm repo update
helm search repo podinfo
helm show values podinfo/podinfo | grep -n replicaCount      # find the value's name
```

**Install** (revision 1):
```bash
helm install web podinfo/podinfo -n web --create-namespace --set replicaCount=2
helm list -n web
kubectl get deploy -n web                  # READY 2/2
helm get values web -n web                 # USER-SUPPLIED VALUES: replicaCount: 2
```

**Upgrade** (revision 2):
```bash
helm upgrade web podinfo/podinfo -n web --set replicaCount=3
kubectl get deploy -n web                  # 3/3
helm history web -n web
```
```text
REVISION  STATUS      CHART           DESCRIPTION
1         superseded  podinfo-x.y.z   Install complete
2         deployed    podinfo-x.y.z   Upgrade complete
```

**Rollback** (creates revision 3, a copy of 1):
```bash
helm rollback web 1 -n web
```

### Verify
```bash
kubectl get deploy -n web                  # back to 2/2 ✅
helm history web -n web                    # revision 3: "Rollback to 1"
```

### Snags
- `helm upgrade` **without** `--set`/`-f` resets values to the chart defaults unless you add `--reuse-values`. This catches people out.
- Forgetting `-n` → helm looks in `default` and says "release not found".
- `helm template web podinfo/podinfo --set replicaCount=2` renders the YAML without installing anything. Handy when an exam task says "save the manifests to a file".

### Clean up
`helm uninstall web -n web; kubectl delete ns web`

---

## Drill 8: Kustomize: base + prod overlay

### Concepts
Kustomize patches plain YAML **without templates**. A **base** holds the common manifests; an **overlay** points at the base and lists changes. It's built into kubectl (`kubectl kustomize`, `kubectl apply -k`).

```mermaid
flowchart LR
    B[base/<br/>deployment.yaml<br/>kustomization.yaml] --> O[overlays/prod/kustomization.yaml<br/>namespace: prod<br/>labels env=prod<br/>replicas: 5]
    O -->|kubectl apply -k| C[(cluster)]
```

### Steps
```bash
mkdir -p kz/base kz/overlays/prod && cd kz
kubectl create deploy web --image=nginx:1.27 --replicas=1 --dry-run=client -o yaml > base/deployment.yaml
```

`base/kustomization.yaml`:
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
- deployment.yaml
```

`overlays/prod/kustomization.yaml`:
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
- ../../base
namespace: prod              # put everything in prod
labels:
- pairs:
    env: prod                # add this label...
  includeSelectors: true     # ...to selectors and pod templates too
replicas:
- name: web
  count: 5
```
(Older docs use `commonLabels: {env: prod}` instead of `labels:`. It's deprecated but does the same thing.)

**Render first, apply second.**
```bash
kubectl kustomize overlays/prod        # read it: namespace prod, env: prod everywhere, replicas 5
kubectl create ns prod                 # kustomize doesn't create the namespace for you
kubectl apply -k overlays/prod
```

### Verify
```bash
kubectl get deploy -n prod --show-labels       # web, 5/5, env=prod
kubectl get pods -n prod -l env=prod           # 5 pods
kubectl kustomize base                         # base unchanged: 1 replica, no namespace
```

### Clean up
`kubectl delete -k overlays/prod; cd ..`

---

## Drill 9: CRDs and an operator (cert-manager)

### Concepts
- A **CRD** (CustomResourceDefinition) teaches the API a new kind, such as `Certificate`. Once installed, `kubectl get certificates` works like any built-in resource.
- An **operator/controller** is a pod that watches those custom resources and acts on them. A CRD without a controller is just stored data.

### Steps

**1. Install** (take the current release version from cert-manager's docs → Installation → kubectl apply):
```bash
kubectl apply -f https://github.com/cert-manager/cert-manager/releases/download/<VERSION>/cert-manager.yaml
kubectl -n cert-manager rollout status deploy/cert-manager-webhook   # wait for this before creating resources
```

**2. Explore what it added.**
```bash
kubectl get crd | grep cert-manager
kubectl api-resources --api-group=cert-manager.io
kubectl explain certificate.spec
kubectl explain certificate.spec.issuerRef
```

**3. Create custom resources.** A self-signed Issuer and a Certificate:
```yaml
# cert.yaml
apiVersion: cert-manager.io/v1
kind: Issuer
metadata:
  name: selfsigned
  namespace: default
spec:
  selfSigned: {}
---
apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: demo-cert
  namespace: default
spec:
  secretName: demo-cert-tls
  dnsNames: ["demo.local"]
  issuerRef:
    name: selfsigned
    kind: Issuer
```
```bash
kubectl apply -f cert.yaml
```

### Verify
```bash
kubectl get issuer,certificate
```
```text
NAME                                READY   AGE
issuer.cert-manager.io/selfsigned   True    10s

NAME                                    READY   SECRET          AGE
certificate.cert-manager.io/demo-cert   True    demo-cert-tls   10s
```
```bash
kubectl get secret demo-cert-tls          # type kubernetes.io/tls, created by the operator, not by you ✅
```

### Snags
- `failed calling webhook "webhook.cert-manager.io"`: you applied too early. Wait for the webhook rollout, then re-apply.

### Clean up
`kubectl delete -f cert.yaml; kubectl delete -f https://github.com/cert-manager/cert-manager/releases/download/<VERSION>/cert-manager.yaml`

---

## Drill 10: Extension interfaces (CNI / CRI / CSI): know where things live

**Goal:** answer the three questions without looking anything up. Here's how to **find** the answers on a node, so you learn them by looking rather than memorising.

**CNI: where is its config?** (on any node)
```bash
ls /etc/cni/net.d/           # 10-flannel.conflist  ← config
ls /opt/cni/bin/             # bridge, flannel, host-local, loopback, …  ← plugin binaries
```

**CRI: which socket does the kubelet use?**
```bash
sudo grep -r "containerd.sock" /var/lib/kubelet/ 2>/dev/null
# → /var/lib/kubelet/kubeadm-flags.env:  --container-runtime-endpoint=unix:///run/containerd/containerd.sock
#   (or containerRuntimeEndpoint: in /var/lib/kubelet/config.yaml on newer versions)
ls -l /run/containerd/containerd.sock
```

**CSI: what does a driver register?**
- A cluster-level **`CSIDriver`** object (`kubectl get csidriver`)
- On each node, its node plugin registers with the kubelet via a socket under `/var/lib/kubelet/plugins_registry/`, and appears in that node's **`CSINode`** object (`kubectl get csinode`)
- StorageClasses then name the driver in `provisioner:`

(The kind and Multipass labs have no CSI driver by default, so these lists will be empty. That's expected.)

### Your answer card
| Interface | Does | Lives at |
|---|---|---|
| **CNI** | Gives pods IPs and connects them | `/etc/cni/net.d/` (config), `/opt/cni/bin/` (binaries) |
| **CRI** | kubelet ↔ container runtime | `unix:///run/containerd/containerd.sock`, set via `--container-runtime-endpoint` / `containerRuntimeEndpoint` |
| **CSI** | kubelet/K8s ↔ storage system | `CSIDriver` + `CSINode` objects; node socket in `/var/lib/kubelet/plugins_registry/` |
