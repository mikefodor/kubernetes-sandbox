# Kubernetes Sandbox

This repo is intended to be used for learning about kubernetes

## Initialization

A provision-kind.sh script has been created to run the commands to start up the cluster that will contain

- 3 nodes: a control-plane, and 2 workers
- Calico CNI
- metrics-server

A provision-multipass.sh script has been created to run the commands to start the cluster in ubuntu vms.

## Commands

### Get Calico resources

```bash
kubectl get crds
```
