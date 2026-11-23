# Module 3 walkthroughs: Services & Networking

Lab: **kind with Calico** (`kubectl config use-context kind-cka`). Calico matters here: it's what **enforces** NetworkPolicy. (Flannel on the Multipass cluster accepts NetworkPolicy objects but **ignores** them, so do all NetworkPolicy work on kind.)

Aliases: `alias k=kubectl; export do="--dry-run=client -o yaml"`

## The mental model

```mermaid
flowchart LR
    C[client pod] -->|"DNS: web → 10.96.12.34"| DNS[CoreDNS]
    C -->|"10.96.12.34:80"| SVC[Service web<br/>ClusterIP 10.96.12.34<br/>port 80 → targetPort 80]
    SVC -->|kube-proxy rules pick one| EP[EndpointSlice<br/>IPs of Ready pods<br/>with label app=web]
    EP --> P1[pod 192.168.1.5:80]
    EP --> P2[pod 192.168.2.7:80]
```

| Service field | Meaning |
|---|---|
| `selector` | Which pods (by label) |
| `port` | The port **clients** connect to on the Service |
| `targetPort` | The port the **container** listens on |
| `nodePort` | (NodePort type only) port 30000–32767 opened on **every node** |

**The test pod you'll use all module:**

```bash
k run tmp --rm -it --image=busybox:1.36 --restart=Never -- sh
#  wget -qO- -T2 http://<svc>[:port]     HTTP test, 2s timeout
#  nslookup <svc>.<ns>.svc.cluster.local DNS test
```
> If busybox's `nslookup` acts strangely with short names, use the full name (`web.default.svc.cluster.local`) or the image `busybox:1.28`, which a lot of CKA material uses for DNS tests.

---

## Drill 1: Break a Service's selector, then fix it

### Steps

```bash
k create deploy web --image=nginx:1.27 --replicas=2
k expose deploy web --port=80                       # copies the deployment's selector app=web
k get svc web
k get endpointslices -l kubernetes.io/service-name=web
```
```text
NAME        ADDRESSTYPE   PORTS   ENDPOINTS
web-x7k2p   IPv4          80      192.168.1.5,192.168.2.7
```

Test it works:
```bash
k run tmp --rm -it --image=busybox:1.36 --restart=Never -- wget -qO- -T2 http://web | head -4
```

**Break it:**
```bash
k patch svc web -p '{"spec":{"selector":{"app":"wrong"}}}'
k get endpointslices -l kubernetes.io/service-name=web     # ENDPOINTS <unset>
k describe svc web | grep -E 'Selector|Endpoints'
```
Run the same wget again: `wget: download timed out` (or "connection refused").

**Diagnose the way you would on the exam:**
```bash
k get svc web -o jsonpath='{.spec.selector}'; echo     # {"app":"wrong"}
k get pods --show-labels                               # pods are app=web → mismatch
```

**Fix:**
```bash
k patch svc web -p '{"spec":{"selector":{"app":"web"}}}'
```

### Verify
Endpoints show 2 IPs again and wget returns the nginx page. ✅

Keep `web` for drill 2.

---

## Drill 2: NodePort, reached from the node

### Concepts
A NodePort Service opens the same port (30000–32767) on **every** node's IP, and forwards it to the Service. On kind the nodes are Docker containers, so you test from inside one with `docker exec`.

### Steps
```bash
k expose deploy web --name=web-np --type=NodePort --port=80
k get svc web-np
```
```text
NAME     TYPE       CLUSTER-IP     PORT(S)        AGE
web-np   NodePort   10.96.80.211   80:31234/TCP   5s
```
`80:31234` = service port 80, node port 31234 (random). Grab it:

```bash
NP=$(k get svc web-np -o jsonpath='{.spec.ports[0].nodePort}')
docker exec cka-worker curl -s localhost:$NP | head -4
docker exec cka-control-plane curl -s localhost:$NP | head -4     # every node answers, even with no web pod on it
```

Want a specific port? Generate with `$do`, add `nodePort: 30080` under `ports:`, and apply.

### Clean up
`k delete svc web-np` (keep `web` for now, or `k delete deploy,svc web`)

---

## Drill 3: Headless Service + StatefulSet → per-pod DNS names

### Concepts
- A **headless** Service (`clusterIP: None`) has no virtual IP. DNS returns the pod IPs directly.
- A **StatefulSet** gives pods stable names (`web-0`, `web-1`, …). Together with a headless Service named in `serviceName`, each pod gets its own DNS name: `<pod>.<service>.<namespace>.svc.cluster.local`.
- There's no `kubectl create statefulset`. Start from the docs page "StatefulSets" (it has a full example), or convert a generated Deployment the way you converted the DaemonSet in Module 1, drill 4.

