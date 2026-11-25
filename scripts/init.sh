#!/usr/local/bin/bash
set -euo pipefail

K8S_MINOR=v1.36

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

if [[ $HOSTNAME == "cp" ]]; then
  sudo kubeadm init --pod-network-cidr=10.244.0.0/16
  mkdir -p ~/.kube && sudo cp /etc/kubernetes/admin.conf ~/.kube/config && sudo chown $(id -u):$(id -g) ~/.kube/config
  kubectl apply -f https://github.com/flannel-io/flannel/releases/latest/download/kube-flannel.yml
  # root (sudo -i) can also use kubectl, as on a typical kubeadm control plane
  sudo mkdir -p /root/.kube && sudo cp /etc/kubernetes/admin.conf /root/.kube/config
fi

# --- Exam-host tooling: match the Linux Foundation list for SSH hosts ---
# Linux Foundation lists: kubectl with k alias + bash completion, yq, curl, wget, man.
# vim/nano are not on that list; installed here as plain editors with no config.
sudo apt-get install -y bash-completion wget man-db manpages vim nano
sudo snap install yq            # mikefarah/yq (apt's "yq" package is a different tool)

# k alias + completion for every interactive bash shell (ubuntu user and root via sudo -i)
cat <<'EOF' | sudo tee /etc/profile.d/zz-k8s-exam.sh >/dev/null
alias k=kubectl
source <(kubectl completion bash)
complete -o default -F __start_kubectl k
EOF
grep -q zz-k8s-exam /etc/bash.bashrc || \
  echo '[ -r /etc/profile.d/zz-k8s-exam.sh ] && . /etc/profile.d/zz-k8s-exam.sh' | sudo tee -a /etc/bash.bashrc >/dev/null
