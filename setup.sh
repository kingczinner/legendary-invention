#!/usr/bin/env bash
set -euo pipefail

# --- Configurable defaults (override via env vars) ---
SLIPSTREAM_REPO="${SLIPSTREAM_REPO:-net2share/slipstream-rust-build}"
SLIPSTREAM_VERSION="${SLIPSTREAM_VERSION:-v2026.04.22.1}"
MAX_CONNECTIONS="${MAX_CONNECTIONS:-256}"
STATE_FILE="/etc/slipstream/state.env"
XRAY_CONF="/usr/local/etc/xray/config.json"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REAL_USER="${SUDO_USER:-${USER:-$(id -un 2>/dev/null || echo root)}}"

[[ $EUID -eq 0 ]] || { echo "Run as root: sudo bash $0"; exit 1; }

# --- Prompts (supports --non-interactive via env vars) ---
NON_INTERACTIVE=0
[[ "${1:-}" == "--non-interactive" ]] && NON_INTERACTIVE=1

if [[ $NON_INTERACTIVE -eq 0 ]]; then
  read -rp "Profile name [Green-SG]: " PROFILE
  PROFILE="${PROFILE:-Green-SG}"
  read -rp "Tunnel domain (delegated NS, e.g. t.kingczin.me): " DOMAIN
  [[ -n "$DOMAIN" ]] || { echo "Domain is required."; exit 1; }
  read -rp "Initial SOCKS5 username [king]: " INIT_USER
  INIT_USER="${INIT_USER:-king}"
else
  PROFILE="${PROFILE:-Green-SG}"
  DOMAIN="${DOMAIN:?Set DOMAIN env var for --non-interactive}"
  INIT_USER="${INIT_USER:-king}"
fi

echo "[1/7] Installing dependencies..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq curl ca-certificates openssl jq tar unzip conntrack

echo "[2/7] Detecting IPs & checking UDP 53..."
PRIV_IP="$(ip -4 route get 1.1.1.1 | awk '{for(i=1;i<=NF;i++) if($i=="src") print $(i+1)}')"
PUB_IP="$(curl -fsS --max-time 5 https://api.ipify.org || echo "$PRIV_IP")"
[[ -n "$PRIV_IP" ]] || { echo "Failed to detect private IPv4."; exit 1; }

# Match 15-char truncated "slipstream-serv" and ignore systemd-resolved on 127.0.0.53
CONFLICT="$(ss -ulnp | awk -v ip="$PRIV_IP" '$4 ~ (ip":53$") || $4 ~ /^(0\.0\.0\.0|\*|\[::\]):53$/' | grep -v 'slipstream-serv' || true)"
if [[ -n "$CONFLICT" ]]; then
  echo "UDP 53 conflict detected on ${PRIV_IP}:"
  echo "$CONFLICT"
  exit 1
fi

echo "[3/7] Tuning kernel (8MB UDP buffers, BBR, RAM-scaled conntrack)..."
RAM_MB="$(awk '/MemTotal/ {printf "%d", $2/1024}' /proc/meminfo)"
if (( RAM_MB < 1800 )); then
  CT_MAX=131072
elif (( RAM_MB < 6000 )); then
  CT_MAX=262144
else
  CT_MAX=524288
fi

cat > /etc/sysctl.d/99-slipstream-tuning.conf <<EOF
net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=bbr
net.core.rmem_max=8388608
net.core.wmem_max=8388608
net.netfilter.nf_conntrack_max=${CT_MAX}
net.netfilter.nf_conntrack_udp_timeout=15
net.netfilter.nf_conntrack_udp_timeout_stream=60
EOF
sysctl --system >/dev/null 2>&1 || true

echo "[4/7] Downloading slipstream-server (${SLIPSTREAM_REPO} @ ${SLIPSTREAM_VERSION})..."
case "$(uname -m)" in
  x86_64)  ARCH="amd64" ;;
  aarch64) ARCH="arm64" ;;
  *) echo "Unsupported arch: $(uname -m)"; exit 1 ;;
esac

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

BIN_NAME="slipstream-server-linux-${ARCH}"
BASE_URL="https://github.com/${SLIPSTREAM_REPO}/releases/download/${SLIPSTREAM_VERSION}"
curl -fsSL "${BASE_URL}/${BIN_NAME}" -o "${TMP_DIR}/${BIN_NAME}"
curl -fsSL "${BASE_URL}/SHA256SUMS" -o "${TMP_DIR}/SHA256SUMS"
(cd "$TMP_DIR" && grep " ${BIN_NAME}$" SHA256SUMS | sha256sum -c - >/dev/null)
install -m 0755 "${TMP_DIR}/${BIN_NAME}" /usr/local/bin/slipstream-server

echo "[5/7] Setting up slipstream user, certs & reset-seed..."
id -u slipstream >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin slipstream
mkdir -p /etc/slipstream

# Preserve existing cert so cert-pinned clients don't break on re-runs
if [[ ! -f /etc/slipstream/cert.pem || ! -f /etc/slipstream/key.pem ]]; then
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
    -keyout /etc/slipstream/key.pem -out /etc/slipstream/cert.pem \
    -days 3650 -subj "/CN=${DOMAIN}" 2>/dev/null
fi
chmod 644 /etc/slipstream/cert.pem
chmod 600 /etc/slipstream/key.pem

# Never leave binary bytes in reset-seed; let slipstream-server auto-create UTF-8 seed
if [[ -f /etc/slipstream/reset-seed ]] && LC_ALL=C grep -q '[^[:print:][:space:]]' /etc/slipstream/reset-seed; then
  rm -f /etc/slipstream/reset-seed
