#!/usr/bin/env bash
set -euo pipefail

XRAY_CONF="/usr/local/etc/xray/config.json"
STATE_FILE="/etc/slipstream/state.env"
[[ $EUID -eq 0 ]] || { echo "Run as root: sudo $0 $*"; exit 1; }
[[ -f "$XRAY_CONF" ]] || { echo "Missing ${XRAY_CONF}. Run setup.sh first."; exit 1; }
[[ -f "$STATE_FILE" ]] && source "$STATE_FILE"

PUB_IP="${PUB_IP:-$(curl -fsS --max-time 5 https://api.ipify.org || echo '<EC2_IP>')}"
DOMAIN="${DOMAIN:-t.example.com}"
PROFILE="${PROFILE:-Green-SG}"

apply_config() {
  local jq_filter="$1"
  shift
  local tmp_dir
  tmp_dir="$(mktemp -d)"
  trap 'rm -rf "$tmp_dir"' RETURN

  jq "$@" "$jq_filter" "$XRAY_CONF" > "${tmp_dir}/config.json"
  xray run -test -config "${tmp_dir}/config.json" >/dev/null
  install -m 644 "${tmp_dir}/config.json" "$XRAY_CONF"
  systemctl restart xray
}

print_user() {
  local u="$1" p="$2"
  echo ""
  echo "--- SlipNet Profile: ${PROFILE} (${u}) ---"
  echo " Domain             : ${DOMAIN}"
  echo " Direct Resolver    : ${PUB_IP}:53 (Authoritative: ON, CC: BBR)"
  echo " Recursive Fallback : 8.8.8.8:53, 1.1.1.1:53"
  echo " SOCKS5 Username    : ${u}"
  echo " SOCKS5 Password    : ${p}"
  echo "------------------------------------------"
}

case "${1:-}" in
  --add)
    USER_NAME="${2:-user-$(openssl rand -hex 3)}"
    if jq -e --arg u "$USER_NAME" '.inbounds[0].settings.accounts[] | select(.user == $u)' "$XRAY_CONF" >/dev/null; then
      echo "User '${USER_NAME}' already exists."; exit 1
    fi
    USER_PASS="$(openssl rand -hex 12)"
    apply_config '.inbounds[0].settings.accounts += [{"user": $u, "pass": $p}]' --arg u "$USER_NAME" --arg p "$USER_PASS"
    print_user "$USER_NAME" "$USER_PASS"
    ;;
  --list)
    jq -r '.inbounds[0].settings.accounts[] | "\(.user)\t\(.pass)"' "$XRAY_CONF" | column -t -N "USERNAME,PASSWORD"
    ;;
  --show)
    USER_NAME="${2:?Usage: $0 --show <username>}"
    USER_PASS="$(jq -r --arg u "$USER_NAME" '.inbounds[0].settings.accounts[] | select(.user == $u) | .pass' "$XRAY_CONF")"
    [[ -n "$USER_PASS" ]] || { echo "User '${USER_NAME}' not found."; exit 1; }
    print_user "$USER_NAME" "$USER_PASS"
    ;;
  --rotate)
    USER_NAME="${2:?Usage: $0 --rotate <username>}"
    jq -e --arg u "$USER_NAME" '.inbounds[0].settings.accounts[] | select(.user == $u)' "$XRAY_CONF" >/dev/null || { echo "User not found."; exit 1; }
    NEW_PASS="$(openssl rand -hex 12)"
    apply_config '(.inbounds[0].settings.accounts[] | select(.user == $u) | .pass) = $p' --arg u "$USER_NAME" --arg p "$NEW_PASS"
    print_user "$USER_NAME" "$NEW_PASS"
    ;;
  --del)
    USER_NAME="${2:?Usage: $0 --del <username>}"
    COUNT="$(jq '.inbounds[0].settings.accounts | length' "$XRAY_CONF")"
    (( COUNT > 1 )) || { echo "Refusing to delete the last remaining user."; exit 1; }
    apply_config '.inbounds[0].settings.accounts |= map(select(.user != $u))' --arg u "$USER_NAME"
    echo "Deleted user '${USER_NAME}'."
    ;;
  *)
    echo "Usage: sudo $0 {--add [user] | --list | --show <user> | --rotate <user> | --del <user>}"
    exit 1
    ;;
esac