### Steps
```yaml
# sts.yaml
apiVersion: v1
kind: Service
metadata:
  name: db
spec:
  clusterIP: None            # headless
  selector:
    app: db
  ports:
  - port: 80
---
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: db
spec:
  serviceName: db            # must name the headless Service
  replicas: 2
  selector:
    matchLabels:
      app: db
  template:
    metadata:
      labels:
        app: db
    spec:
      containers:
      - name: nginx
        image: nginx:1.27
```
```bash
k apply -f sts.yaml
k get pods -l app=db -o wide        # db-0, db-1 (created in order)
k get svc db                        # CLUSTER-IP None
```

### Verify
```bash
k run tmp --rm -it --image=busybox:1.28 --restart=Never -- sh
# inside:
nslookup db-0.db.default.svc.cluster.local      # → db-0's pod IP
nslookup db.default.svc.cluster.local           # → BOTH pod IPs (no single ClusterIP)
```
Compare with `k get pods -o wide`. Delete `db-0`: it comes back with the **same name**, and the DNS name keeps working (pointing at its new IP).

### Clean up
`k delete -f sts.yaml`

---

## Drills 4–6 setup: namespace `prod` with frontend + api

Do this once, before drills 4–6.

```bash
k create ns prod
```

`api` needs to listen on **8080**. `hashicorp/http-echo` is a tiny web server that replies with fixed text and lets you pick the port:

```yaml
# api.yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: api
  namespace: prod
spec:
  replicas: 1
  selector:
    matchLabels: { app: api }
  template:
    metadata:
      labels: { app: api }
    spec:
      containers:
      - name: api
        image: hashicorp/http-echo:0.2.3
        args: ["-listen=:8080", "-text=hello from api"]
        ports:
        - containerPort: 8080
---
apiVersion: v1
kind: Service
metadata:
  name: api
  namespace: prod
spec:
  selector: { app: api }
  ports:
  - port: 8080
    targetPort: 8080
```
```bash
k apply -f api.yaml
# two long-lived client pods: one that should be allowed, one that shouldn't
k run frontend -n prod --image=busybox:1.36 --labels=app=frontend -- sleep 36000
k run other    -n prod --image=busybox:1.36 --labels=app=other    -- sleep 36000
k get pods -n prod
```
> If the `api` pod shows `CrashLoopBackOff`/`ImagePullBackOff`, check `k logs -n prod deploy/api` / `describe`. Any small HTTP server on 8080 will do, so you can swap the image if needed.

**Baseline: with no policies, everything can talk.**
```bash
k exec -n prod frontend -- wget -qO- -T2 http://api:8080     # hello from api
k exec -n prod other    -- wget -qO- -T2 http://api:8080     # hello from api
```

### How NetworkPolicy thinks

```mermaid
flowchart TB
    A[A pod is selected by NO policy] --> B[All traffic allowed]
    C[A pod is selected by ≥1 policy<br/>for Ingress] --> D[Only ingress that some<br/>policy explicitly allows]
    E[A pod is selected by ≥1 policy<br/>for Egress] --> F[Only egress that some<br/>policy explicitly allows]
```

- Policies only **add** allowances. There's no "deny" rule; denial comes from a pod being selected with nothing allowing the traffic.
- `spec.podSelector` = **which pods this policy protects**. `{}` = every pod in the namespace.
- For a connection to work, **egress from the source AND ingress to the destination** must both be allowed (when each side is selected by policies).
- `ports` in a policy are the **pod's** port (targetPort), not the Service port.

---

## Drill 4: Default-deny ingress, then allow frontend → api:8080

### Steps

**1. Default deny.** Copy the "default-deny" snippet from the guide (Module 3 snippets):

```bash
k apply -f default-deny.yaml
k exec -n prod frontend -- wget -qO- -T2 http://api:8080     # download timed out
k exec -n prod other    -- wget -qO- -T2 http://api:8080     # download timed out
```

**2. Allow frontend → api.** Copy the guide's `api-allow-frontend` snippet:

```bash
k apply -f api-allow-frontend.yaml
k describe netpol -n prod api-allow-frontend
```

### Verify
```bash
k exec -n prod frontend -- wget -qO- -T2 http://api:8080     # hello from api ✅
k exec -n prod other    -- wget -qO- -T2 http://api:8080     # timed out ✅
```
DNS still worked throughout: DNS is *egress* from the client to CoreDNS in `kube-system`, and these policies only restrict *ingress* into `prod` pods.

