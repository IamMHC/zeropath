#!/usr/bin/env bash
# ZeroPath — One-click Linode deployment
# Usage: bash deploy/deploy.sh [all|auth|relays]
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/.." && pwd)"
STATE="$DIR/state.env"

# ── Colors ─────────────────────────────────────────────────────────────────────
cyan='\033[36m'; green='\033[32m'; yellow='\033[33m'; red='\033[31m'; bold='\033[1m'; reset='\033[0m'
step() { printf "${cyan}→${reset} %s\n" "$*" >&2; }
ok()   { printf "${green}✓${reset} %s\n" "$*" >&2; }
warn() { printf "${yellow}!${reset} %s\n" "$*" >&2; }
die()  { printf "${red}✗${reset} %s\n" "$*" >&2; exit 1; }

# ── Load config ────────────────────────────────────────────────────────────────
[[ -f "$DIR/config.env" ]] || die "Missing deploy/config.env — copy deploy/config.env.example and fill it in"
# shellcheck source=/dev/null
source "$DIR/config.env"
touch "$STATE"
source "$STATE"

# ── Validate required vars ─────────────────────────────────────────────────────
[[ -n "${LINODE_TOKEN:-}" ]] || die "LINODE_TOKEN not set in config.env"
[[ -n "${SSH_PUBKEY:-}"   ]] || die "SSH_PUBKEY not set in config.env"
[[ -n "${ROOT_PASS:-}"    ]] || die "ROOT_PASS not set in config.env"
[[ -n "${ADMIN_EMAIL:-}"  ]] || die "ADMIN_EMAIL not set in config.env"
[[ -n "${ADMIN_PASS:-}"   ]] || die "ADMIN_PASS not set in config.env"

export LINODE_CLI_TOKEN="$LINODE_TOKEN"

