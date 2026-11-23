# Module 2 walkthroughs: Storage

Lab: **kind** (`kubectl config use-context kind-cka`). Aliases: `alias k=kubectl; export do="--dry-run=client -o yaml"`.

## The mental model

```mermaid
flowchart LR
    Pod -->|volumes: persistentVolumeClaim| PVC[PVC<br/>'I need 500Mi, RWO,<br/>class manual']
    PVC -->|binds 1:1| PV[PV<br/>'1Gi of storage at /data/x,<br/>class manual']
    SC[StorageClass] -.dynamic: creates PVs on demand.-> PV
    PV --> Disk[(actual storage:<br/>hostPath, cloud disk, NFS…)]
```

- **PV** = a piece of storage. It's cluster-wide (no namespace).
- **PVC** = a pod's request for storage. It's namespaced. The PVC binds to one PV that satisfies it: **same `storageClassName`, a compatible access mode, capacity ≥ the request**.
- **StorageClass** = a recipe that creates PVs automatically (dynamic provisioning) when a PVC asks for that class.
- **Static** = you create the PV by hand. **Dynamic** = the StorageClass's provisioner creates it.

> **kind quirk:** a kind "node" is a Docker container. A `hostPath` volume lives *inside that node container*, so data on `cka-worker` isn't visible on `cka-worker2`. Pin pods that use hostPath to one node, or they may "lose" their data when they get scheduled somewhere else.

---

## Drill 1: Static PV + PVC + pod, data survives a pod restart

### Steps

**1. Create the PV.** This is the guide's snippet with `type: DirectoryOrCreate`, so the directory gets created if it's missing:

```yaml
# pv.yaml
apiVersion: v1
kind: PersistentVolume
metadata:
  name: pv-manual
spec:
  capacity:
    storage: 1Gi
  accessModes: [ReadWriteOnce]
  persistentVolumeReclaimPolicy: Retain
  storageClassName: manual
  hostPath:
    path: /data/pv-manual
    type: DirectoryOrCreate
```
```bash
k apply -f pv.yaml
k get pv
```
```text
NAME        CAPACITY   ACCESS MODES   RECLAIM POLICY   STATUS      CLAIM   STORAGECLASS
pv-manual   1Gi        RWO            Retain           Available           manual
```

**2. Create the PVC.** There's no `kubectl create pvc`, so copy one from the docs page "Configure a Pod to Use a PersistentVolume for Storage":

```yaml
# pvc.yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: data
spec:
  storageClassName: manual
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 500Mi
```
```bash
k apply -f pvc.yaml
k get pvc data
```
```text
NAME   STATUS   VOLUME      CAPACITY   ACCESS MODES   STORAGECLASS
data   Bound    pv-manual   1Gi        RWO            manual
```
You asked for 500Mi and got the whole 1Gi PV. A PV binds to one PVC, all or nothing.

**3. Pod that writes a file, pinned to one node.**

```bash
k run writer --image=busybox:1.36 $do -- sh -c 'echo "hello $(date)" >> /data/hello.txt; sleep 3600' > writer.yaml
```
Add under `spec:` (`volumes` next to `containers`, `volumeMounts` inside the container):

```yaml
spec:
  nodeSelector:
    kubernetes.io/hostname: cka-worker
  containers:
  - name: writer
    image: busybox:1.36
    args: [sh, -c, 'echo "hello $(date)" >> /data/hello.txt; sleep 3600']
    volumeMounts:
    - name: store
      mountPath: /data
  volumes:
  - name: store
    persistentVolumeClaim:
      claimName: data
```
```bash
k apply -f writer.yaml
k exec writer -- cat /data/hello.txt
```

**4. Delete the pod and recreate it.**

```bash
k delete pod writer --force --grace-period 0
k apply -f writer.yaml
```

### Verify
```bash
k exec writer -- cat /data/hello.txt
```
```text
hello Sat Nov 22 10:01:12 UTC 2026
hello Sat Nov 22 10:03:40 UTC 2026
```
Two lines: the first pod's write survived. ✅ You can also look on the node itself: `docker exec cka-worker cat /data/pv-manual/hello.txt`.

