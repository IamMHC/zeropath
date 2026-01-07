# ZeroPath — Relay Node Design

## Overview
Each relay node is a Zig UDP server running on Linux (production) or macOS/Windows (dev). It forwards game traffic between clients and game servers. All relay nodes are stateless except for in-memory session tables (no persistence needed — if relay restarts, clients reconnect).

## Source: `relay/src/`

```
main.zig          Entry point, config parsing, startup
server.zig        UDP socket pool, accept loop, dispatch
protocol.zig      ZPP encode/decode (shared spec from docs/protocol.md)
session.zig       Session table, SessionState struct
multipath.zig     Per-session path management, dedup bitmap
forward.zig       Packet forwarding to game servers
metrics.zig       RTT tracking, periodic report to auth server
config.zig        JSON config parsing
```

## Configuration (`/etc/zeropath/relay.json`)
```json
{
  "relay_id": "relay_us_east",
  "auth_server_url": "http://auth.internal:8080",
  "relay_secret": "strong_random_secret_from_db",
  "listen_port": 7777,
  "fallback_port": 443,
  "worker_threads": 0,
  "max_sessions": 10000,
  "heartbeat_interval_s": 60,
  "metrics_interval_s": 10,
  "session_timeout_s": 120
}
```
`worker_threads: 0` means use all CPU cores.

## Architecture

### Threading Model
```
main thread:
  parse config
  init global session table (RwLock-guarded HashMap)
  spawn N worker threads (N = CPU cores)
  spawn metrics thread
  park forever

worker thread i:
  create UDP socket with SO_REUSEPORT (all workers share same port)
  event loop:
    recvfrom() → parse ZPP header → dispatch by msg type
    (all workers can handle any packet — session table is shared)

metrics thread:
  every metrics_interval_s:
    aggregate per-session stats
    POST /internal/metrics to auth server
  every heartbeat_interval_s:
    for each active session:
      POST /internal/heartbeat
      if !valid: send DISCONNECT, remove session
```

### Session Table (session.zig)
```zig
pub const SessionState = struct {
    user_id: [36]u8,                    // UUID string
    plan_type: PlanType,                // .trial | .paid
    paths: [4]PathState,
    path_count: u8,
    dedup_bitmap: [256]u64,             // 16384-bit dedup window
    seq_counter: u32,                   // for outbound packets relay→client
    last_seen_ms: i64,
    connected_at_ms: i64,
    bytes_forwarded: u64,
};

pub const PathState = struct {
    src_addr: std.net.Address,
    last_rtt_ms: u16,
    loss_count: u32,
    send_count: u32,
    last_ping_id: u64,
    last_ping_sent_ms: i64,
};

// Global table: session_token (u64) → SessionState
// Protected by RwLock: readers don't block each other
pub var sessions: std.HashMap(u64, *SessionState, ...);
pub var sessions_lock: std.Thread.RwLock;
```

### Packet Processing Flow (per worker)

```
recvfrom(buf) → [src_addr, packet]
  │
  ├── parse ZPP header (22 bytes)
  │
  ├── type == HANDSHAKE (0x1):
  │     parse relay_token, hwid, path_count from payload
  │     POST /internal/verify-session to auth server (sync HTTP)
  │     if !valid: send HANDSHAKE_REJECT
  │     else:
  │       alloc SessionState
  │       assign session_token (random u64)
  │       register path (src_addr → path_id)
  │       insert into sessions table
  │       send HANDSHAKE_ACK
  │
  ├── type == DATA (0x4):
  │     lookup session by session_token
  │     dedup check (bitmap):
  │       if dup: drop, continue
  │     update last_seen_ms
  │     forward raw payload as UDP to game server IP:port
  │       (IP from inner IP header, port from inner TCP/UDP header)
  │
  ├── type == PING (0x5):
  │     update PathState.last_ping_sent_ms = now
  │     send PONG (echo ping_id + timestamps)
  │
  ├── type == DISCONNECT (0x7):
  │     remove session from table
  │     POST /internal/session-end to auth server (async)
  │
  ├── type == KEEPALIVE (0xA):
  │     update last_seen_ms
  │
  └── unknown: drop
```

### Game Server Response Routing
When a game server sends a response UDP packet back to the relay's IP:
- Relay must know which client to forward it to
- Relay maintains a second table: `(game_server_ip, game_server_port) → session_token`
- This is populated when the relay first forwards a DATA packet for that session
- Response: relay wraps game response in ZPP DATA, sends back on all active paths for that session

### Dedup Algorithm
```zig
fn isDuplicate(session: *SessionState, seq: u32) bool {
    const word = (seq / 64) % 256;
    const bit: u6 = @truncate(seq % 64);
    const mask = @as(u64, 1) << bit;
    if (session.dedup_bitmap[word] & mask != 0) return true;
    session.dedup_bitmap[word] |= mask;
    return false;
}
```

## Packet Forwarding (forward.zig)
```zig
// Extract destination from inner IP header and forward
fn forwardToGameServer(session_token: u64, ip_payload: []const u8) void {
    // parse IP header (min 20 bytes)
    const dst_ip = ip_payload[16..20];  // bytes 16-19 of IPv4 header
    const proto = ip_payload[9];        // byte 9 = protocol
    const ihl = (ip_payload[0] & 0x0F) * 4;
    
    // get destination port from TCP/UDP header
    const dst_port = std.mem.readInt(u16, ip_payload[ihl+2..ihl+4], .big);
    
    // send ip_payload as raw UDP to dst_ip:dst_port
    // (relay uses raw socket or per-destination UDP socket)
    
    // record reverse mapping: (dst_ip, dst_port) → session_token
}
```

## Build (`relay/build.zig`)
```zig
// Target: aarch64-linux-musl (for production VPS)
// Also builds for: x86_64-linux-musl, x86_64-macos, aarch64-macos
// Optimization: ReleaseFast (no safety checks, max speed)
// Single binary, no dependencies
```

## Deployment
Each relay runs as a systemd service:
```ini
[Service]
ExecStart=/usr/local/bin/zeropath-relay
Restart=always
LimitNOFILE=1000000
```

UDP buffer sizes tuned:
```bash
sysctl -w net.core.rmem_max=134217728
sysctl -w net.core.wmem_max=134217728
```