Keep both policies for now.

---

## Drill 5: Default-deny **egress**, and the DNS trap

### Steps

**1. Deny all egress in `prod`.**
```yaml
# deny-egress.yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: { name: default-deny-egress, namespace: prod }
spec:
  podSelector: {}
  policyTypes: [Egress]
```
```bash
k apply -f deny-egress.yaml
k exec -n prod frontend -- wget -qO- -T2 http://api:8080
```
```text
wget: bad address 'api:8080'
```
"bad address" = **name resolution failed**. The pod can't even reach DNS.

**2. Allow DNS for every pod in `prod`.**
```yaml
# allow-dns.yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: { name: allow-dns, namespace: prod }
spec:
  podSelector: {}
  policyTypes: [Egress]
  egress:
  - to:
    - namespaceSelector:
        matchLabels: { kubernetes.io/metadata.name: kube-system }
      podSelector:
        matchLabels: { k8s-app: kube-dns }     # CoreDNS pods carry this label
    ports:
    - { protocol: UDP, port: 53 }
    - { protocol: TCP, port: 53 }
```
```bash
k apply -f allow-dns.yaml
k exec -n prod frontend -- wget -qO- -T2 http://api:8080     # download timed out
```
The error changed from "bad address" to "timed out". DNS works now; the HTTP connection is what's still blocked.

**3. Allow frontend egress to api.**
```yaml
# frontend-egress.yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: { name: frontend-to-api, namespace: prod }
spec:
  podSelector:
    matchLabels: { app: frontend }
  policyTypes: [Egress]
  egress:
  - to:
    - podSelector:
        matchLabels: { app: api }
    ports:
    - { protocol: TCP, port: 8080 }
```
```bash
k apply -f frontend-egress.yaml
```

### Verify
```bash
k exec -n prod frontend -- wget -qO- -T2 http://api:8080    # hello from api ✅ (egress + drill 4's ingress both allow it)
k exec -n prod other    -- wget -qO- -T2 http://api:8080    # timed out ✅
k get netpol -n prod
```

**Error-message cheat sheet:** `bad address` → DNS blocked/broken. `timed out` → packets dropped (NetworkPolicy, wrong IP). `connection refused` → reached the pod but nothing is listening on that port (wrong targetPort).

### Clean up for drill 6
```bash
k delete netpol -n prod default-deny-egress allow-dns frontend-to-api
```

---

## Drill 6: Allow from another namespace, and AND vs OR

### Concepts: the one-dash difference

```yaml
# AND: ONE list item with two selectors
# → pods labelled app=prober THAT ARE IN namespace monitoring
  ingress:
  - from:
    - namespaceSelector: { matchLabels: { kubernetes.io/metadata.name: monitoring } }
      podSelector:       { matchLabels: { app: prober } }

# OR: TWO list items (note the second "-")
# → ANY pod in monitoring, OR pods labelled app=prober in THIS policy's namespace (prod)
  ingress:
  - from:
    - namespaceSelector: { matchLabels: { kubernetes.io/metadata.name: monitoring } }
    - podSelector:       { matchLabels: { app: prober } }
```

Every namespace automatically gets the label `kubernetes.io/metadata.name=<name>`, so you can always select a namespace by name.

### Steps

**1. Test pods.**
```bash
k create ns monitoring
k run prober     -n monitoring --image=busybox:1.36 --labels=app=prober -- sleep 36000
k run random     -n monitoring --image=busybox:1.36 --labels=app=random -- sleep 36000
k run prod-prober -n prod      --image=busybox:1.36 --labels=app=prober -- sleep 36000
```
`default-deny` and `api-allow-frontend` from drill 4 are still active in `prod`.

A quick test loop (paste it as-is):
```bash
t() { k exec -n $1 $2 -- wget -qO- -T2 http://api.prod:8080 >/dev/null 2>&1 && echo "$1/$2 → ALLOWED" || echo "$1/$2 → blocked"; }
t monitoring prober; t monitoring random; t prod prod-prober
```
Right now all three are blocked.

**2. Apply the AND version** (policy name `api-allow-monitoring`, `podSelector: {matchLabels: {app: api}}`, `policyTypes: [Ingress]`, ports 8080, with the AND `from` above), then run `t …` again:
```text
monitoring/prober → ALLOWED
monitoring/random → blocked
prod/prod-prober → blocked
```

