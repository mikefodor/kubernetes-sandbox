#!/usr/local/bin/bash
# Builds "base": an XFCE desktop VM you RDP into, mimicking the CKA exam's base host.
# - base has NO kubectl/k alias (per LF docs, the base system has none of the tools)
# - from base's terminal you `ssh cp` / `ssh w1` / `ssh w2`, like the exam's per-task hosts
#
# Safe to re-run: if base already exists, it skips the desktop install and only
# refreshes the SSH wiring (useful after rebuilding the cluster).
#
# Connect from the Mac with Windows App (Mac App Store) -> Add PC -> base's IP,
# user "ubuntu", the password you set below.
set -euo pipefail

BASE=base
NODES=(cp w1 w2)

if ! multipass info "$BASE" >/dev/null 2>&1; then
  if [[ -z "${BASE_PASSWORD:-}" ]]; then
    read -rsp "Password for 'ubuntu' on $BASE (used for the RDP login): " BASE_PASSWORD; echo
  fi

  multipass launch 24.04 --name "$BASE" --cpus 2 --memory 4G --disk 15G --timeout 900

  multipass exec "$BASE" -- bash -s <<'EOF'
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
sudo apt-get update
sudo apt-get install -y xfce4 xfce4-terminal xrdp dbus-x11
sudo snap install firefox

# xrdp starts an XFCE session; xrdp needs to read the TLS key
echo xfce4-session > ~/.xsession
sudo adduser xrdp ssl-cert
sudo systemctl enable --now xrdp

# Firefox opens on the Kubernetes docs (snap Firefox reads this policy path)
sudo mkdir -p /etc/firefox/policies
cat <<'JSON' | sudo tee /etc/firefox/policies/policies.json >/dev/null
{ "policies": { "Homepage": { "URL": "https://kubernetes.io/docs/", "StartPage": "homepage" } } }
JSON

# Key used to ssh from base to the cluster nodes
[[ -f ~/.ssh/id_ed25519 ]] || ssh-keygen -t ed25519 -N '' -f ~/.ssh/id_ed25519 -q
EOF

  # Multipass users have no password by default; xrdp needs one
  multipass exec "$BASE" -- sudo chpasswd <<< "ubuntu:$BASE_PASSWORD"
fi

# --- Wire base -> cluster nodes (runs every time) ---
PUBKEY=$(multipass exec "$BASE" -- cat .ssh/id_ed25519.pub)

for n in "${NODES[@]}"; do
  if ! multipass info "$n" >/dev/null 2>&1; then
    echo "WARN: $n not found, skipping (run provision-multipass.sh first)"; continue
  fi
  ip=$(multipass info "$n" | awk '/IPv4/{print $2; exit}')

  # authorize base's key on the node
  multipass exec "$n" -- bash -c "grep -qxF '$PUBKEY' ~/.ssh/authorized_keys || echo '$PUBKEY' >> ~/.ssh/authorized_keys"

  # name resolution + host key on base, so `ssh $n` works with no prompt
  multipass exec "$BASE" -- bash -c "
    sudo sed -i '/[[:space:]]$n\$/d' /etc/hosts
    echo '$ip $n' | sudo tee -a /etc/hosts >/dev/null
    ssh-keygen -R $n >/dev/null 2>&1 || true
    ssh-keyscan -H $n 2>/dev/null >> ~/.ssh/known_hosts"
  echo "wired: base -> $n ($ip)"
done

BASE_IP=$(multipass info "$BASE" | awk '/IPv4/{print $2; exit}')
echo
echo "RDP to $BASE_IP as 'ubuntu' with Windows App. From the XFCE terminal: ssh cp"
