#!/usr/bin/env bash
set -euo pipefail

[[ $EUID -eq 0 ]] || { echo "Run as root: sudo bash $0"; exit 1; }

read -rp "Remove Slipstream + configs? (y/N): " confirm
[[ "${confirm,,}" == "y" ]] || { echo "Aborted."; exit 0; }

systemctl disable --now slipstream 2>/dev/null || true
rm -f /etc/systemd/system/slipstream.service
systemctl daemon-reload

rm -rf /etc/slipstream
rm -f /usr/local/bin/slipstream-server /usr/local/bin/slip-user /usr/local/bin/slip-menu /usr/local/bin/slip-uninstall
rm -f /etc/sysctl.d/99-slipstream-tuning.conf
sysctl --system >/dev/null 2>&1 || true

# Remove only our tagged UFW rule; never touch SSH or disable UFW
if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
  ufw status numbered | awk '/slipstream-udp-53/ {gsub(/[\[\]]/,"",$1); print $1}' | sort -rn | while read -r n; do
    yes | ufw delete "$n" >/dev/null || true
  done
fi

id -u slipstream >/dev/null 2>&1 && userdel slipstream 2>/dev/null || true

read -rp "Also remove Xray-core? (y/N): " rm_xray
if [[ "${rm_xray,,}" == "y" ]]; then
  bash -c "$(curl -fsSL https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ remove --purge || true
fi

echo "Cleanup complete. SSH and UFW left intact."
