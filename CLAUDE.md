# ZeroPath — Gaming VPN (ExitLag-level)

## What this is
ZeroPath is a commercial gaming route optimizer / VPN. Like ExitLag: unencrypted UDP tunneling with multipath routing for minimum latency. NOT a privacy VPN — performance is the goal.

## Stack
| Component | Tech | Location |
|-----------|------|----------|
| Auth Server | Go + Chi + SQLite | `auth-server/` |
| Relay Nodes | Zig | `relay/` |
| VPN Daemon (client-side) | Zig (privileged OS service) | `core/` |
| Desktop Client | Tauri (Rust + React/TS) | `client/` |
| Protocol | ZPP — custom UDP, NO encryption | `docs/protocol.md` |

## Architecture in one paragraph
The Tauri **client** shows the UI and talks to the **vpn-daemon** (Zig, runs as admin service) via IPC (named pipe on Windows, Unix socket on macOS). The daemon handles the TUN device and ZPP protocol. To connect, the client authenticates with the **auth server** (Go/Chi/SQLite) and gets a short-lived relay_token. The daemon sends this token in a ZPP HANDSHAKE to the **relay node** (Zig UDP server). The relay verifies the token with the auth server before allowing any traffic. Every 60s the relay re-validates the session — if the user was kicked/logged out, the relay disconnects them. Zero users can bypass auth.

## No encryption — by design
ZPP carries raw IP packets with NO encryption. This removes ~3-5ms of crypto overhead. Users understand this: ZeroPath is a route optimizer, not a privacy tool.

## Key design decisions
- **Daemon/client split**: TUN devices require admin privileges. Daemon runs as OS service, Tauri runs as normal user. They talk via IPC.
- **Multipath**: Client opens 1-4 UDP paths to relay simultaneously. Duplicate packets sent on all paths. First arrival wins, others dropped (sequence number dedup). Provides automatic failover and redundancy.
- **HWID**: SHA-256(motherboard_uuid + cpu_serial + disk_serial). Trial accounts: HWID locked to first device. Paid: unlimited devices.
- **Single session (trial)**: New login kicks existing session via JWT jti revocation. Relay heartbeat detects this and disconnects old client.
- **relay_token**: Short-lived (5 min, single-use) token used to authenticate at relay. Prevents token replay attacks.

## Auth flow (critical — read before touching auth or relay code)
```
login → JWT + refresh_token
  ↓
POST /session/connect → relay_token (5min, single-use)
  ↓
daemon → HANDSHAKE (relay_token + HWID) → relay
  ↓
relay → POST /internal/verify-session → auth server
  ↓
auth server validates → HANDSHAKE_ACK (or HANDSHAKE_REJECT)
  ↓
tunnel active — relay re-validates every 60s
```

## HWID policy
- Trial: HWID bound on first login. Subsequent logins from different HWID → `HWID_MISMATCH` error. Admin can reset via `PUT /admin/users/:id`.
- Paid: HWID not checked. Unlimited devices.

## IPC commands (client ↔ daemon)
```
GET_HWID            → {hwid: string}
CONNECT             ← {server_ip, port, relay_token}   → {ok} | {error}
DISCONNECT          → {ok}
GET_STATUS          → {state, server, uptime_s, paths[{id,rtt_ms,loss_pct}]}
SET_MODE            ← {mode: "full"|"app"}              → {ok}
SET_APPS            ← {apps: [{exe_path}]}              → {ok}
```

## Directory map
```
vpn/
├── CLAUDE.md                    ← you are here
├── docs/
│   ├── architecture.md          ← component diagram + data flows
│   ├── protocol.md              ← ZPP binary spec (exact byte layout)
│   ├── auth-api.md              ← every API endpoint with shapes
│   ├── database.md              ← SQLite schema
│   ├── relay.md                 ← relay node design
│   ├── client.md                ← UI design + theme tokens
│   └── infrastructure.md       ← server regions + deployment
├── auth-server/                 ← Go + Chi + SQLite
├── relay/                       ← Zig relay node
├── core/                        ← Zig vpn-daemon
└── client/                      ← Tauri desktop app
```

## Current phase
**Phase 1** — Foundation
- [x] Monorepo structure created
- [x] CLAUDE.md + docs written
- [ ] Auth server: login/register/JWT/HWID/sessions
- [ ] Relay: UDP server + HANDSHAKE + verify
- [ ] VPN daemon: IPC + HWID + CONNECT stub
- [ ] Tauri: login page + dashboard shell

## ZPP protocol summary
22-byte header: version+type (1B) | flags (1B) | path_id (1B) | reserved (1B) | session_token (8B) | seq_num (4B) | timestamp (4B) | payload_len (2B)
Full spec: `docs/protocol.md`

## Relay regions (Phase 1)
us-east (NY), us-west (LA), eu-west (Frankfurt), ap-sg (Singapore), ap-jp (Tokyo), sa-br (São Paulo)
Providers: Vultr + Hetzner. Port: UDP 7777 (fallback: UDP 443)

## Dependencies
- Auth server: `github.com/go-chi/chi/v5`, `modernc.org/sqlite`, `github.com/golang-jwt/jwt/v5`, `golang.org/x/crypto`
- Relay/Core: Zig stdlib only (no external deps)
- Client: Tauri v2, React 18, TypeScript, Zustand, Recharts