### Snags (every reason a PVC stays `Pending`, which is the module's "done" criterion)
| Cause | How `describe pvc` shows it |
|---|---|
| `storageClassName` doesn't match any PV | "no persistent volumes available for this claim and no storage class is set" |
| PVC asks for more than any PV has | same as above |
| Access mode mismatch (PVC wants RWX, PV is RWO) | same as above |
| PVC has no class, so the **default** StorageClass gets applied and it doesn't match your PV | the PVC shows `standard` as its class |
| `WaitForFirstConsumer` class and no pod uses it yet | "waiting for first consumer to be created before binding" |
| Class names a provisioner that isn't installed | "waiting for a volume to be created … by external provisioner" |

Keep everything for drill 2.

---

## Drill 2: Delete the PVC, see `Released`, make the PV bindable again

### Concepts
- `Retain` = when the PVC is deleted, **keep** the PV and its data (`Delete` would remove both).
- The PV goes to **`Released`**, not `Available`, because it still holds a `claimRef` pointing at the old PVC. Kubernetes won't hand someone else's data to a new claim automatically. An admin has to clear it.

### Steps

**1. Delete the pod first, then the PVC.**

```bash
k delete pod writer --force --grace-period 0
k delete pvc data
k get pv pv-manual
```
```text
NAME        ...   STATUS     CLAIM          STORAGECLASS
pv-manual   ...   Released   default/data   manual
```
(If you delete the PVC while a pod still uses it, it sits in `Terminating`. The `kubernetes.io/pvc-protection` finalizer waits for the pod to go away.)

**2. See the reason.**

```bash
k get pv pv-manual -o jsonpath='{.spec.claimRef}'; echo
```

**3. Clear `claimRef`.**

```bash
k patch pv pv-manual --type=json -p='[{"op":"remove","path":"/spec/claimRef"}]'
k get pv pv-manual            # STATUS Available
```
(Or `k edit pv pv-manual`, delete the `claimRef:` block, and save.)

### Verify
Re-apply `pvc.yaml` → `Bound` again. Re-apply `writer.yaml` → `cat /data/hello.txt` still shows the old lines (the data was retained).

### Clean up
`k delete pod writer --force --grace-period 0; k delete pvc data; k delete pv pv-manual; docker exec cka-worker rm -rf /data/pv-manual`

---

## Drill 3: Dynamic provisioning with StorageClass `fast`

### Concepts
- kind ships with StorageClass `standard` (provisioner `rancher.io/local-path`), marked as the default.
- `volumeBindingMode: WaitForFirstConsumer` = don't create or bind a PV until a pod uses the PVC, so the volume gets created on the node where that pod lands.

### Steps

```bash
k get sc
```
```text
NAME                 PROVISIONER             RECLAIMPOLICY   VOLUMEBINDINGMODE      ALLOWVOLUMEEXPANSION
standard (default)   rancher.io/local-path   Delete          WaitForFirstConsumer   false
```

**1. Create `fast`** (copy the YAML from the guide, Module 2 snippets) and `k apply -f sc-fast.yaml`.

**2. PVC using it.**

```yaml
# pvc-fast.yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: fast-claim
spec:
  storageClassName: fast
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 1Gi
```
```bash
k apply -f pvc-fast.yaml
k get pvc fast-claim                       # Pending
k describe pvc fast-claim | tail -2
```
```text
Normal  WaitForFirstConsumer  ...  waiting for first consumer to be created before binding
```
`Pending` here is **expected**, not an error.

**3. Add a consumer.**

```bash
k run consumer --image=busybox:1.36 $do -- sleep 3600 > consumer.yaml
```
Add a `volumeMounts` (`/data`) + `volumes.persistentVolumeClaim.claimName: fast-claim` as in drill 1 (no nodeSelector needed), then apply.

