#!/usr/local/bin/bash

for n in cp w1 w2; do
  multipass launch 24.04 --name $n --cpus 2 --memory 2G --disk 15G --timeout 600
  multipass exec $n -- bash -s < ./init.sh
done

WORKER_JOIN=$(multipass exec cp -- kubeadm token create --print-join-command)
multipass exec w1 -- sudo $WORKER_JOIN
multipass exec w2 -- sudo $WORKER_JOIN