**3. Change it to the OR version** (add the second `-`), re-apply, and test:
```text
monitoring/prober → ALLOWED
monitoring/random → ALLOWED      ← any pod in monitoring
prod/prod-prober → ALLOWED       ← app=prober in prod
```

### Verify
You can predict all three results **before** running `t`. That's this module's "done" criterion.

### Clean up
`k delete ns monitoring; k delete netpol -n prod --all` (keep `prod` with `api` for drills 7–8 if you like)

---

## Drill 7: Ingress controller + an Ingress with two paths

### Concepts
- An **Ingress** resource is only a routing rule ("host X, path /foo → service foo"). It does nothing without an **Ingress controller** (a reverse proxy running in the cluster) that reads those rules.
- `ingressClassName` says which controller should handle the Ingress.
- **pathType**: `Prefix` (`/foo` matches `/foo/bar`) or `Exact`. With `kubectl create ingress`, a path ending in `*` becomes Prefix; without it, Exact.

> **Which controller?** The guide notes that ingress-nginx was announced for retirement. The exam tests the Ingress **resource**, not installing a controller, so any controller works for practice. Below uses ingress-nginx via Helm (from its install docs). If that no longer installs cleanly, follow the kind docs' Ingress page. Everything after the install step stays the same, apart from the class name and the controller's service name.

### Steps

**1. Install Helm (once) and a controller.**
```bash
brew install helm
helm upgrade --install ingress-nginx ingress-nginx \
  --repo https://kubernetes.github.io/ingress-nginx \
  --namespace ingress-nginx --create-namespace
k -n ingress-nginx rollout status deploy/ingress-nginx-controller
k get ingressclass                          # NAME: nginx
```
Its Service will show `EXTERNAL-IP <pending>` on kind. That's fine, because you'll use port-forward.

**2. Two backends.**
```bash
for n in foo bar; do
  k create deploy $n --image=hashicorp/http-echo:0.2.3 -- /http-echo -text="hello from $n"
  k expose deploy $n --port=5678                   # http-echo's default port
done
k get pods -l 'app in (foo,bar)'
```

**3. The Ingress.**
```bash
k create ingress demo --class=nginx \
  --rule="demo.local/foo*=foo:5678" \
  --rule="demo.local/bar*=bar:5678" $do > ingress.yaml
cat ingress.yaml          # read it: host, two paths, pathType Prefix, backends
k apply -f ingress.yaml
k get ingress demo
k describe ingress demo   # each rule should show backend pod IPs
```

**4. Reach it.** Use port-forward so you don't need kind port mappings. In a second terminal:
```bash
k -n ingress-nginx port-forward svc/ingress-nginx-controller 8080:80
```

### Verify (from your Mac)
```bash
curl -s -H "Host: demo.local" localhost:8080/foo     # hello from foo
curl -s -H "Host: demo.local" localhost:8080/bar     # hello from bar
curl -s -H "Host: demo.local" localhost:8080/baz     # 404 from the controller
curl -s localhost:8080/foo                           # 404: wrong Host, rule doesn't match
```
The `Host:` header stands in for DNS: the controller routes on hostname.

### Snags
- If an image's `/http-echo` path is wrong (the pod crashes), swap `-- /http-echo …` for args in YAML: `args: ["-text=hello from foo"]`.
- An Ingress with no `ingressClassName` and no default class gets ignored by every controller.

Keep foo/bar for drill 8.

---

## Drill 8: Gateway API (GatewayClass → Gateway → HTTPRoute)

### Concepts
Gateway API is the successor to Ingress. It splits the job by role:

| Object | Who owns it | What it says |
|---|---|---|
| **GatewayClass** | Infra provider | "Gateways of this class are handled by controller X" (like IngressClass) |
| **Gateway** | Cluster operator | "Listen on port 80, HTTP" (the actual entry point) |
| **HTTPRoute** | App team | "host demo.local, path /foo → service foo:5678", attached to a Gateway by `parentRefs` |

The Gateway API **CRDs** aren't built into Kubernetes; you install them, plus a controller that implements them.

> **Versions:** the commands below follow the shape of Envoy Gateway's quickstart. Take the current version number from that quickstart (search "Envoy Gateway quickstart"). I've left the version as `<VERSION>` rather than guess.

### Steps

**1. Install Envoy Gateway.** Its Helm chart also installs the Gateway API CRDs.
```bash
helm install eg oci://docker.io/envoyproxy/gateway-helm --version <VERSION> \
  -n envoy-gateway-system --create-namespace
k -n envoy-gateway-system rollout status deploy/envoy-gateway
k get crd | grep gateway.networking.k8s.io     # gatewayclasses, gateways, httproutes, …
```

