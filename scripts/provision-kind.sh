#!/usr/local/bin/bash
set -ex

CALICO_URL=https://raw.githubusercontent.com/projectcalico/calico/v3.33.0/manifests/calico.yaml
METRICS_SERVER_URL=https://github.com/kubernetes-sigs/metrics-server/releases/latest/download/components.yaml

kind create cluster --config kind-cka.yaml

# Install calico
kubectl apply -f $CALICO_URL
kubectl wait --for=condition=Ready nodes --all --timeout=300s

# Install metrics-server
kubectl apply -f $METRICS_SERVER_URL
kubectl -n kube-system patch deploy metrics-server --type=json \
  -p='[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]'