### Verify
```bash
k get pvc fast-claim      # Bound
k get pv                  # a new pvc-<uid> PV you didn't create, class fast, reclaim Retain
```

Delete the pod and the PVC: because `fast` uses `Retain`, the PV stays as `Released`. With kind's `standard` class (`Delete`) it would disappear.

### Clean up
`k delete pod consumer --force --grace-period 0; k delete pvc fast-claim; k delete pv <the pvc-… name>` (keep the `fast` class for drills 4–5)

---

## Drill 4: Change the default StorageClass

### Concepts
The default class is set by the annotation `storageclass.kubernetes.io/is-default-class: "true"`. A PVC with **no** `storageClassName` gets the default. Only one class should be default.

### Steps
```bash
k patch sc standard -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"false"}}}'
k patch sc fast     -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"true"}}}'
k get sc
```
```text
NAME             PROVISIONER             ...
fast (default)   rancher.io/local-path
standard         rancher.io/local-path
```

### Verify
Create a PVC **without** `storageClassName`, then `k get pvc <name> -o jsonpath='{.spec.storageClassName}'` → `fast`.

### Clean up (put it back)
Run the two patches the other way round, and delete the test PVC.

---

## Drill 5: Expand a PVC

### Concepts
- You grow a PVC by editing `spec.resources.requests.storage` upward. You can never shrink one.
- The API only allows it if the PVC's StorageClass has `allowVolumeExpansion: true`.
- The resize itself is done by the storage driver (usually CSI with a resizer).

> ⚠️ **Lab limit:** kind's `local-path` provisioner is not a CSI driver and (to my knowledge) can't really resize volumes. In kind you can practise the **API side**, which is the part an exam task checks: the class permits it, you patch the PVC, the spec shows the new size. Don't expect `status.capacity` to change.

### Steps
```bash
# 1. a PVC on 'fast' (allowVolumeExpansion: true), consumed by a pod so it binds (as in drill 3)
# 2. grow it
k patch pvc fast-claim -p '{"spec":{"resources":{"requests":{"storage":"2Gi"}}}}'
k get pvc fast-claim -o jsonpath='{.spec.resources.requests.storage}'; echo     # 2Gi
k describe pvc fast-claim | tail -5          # resize-related events/conditions
```

### See the refusal on a class without expansion
Make a PVC on `standard` (where `allowVolumeExpansion` is unset), bind it, and patch it:
```text
error: persistentvolumeclaims "x" could not be patched: ... only dynamically provisioned pvc can be resized
and the storageclass that provisions the pvc must support resize
```
The fix is `k patch sc standard -p '{"allowVolumeExpansion":true}'` (StorageClass parameters are otherwise immutable, but this field can change).

### Clean up
Delete the test pods and PVCs. `k delete sc fast` when you're done with the module.

---

## Drill 6: Two containers sharing an `emptyDir`

### Concepts
`emptyDir` is a scratch directory that's created empty when the pod starts and deleted when the pod is removed. Every container in the pod that mounts it sees the same files. This is the basis of the sidecar pattern.

### Steps
```yaml
# shared.yaml
apiVersion: v1
kind: Pod
metadata:
  name: shared
spec:
  volumes:
  - name: scratch
    emptyDir: {}
  containers:
  - name: writer
    image: busybox:1.36
    command: [sh, -c, 'while true; do date >> /work/log.txt; sleep 2; done']
    volumeMounts:
    - { name: scratch, mountPath: /work }
  - name: reader
    image: busybox:1.36
    command: [sh, -c, 'tail -F /shared/log.txt']
    volumeMounts:
    - { name: scratch, mountPath: /shared }      # different path, same volume
```
```bash
k apply -f shared.yaml
```

### Verify
```bash
k get pod shared                 # READY 2/2
k logs shared -c reader          # timestamps written by the OTHER container
```
With more than one container you must pick one with `-c`; otherwise kubectl uses the first container (newer versions) or errors.

### Clean up
`k delete pod shared --force --grace-period 0`

---

**✅ Module done when** you can go through the `Pending` table under drill 1 from memory.
