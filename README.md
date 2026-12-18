# Slipstream UDP 53 Tunnel (`legendary-invention`)

Standalone, hardened installer and multi-user manager for **Slipstream (QUIC-over-DNS)** on Ubuntu/Debian (AWS EC2). No Nginx, no Cloudflare CDN proxy, no bloat—just fast UDP `53` tunneling with local Xray SOCKS5 auth.

```text
[SlipNet Client]
       │  UDP :53 (Direct Authoritative + BBR  OR  Recursive Multipath)
       ▼
[slipstream-server]  ──▶ bound to <EC2_PRIVATE_IP>:53 (non-root user, zero systemd-resolved conflict)
       │  127.0.0.1:10808
       ▼
[Xray-core SOCKS5]   ──▶ multi-user auth + geoip:private blackhole
       │
       ▼
[Direct EC2 Egress]
```

## Features
- **Zero `systemd-resolved` conflict:** Binds EC2's private IPv4 on UDP `53` while leaving `127.0.0.53:53` intact.
- **Hardened systemd unit:** Runs as dedicated non-root `slipstream` user with `CAP_NET_BIND_SERVICE`, `LimitNOFILE=65536`, and `--max-connections 256`.
- **Kernel & conntrack tuning:** 8 MB UDP buffers, TCP BBR, and RAM-scaled `nf_conntrack_max` (`131072` on 1 GB Free Tier, `262144` on 2–4 GB, `524288` on 8 GB+).
- **Safe re-runs:** Preserves existing `/etc/slipstream/cert.pem` (won't break cert-pinned clients) and auto-cleans corrupt binary `reset-seed` files.
- **Multi-user CLI & TUI:** Manage users, rotate passwords, check UDP drops, stream logs, and back up configs via `slip-menu` and `slip-user`.

---

## Prerequisites

1. **AWS EC2 (Ubuntu/Debian):** Allow **Inbound UDP `53`** from `0.0.0.0/0` in your Security Group.
2. **Cloudflare DNS (DNS-Only / Gray Cloud — NOT Proxied):**
   - `A` record: `ns.yourdomain.com` -> `<EC2_PUBLIC_IP>` (Gray Cloud)
   - `NS` record: `t.yourdomain.com` -> `ns.yourdomain.com` *(keep the subdomain short to maximize DNS MTU)*

---

## Quick Install

```bash
git clone [https://github.com/kingczinner/legendary-invention.git](https://github.com/kingczinner/legendary-invention.git)
cd legendary-invention
chmod +x *.sh
sudo ./setup.sh
```

### Non-Interactive Install
```bash
sudo DOMAIN="t.yourdomain.com" PROFILE="Green-SG" INIT_USER="king" ./setup.sh --non-interactive
```

Optional env overrides: `SLIPSTREAM_REPO`, `SLIPSTREAM_VERSION`, `MAX_CONNECTIONS`.

---

## Client Setup (Android — SlipNet)

| Field | Direct Mode *(Fastest)* | Recursive Fallback *(If Direct UDP 53 Is Blocked)* |
| :--- | :--- | :--- |
| **Tunnel Type** | `Slipstream` | `Slipstream` |
| **Domain** | `t.yourdomain.com` | `t.yourdomain.com` |
| **Resolver** | `<EC2_PUBLIC_IP>:53` | `8.8.8.8:53`, `1.1.1.1:53`, `9.9.9.9:53` |
| **Authoritative Mode** | **ON** | OFF |
| **Congestion Control** | **BBR** | `dcubic` or `BBR` |
| **SOCKS5 Auth** | Printed `username` / `password` | Printed `username` / `password` |
| **Reject QUIC (UDP 443)** | **ON** *(recommended)* | **ON** *(recommended)* |

> **Tip:** Enabling **Reject QUIC (UDP 443)** in SlipNet prevents browsers/YouTube from nesting QUIC-inside-QUIC-inside-DNS and eliminates random stalls.

---

## Management Commands

After `setup.sh` finishes, the helper scripts are installed globally:

```bash
# Interactive terminal dashboard (status, users, health check, logs, backup, update)
sudo slip-menu

# Multi-user SOCKS5 management
sudo slip-user --list
sudo slip-user --add alice
sudo slip-user --show alice
sudo slip-user --rotate alice
sudo slip-user --del alice

# Clean uninstall (preserves SSH and UFW)
sudo slip-uninstall
```

---

## Quick Troubleshooting

- **Check port 53 & non-root user:**
  ```bash
  sudo ss -ulnp | grep ':53'
  ps -eo user,comm | grep slipstream
  ```
- **Check UDP buffer drops & conntrack pressure:**
  ```bash
  nstat -az UdpInErrors UdpRcvbufErrors
  sudo conntrack -C && sysctl net.netfilter.nf_conntrack_max
  ```
- **EC2 Public IP changed after Stop/Start:** Update your Cloudflare `A` record (`ns.yourdomain.com`) and the Direct Resolver IP in SlipNet (or attach an Elastic IP).