fi
chown -R slipstream:slipstream /etc/slipstream

cat > "$STATE_FILE" <<EOF
PROFILE="${PROFILE}"
DOMAIN="${DOMAIN}"
PUB_IP="${PUB_IP}"
PRIV_IP="${PRIV_IP}"
SLIPSTREAM_REPO="${SLIPSTREAM_REPO}"
SLIPSTREAM_VERSION="${SLIPSTREAM_VERSION}"
EOF
chmod 644 "$STATE_FILE"

echo "[6/7] Installing Xray-core & configuring local SOCKS5 (127.0.0.1:10808)..."
if ! command -v xray >/dev/null 2>&1; then
  bash -c "$(curl -fsSL https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install
fi

INIT_PASS="$(openssl rand -hex 12)"
if [[ -f "$XRAY_CONF" ]] && jq -e '.inbounds[0].settings.accounts | length > 0' "$XRAY_CONF" >/dev/null 2>&1; then
  echo "Existing Xray SOCKS5 accounts preserved; applying IPv4 DNS cache & QUIC block..."
  INIT_USER="$(jq -r '.inbounds[0].settings.accounts[0].user' "$XRAY_CONF")"
  INIT_PASS="$(jq -r '.inbounds[0].settings.accounts[0].pass' "$XRAY_CONF")"
  jq '
    .dns = { "servers": ["1.1.1.1", "8.8.8.8"], "queryStrategy": "UseIPv4" }
    | .inbounds[0].sniffing = { "enabled": true, "destOverride": ["http", "tls", "quic"], "routeOnly": true }
    | .outbounds[0].settings = { "domainStrategy": "UseIPv4" }
    | .routing.rules = [
        { "type": "field", "ip": ["geoip:private"], "outboundTag": "block" },
        { "type": "field", "network": "udp", "port": "443", "outboundTag": "block" }
      ]
  ' "$XRAY_CONF" > "${TMP_DIR}/config.json"
else
  cat > "${TMP_DIR}/config.json" <<EOF
{
  "log": { "loglevel": "warning" },
  "dns": {
    "servers": ["1.1.1.1", "8.8.8.8"],
    "queryStrategy": "UseIPv4"
  },
  "inbounds": [{
    "listen": "127.0.0.1",
    "port": 10808,
    "protocol": "socks",
    "settings": {
      "auth": "password",
      "accounts": [{ "user": "${INIT_USER}", "pass": "${INIT_PASS}" }],
      "udp": true
    },
    "sniffing": {
      "enabled": true,
      "destOverride": ["http", "tls", "quic"],
      "routeOnly": true
    }
  }],
  "outbounds": [
    {
      "protocol": "freedom",
      "tag": "direct",
      "settings": { "domainStrategy": "UseIPv4" }
    },
    { "protocol": "blackhole", "tag": "block" }
  ],
  "routing": {
    "domainStrategy": "IPIfNonMatch",
    "rules": [
      { "type": "field", "ip": ["geoip:private"], "outboundTag": "block" },
      { "type": "field", "network": "udp", "port": "443", "outboundTag": "block" }
    ]
  }
}
EOF
fi

xray run -test -config "${TMP_DIR}/config.json" >/dev/null
mkdir -p "$(dirname "$XRAY_CONF")"
install -m 644 "${TMP_DIR}/config.json" "$XRAY_CONF"

systemctl enable --now xray
systemctl restart xray

echo "[7/7] Creating hardened slipstream.service & UFW rule..."
cat > /etc/systemd/system/slipstream.service <<EOF
[Unit]
Description=Slipstream QUIC-over-DNS Server
After=network-online.target xray.service
Wants=network-online.target xray.service

[Service]
Type=simple
User=slipstream
Group=slipstream
ExecStart=/usr/local/bin/slipstream-server \\
  --dns-listen-host ${PRIV_IP} \\
  --dns-listen-port 53 \\
  --domain ${DOMAIN} \\
  --cert /etc/slipstream/cert.pem \\
  --key /etc/slipstream/key.pem \\
  --reset-seed /etc/slipstream/reset-seed \\
  --max-connections ${MAX_CONNECTIONS} \\
  --target-address 127.0.0.1:10808
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=true
LimitNOFILE=65536
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now slipstream
systemctl restart slipstream

if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
  ufw allow 53/udp comment 'slipstream-udp-53' >/dev/null
fi

# Install helper CLI commands if scripts exist alongside setup.sh
[[ -f "${SCRIPT_DIR}/user-mgr.sh" ]] && install -m 0755 "${SCRIPT_DIR}/user-mgr.sh" /usr/local/bin/slip-user
[[ -f "${SCRIPT_DIR}/menu.sh" ]] && install -m 0755 "${SCRIPT_DIR}/menu.sh" /usr/local/bin/slip-menu
[[ -f "${SCRIPT_DIR}/uninstall.sh" ]] && install -m 0755 "${SCRIPT_DIR}/uninstall.sh" /usr/local/bin/slip-uninstall

echo ""
echo "================ SLIPNET CLIENT CONFIG (${PROFILE}) ================"
echo " Tunnel Type        : Slipstream"
echo " Domain             : ${DOMAIN}"
echo " Direct Resolver    : ${PUB_IP}:53  (Authoritative: ON, CC: BBR)"
echo " Recursive Fallback : 8.8.8.8:53, 1.1.1.1:53"
echo " SOCKS5 User / Pass : ${INIT_USER} / ${INIT_PASS}"
echo " Tip                : Enable 'Reject QUIC (UDP 443)' in SlipNet"
echo "===================================================================="
echo "Installed by: ${REAL_USER} | Run 'sudo slip-menu' anytime."