# ── Check required tools ───────────────────────────────────────────────────────
check_tools() {
  local missing=()
  for t in linode-cli jq ssh scp curl; do
    command -v "$t" &>/dev/null || missing+=("$t")
  done
  if (( ${#missing[@]} > 0 )); then
    die "Missing tools: ${missing[*]}\n  Install: pip3 install linode-cli  (and brew/apt install jq curl)"
  fi
  ok "Tools OK"
}

# ── Auto-generate secrets ──────────────────────────────────────────────────────
gen_secret() { openssl rand -hex 32; }

ensure_secrets() {
  local changed=false

  if [[ -z "${JWT_SECRET:-}" ]]; then
    JWT_SECRET=$(gen_secret)
    echo "JWT_SECRET=$JWT_SECRET" >> "$DIR/config.env"
    changed=true
  fi

  read -ra REGION_ARR <<< "$REGIONS"
  for region in "${REGION_ARR[@]}"; do
    local var="RELAY_SECRET_${region//-/_}"
    if [[ -z "${!var:-}" ]]; then
      local s; s=$(gen_secret)
      echo "${var}=${s}" >> "$DIR/config.env"
      eval "export ${var}=${s}"
      changed=true
    fi
  done

  $changed && ok "Generated missing secrets → deploy/config.env"
  # Reload so new values are visible
  source "$DIR/config.env"
}

# ── Cross-compile Linux binaries ───────────────────────────────────────────────
build_linux() {
  step "Cross-compiling for Linux x86_64..."
  mkdir -p "$ROOT/bin/linux"

  # Go auth server — zero-dependency static binary
  step "  auth server (Go)..."
  cd "$ROOT/auth-server"
  GOOS=linux GOARCH=amd64 CGO_ENABLED=0 \
    go build -ldflags="-s -w" -o "$ROOT/bin/linux/zeropath-auth" ./cmd/server
  ok "  bin/linux/zeropath-auth"

  # Zig relay — cross-compile to musl for a fully static binary
  step "  relay node (Zig)..."
  cd "$ROOT/relay"
  zig build -Dtarget=x86_64-linux-musl -Doptimize=ReleaseFast
  cp "$ROOT/relay/zig-out/bin/zeropath-relay" "$ROOT/bin/linux/zeropath-relay"
  ok "  bin/linux/zeropath-relay"
}

# ── Linode helpers ─────────────────────────────────────────────────────────────
linode_create() {
  local label=$1 region=$2 type=$3
  step "Creating Linode: $label ($type) in $region..."

  local out
  out=$(linode-cli linodes create \
    --type    "$type" \
    --region  "$region" \
    --image   linode/debian12 \
    --label   "$label" \
    --root_pass "$ROOT_PASS" \
    --authorized_keys "$SSH_PUBKEY" \
    --json --no-headers 2>/dev/null)

  # Return "id:ip"
  echo "$(echo "$out" | jq -r '.[0].id'):$(echo "$out" | jq -r '.[0].ipv4[0]')"
}

wait_for_ssh() {
  local ip=$1 label=$2
  step "Waiting for SSH on $label ($ip)..."
  local n=0
  until ssh -o ConnectTimeout=5 \
            -o StrictHostKeyChecking=no \
            -o BatchMode=yes \
            -o LogLevel=ERROR \
            root@"$ip" true 2>/dev/null; do
    n=$((n+1)); (( n > 72 )) && die "SSH timeout for $ip after 6 minutes"
    sleep 5
  done
  ok "$label: SSH ready"
}

run_ssh() {
  local ip=$1; shift
  ssh -o StrictHostKeyChecking=no -o LogLevel=ERROR root@"$ip" "$@"
}

upload() {
  local src=$1 ip=$2 dst=$3
  scp -q -o StrictHostKeyChecking=no -o LogLevel=ERROR "$src" "root@$ip:$dst"
}

# ── Deploy auth server ─────────────────────────────────────────────────────────
deploy_auth() {
  if [[ -n "${AUTH_IP:-}" ]]; then
    warn "Auth server already deployed at $AUTH_IP (delete deploy/state.env to redeploy)"
    return 0
  fi

  local auth_linode_region; auth_linode_region=$(map_region "${AUTH_REGION:-us-east}")
  local pair
  pair=$(linode_create "zeropath-auth" "$auth_linode_region" "${AUTH_TYPE:-g6-nanode-1}")
  AUTH_ID="${pair%%:*}"
  AUTH_IP="${pair##*:}"

  # Persist immediately so it's available even if later steps fail
  { echo "AUTH_ID=$AUTH_ID"; echo "AUTH_IP=$AUTH_IP"; } >> "$STATE"

  wait_for_ssh "$AUTH_IP" "auth-server"

  step "Uploading to $AUTH_IP..."
  upload "$ROOT/bin/linux/zeropath-auth"      "$AUTH_IP" /tmp/zeropath-auth
  upload "$DIR/scripts/setup-auth.sh"         "$AUTH_IP" /tmp/setup-auth.sh

  step "Configuring auth server..."
  run_ssh "$AUTH_IP" env \
    JWT_SECRET="$JWT_SECRET" \
    AUTH_PORT="${AUTH_PORT:-8080}" \
    bash /tmp/setup-auth.sh

  ok "Auth server: http://$AUTH_IP:${AUTH_PORT:-8080}"
}

# ── Create admin user ──────────────────────────────────────────────────────────
setup_admin() {
  local base="http://${AUTH_IP}:${AUTH_PORT:-8080}"

  step "Waiting for auth server to respond..."
  local n=0
  until curl -sf "$base/health" >/dev/null; do
    n=$((n+1)); (( n > 30 )) && die "Auth server not responding at $base"
    sleep 3
  done

  step "Creating admin user ($ADMIN_EMAIL)..."

  # Register (ignore error if already exists)
  curl -sf -X POST "$base/auth/register" \
    -H "Content-Type: application/json" \
    -d "{\"email\":\"${ADMIN_EMAIL}\",\"password\":\"${ADMIN_PASS}\"}" \
    >/dev/null 2>&1 || true

  # Promote to admin directly in SQLite
  echo "UPDATE users SET role='admin' WHERE email='${ADMIN_EMAIL}';" | \
    ssh -o StrictHostKeyChecking=no -o LogLevel=ERROR root@"$AUTH_IP" \
    "sqlite3 /var/lib/zeropath/auth.db"

  ok "Admin: $ADMIN_EMAIL"
}

# ── Get admin JWT ──────────────────────────────────────────────────────────────
get_admin_token() {
  curl -s -X POST "http://${AUTH_IP}:${AUTH_PORT:-8080}/auth/login" \
    -H "Content-Type: application/json" \
    -d "{\"email\":\"${ADMIN_EMAIL}\",\"password\":\"${ADMIN_PASS}\",\"hwid\":\"deploy\"}" \
    2>/dev/null | jq -r '.access_token // empty' 2>/dev/null || echo ""
}

# ── Deploy a relay node ────────────────────────────────────────────────────────
deploy_relay() {
  local region=$1
  local slug="${region//-/_}"
  local ip_var="RELAY_IP_${slug}"
  local secret_var="RELAY_SECRET_${slug}"
  local relay_secret="${!secret_var:-}"

  [[ -z "$relay_secret" ]] && die "Missing $secret_var — run ensure_secrets first"

  if [[ -n "${!ip_var:-}" ]]; then
    warn "Relay $region already deployed at ${!ip_var} — skipping"
    return 0
  fi

  local linode_region; linode_region=$(map_region "$region")
  local pair; pair=$(linode_create "zeropath-relay-${region}" "$linode_region" "${RELAY_TYPE:-g6-nanode-1}")
  local relay_id_num="${pair%%:*}"
  local relay_ip="${pair##*:}"

  { echo "${ip_var}=${relay_ip}"; echo "RELAY_ID_${slug}=${relay_id_num}"; } >> "$STATE"

  wait_for_ssh "$relay_ip" "relay-$region"

  step "Uploading relay binary for $region..."
  upload "$ROOT/bin/linux/zeropath-relay" "$relay_ip" /tmp/zeropath-relay
  upload "$DIR/scripts/setup-relay.sh"    "$relay_ip" /tmp/setup-relay.sh

  step "Configuring relay-$region..."
  run_ssh "$relay_ip" env \
    RELAY_ID="relay-${region}" \
    RELAY_SECRET="$relay_secret" \
    AUTH_URL="http://${AUTH_IP}:${AUTH_PORT:-8080}" \
    LISTEN_PORT="${RELAY_PORT:-7777}" \
    bash /tmp/setup-relay.sh

  ok "Relay $region: $relay_ip:${RELAY_PORT:-7777} (UDP)"

  register_relay "relay-${region}" "$relay_ip" "$region" "$relay_secret"
}

register_relay() {
  local relay_id=$1 relay_ip=$2 region=$3 secret=$4

  step "Registering relay-$region with auth server..."

  local token; token=$(get_admin_token)
  [[ -z "$token" || "$token" == "null" ]] && { warn "Could not get admin token — register $region manually"; return 0; }

  curl -sf -X POST "http://${AUTH_IP}:${AUTH_PORT:-8080}/admin/servers" \
    -H "Authorization: Bearer $token" \
    -H "Content-Type: application/json" \
    -d "$(jq -n \
      --arg name    "ZeroPath $(region_city "$region")" \
      --arg ip      "$relay_ip" \
      --argjson port "${RELAY_PORT:-7777}" \
      --arg region  "$region" \
      --arg city    "$(region_city "$region")" \
      --arg country "$(region_country "$region")" \
      --arg secret  "$secret" \
      '{name:$name,ip:$ip,port:$port,region:$region,city:$city,country:$country,secret_key:$secret}')" \
    >/dev/null

  ok "Relay $region registered"
}

# ── Region metadata ────────────────────────────────────────────────────────────
map_region() {
  case "$1" in
    us-east) echo "us-east"      ;;
    us-west) echo "us-west"      ;;
    eu-west) echo "eu-central"   ;;
    ap-sg)   echo "ap-south"     ;;
    ap-jp)   echo "ap-northeast" ;;
    sa-br)   echo "br-gru"       ;;
    *)       echo "$1"           ;;
  esac
}
region_city() {
  case "$1" in
    us-east) echo "New York"    ;;
    us-west) echo "Los Angeles" ;;
    eu-west) echo "Frankfurt"   ;;
    ap-sg)   echo "Singapore"   ;;
    ap-jp)   echo "Tokyo"       ;;
    sa-br)   echo "Sao Paulo"   ;;
    *)       echo "$1"          ;;
  esac
}
region_country() {
  case "$1" in
    us-east|us-west) echo "US" ;;
    eu-west)         echo "DE" ;;
    ap-sg)           echo "SG" ;;
    ap-jp)           echo "JP" ;;
    sa-br)           echo "BR" ;;
    *)               echo "??" ;;
  esac
}

