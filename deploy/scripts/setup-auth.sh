#!/usr/bin/env bash
# Runs on the auth server Linode instance as root.
# Called by deploy.sh via SSH with env vars set.
set -euo pipefail

AUTH_PORT="${AUTH_PORT:-8080}"

# ── System prep ────────────────────────────────────────────────────────────────
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq sqlite3 ufw curl

# ── Create service user + directories ─────────────────────────────────────────
id -u zeropath &>/dev/null || useradd --system --no-create-home --shell /usr/sbin/nologin zeropath
mkdir -p /usr/local/bin /var/lib/zeropath /etc/zeropath
chown zeropath:zeropath /var/lib/zeropath

# ── Install binary ─────────────────────────────────────────────────────────────
install -m 755 /tmp/zeropath-auth /usr/local/bin/zeropath-auth

# ── Write environment file ─────────────────────────────────────────────────────
cat > /etc/zeropath/auth.env <<EOF
JWT_SECRET=${JWT_SECRET}
EOF
chmod 600 /etc/zeropath/auth.env
chown zeropath:zeropath /etc/zeropath/auth.env

# ── Systemd service ────────────────────────────────────────────────────────────
cat > /etc/systemd/system/zeropath-auth.service <<EOF
[Unit]
Description=ZeroPath Auth Server
After=network.target

[Service]
Type=simple
User=zeropath
EnvironmentFile=/etc/zeropath/auth.env
ExecStart=/usr/local/bin/zeropath-auth \\
  --db /var/lib/zeropath/auth.db \\
  --port ${AUTH_PORT}
Restart=always
RestartSec=5
LimitNOFILE=65536
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now zeropath-auth

# ── Firewall ────────────────────────────────────────────────────────────────────
ufw --force reset >/dev/null
ufw default deny incoming >/dev/null
ufw default allow outgoing >/dev/null
ufw allow 22/tcp   comment "SSH"
ufw allow "${AUTH_PORT}/tcp" comment "ZeroPath auth API"
ufw --force enable >/dev/null

echo "✓ Auth server ready on :${AUTH_PORT}"
