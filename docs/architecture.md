# ZeroPath — System Architecture

## Component Overview

```
┌─────────────────────────────────────────────────────────┐
│                   USER'S MACHINE                         │
│                                                          │
│  ┌──────────────┐   IPC (pipe/socket)  ┌─────────────┐ │
│  │ Tauri Client │◄────────────────────►│ vpn-daemon  │ │
│  │ (React + Rust│                      │ (Zig, root) │ │
│  │  normal user)│                      │             │ │
│  └──────┬───────┘                      └──────┬──────┘ │
│         │ HTTPS                               │ UDP     │
│         │                               ZPP packets     │
└─────────┼───────────────────────────────────┼───────────┘
          │                                    │
          ▼                                    ▼
┌─────────────────┐              ┌──────────────────────┐
│   Auth Server   │◄─────────────│    Relay Node (Zig)  │
│ Go + Chi +      │ /internal/   │    UDP :7777         │
│ SQLite          │ verify-session│   multipath dedup    │
│                 │ /internal/   │   session table      │
│ REST API        │ metrics      │   forward to game    │
│ JWT + HWID      │              │   servers            │
└─────────────────┘              └──────────────────────┘
                                          │ UDP
                                          ▼
                                 ┌────────────────┐
                                 │  Game Servers  │
                                 │ (Riot, Valve,  │
                                 │  Blizzard...)  │
                                 └────────────────┘
```

## Data Flow: Connection Setup

```
1. App launch
   Client ──IPC──► Daemon: GET_HWID
   Daemon ──────► Client: {hwid: "sha256..."}

2. Login
   Client ──HTTPS──► Auth: POST /auth/login {email, password, hwid}
   Auth validates HWID (trial) + bcrypt password
   Auth kicks any existing session (single-session enforcement)
   Auth ──────────► Client: {access_token, refresh_token}

3. Connect
   Client ──HTTPS──► Auth: POST /session/connect {server_id, hwid}
   Auth creates single-use relay_token (5min TTL)
   Auth ──────────► Client: {relay_token, server_ip, port}

4. Tunnel establishment
   Client ──IPC──► Daemon: CONNECT {server_ip, port, relay_token}
   Daemon opens N UDP sockets (multipath paths)
   Daemon ──ZPP HANDSHAKE (on each path)──► Relay
   Relay ──HTTPS──► Auth: POST /internal/verify-session {relay_token, hwid, relay_id}
   Auth validates, marks token used
   Auth ────────────────────────────────► Relay: {valid: true, user_id, plan_type}
   Relay ──ZPP HANDSHAKE_ACK──► Daemon
   Daemon creates TUN device + sets up routes
   Daemon ──IPC──► Client: {ok, session_id}

5. Tunnel active
   Game traffic ──► TUN device ──► Daemon encapsulates in ZPP ──► all N paths ──► Relay
   Relay deduplicates (seq_num), forwards raw IP to game server
   Game response ──► Relay ──► best path back to Daemon ──► TUN ──► game app

6. Re-validation (every 60s)
   Relay ──HTTPS──► Auth: POST /internal/heartbeat {session_id}
   If session kicked/expired: Auth returns {valid: false}
   Relay ──ZPP DISCONNECT──► Daemon
   Daemon tears down TUN + routes
   Daemon ──IPC──► Client: session ended
```

## Component Responsibilities

### Auth Server (Go)
- User account management (register, login, roles)
- JWT issuance and verification
- HWID binding for trial accounts
- Single-session enforcement (JWT jti revocation)
- Subscription plan management
- Discount codes + affiliate system
- Game listing + relay server registry
- Relay metrics aggregation
- Internal API for relay nodes

### Relay Node (Zig)
- UDP server (SO_REUSEPORT, 1 thread per core)
- ZPP packet parsing
- Session table (concurrent hashmap)
- Token verification via auth server HTTP call
- Multipath deduplication (ring buffer per session)
- Packet forwarding (client ↔ game server)
- Path quality monitoring (RTT, loss)
- Metrics reporting to auth server

### VPN Daemon / Core (Zig)
- IPC server (named pipe / Unix socket)
- HWID collection (OS-specific)
- TUN device management (WinTUN / utun / /dev/net/tun)
- Routing table manipulation
- ZPP protocol implementation (client side)
- Multipath connection management
- Per-app routing (WFP / NetworkExtension)
- State machine: IDLE → CONNECTING → TUNNELING → DISCONNECTING

### Tauri Client
- Login / registration UI
- Server selection (with live ping)
- Game selector → auto-recommend server
- Real-time metrics display
- Subscription + affiliate pages
- Admin pages (if role=admin)
- IPC bridge to vpn-daemon
- HTTP client for auth server

## Security Boundaries

```
Internet
   │
   ▼
Auth Server ── TLS/HTTPS only ── external
   │
   │ internal HTTP (same datacenter, no TLS required)
   ▼
Relay Nodes ── authenticate with secret_key header
   │
   │ ZPP (unencrypted UDP — by design)
   ▼
vpn-daemon ── local IPC only (no network exposure)
   │
   │ in-process
   ▼
Tauri Client
```

**Trust model:**
- Relay nodes trust auth server's `/internal/verify-session` response
- Auth server authenticates relay nodes via `X-Relay-Secret` header (per-relay secret stored in DB)
- vpn-daemon trusts only local IPC (no remote commands accepted)
- Clients cannot bypass relay auth — relay_token is single-use and verified server-side

## Multipath Detail

```
Client UDP socket 0 (port 50001) ──path 0──┐
Client UDP socket 1 (port 50002) ──path 1──┼──► Relay :7777
Client UDP socket 2 (port 50003) ──path 2──┘

For each outgoing game packet:
  seq_num++
  for each path:
    send ZPP{path_id=i, seq=seq_num, payload=ip_packet}

At relay:
  recv packet → check session.dedup_bitmap[seq_num % 8192]
  if seen: drop (duplicate)
  if new:  mark seen, forward ip_packet to game server

Path weighting (dynamic):
  path_weight[i] = 1.0 / rtt_ms[i]    // proportional to speed
  paths with loss > 5% get weight *= 0.1
  re-evaluate every PONG response
```