# ── Summary ────────────────────────────────────────────────────────────────────
print_summary() {
  source "$STATE"
  echo ""
  printf "${bold}%s${reset}\n" "  ╔══════════════════════════════════════════════════╗"
  printf "${bold}%s${reset}\n" "  ║  ZeroPath Deployment Complete                  ║"
  printf "${bold}%s${reset}\n" "  ╠══════════════════════════════════════════════════╣"
  [[ -n "${AUTH_IP:-}" ]] && \
  printf "${bold}  ║${reset}  Auth Server   http://%-26s${bold}║${reset}\n" "${AUTH_IP}:${AUTH_PORT:-8080}"
  read -ra REGION_ARR <<< "$REGIONS"
  for region in "${REGION_ARR[@]}"; do
    local slug="${region//-/_}"
    local ip_var="RELAY_IP_${slug}"
    [[ -n "${!ip_var:-}" ]] && \
    printf "${bold}  ║${reset}  Relay %-8s UDP %-27s${bold}║${reset}\n" \
      "$region" "${!ip_var}:${RELAY_PORT:-7777}"
  done
  printf "${bold}%s${reset}\n" "  ╚══════════════════════════════════════════════════╝"
  echo ""
  echo "  Admin: $ADMIN_EMAIL"
  echo "  State saved: deploy/state.env"
  echo "  Linode dashboard: https://cloud.linode.com/linodes"
  echo ""
}

