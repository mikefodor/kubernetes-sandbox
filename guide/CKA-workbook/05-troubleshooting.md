# Module 5 walkthroughs: Troubleshooting (break / fix)

Lab: **Multipass** (rows 1–9, 11–13) and **kind** (row 10, because Flannel doesn't enforce NetworkPolicy).

## How to use this file

Each row has three parts:
1. **Break it.** Run the commands.
2. **Symptom.** What you'll see. Now **close this file** and diagnose using the method below.
3. **Diagnosis & fix** is folded away in a collapsible section. Open it only once you've fixed the problem or you're truly stuck.

You've seen the break command, so it isn't a blind test the first time. That's fine; the point of the first pass is learning **where to look**. On later passes, do rows in random order and break things without reading the details (or have a colleague break them).

**Before you start:** take a Multipass snapshot (see `04-cluster-architecture.md`). If a fix goes badly, `multipass restore` is your undo button.

---

## Setup: tools you'll need on the nodes

**crictl** (comes with kubeadm) talks to containerd directly. It still works when the apiserver is down, which is exactly when you need it. Tell it where containerd is, once **on every node**:
```bash
cat <<EOF | sudo tee /etc/crictl.yaml
runtime-endpoint: unix:///run/containerd/containerd.sock
image-endpoint: unix:///run/containerd/containerd.sock
EOF
sudo crictl ps            # should list containers without warnings
```

| Command | Use |
|---|---|
| `sudo crictl ps -a` | All containers, **including exited ones** (`-a` is the important part) |
| `sudo crictl logs <container-id>` | Logs of a container, even an exited one |
| `sudo crictl pods` | Pod sandboxes |
| `sudo systemctl status kubelet` | Is the kubelet running? |
| `sudo journalctl -u kubelet --no-pager \| tail -50` | Why the kubelet is unhappy |
| `sudo journalctl -u kubelet -f` | Follow live |
| `ls /var/log/pods/` | Pod log files on disk (also work without the apiserver) |

## The method (memorise this order)

```mermaid
flowchart TD
    A[Does kubectl work?] -->|"No: 'connection refused' to :6443"| B[Control plane: ssh cp<br/>crictl ps -a → apiserver/etcd exited?<br/>crictl logs → the error<br/>fix /etc/kubernetes/manifests/*.yaml]
    A -->|Yes| C[kubectl get nodes:<br/>any NotReady?]
    C -->|Yes| D[ssh that node<br/>systemctl status kubelet / containerd<br/>journalctl -u kubelet]
    C -->|No| E["kubectl get pods -A | grep -v Running<br/>(kube-system first!)"]
    E --> F[describe → Events<br/>logs / logs -p]
    F --> G[Pods fine but app unreachable?<br/>svc selector ↔ labels, endpoints,<br/>targetPort, DNS, NetworkPolicy]
```

**Read error messages literally.** They nearly always name the file, flag or object that's wrong.

---

## Row 1: kube-apiserver broken (typo in its manifest)

**Break** (on cp):
```bash
sudo cp /etc/kubernetes/manifests/kube-apiserver.yaml /root/kube-apiserver.yaml.bak
sudo sed -i 's/--etcd-servers=/--etcd-serverz=/' /etc/kubernetes/manifests/kube-apiserver.yaml
sleep 60
kubectl get nodes
```
**Symptom:**
```text
The connection to the server 192.168.64.5:6443 was refused - did you specify the right host or port?
```

<details><summary>Diagnosis & fix</summary>

kubectl can't help you, because kubectl *talks to* the apiserver. Go one level down:
```bash
sudo crictl ps -a | grep kube-apiserver        # Exited, with a recent age
sudo crictl logs <id-from-above> 2>&1 | tail -5
```
```text
Error: unknown flag: --etcd-serverz
```
Fix the manifest:
```bash
sudo vi /etc/kubernetes/manifests/kube-apiserver.yaml     # serverz → servers
```
The kubelet notices the file change and recreates the pod within ~1 min. `watch sudo crictl ps` until the apiserver is Running, then `kubectl get nodes` works.

**Variant: YAML syntax error** (e.g. bad indentation). There's no container at all, so `crictl ps -a` shows nothing new. Then the answer is in `sudo journalctl -u kubelet | grep -i apiserver` ("could not process manifest file …").
**Variant: wrong image tag.** `crictl ps -a` shows nothing running, and `journalctl -u kubelet` or `crictl pods` show pull errors.

</details>

---

## Row 2: kube-scheduler broken

**Break** (on cp):
```bash
sudo cp /etc/kubernetes/manifests/kube-scheduler.yaml /root/
sudo sed -i 's#/etc/kubernetes/scheduler.conf#/etc/kubernetes/scheduler.conff#' /etc/kubernetes/manifests/kube-scheduler.yaml
sleep 60
kubectl run sched-test --image=nginx
kubectl get pod sched-test
```
**Symptom:** `sched-test` stays `Pending`. `kubectl describe pod sched-test` shows `Node: <none>` and **no events at all**.

<details><summary>Diagnosis & fix</summary>

"Pending with **no** scheduling events" = no scheduler is looking at it. (A working scheduler that can't place a pod *says why*, as in row 11.)
```bash
kubectl -n kube-system get pods | grep scheduler       # CrashLoopBackOff / Error
kubectl -n kube-system logs kube-scheduler-cp          # (or crictl logs on cp)
```
```text
... stat /etc/kubernetes/scheduler.conff: no such file or directory
```
Fix the path in `/etc/kubernetes/manifests/kube-scheduler.yaml` (it appears more than once: `--kubeconfig`, `--authentication-kubeconfig`, `--authorization-kubeconfig`, and in `volumes`/`volumeMounts`). The sed changed all of them, so check each one. Within a minute `sched-test` goes Running.

Clean up: `kubectl delete pod sched-test`
</details>

---

## Row 3: kubelet stopped and disabled on w1

**Break** (on w1):
```bash
sudo systemctl stop kubelet && sudo systemctl disable kubelet
```
**Symptom** (on cp, after ~40–60 s): `kubectl get nodes` → `w1  NotReady`.

<details><summary>Diagnosis & fix</summary>

```bash
kubectl describe node w1 | grep -A6 Conditions     # "Kubelet stopped posting node status."
```
That message means the kubelet isn't talking to the apiserver at all. SSH to the node:
```bash
sudo systemctl status kubelet        # inactive (dead); disabled
sudo systemctl enable --now kubelet  # enable = survives reboot, --now = start it now
```
`kubectl get nodes` → Ready within ~30 s.

**Why "enable" matters:** the exam checks the node is Ready, and a grader (or reboot) may check it *stays* that way. Always fix both.
</details>

---

## Row 4: kubelet config broken on w1

**Break** (on w1):
```bash
sudo cp /var/lib/kubelet/config.yaml /root/kubelet-config.bak
sudo sed -i 's#/etc/kubernetes/pki/ca.crt#/etc/kubernetes/pki/ca-wrong.crt#' /var/lib/kubelet/config.yaml
sudo systemctl restart kubelet
```
**Symptom:** w1 goes NotReady. `systemctl status kubelet` shows `activating (auto-restart)`, so it keeps dying.

<details><summary>Diagnosis & fix</summary>

```bash
sudo journalctl -u kubelet --no-pager | tail -20
```
```text
... failed to construct kubelet dependencies: unable to load client CA file /etc/kubernetes/pki/ca-wrong.crt:
open /etc/kubernetes/pki/ca-wrong.crt: no such file or directory
```
```bash
ls /etc/kubernetes/pki/                         # see what really exists: ca.crt
sudo vi /var/lib/kubelet/config.yaml            # fix clientCAFile
sudo systemctl restart kubelet
```

**Where kubelet settings live**, in case the next break is somewhere else:
- `/var/lib/kubelet/config.yaml`: the main config (clientCAFile, staticPodPath, cgroupDriver, …)
- `/var/lib/kubelet/kubeadm-flags.env`: extra flags kubeadm added
- `/etc/systemd/system/kubelet.service.d/10-kubeadm.conf` (or `/usr/lib/systemd/...`): the systemd drop-in that ties them together. If you edit this, run `sudo systemctl daemon-reload` first.
- `/etc/kubernetes/kubelet.conf`: the kubelet's kubeconfig (apiserver address + its credentials)

`systemctl cat kubelet` shows the unit file and its drop-ins together.
</details>

---

## Row 5: containerd stopped on w2

**Break** (on w2):
```bash
sudo systemctl stop containerd
```
**Symptom:** after a minute or so, `w2 NotReady`.

<details><summary>Diagnosis & fix</summary>

```bash
sudo systemctl status kubelet          # running! The kubelet itself is fine
sudo journalctl -u kubelet --no-pager | tail -20
```
```text
... "Container runtime network not ready" ... / "rpc error: ... dial unix /run/containerd/containerd.sock:
connect: no such file or directory"
```
That's the kubelet saying it can't reach the CRI socket, so the runtime is down.
```bash
sudo systemctl status containerd       # inactive
sudo systemctl enable --now containerd
```
**Lesson:** the kubelet running isn't the same as the node being OK. Read *what* it complains about.
</details>

---

## Row 6: CNI broken on w1

> **Why not just delete the Flannel DaemonSet?** On a lab cluster that often shows **no clear symptom** for a while, because the CNI config and network interfaces Flannel already created stay on the nodes. Removing the CNI config is a cleaner, more realistic break, so that's the main version here. The DaemonSet version is below as a variant.

**Break** (on w1):
```bash
sudo mkdir -p /root/cni-bak && sudo mv /etc/cni/net.d/* /root/cni-bak/
```
Then on cp, create a pod pinned to w1:
```bash
kubectl run cni-test --image=nginx --overrides='{"spec":{"nodeName":"w1"}}'
```
**Symptom:** `cni-test` stuck in `ContainerCreating`; after a bit `w1` goes NotReady.

<details><summary>Diagnosis & fix</summary>

```bash
kubectl describe pod cni-test | tail -5
```
```text
... failed to setup network for sandbox ...: plugin type="..." ... / "no networks found in /etc/cni/net.d"
```
```bash
kubectl describe node w1 | grep -i -A2 ready     # "container runtime network not ready ... cni plugin not initialized"
```
On w1: `ls /etc/cni/net.d/` is empty. Compare with a healthy node (`multipass exec w2 -- ls /etc/cni/net.d`). Restore:
```bash
sudo mv /root/cni-bak/* /etc/cni/net.d/
sudo systemctl restart kubelet     # usually picked up anyway; this speeds it up
```
Clean up: `kubectl delete pod cni-test`

**Variant (from the guide):** `kubectl -n kube-flannel delete ds kube-flannel-ds`. Fix by re-applying the Flannel manifest (same URL as guide 0.3). Watch for: new nodes never becoming Ready, and cross-node pod traffic breaking over time.
</details>

---

## Row 7: CoreDNS scaled to 0

**Break** (on cp):
```bash
kubectl -n kube-system scale deploy coredns --replicas=0
kubectl create deploy web --image=nginx && kubectl expose deploy web --port=80
```
**Symptom:**
```bash
kubectl run tmp --rm -it --image=busybox:1.28 --restart=Never -- nslookup web
# → ";; connection timed out; no servers could be reached"  (or "can't resolve")
```

<details><summary>Diagnosis & fix</summary>

Separate "DNS broken" from "network broken": does the Service **IP** work?
```bash
kubectl get svc web                          # note CLUSTER-IP
kubectl run tmp --rm -it --image=busybox:1.28 --restart=Never -- wget -qO- -T2 http://<CLUSTER-IP> | head -3   # works
```
IP works and the name doesn't → DNS. Check what the pods' `/etc/resolv.conf` points to:
```bash
kubectl -n kube-system get svc kube-dns                    # the nameserver IP pods use
kubectl -n kube-system get endpointslices -l kubernetes.io/service-name=kube-dns   # empty!
kubectl -n kube-system get deploy coredns                  # 0/0
kubectl -n kube-system scale deploy coredns --replicas=2
```
Other CoreDNS breaks to know: pods CrashLooping (`kubectl -n kube-system logs -l k8s-app=kube-dns`, usually a bad Corefile edit, see Module 3 drill 9), or the `kube-dns` Service selector changed.

Clean up: `kubectl delete deploy,svc web`
</details>

---

## Row 8: kube-controller-manager broken

**Break** (on cp):
```bash
sudo cp /etc/kubernetes/manifests/kube-controller-manager.yaml /root/
sudo sed -i 's#--kubeconfig=/etc/kubernetes/controller-manager.conf#--kubeconfig=/etc/kubernetes/cm.conf#' \
  /etc/kubernetes/manifests/kube-controller-manager.yaml
sleep 60
kubectl create deploy cm-test --image=nginx --replicas=2
```
**Symptom:**
```bash
kubectl get deploy cm-test       # READY 0/2, UP-TO-DATE 0, AVAILABLE 0
kubectl get rs,pods -l app=cm-test   # No resources found
```

<details><summary>Diagnosis & fix</summary>

The Deployment object exists (the apiserver stored it) but **nothing acted on it**. Turning a Deployment into ReplicaSets, and ReplicaSets into pods, is the controller-manager's job. Scaling an existing Deployment would do nothing either.
```bash
kubectl -n kube-system get pods | grep controller-manager       # CrashLoopBackOff
kubectl -n kube-system logs kube-controller-manager-cp | tail -3
```
```text
... stat /etc/kubernetes/cm.conf: no such file or directory
```
```bash
ls /etc/kubernetes/*.conf       # admin.conf controller-manager.conf kubelet.conf scheduler.conf super-admin.conf
sudo vi /etc/kubernetes/manifests/kube-controller-manager.yaml   # fix the path
```
A minute later the ReplicaSet and pods appear.

**Symptom → component cheat sheet:**
| Symptom | Suspect |
|---|---|
| kubectl dead | apiserver (or etcd behind it) |
| Pods Pending, no events | scheduler |
| Deployments don't create pods, nodes never marked NotReady, PVCs never bind | controller-manager |
| One node NotReady | that node's kubelet / containerd / CNI |

Clean up: `kubectl delete deploy cm-test`
</details>

---

## Row 9: Service with the wrong targetPort / selector

**Break** (on cp, or kind):
```bash
kubectl create deploy shop --image=nginx --replicas=2
kubectl expose deploy shop --port=80 --target-port=8080      # nginx listens on 80, not 8080
```
**Symptom:**
```bash
kubectl run tmp --rm -it --image=busybox:1.36 --restart=Never -- wget -qO- -T2 http://shop
# → wget: can't connect to remote host: Connection refused
```

<details><summary>Diagnosis & fix</summary>

Work along the chain: **Service → endpoints → pod → port**.
```bash
kubectl describe svc shop | grep -E 'Selector|TargetPort|Endpoints'
```
```text
Selector:    app=shop
TargetPort:  8080/TCP
Endpoints:   10.244.1.12:8080,10.244.2.9:8080
```
- Endpoints **exist**, so the selector matches. It's not a label problem.
- Endpoints are on **:8080**. What does the container listen on?
```bash
kubectl get deploy shop -o jsonpath='{.spec.template.spec.containers[0].ports}'; echo   # often empty for create deploy
kubectl exec deploy/shop -- sh -c 'cat /etc/nginx/conf.d/default.conf | grep listen'   # listen 80
```
Fix:
```bash
kubectl patch svc shop -p '{"spec":{"ports":[{"port":80,"targetPort":80}]}}'
```

**Read the endpoints:**
| Endpoints | Error from client | Cause |
|---|---|---|
| `<none>` | timeout | selector ↔ labels mismatch, or pods not Ready |
| IPs present | connection refused | wrong `targetPort` |
| IPs present | timeout | NetworkPolicy, or a CNI/kube-proxy problem |

Clean up: `kubectl delete deploy,svc shop`
</details>

---

## Row 10: NetworkPolicy blocking DNS (do this on **kind**)

**Break:**
```bash
kubectl config use-context kind-cka
kubectl create ns locked
kubectl create deploy web -n locked --image=nginx && kubectl expose deploy web -n locked --port=80
kubectl run client -n locked --image=busybox:1.36 -- sleep 36000
cat <<EOF | kubectl apply -f -
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: { name: lockdown, namespace: locked }
spec:
  podSelector: {}
  policyTypes: [Egress]
  egress:
  - to:
    - podSelector: { matchLabels: { app: web } }
    ports:
    - { protocol: TCP, port: 80 }
EOF
```
**Symptom:**
```bash
kubectl exec -n locked client -- wget -qO- -T2 http://web        # wget: bad address 'web'
```

<details><summary>Diagnosis & fix</summary>

"bad address" = name resolution failed. Is it DNS itself, or the network?
```bash
WEBIP=$(kubectl get pod -n locked -l app=web -o jsonpath='{.items[0].status.podIP}')
kubectl exec -n locked client -- wget -qO- -T2 http://$WEBIP | head -3     # works by IP!
kubectl get netpol -n locked
kubectl describe netpol -n locked lockdown
```
The policy selects every pod for **Egress** and only allows TCP 80 to `app=web`. DNS (UDP/TCP 53 to CoreDNS in kube-system) isn't allowed. Add a DNS rule (same as Module 3 drill 5):
```bash
cat <<EOF | kubectl apply -f -
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: { name: allow-dns, namespace: locked }
spec:
  podSelector: {}
  policyTypes: [Egress]
  egress:
  - to:
    - namespaceSelector: { matchLabels: { kubernetes.io/metadata.name: kube-system } }
      podSelector: { matchLabels: { k8s-app: kube-dns } }
    ports:
    - { protocol: UDP, port: 53 }
    - { protocol: TCP, port: 53 }
EOF
kubectl exec -n locked client -- wget -qO- -T2 http://web | head -3       # works ✅
```
Clean up: `kubectl delete ns locked`
</details>

---

## Row 11: Pod requests more CPU than any node has

**Break:**
```bash
kubectl create deploy big --image=nginx
kubectl set resources deploy big --requests=cpu=64
```
**Symptom:** the new pod stays `Pending`; the old one may keep running (rolling update).

<details><summary>Diagnosis & fix</summary>

```bash
kubectl describe pod -l app=big | grep -A3 Events
```
```text
Warning  FailedScheduling  ...  0/3 nodes are available: 1 node(s) had untolerated taint
{node-role.kubernetes.io/control-plane: }, 2 Insufficient cpu. ...
```
How much is there?
```bash
kubectl describe node w1 | grep -A6 "Allocatable"          # cpu: 2
kubectl describe node w1 | grep -A8 "Allocated resources"  # how much is already requested
```
Fix: `kubectl set resources deploy big --requests=cpu=100m`. Or, if the task says the pod must run as is, free capacity by scaling something else down.

The same pattern covers `Insufficient memory`, `didn't match Pod's node affinity/selector`, `untolerated taint`, and `pod has unbound immediate PersistentVolumeClaims`. **The scheduler tells you the reason in the event.**

Clean up: `kubectl delete deploy big`
</details>

---

## Row 12: kube-proxy deleted

**Break** (on cp). Back it up first, because you'll need it:
```bash
kubectl -n kube-system get ds kube-proxy -o yaml | grep -vE 'resourceVersion|uid:|creationTimestamp' > /root/kube-proxy-ds.yaml
kubectl -n kube-system delete ds kube-proxy
kubectl create deploy late --image=nginx && kubectl expose deploy late --port=80     # a NEW service
```
**Symptom:**
```bash
kubectl run tmp --rm -it --image=busybox:1.36 --restart=Never -- wget -qO- -T2 http://late
# → download timed out, although endpoints exist and the pod works by IP
```

<details><summary>Diagnosis & fix</summary>

kube-proxy turns Services into iptables rules on each node. Rules that already exist **stay** after it's deleted, so **old** Services keep working (for example `kubernetes` and `kube-dns`). **New** Services or endpoint changes are never programmed. That's what makes this one confusing.
```bash
kubectl get endpointslices -l kubernetes.io/service-name=late     # IPs present
kubectl -n kube-system get ds                                     # no kube-proxy!
kubectl -n kube-system get pods -l k8s-app=kube-proxy             # none
# on a node: no rules for the new service
sudo iptables -t nat -L KUBE-SERVICES -n | grep late              # nothing
```
Restore:
```bash
kubectl apply -f /root/kube-proxy-ds.yaml
kubectl -n kube-system rollout status ds kube-proxy
```
The wget now works.

No backup? kubeadm can reinstall the add-on: `sudo kubeadm init phase addon kube-proxy --help` shows the flags. It needs the same pod CIDR and apiserver address you used at init. Treat this as a fallback and check the help output; it's not a well-trodden path.

Clean up: `kubectl delete deploy,svc late`
</details>

---

## Row 13: App logs to a file, so `kubectl logs` shows nothing

**Break:**
```yaml
# logger.yaml
apiVersion: v1
kind: Pod
metadata:
  name: logger
spec:
  containers:
  - name: app
    image: busybox:1.36
    command: [sh, -c, 'i=0; while true; do echo "$(date) line $i" >> /var/log/app/app.log; i=$((i+1)); sleep 2; done']
    volumeMounts:
    - { name: logs, mountPath: /var/log/app }
  volumes:
  - name: logs
    emptyDir: {}
```
```bash
kubectl apply -f logger.yaml
kubectl logs logger              # empty
```
**Task:** make the logs readable with `kubectl logs` **without changing the app**.

<details><summary>Diagnosis & fix</summary>

`kubectl logs` only shows a container's **stdout/stderr**. The app writes to a file, so add a **sidecar** that reads the file and prints it to its own stdout. Both containers mount the same `emptyDir`.

Pods can't gain containers in place, so export, edit, and replace:
```bash
kubectl get pod logger -o yaml > logger-fix.yaml
vi logger-fix.yaml
```
Add a native sidecar (an `initContainer` with `restartPolicy: Always`, which starts before the app and keeps running) under `spec:`:
```yaml
  initContainers:
  - name: log-shipper
    image: busybox:1.36
    restartPolicy: Always
    command: [sh, -c, 'tail -n+1 -F /var/log/app/app.log']
    volumeMounts:
    - { name: logs, mountPath: /var/log/app }
```
```bash
kubectl replace --force -f logger-fix.yaml
```
(The guide's snippet uses `tail -F`; `-n+1` also prints the existing lines from the start.)

### Verify
```bash
kubectl get pod logger                 # READY 2/2
kubectl logs logger -c log-shipper     # the app's lines ✅
```
If the exam task names a regular (non-init) sidecar container instead, put the same container under `containers:`. Both are valid; do what the task says.

Clean up: `kubectl delete pod logger --force --grace-period 0`
</details>

---

## After every break: restore and confirm health

```bash
kubectl get nodes
kubectl get pods -A | grep -v -E 'Running|Completed'     # should print only the header
```
If something is still off and you can't find it, restore the Multipass snapshot rather than losing an evening to it, and note which row to redo.

**✅ Module done when** you can diagnose and fix any row in under 8 minutes **without opening the collapsed sections**.
