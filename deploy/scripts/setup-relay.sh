#!/usr/bin/env bash
# Runs on a relay node Linode instance as root.
# Called by deploy.sh via SSH with env vars set.
set -euo pipefail

LISTEN_PORT="${LISTEN_PORT:-7777}"
FALLBACK_PORT="${FALLBACK_PORT:-443}"

# ── System prep ────────────────────────────────────────────────────────────────
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq ufw

# ── Create service user + directories ─────────────────────────────────────────
id -u zeropath &>/dev/null || useradd --system --no-create-home --shell /usr/sbin/nologin zeropath
mkdir -p /usr/local/bin /etc/zeropath

# ── Install binary ─────────────────────────────────────────────────────────────
install -m 755 /tmp/zeropath-relay /usr/local/bin/zeropath-relay

# ── Write config ──────────────────────────────────────────────────────────────
cat > /etc/zeropath/relay.json <<EOF
{
  "relay_id":             "${RELAY_ID}",
  "auth_server_url":      "${AUTH_URL}",
  "relay_secret":         "${RELAY_SECRET}",
  "listen_port":          ${LISTEN_PORT},
  "fallback_port":        ${FALLBACK_PORT},
  "worker_threads":       0,
  "max_sessions":         10000,
  "heartbeat_interval_s": 60,
  "metrics_interval_s":   10,
  "session_timeout_s":    120
}
EOF
chmod 640 /etc/zeropath/relay.json
chown root:zeropath /etc/zeropath/relay.json

# ── Kernel tuning for high-throughput UDP ─────────────────────────────────────
cat > /etc/sysctl.d/99-zeropath.conf <<EOF
net.core.rmem_max=134217728
net.core.wmem_max=134217728
net.core.rmem_default=26214400
net.core.wmem_default=26214400
net.core.netdev_max_backlog=5000
EOF
sysctl -p /etc/sysctl.d/99-zeropath.conf >/dev/null

# ── Systemd service ────────────────────────────────────────────────────────────
cat > /etc/systemd/system/zeropath-relay.service <<EOF
[Unit]
Description=ZeroPath Relay Node (${RELAY_ID})
After=network.target

[Service]
Type=simple
User=zeropath
ExecStart=/usr/local/bin/zeropath-relay --config /etc/zeropath/relay.json
Restart=always
RestartSec=3
LimitNOFILE=1048576
LimitNPROC=65536
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now zeropath-relay

# ── Firewall ────────────────────────────────────────────────────────────────────
ufw --force reset >/dev/null
ufw default deny incoming >/dev/null
ufw default allow outgoing >/dev/null
ufw allow 22/tcp  comment "SSH"
ufw allow "${LISTEN_PORT}/udp"   comment "ZeroPath relay"
ufw allow "${FALLBACK_PORT}/udp" comment "ZeroPath relay fallback"
ufw --force enable >/dev/null

echo "✓ Relay ${RELAY_ID} ready on UDP :${LISTEN_PORT} (fallback :${FALLBACK_PORT})"
