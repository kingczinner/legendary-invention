#!/usr/bin/env bash
set -euo pipefail

[[ $EUID -eq 0 ]] || { echo "Run as root: sudo $0"; exit 1; }
STATE_FILE="/etc/slipstream/state.env"
XRAY_CONF="/usr/local/etc/xray/config.json"
USER_MGR="$(command -v slip-user || echo "$(dirname "$0")/user-mgr.sh")"
UNINSTALLER="$(command -v slip-uninstall || echo "$(dirname "$0")/uninstall.sh")"

badge() { systemctl is-active --quiet "$1" && echo -e "\e[32mON\e[0m" || echo -e "\e[31mOFF\e[0m"; }

header() {
  clear
  [[ -f "$STATE_FILE" ]] && source "$STATE_FILE"
  local users ct_cur ct_max
  users="$(jq '.inbounds[0].settings.accounts | length' "$XRAY_CONF" 2>/dev/null || echo 0)"
  ct_cur="$(conntrack -C 2>/dev/null || echo 0)"
  ct_max="$(sysctl -n net.netfilter.nf_conntrack_max 2>/dev/null || echo '?')"
  echo -e "\e[36m==================================================\e[0m"
  echo -e "  SLIPSTREAM PANEL — ${PROFILE:-Green-SG} (${DOMAIN:-unset})"
  echo -e "\e[36m==================================================\e[0m"
  echo -e "  Public IP  : ${PUB_IP:-unknown}   Users: ${users}"
  echo -e "  Services   : slipstream [$(badge slipstream)]  xray [$(badge xray)]"
  echo -e "  Conntrack  : ${ct_cur} / ${ct_max}"
  echo -e "\e[36m==================================================\e[0m"
}

while true; do
  header
  echo "  1) List Users           6) Health Check (ss/sysctl/drops)"
  echo "  2) Show User Config     7) Live Logs (slipstream)"
  echo "  3) Add User             8) Backup Configs (.tar.gz)"
  echo "  4) Rotate Password      9) Update slipstream-server Binary"
  echo "  5) Delete User          0) Uninstall    q) Quit"
  echo ""
  read -rp "Select: " ch
  case "$ch" in
    1) bash "$USER_MGR" --list ;;
    2) read -rp "Username: " u; bash "$USER_MGR" --show "$u" ;;
    3) read -rp "New username (blank=auto): " u; bash "$USER_MGR" --add ${u:+"$u"} ;;
    4) read -rp "Username to rotate: " u; bash "$USER_MGR" --rotate "$u" ;;
    5) read -rp "Username to delete: " u; bash "$USER_MGR" --del "$u" ;;
    6)
      echo "--- Listening UDP 53 & Local SOCKS5 ---"
      ss -tulnp | grep -E ':53 |:10808 ' || true
      echo "--- Sysctl ---"
      sysctl net.core.rmem_max net.ipv4.tcp_congestion_control net.netfilter.nf_conntrack_max
      echo "--- UDP Receive Errors ---"
      nstat -az UdpInErrors UdpRcvbufErrors || true
      ;;
    7) journalctl -u slipstream -n 50 -f ;;
    8)
      OUT="/root/slipstream-backup-$(date +%Y%m%d-%H%M%S).tar.gz"
      tar -czf "$OUT" /etc/slipstream /usr/local/etc/xray/config.json /etc/systemd/system/slipstream.service
      chmod 600 "$OUT"
      echo "Saved backup: ${OUT} (chmod 600)"
      ;;
    9)
      source "$STATE_FILE"
      read -rp "Release tag [${SLIPSTREAM_VERSION}]: " tag
      tag="${tag:-$SLIPSTREAM_VERSION}"
      ARCH="$([[ $(uname -m) == aarch64 ]] && echo arm64 || echo amd64)"
      TMP_DIR="$(mktemp -d)"
      BASE_URL="https://github.com/${SLIPSTREAM_REPO}/releases/download/${tag}"
      curl -fsSL "${BASE_URL}/slipstream-server-linux-${ARCH}" -o "${TMP_DIR}/slipstream-server-linux-${ARCH}"
      curl -fsSL "${BASE_URL}/SHA256SUMS" -o "${TMP_DIR}/SHA256SUMS"
      (cd "$TMP_DIR" && grep " slipstream-server-linux-${ARCH}$" SHA256SUMS | sha256sum -c -)
      systemctl stop slipstream
      install -m 0755 "${TMP_DIR}/slipstream-server-linux-${ARCH}" /usr/local/bin/slipstream-server
      rm -rf "$TMP_DIR"
      sed -i "s/^SLIPSTREAM_VERSION=.*/SLIPSTREAM_VERSION=\"${tag}\"/" "$STATE_FILE"
      systemctl start slipstream
      echo "Updated to ${tag}."
      ;;
    0) bash "$UNINSTALLER"; exit 0 ;;
    q|Q) exit 0 ;;
  esac
  echo ""
  read -rp "Press Enter to continue..." _
done
