# CKA Study Guide

**Takeaway:** You already know most of what the *Workloads* and *Storage* domains test. Those two are only 25% of the exam. The other 75% is Troubleshooting, Cluster Architecture (kubeadm, upgrades, RBAC, Helm/Kustomize, CRDs) and Networking (Services, NetworkPolicy, Ingress/Gateway API, DNS), and kind can't give you practice on most of it. So this guide does three things:

1. Gets you **fast** at the objects you already know. The exam is a race against the clock.
2. Builds a **real kubeadm cluster on Multipass VMs** so you can install, upgrade, back up and break a cluster.
3. Ends with **break/fix troubleshooting drills**, the biggest part of the exam.

> 📘 **Step-by-step walkthroughs:** every drill in this guide has a detailed walkthrough (commands, expected output, explanations, cleanup) in [`CKA-workbook/`](CKA-workbook/README.md). Start with its README, which includes a Kubernetes primer.

> ⚠️ **Check these before you book.** Exam details change. The Linux Foundation updated the CKA curriculum in early 2025, adding Helm/Kustomize, Gateway API, CRDs/operators and autoscaling. The facts below are as I understand them, but confirm them on the official pages: the [CKA exam page](https://training.linuxfoundation.org/certification/certified-kubernetes-administrator-cka/), the [curriculum repo](https://github.com/cncf/curriculum) and the LF "Important Instructions" / allowed-resources page. I have **not** listed a price or a Kubernetes version because I can't confirm the current ones.

---

## 0. Exam at a glance

| Item | Detail (verify on LF site) |
|---|---|
| Format | Hands-on tasks in a remote Linux desktop (terminal + browser). No multiple choice. |
| Length | 2 hours, roughly 15–20 tasks with different weights |
| Passing score | 66% |
| Open book? | Yes, but only the allowed docs (kubernetes.io/docs, kubernetes.io/blog, plus whatever else the current allowed list names) |
| Included extras | One free retake + 2 sessions on the killer.sh simulator (each stays open for 36 hours) |
| Validity | 2 years |

### Domain weights (2025 curriculum)

| Domain | Weight | Your starting point |
|---|---|---|
| Troubleshooting | **30%** | 🔴 Mostly new |
| Cluster Architecture, Installation & Configuration | **25%** | 🔴 Mostly new |
| Services & Networking | **20%** | 🟡 Partial |
| Workloads & Scheduling | **15%** | 🟢 Strong (pods, deployments, rollouts, CMs, secrets) |
| Storage | **10%** | 🟢 Strong (PVs), 🟡 StorageClasses/dynamic provisioning |

### Study path

```mermaid
flowchart LR
    A[Module 0<br/>Lab setup + speed] --> B[Module 1<br/>Workloads & Scheduling]
    B --> C[Module 2<br/>Storage]
    C --> D[Module 3<br/>Services & Networking]
    D --> E[Module 4<br/>Cluster Architecture<br/>kubeadm / RBAC / Helm]
    E --> F[Module 5<br/>Troubleshooting]
    F --> G[Module 6<br/>Mock exams<br/>killer.sh x2]
    G -->|score < 80%| F
    G -->|score ≥ 80%| H[Book / sit exam]
```

The order runs from familiar to unfamiliar, so you build speed on known material before the hard parts. You don't have a date yet, so let **Module 6's readiness checklist** decide when to book, not the calendar.

---

## Module 0: Lab setup and exam speed

### 0.1 Two labs, two jobs

| Lab | Use it for | Why |
|---|---|---|
| **kind** (multi-node) | Daily drills: workloads, scheduling, services, NetworkPolicy, storage, RBAC, Helm | Starts in seconds, easy to throw away |
| **Multipass VMs + kubeadm** | Installing, joining nodes, upgrading, etcd backup/restore, kubelet/static-pod troubleshooting | The exam runs on kubeadm clusters with real systemd/kubelet/containerd |

### 0.2 kind cluster (3 nodes, Calico for NetworkPolicy)

`kind-cka.yaml`:

```yaml
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
name: cka
networking:
  disableDefaultCNI: true      # we install Calico so NetworkPolicy is enforced
  podSubnet: 192.168.0.0/16
nodes:
  - role: control-plane
  - role: worker
  - role: worker
```

```bash
kind create cluster --config kind-cka.yaml
# Install Calico: copy the current manifest URL from the Calico docs (Quickstart → "Install Calico with manifests")
kubectl apply -f <calico-manifest-url>
kubectl get nodes -w          # wait for Ready

# metrics-server (needed for `kubectl top` and HPA). kind needs insecure kubelet TLS:
kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/latest/download/components.yaml
kubectl -n kube-system patch deploy metrics-server --type=json \
  -p='[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]'
```

### 0.3 Multipass + kubeadm cluster (1 control plane + 2 workers)

```bash
brew install --cask multipass
for n in cp w1 w2; do multipass launch 24.04 --name $n --cpus 2 --memory 2G --disk 15G; done
multipass shell cp
```

Run this **on every node** (`cp`, `w1`, `w2`). Set `K8S_MINOR` to **one minor version below** the current exam version so you can practise an upgrade later:

```bash
K8S_MINOR=v1.XX   # e.g. one minor below the exam's version

# Kernel modules + sysctl
cat <<EOF | sudo tee /etc/modules-load.d/k8s.conf
overlay
br_netfilter
EOF
sudo modprobe overlay && sudo modprobe br_netfilter
cat <<EOF | sudo tee /etc/sysctl.d/k8s.conf
net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
EOF
sudo sysctl --system
sudo swapoff -a

# containerd with systemd cgroups
sudo apt-get update && sudo apt-get install -y containerd apt-transport-https ca-certificates curl gpg
sudo mkdir -p /etc/containerd
containerd config default | sudo tee /etc/containerd/config.toml >/dev/null
sudo sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' /etc/containerd/config.toml
sudo systemctl restart containerd

# kubeadm / kubelet / kubectl from pkgs.k8s.io
sudo mkdir -p /etc/apt/keyrings
curl -fsSL https://pkgs.k8s.io/core:/stable:/${K8S_MINOR}/deb/Release.key \
  | sudo gpg --dearmor -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/${K8S_MINOR}/deb/ /" \
  | sudo tee /etc/apt/sources.list.d/kubernetes.list
sudo apt-get update && sudo apt-get install -y kubelet kubeadm kubectl
sudo apt-mark hold kubelet kubeadm kubectl
```

On **cp** only:

```bash
sudo kubeadm init --pod-network-cidr=10.244.0.0/16
mkdir -p ~/.kube && sudo cp /etc/kubernetes/admin.conf ~/.kube/config && sudo chown $(id -u):$(id -g) ~/.kube/config
kubectl apply -f https://github.com/flannel-io/flannel/releases/latest/download/kube-flannel.yml
kubeadm token create --print-join-command     # copy the output
```

On **w1, w2**: `sudo <paste join command>`. Then on cp, check `kubectl get nodes`.

> Snapshot your VMs before you start break/fix drills (`multipass stop cp w1 w2`, then `multipass snapshot cp`, `w1`, `w2`; roll back with `multipass restore <vm>.<snapshot>`), so you can roll back instead of rebuilding.

### 0.4 Speed setup (do this in the first minute of the exam too)

```bash
alias k=kubectl                                   # usually preconfigured on the exam
source <(kubectl completion bash)
complete -o default -F __start_kubectl k
export do="--dry-run=client -o yaml"              # k run web --image=nginx $do > pod.yaml
export now="--force --grace-period 0"             # k delete pod web $now
```

`~/.vimrc`:

```vim
set expandtab tabstop=2 shiftwidth=2 number
```

### 0.5 Habits that win points

- **Generate YAML; don't write it by hand.** `k create deploy|svc|cm|secret|job|cronjob|role|rolebinding|sa|ingress|quota|pdb ... $do`
- **`k explain <res>.spec --recursive | less`** saves you a docs lookup for field names.
- **Always run the context/ssh command the task gives you** before doing anything. Working on the wrong cluster scores zero.
- **Skip and flag.** If a task is taking more than about 2× its weight in minutes, move on and come back.
- Know where things are in the docs. Practise finding these fast: *kubeadm upgrade*, *etcd backup*, *NetworkPolicy*, *PV/PVC*, *Gateway API*, *Ingress*, *RBAC*, *kubectl cheat sheet*.

**✅ Module 0 done when:** both clusters are up, and you can create a Deployment+Service from the CLI in under 60 seconds without docs.

---

## Module 1: Workloads & Scheduling (15%) 🟢

You know the basics. Here the focus is **speed**, plus the scheduling features you probably haven't used.

### Concepts to cover
- Deployments, rolling updates (`maxSurge`/`maxUnavailable`), `rollout status|history|undo|pause|resume`
- ConfigMaps/Secrets as **env**, **envFrom** and **volume mounts**
- Self-healing primitives: ReplicaSets, DaemonSets, StatefulSets, Jobs/CronJobs, liveness/readiness/startup probes, PodDisruptionBudgets
- **Native sidecars**: an `initContainer` with `restartPolicy: Always`
- **Autoscaling**: HPA (requires resource *requests* + metrics-server)
- **Scheduling**: requests/limits, `nodeSelector`, node affinity/anti-affinity, pod affinity, taints and tolerations, `nodeName`, PriorityClass, LimitRange, ResourceQuota, static pods

### Key commands
```bash
k create deploy web --image=nginx:1.27 --replicas=3 $do > web.yaml
k set image deploy/web nginx=nginx:1.28 && k rollout status deploy/web
k rollout history deploy/web; k rollout undo deploy/web --to-revision=1
k scale deploy/web --replicas=5
k autoscale deploy web --cpu-percent=50 --min=2 --max=6   # newer kubectl may use --cpu=50%; check `k autoscale -h`
k create cm app-cfg --from-literal=MODE=prod --from-file=app.properties
k create secret generic db --from-literal=PASSWORD=s3cr3t
k taint nodes cka-worker env=prod:NoSchedule        # remove with trailing '-'
k label node cka-worker2 disk=ssd
k create quota ns-quota -n dev --hard=pods=10,requests.cpu=2,limits.memory=4Gi
```

### Snippets worth memorising
```yaml
# Node affinity + toleration
spec:
  tolerations:
  - key: env
    operator: Equal
    value: prod
    effect: NoSchedule
  affinity:
    nodeAffinity:
      requiredDuringSchedulingIgnoredDuringExecution:
        nodeSelectorTerms:
        - matchExpressions:
          - key: disk
            operator: In
            values: ["ssd"]
---
# Native sidecar
spec:
  initContainers:
  - name: log-shipper
    image: busybox
    restartPolicy: Always
    command: ["sh","-c","tail -F /var/log/app/app.log"]
```

### Drills (kind)
1. Deployment `web` (3 replicas, `nginx:1.27`). Update to `nginx:1.28`, then do a rolling update to a **bad** image tag (e.g. `nginx:9.9.9-doesnotexist`), watch it stall, then roll back. *Verify:* `rollout history` shows 3 revisions (1, 3, 4: the rollback renumbers revision 2 as 4), the image is `nginx:1.28`, and the pods are Running.
2. Mount ConfigMap `app-cfg` as files at `/etc/app` and Secret `db` as env var `DB_PASSWORD`. *Verify:* `k exec` → `cat /etc/app/*`, `env | grep DB`.
3. Taint `cka-worker`, then schedule a pod that tolerates it **and** must land on it (toleration + nodeSelector/affinity). *Verify:* `k get po -o wide`.
4. DaemonSet that also runs on the control-plane node (needs a toleration for `node-role.kubernetes.io/control-plane`).
5. HPA on `web` with requests `cpu: 100m`. Generate load with `k run load --image=busybox -- sh -c "while true; do wget -qO- web; done"` and watch `k get hpa -w`.
6. Namespace `dev` with a LimitRange (default requests/limits) and a ResourceQuota of `pods=3`. Try to create a 4th pod and read the error.
7. Static pod: on a Multipass worker, drop a pod manifest in `/etc/kubernetes/manifests/`. *Verify:* the mirror pod named `<name>-w1` appears and `k delete` doesn't remove it.
8. CronJob that runs every minute, keeps 2 successful jobs and has `activeDeadlineSeconds: 30`.
9. Pod with liveness (httpGet) and readiness probes. Break the readiness path and watch the endpoints drop it.

**✅ Done when:** you can do drills 1–6 back-to-back in under 25 minutes.

---

## Module 2: Storage (10%) 🟢/🟡

### Concepts to cover
- PV ↔ PVC binding: capacity, **accessModes** (RWO, ROX, RWX, RWOP), `storageClassName` must match, `volumeMode`
- **Reclaim policies**: Retain, Delete (Recycle is deprecated)
- **StorageClasses and dynamic provisioning**: `provisioner`, `volumeBindingMode: WaitForFirstConsumer`, `allowVolumeExpansion`, the default class annotation
- Volume types: `emptyDir`, `hostPath`, `configMap`, `secret`, `projected`, `persistentVolumeClaim`
- CSI at a conceptual level (what the driver does; the `CSIDriver` object)

### Snippets
```yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: fast
  annotations:
    storageclass.kubernetes.io/is-default-class: "false"
provisioner: rancher.io/local-path      # kind's built-in provisioner
reclaimPolicy: Retain
volumeBindingMode: WaitForFirstConsumer
allowVolumeExpansion: true
---
apiVersion: v1
kind: PersistentVolume
metadata:
  name: pv-manual
spec:
  capacity: { storage: 1Gi }
  accessModes: [ReadWriteOnce]
  persistentVolumeReclaimPolicy: Retain
  storageClassName: manual
  hostPath: { path: /data/pv-manual }
```

### Drills
1. Static: create PV `pv-manual` + PVC (`storageClassName: manual`, 500Mi) + a pod that writes a file. Delete the pod, recreate it, check the file survived. **Pin the pod to one node** (`nodeSelector: {kubernetes.io/hostname: cka-worker}`): on multi-node kind, hostPath data only exists on the node where it was written, so a pod rescheduled elsewhere would see an empty directory. Adding `type: DirectoryOrCreate` under the PV's `hostPath` makes sure the directory exists.
2. Delete the PVC. Explain why the PV goes to `Released` rather than `Available`, then make it bindable again (clear `spec.claimRef`).
3. Dynamic: create StorageClass `fast` (above) and a PVC using it. Note it stays `Pending` until a pod consumes it (WaitForFirstConsumer).
4. Change which StorageClass is the default.
5. Expand a PVC on a class with `allowVolumeExpansion: true`.
6. Pod with two containers sharing an `emptyDir`.

**✅ Done when:** you can explain every reason a PVC sits in `Pending` (no matching class/size/accessMode, WaitForFirstConsumer, no provisioner).

---

## Module 3: Services & Networking (20%) 🟡

### Concepts to cover
- Pod-to-pod networking model: every pod gets an IP and there's no NAT between pods. The CNI plugin implements this.
- Service types: **ClusterIP, NodePort, LoadBalancer**, headless (`clusterIP: None`), ExternalName. Selectors → **EndpointSlices**.
- **CoreDNS**: `svc.ns.svc.cluster.local`, pod DNS records, the `coredns` ConfigMap, the `/etc/resolv.conf` search path
- **NetworkPolicy**: default-deny, ingress/egress, `podSelector` / `namespaceSelector` / `ipBlock`, AND vs OR semantics, and *don't forget DNS egress*
- **Ingress**: controller vs resource, `ingressClassName`, path types, TLS
- **Gateway API**: GatewayClass → Gateway → HTTPRoute (new in the 2025 curriculum)

```mermaid
flowchart LR
    C[Client] --> GW[Gateway<br/>listener :80]
    GW --> R[HTTPRoute<br/>path /api]
    R --> S[Service api<br/>ClusterIP]
    S --> ES[EndpointSlice]
    ES --> P1[Pod]
    ES --> P2[Pod]
    GC[GatewayClass] -.defines controller.-> GW
```

### Snippets
```yaml
# Default deny all ingress in namespace
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: { name: default-deny, namespace: prod }
spec:
  podSelector: {}
  policyTypes: [Ingress]
---
# Allow frontend → api on 8080 (same ns) — note single list item = AND
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: { name: api-allow-frontend, namespace: prod }
spec:
  podSelector: { matchLabels: { app: api } }
  policyTypes: [Ingress]
  ingress:
  - from:
    - podSelector: { matchLabels: { app: frontend } }
    ports:
    - { protocol: TCP, port: 8080 }
---
# Gateway API
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata: { name: api-route, namespace: prod }
spec:
  parentRefs: [{ name: main-gw }]
  hostnames: ["shop.example.com"]
  rules:
  - matches: [{ path: { type: PathPrefix, value: /api } }]
    backendRefs: [{ name: api, port: 8080 }]
```

### Key commands
```bash
k expose deploy web --port=80 --target-port=8080 --type=NodePort $do
k get endpointslices -l kubernetes.io/service-name=web
k run tmp --rm -it --image=busybox:1.36 --restart=Never -- sh
  # inside: nslookup web.prod.svc.cluster.local ; wget -qO- -T2 web.prod:80
k -n kube-system get cm coredns -o yaml
k create ingress web --class=nginx --rule="shop.example.com/api*=api:8080" $do
```

### Drills (kind with Calico)
1. Deployment + ClusterIP Service. Break the selector and watch the EndpointSlice empty out. Fix it.
2. NodePort service: reach it via `docker exec cka-worker curl localhost:<nodePort>`.
3. Headless service + StatefulSet: resolve `web-0.web.<ns>.svc.cluster.local`.
4. Namespace `prod`: default-deny ingress, then allow only `app=frontend` → `app=api:8080`. Test both directions with busybox.
5. **Egress** default-deny, then allow DNS (UDP/TCP 53 to kube-system) plus one service. Notice that nothing resolves until you add the DNS rule.
6. Allow traffic from a *different namespace* by `namespaceSelector` (`kubernetes.io/metadata.name: monitoring`). Then deliberately write the AND version and the OR version and compare.
7. Install an ingress controller (check the kind docs' Ingress page for current options) and route two paths to two services.
8. Install the Gateway API CRDs + an implementation (e.g. Envoy Gateway or NGINX Gateway Fabric, following their quickstarts). Create Gateway + HTTPRoute, and convert drill 7's Ingress into an HTTPRoute.
9. Add a custom stub domain or forward rule to the CoreDNS ConfigMap and restart CoreDNS.

**✅ Done when:** you can write a NetworkPolicy from memory and correctly predict AND vs OR behaviour.

> Note: the upstream **ingress-nginx** project was announced for retirement (best-effort maintenance ended around March 2026). Ingress *resources* are still on the curriculum. For practice controllers, follow whatever the kind docs currently recommend.

---

## Module 4: Cluster Architecture, Installation & Configuration (25%) 🔴

### 4.1 How the cluster fits together

```mermaid
flowchart TB
    subgraph CP[Control plane node]
        API[kube-apiserver]
        ETCD[(etcd)]
        SCH[kube-scheduler]
        CM[kube-controller-manager]
        KLcp[kubelet]
        API <--> ETCD
        SCH --> API
        CM --> API
        KLcp -->|runs static pods from<br/>/etc/kubernetes/manifests| API
    end
    subgraph W[Worker node]
        KL[kubelet] --> CRI[containerd via CRI]
        KP[kube-proxy]
        CNI[CNI plugin]
    end
    KL --> API
    KP --> API
    kubectl[kubectl / ~/.kube/config] --> API
```

Key paths on a kubeadm node (memorise these):

| Path | What |
|---|---|
| `/etc/kubernetes/manifests/` | Static pod manifests: apiserver, etcd, scheduler, controller-manager |
| `/etc/kubernetes/pki/` | Cluster CA + component certs (`etcd/` subdir for etcd certs) |
| `/etc/kubernetes/admin.conf`, `kubelet.conf` | kubeconfigs |
| `/var/lib/kubelet/config.yaml` | kubelet configuration |
| `/etc/systemd/system/kubelet.service.d/` | kubelet systemd drop-in (flags) |
| `/var/lib/etcd` | etcd data dir |
| `/etc/cni/net.d/`, `/opt/cni/bin/` | CNI config + binaries |

### 4.2 Topics
- **kubeadm**: preparing nodes (Module 0.3 *is* this objective), `init`, `join`, tokens
- **Cluster lifecycle**: upgrading the control plane and workers one minor version at a time, drain/cordon/uncordon
- **HA control plane**: stacked vs external etcd, `--control-plane-endpoint`, load balancer in front of the API servers. Understand this conceptually and know the docs page; it's hard to lab on a laptop.
- **etcd backup/restore**: no longer called out explicitly in the 2025 curriculum, but it's still widely practised and is fair game under "lifecycle". Do it anyway.
- **RBAC**: Role/ClusterRole, RoleBinding/ClusterRoleBinding, ServiceAccounts, `auth can-i`, user certs via the CSR API
- **Helm & Kustomize** for installing cluster components
- **Extension interfaces**: CNI, CSI, CRI. Know what each does and where each is configured.
- **CRDs & operators**: install a CRD/operator, create a custom resource, `k explain` it

### 4.3 Upgrade (kubeadm) — sequence

```mermaid
sequenceDiagram
    participant CP as Control plane
    participant W as Each worker
    CP->>CP: switch apt repo to next minor; install new kubeadm
    CP->>CP: kubeadm upgrade plan → kubeadm upgrade apply v1.X.Y
    CP->>CP: kubectl drain cp --ignore-daemonsets
    CP->>CP: upgrade kubelet+kubectl, daemon-reload, restart kubelet
    CP->>CP: kubectl uncordon cp
    W->>W: new kubeadm → kubeadm upgrade node
    W->>W: drain (from cp) → upgrade kubelet+kubectl → restart → uncordon
```

```bash
# control plane
sudo sed -i 's/v1.OLD/v1.NEW/' /etc/apt/sources.list.d/kubernetes.list && sudo apt-get update
sudo apt-mark unhold kubeadm && sudo apt-get install -y kubeadm='1.NEW.x-*' && sudo apt-mark hold kubeadm
sudo kubeadm upgrade plan
sudo kubeadm upgrade apply v1.NEW.x
kubectl drain cp --ignore-daemonsets --delete-emptydir-data
sudo apt-mark unhold kubelet kubectl && sudo apt-get install -y kubelet='1.NEW.x-*' kubectl='1.NEW.x-*' && sudo apt-mark hold kubelet kubectl
sudo systemctl daemon-reload && sudo systemctl restart kubelet
kubectl uncordon cp
# workers: same, but `sudo kubeadm upgrade node` instead of plan/apply
```

### 4.4 etcd backup and restore
```bash
# etcdctl may not be on the host: `sudo apt install etcd-client`, or exec into the etcd pod
sudo ETCDCTL_API=3 etcdctl --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key \
  snapshot save /opt/backup/etcd.db

# Restore into a NEW data dir, then point the static pod at it
sudo etcdutl snapshot restore /opt/backup/etcd.db --data-dir /var/lib/etcd-restored
sudo vi /etc/kubernetes/manifests/etcd.yaml    # change hostPath for etcd-data → /var/lib/etcd-restored
# wait for etcd + apiserver to restart (watch: sudo crictl ps)
```
Tip: the cert paths are in `/etc/kubernetes/manifests/etcd.yaml`. Read them from there instead of memorising them.

### 4.5 RBAC and users
```bash
k create sa app-sa -n dev
k create role pod-reader -n dev --verb=get,list,watch --resource=pods
k create rolebinding app-sa-read -n dev --role=pod-reader --serviceaccount=dev:app-sa
k auth can-i list pods -n dev --as=system:serviceaccount:dev:app-sa      # yes
k auth can-i delete pods -n dev --as=system:serviceaccount:dev:app-sa    # no

# New user "jane" via CSR API
openssl genrsa -out jane.key 2048
openssl req -new -key jane.key -subj "/CN=jane/O=dev-team" -out jane.csr
cat <<EOF | k apply -f -
apiVersion: certificates.k8s.io/v1
kind: CertificateSigningRequest
metadata: { name: jane }
spec:
  request: $(base64 < jane.csr | tr -d '\n')
  signerName: kubernetes.io/kube-apiserver-client
  usages: [client auth]
EOF
k certificate approve jane
k get csr jane -o jsonpath='{.status.certificate}' | base64 -d > jane.crt
k config set-credentials jane --client-key=jane.key --client-certificate=jane.crt --embed-certs
k config set-context jane@kubernetes --cluster=kubernetes --user=jane
```

### 4.6 Helm, Kustomize, CRDs
```bash
# podinfo is a small demo chart. (Bitnami changed its free image distribution in 2025, so its charts may fail to pull images.)
helm repo add podinfo https://stefanprodan.github.io/podinfo && helm repo update
helm search repo podinfo; helm show values podinfo/podinfo | less
helm install web podinfo/podinfo -n web --create-namespace --set replicaCount=2
helm list -A; helm get values web -n web; helm upgrade web podinfo/podinfo -n web --set replicaCount=3
helm history web -n web; helm rollback web 1 -n web; helm uninstall web -n web
helm template web podinfo/podinfo > rendered.yaml     # see what it would create

kubectl kustomize overlays/prod      # render
kubectl apply -k overlays/prod       # apply

k get crd; k explain <kind>.spec; k get <plural> -A
```

### Drills
1. (Multipass) Build the cluster from 0.3 **from scratch, using only the kubernetes.io docs**. Time yourself.
2. Remove `w2` (`drain` → `delete node` → `kubeadm reset` on w2), then re-join it with a fresh token.
3. Upgrade the whole cluster by one minor version.
4. Back up etcd, create a deployment `canary`, restore the snapshot, and confirm `canary` is **gone**.
5. `kubeadm certs check-expiration`; renew all certs, and say which components need a restart afterwards.
6. RBAC: ServiceAccount that can only `get/list` deployments in `dev`, plus a ClusterRole for reading nodes bound to user `jane`. Prove both with `auth can-i`.
7. Helm: install a chart into its own namespace with a custom value, upgrade it, roll it back.
8. Kustomize: base + `prod` overlay that changes the replica count, adds a label and a namespace.
9. CRDs: install cert-manager (or any operator) using its docs, list its CRDs, create one custom resource.
10. Without looking anything up, write down where the CNI config lives, which socket the kubelet uses for CRI, and what a CSI driver registers.

**✅ Done when:** drills 3 and 4 each take under 15 minutes with docs open.

---

## Module 5: Troubleshooting (30%) 🔴

This is the biggest domain. The exam hands you a broken cluster or app and asks you to fix it.

### 5.1 Method

```mermaid
flowchart TD
    S[Symptom] --> Q1{kubectl works?}
    Q1 -->|No| CPx[Control plane down:<br/>ssh to cp → crictl ps -a<br/>crictl logs &lt;apiserver&gt;<br/>check /etc/kubernetes/manifests]
    Q1 -->|Yes| Q2{Node NotReady?}
    Q2 -->|Yes| N[ssh node → systemctl status kubelet<br/>journalctl -u kubelet<br/>check containerd, CNI, certs, config.yaml]
    Q2 -->|No| Q3{Pod not Running?}
    Q3 -->|Pending| P1[describe → events:<br/>resources, taints, affinity,<br/>PVC, quota]
    Q3 -->|CrashLoop / Error| P2[logs / logs -p<br/>command, env, probes,<br/>CM/Secret missing]
    Q3 -->|ImagePull| P3[image name/tag,<br/>pull secret]
    Q3 -->|Running but broken| Q4{Reachable?}
    Q4 --> SV[Service selector ↔ labels<br/>EndpointSlices, targetPort<br/>DNS, NetworkPolicy, kube-proxy]
```

### 5.2 Toolkit
```bash
k get events -A --sort-by=.lastTimestamp | tail -20
k describe po <p>; k logs <p> -c <c> -p; k logs <p> --all-containers
k get po -A -o wide | grep -v Running
k top nodes; k top pods -A --sort-by=memory
sudo systemctl status kubelet; sudo journalctl -u kubelet --no-pager | tail -50
sudo crictl ps -a; sudo crictl logs <id>; sudo crictl pods
cat /var/log/pods/... ; ls /var/log/containers/
k -n kube-system get po; k get --raw='/readyz?verbose'
```

### 5.3 Break/fix drills (Multipass, except row 10)
Take a VM snapshot first. For each one: break it (or have someone else break it), then fix it **without** looking at what was changed.

> Row 10 must run on **kind (Calico)**. Flannel on the Multipass cluster accepts NetworkPolicy objects but doesn't enforce them, so the break would have no effect there.

| # | Break | What you should find |
|---|---|---|
| 1 | Typo in an image or flag in `kube-apiserver.yaml` | kubectl dead → `crictl ps -a` / `crictl logs` / `journalctl -u kubelet` |
| 2 | Wrong cert path in `kube-scheduler.yaml` | New pods stay Pending, scheduler pod is crashing |
| 3 | `sudo systemctl stop kubelet && disable` on w1 | Node NotReady; enable + start |
| 4 | Wrong `clientCAFile` / `staticPodPath` in `/var/lib/kubelet/config.yaml` | kubelet crash-loops, read the journal |
| 5 | Stop containerd on w2 | NotReady, CRI errors in kubelet logs |
| 6 | Move the CNI config out of `/etc/cni/net.d/` on w1 (variant: delete the Flannel DaemonSet, though that often shows no clear symptom for a while, because existing CNI config and interfaces stay on the nodes) | New pods on w1 stuck ContainerCreating, "cni plugin not initialized", node NotReady |
| 7 | Scale CoreDNS to 0 | Service names don't resolve |
| 8 | Wrong `--kubeconfig` path in `kube-controller-manager.yaml` | Deployments create no ReplicaSets/pods; scaling does nothing |
| 9 | Service with wrong `targetPort` or selector | Empty endpoints / connection refused |
| 10 | NetworkPolicy blocking DNS egress (**on kind**) | `bad address` on name lookup; the same target works by IP |
| 11 | Pod requesting more CPU than any node has | Pending: `Insufficient cpu` |
| 12 | Delete kube-proxy DaemonSet | ClusterIP services unreachable |
| 13 | App writing logs to a file instead of stdout | Add a sidecar to stream them, read with `k logs -c` |

**✅ Done when:** you can diagnose and fix any row in under 8 minutes.

---

## Module 6: Mock exams and readiness

### Practice resources
- **killer.sh**: 2 sessions come with your exam purchase. It's harder than the real exam. Use session 1 after Module 5 and session 2 about a week before the exam.
- **Killercoda**: free browser-based CKA scenarios, good for daily reps
- **kubernetes.io docs**: the only reference you'll have in the exam, so practise with it, not with blogs.
- Optional paid courses (e.g. KodeKloud, Linux Foundation LFS258) if you want structured video and labs.

### Readiness checklist (book the exam when all are ✅)
- [ ] Module 0: both labs up; aliases/vim config automatic
- [ ] Module 1: drills 1–6 in < 25 min
- [ ] Module 2: can explain every PVC `Pending` cause
- [ ] Module 3: NetworkPolicy from memory, Gateway API HTTPRoute working
- [ ] Module 4: cluster upgrade < 15 min, etcd restore < 15 min, Helm/Kustomize/CRD drills done
- [ ] Module 5: all 13 break/fix rows < 8 min each
- [ ] killer.sh session 1 reviewed: every wrong answer redone
- [ ] killer.sh session 2 ≥ ~70% (it's harder than the real exam)
- [ ] Can find these docs pages in < 30 s: kubeadm upgrade, etcd backup, NetworkPolicy, PV/PVC, RBAC, Gateway API, kubectl cheat sheet

### Exam-day checklist
- [ ] Run the PSI system check on the actual machine/network beforehand
- [ ] Clean desk, government ID, webcam, single monitor
- [ ] First minute: aliases, completion, `.vimrc`
- [ ] For every task: run the given context/ssh command → read the whole task → do it → **verify**
- [ ] Flag anything over ~2× its weight in minutes; second pass at the end

---

## Quick reference

```bash
# Generate
k run p --image=nginx $do
k create deploy d --image=nginx --replicas=2 $do
k create job j --image=busybox $do -- sh -c "echo hi"
k create cronjob cj --image=busybox --schedule="*/5 * * * *" $do -- date
k expose deploy d --port=80 $do
k create pdb d-pdb --selector=app=d --min-available=1 $do

# Inspect
k get po -o wide --show-labels
k get po -o jsonpath='{.items[*].spec.containers[*].image}'
k get po --sort-by=.metadata.creationTimestamp
k api-resources --namespaced=false
k explain deploy.spec.strategy --recursive

# Nodes
k cordon|uncordon|drain <node> --ignore-daemonsets --delete-emptydir-data
k config get-contexts; k config use-context <ctx>; k config set-context --current --namespace=dev
```