**2. GatewayClass + Gateway + HTTPRoute.**
```yaml
# gw.yaml
apiVersion: gateway.networking.k8s.io/v1
kind: GatewayClass
metadata:
  name: eg
spec:
  controllerName: gateway.envoyproxy.io/gatewayclass-controller
---
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: main-gw
  namespace: default
spec:
  gatewayClassName: eg
  listeners:
  - name: http
    protocol: HTTP
    port: 80
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: demo
  namespace: default
spec:
  parentRefs:
  - name: main-gw
  hostnames: ["demo.local"]
  rules:
  - matches:
    - path: { type: PathPrefix, value: /foo }
    backendRefs:
    - { name: foo, port: 5678 }
  - matches:
    - path: { type: PathPrefix, value: /bar }
    backendRefs:
    - { name: bar, port: 5678 }
```
```bash
k apply -f gw.yaml
k get gatewayclass          # ACCEPTED True
k get gateway main-gw       # PROGRAMMED True (may take ~30s)
k describe httproute demo   # look for Accepted / ResolvedRefs = True
```

**3. Reach it.** Envoy Gateway creates a proxy Service for your Gateway in `envoy-gateway-system`:
```bash
k -n envoy-gateway-system get svc -l gateway.envoyproxy.io/owning-gateway-name=main-gw
k -n envoy-gateway-system port-forward svc/<that-service-name> 8081:80
```

### Verify
```bash
curl -s -H "Host: demo.local" localhost:8081/foo    # hello from foo ✅
curl -s -H "Host: demo.local" localhost:8081/bar    # hello from bar ✅
```

### Ingress → HTTPRoute translation (the second half of the drill)
| Ingress field | HTTPRoute equivalent |
|---|---|
| `ingressClassName: nginx` | `parentRefs: [{name: main-gw}]` (the Gateway carries the class) |
| `rules[].host` | `hostnames: [...]` |
| `paths[].path` + `pathType: Prefix` | `matches[].path: {type: PathPrefix, value: …}` |
| `backend.service.name/port.number` | `backendRefs: [{name, port}]` |

### Clean up
`k delete -f gw.yaml; k delete ingress demo; k delete deploy,svc foo bar`

---

## Drill 9: Customise CoreDNS

### Concepts
CoreDNS reads its config (the **Corefile**) from ConfigMap `coredns` in `kube-system`. Each block is a server for a zone. `.:53` is the catch-all. Plugins inside a block (`errors`, `kubernetes`, `forward`, `cache`, …) do the work.

> ⚠️ A broken Corefile breaks DNS for the **whole cluster**. Back it up first. (This makes a good troubleshooting drill too.)

### Steps

**1. Back up and look.**
```bash
k -n kube-system get cm coredns -o yaml | grep -v resourceVersion > coredns-backup.yaml   # without resourceVersion, so it can be restored later
k -n kube-system get cm coredns -o jsonpath='{.data.Corefile}'
```

**2. Edit.**
```bash
k -n kube-system edit cm coredns
```

Option A, a custom host record (easiest to test). Inside the existing `.:53 { … }` block, add:
```text
    hosts {
       10.10.10.10 legacy.example.internal
       fallthrough
    }
```
`fallthrough` = names not listed here carry on to the other plugins. Without it, every other lookup would fail.

Option B, a stub domain (forward one zone to a specific DNS server). Add a **new block** after the closing `}` of `.:53`:
```text
example.internal:53 {
    errors
    cache 30
    forward . 10.150.0.1
}
```

**3. Apply.** The Corefile has a `reload` plugin that picks up changes within a minute or two; to make it immediate:
```bash
k -n kube-system rollout restart deploy coredns
k -n kube-system rollout status deploy coredns
```

### Verify (Option A)
```bash
k run tmp --rm -it --image=busybox:1.28 --restart=Never -- nslookup legacy.example.internal
```
```text
Name:      legacy.example.internal
Address 1: 10.10.10.10
```
And check normal lookups still work: `nslookup kubernetes.default.svc.cluster.local`.

### If you broke it
`k -n kube-system logs deploy/coredns` shows the Corefile parse error. Restore with `k replace -f coredns-backup.yaml` and restart the deployment.

### Clean up
Restore the backup (or remove your edit) and restart CoreDNS.

---

**✅ Module done when** you can write a NetworkPolicy from memory and predict drill 6's AND/OR results before testing.
