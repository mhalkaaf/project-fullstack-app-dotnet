#!/usr/bin/env bash
# One-time setup for a fresh Ubuntu 24.04 VPS (tested target: Oracle Cloud
# Ampere A1, arm64). Run as the default sudo user (ubuntu):
#
#   sudo bash deploy/server-setup.sh
#
# It installs Docker Engine + Compose from Docker's apt repository, opens ports
# 80/443 in the host firewall, and turns on automatic security updates.
# Safe to run more than once.
set -euo pipefail

if [[ $EUID -ne 0 ]]; then
  echo "Run with sudo: sudo bash $0" >&2
  exit 1
fi

TARGET_USER="${SUDO_USER:-ubuntu}"

echo "==> Installing base packages"
apt-get update -y
apt-get install -y ca-certificates curl gnupg git make unattended-upgrades iptables-persistent

echo "==> Installing Docker Engine and the Compose plugin"
install -m 0755 -d /etc/apt/keyrings
if [[ ! -f /etc/apt/keyrings/docker.asc ]]; then
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
fi
# shellcheck disable=SC1091
. /etc/os-release
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu ${VERSION_CODENAME} stable" \
  > /etc/apt/sources.list.d/docker.list
apt-get update -y
apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
systemctl enable --now docker
usermod -aG docker "$TARGET_USER"

echo "==> Opening ports 80 and 443 in the host firewall"
# Oracle's Ubuntu images ship iptables rules that REJECT everything except SSH.
# Insert ACCEPT rules at the top so they come before that REJECT rule.
add_rule() {
  iptables -C INPUT "$@" 2>/dev/null || iptables -I INPUT 1 "$@"
}
add_rule -p tcp -m multiport --dports 80,443 -m conntrack --ctstate NEW -j ACCEPT
add_rule -p udp --dport 443 -m conntrack --ctstate NEW -j ACCEPT
netfilter-persistent save

echo "==> Enabling automatic security updates"
dpkg-reconfigure -f noninteractive unattended-upgrades

echo
echo "Done. Next steps:"
echo "  1. Log out and back in so '$TARGET_USER' can run docker without sudo."
echo "  2. Also open TCP 80, TCP 443 and UDP 443 in the cloud firewall"
echo "     (Oracle: VCN > Security List > Ingress Rules)."
echo "  3. Follow docs/deployment.md from 'Configure and start'."