# ── Main ───────────────────────────────────────────────────────────────────────
main() {
  local target="${1:-all}"
  shift || true

  echo ""
  printf "${bold}  ZeroPath — Linode Deploy${reset}  (target: ${cyan}%s${reset})\n" "$target"
  echo ""

  check_tools
  ensure_secrets

  case "$target" in
    auth)
      build_linux
      deploy_auth
      setup_admin
      ;;
    relays)
      [[ -n "${AUTH_IP:-}" ]] || die "AUTH_IP not set. Deploy auth first: make deploy-auth"
      build_linux
      read -ra REGION_ARR <<< "$REGIONS"
      for region in "${REGION_ARR[@]}"; do deploy_relay "$region"; done
      ;;
    all)
      build_linux
      deploy_auth
      setup_admin
      read -ra REGION_ARR <<< "$REGIONS"
      for region in "${REGION_ARR[@]}"; do
        deploy_relay "$region" &
      done
      wait
      ;;
    relay)
      local region="${1:-}"
      [[ -z "$region" ]] && die "Usage: deploy.sh relay <region>  (e.g. ap-sg)"
      [[ -n "${AUTH_IP:-}" ]] || die "AUTH_IP not set. Deploy auth first: make deploy-auth"
      build_linux
      deploy_relay "$region"
      ;;
    *)
      die "Unknown target '$target'. Use: all | auth | relays | relay <region>"
      ;;
  esac

  print_summary
}

main "$@"
