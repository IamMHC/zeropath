# ZeroPath — Infrastructure & Deployment

## Network Overview

```
Clients (worldwide)
       │
       │ HTTPS (auth API)
       ▼
┌──────────────────┐
│   Auth Server    │
│ Hetzner CX21     │
│ Frankfurt        │
│ auth.zeropath.gg │
└──────────────────┘
       │
       │ Internal HTTP (same DC or private network)
       ▼
┌──────────────────────────────────────────────────────────┐
│                   Relay Nodes                            │
│                                                          │
│  relay-us-east   relay-us-west   relay-eu-west          │
│  Vultr NY        Vultr LA        Hetzner Frankfurt       │
│                                                          │
│  relay-ap-sg     relay-ap-jp     relay-sa-br            │
│  Vultr Singapore Vultr Tokyo     Vultr São Paulo        │
└──────────────────────────────────────────────────────────┘
       │
       │ UDP (game traffic)
       ▼
Game Servers (Riot, Valve, Blizzard, etc.)
```

## Relay Node Specs (Phase 1)

| ID | Region | City | Provider | Plan | vCPU | RAM | Bandwidth |
|----|--------|------|----------|------|------|-----|-----------|
| relay-us-east | us-east | New York | Vultr | Cloud Compute | 4 | 8GB | 5TB |
| relay-us-west | us-west | Los Angeles | Vultr | Cloud Compute | 4 | 8GB | 5TB |
| relay-eu-west | eu-west | Frankfurt | Hetzner | CX31 | 2 | 8GB | 20TB |
| relay-ap-sg | ap-sg | Singapore | Vultr | Cloud Compute | 4 | 8GB | 5TB |
| relay-ap-jp | ap-jp | Tokyo | Vultr | Cloud Compute | 4 | 8GB | 5TB |
| relay-sa-br | sa-br | São Paulo | Vultr | Cloud Compute | 4 | 8GB | 5TB |

All relay nodes: **Ubuntu 22.04 LTS**, kernel 6.x for io_uring support.

## Auth Server

| Spec | Value |
|------|-------|
| Provider | Hetzner |
| Plan | CX21 (2 vCPU, 4GB RAM, 40GB SSD) |
| OS | Ubuntu 22.04 LTS |
| Domain | auth.zeropath.gg |
| TLS | Let's Encrypt (auto-renew via certbot) |
| Reverse proxy | Caddy (automatic HTTPS) |
| Process manager | systemd |

**SQLite backup**: Daily snapshot to Hetzner Object Storage (S3-compatible) via cron + rclone.

## DNS

```
zeropath.gg           A     → static marketing site IP
auth.zeropath.gg      A     → auth server IP
cdn.zeropath.gg       CNAME → CDN for game icons / assets

# Relay IPs (not DNS-exposed, distributed via /servers API)
relay-us-east IP: configured in DB, returned by /servers endpoint
```

## Port Mapping

| Port | Proto | Service |
|------|-------|---------|
| 80 | TCP | Caddy HTTP→HTTPS redirect |
| 443 | TCP | Caddy HTTPS (auth API) |
| 8080 | TCP | Go auth server (internal, not exposed) |
| 7777 | UDP | Relay primary port |
| 443 | UDP | Relay fallback (for ISPs blocking non-standard UDP) |

## Deployment (Relay Node)

### Initial setup script (`scripts/setup-relay.sh`)
```bash
#!/bin/bash
set -e

# Tune kernel for UDP performance
sysctl -w net.core.rmem_max=134217728
sysctl -w net.core.wmem_max=134217728
sysctl -w net.core.rmem_default=16777216
sysctl -w net.core.netdev_max_backlog=16384
echo 'net.core.rmem_max=134217728' >> /etc/sysctl.conf
echo 'net.core.wmem_max=134217728' >> /etc/sysctl.conf

# Allow relay binary to bind port 443 without root
setcap 'cap_net_bind_service=+ep' /usr/local/bin/zeropath-relay

# Create config
mkdir -p /etc/zeropath
cat > /etc/zeropath/relay.json << EOF
{
  "relay_id": "$RELAY_ID",
  "auth_server_url": "http://auth.internal:8080",
  "relay_secret": "$RELAY_SECRET",
  "listen_port": 7777,
  "fallback_port": 443,
  "worker_threads": 0,
  "max_sessions": 10000
}
EOF

# Systemd service
cat > /etc/systemd/system/zeropath-relay.service << EOF
[Unit]
Description=ZeroPath Relay Node
After=network.target

[Service]
ExecStart=/usr/local/bin/zeropath-relay --config /etc/zeropath/relay.json
Restart=always
RestartSec=5
LimitNOFILE=1000000
LimitNPROC=65536

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable zeropath-relay
systemctl start zeropath-relay
```

### Deploy new relay version
```bash
# Build on dev machine
cd relay && zig build -Doptimize=ReleaseFast -Dtarget=x86_64-linux-musl
# Copy to relay
scp zig-out/bin/zeropath-relay root@$RELAY_IP:/usr/local/bin/zeropath-relay.new
ssh root@$RELAY_IP "mv /usr/local/bin/zeropath-relay.new /usr/local/bin/zeropath-relay && systemctl restart zeropath-relay"
```

## Deployment (Auth Server)

### Caddy config (`/etc/caddy/Caddyfile`)
```
auth.zeropath.gg {
    reverse_proxy localhost:8080
    encode gzip
}
```

### Auth server systemd
```ini
[Service]
ExecStart=/usr/local/bin/zeropath-auth --db /var/lib/zeropath/zeropath.db --port 8080
WorkingDirectory=/var/lib/zeropath
Restart=always
RestartSec=5
```

## Monitoring (Phase 1 — simple)
- Relay metrics pushed to auth server every 10s, visible in `/admin/metrics`
- Auth server exposes `/health` endpoint (returns 200 + uptime)
- Uptime monitoring via UptimeRobot (free tier) on `/health`
- Alerts: email on downtime

## Phase 2+ — Infrastructure Upgrades
- Anycast IPs for nearest-relay auto-selection
- BGP session at key PoPs for better routing
- Prometheus + Grafana for metrics visualization
- Horizontal scaling: auth server → PostgreSQL (SQLite → swap out db layer)
- DDoS protection: Cloudflare UDP proxy or OVH anti-DDoS

## Client VPN Daemon — OS Service Installation

### Windows
```
vpn-daemon.exe install    → registers as Windows Service, starts on boot
vpn-daemon.exe uninstall  → removes service
Runs as: LocalSystem (needed for WinTUN + WFP)
```

### macOS
```
zeropath-daemon install   → installs LaunchDaemon plist at /Library/LaunchDaemons/gg.zeropath.daemon.plist
                            requires admin privileges (installer asks for password)
Runs as: root
Socket: /var/run/zeropath.sock
```
