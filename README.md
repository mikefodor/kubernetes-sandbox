# Kubernetes Sandbox

This repo is intended to be used for learning about kubernetes

## Initialization

A provision-kind.sh script has been created to run the commands to start up the cluster that will contain

- 3 nodes: a control-plane, and 2 workers
- Calico CNI
- metrics-server

A provision-multipass.sh script has been created to run the commands to start the cluster in ubuntu vms.

A provision-exam-desktop.sh script builds `base`, an XFCE desktop VM that mimics the CKA exam's base host.
Run it after provision-multipass.sh, then RDP to it with Windows App (Mac App Store) as `ubuntu`.
From its terminal, `ssh cp` / `ssh w1` / `ssh w2` like the exam. Re-run it after rebuilding the cluster to refresh SSH keys and hosts.

## Commands

### Get Calico resources

```bash
kubectl get crds
```
