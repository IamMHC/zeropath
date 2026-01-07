# ZPP — ZeroPath Protocol Specification

Version: 1.0

## Overview
ZPP is a custom UDP-based protocol for gaming traffic forwarding. It provides:
- Session management (auth-gated handshake)
- Multipath support (path_id field, duplicate packet routing)
- Path quality monitoring (PING/PONG with timestamps)
- Sequence-number based deduplication
- Zero encryption (intentional — minimize latency)

## Packet Structure

```
 0                   1                   2                   3
 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|  Ver  | Type  |     Flags     |    Path ID    |   Reserved    |  ← bytes 0-3
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|                    Session Token (64-bit)                      |  ← bytes 4-7
|                                                                |  ← bytes 8-11
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|                   Sequence Number (32-bit)                     |  ← bytes 12-15
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|                    Timestamp (32-bit ms)                       |  ← bytes 16-19
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|            Payload Length (16-bit)            |               |  ← bytes 20-21
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+               |
|                        Payload ...                             |  ← bytes 22+
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
```

**Total fixed header: 22 bytes**

### Field Descriptions

| Field | Bits | Description |
|-------|------|-------------|
| Ver | 4 | Protocol version. Currently `0x1`. |
| Type | 4 | Message type (see table below). |
| Flags | 8 | Bitmask. Bit 0: MORE_PATHS (handshake has more path registrations). |
| Path ID | 8 | Which multipath leg this packet is on (0-3). |
| Reserved | 8 | Must be 0. |
| Session Token | 64 | Opaque token assigned by relay in HANDSHAKE_ACK. Zero in HANDSHAKE. |
| Sequence Number | 32 | Monotonically increasing per-session counter. Used for deduplication. |
| Timestamp | 32 | Sender's clock in milliseconds (mod 2^32). Used for RTT calculation. |
| Payload Length | 16 | Number of bytes in payload. |
| Payload | var | Message-type specific payload. |

### Message Types

| Name | Value | Direction | Description |
|------|-------|-----------|-------------|
| HANDSHAKE | 0x1 | Client → Relay | Initiate session, send relay_token + HWID |
| HANDSHAKE_ACK | 0x2 | Relay → Client | Session accepted, return session token |
| HANDSHAKE_REJECT | 0x3 | Relay → Client | Session rejected, include reason code |
| DATA | 0x4 | Both | Encapsulated raw IP packet |
| PING | 0x5 | Client → Relay | Path RTT probe |
| PONG | 0x6 | Relay → Client | RTT response, echoes timestamp |
| DISCONNECT | 0x7 | Both | Graceful session termination |
| PATH_SWITCH | 0x8 | Relay → Client | Suggest switching primary path |
| METRICS | 0x9 | Relay → Client | Push path quality stats to client |
| KEEPALIVE | 0xA | Both | Prevent NAT mapping expiry (empty payload) |

---

## Message Payloads

### HANDSHAKE (0x1)
Sent on each UDP path simultaneously. Relay registers all paths for the session.

```
Offset  Size  Field
0       2     relay_token_len (uint16 big-endian)
2       N     relay_token (UTF-8 string, N = relay_token_len)
N+2     32    hwid_hash (SHA-256, raw bytes)
N+34    1     path_count (total number of paths client is sending from, 1-4)
N+35    4     client_version (major.minor.patch.build, 1 byte each)
```

### HANDSHAKE_ACK (0x2)
```
Offset  Size  Field
0       8     session_token (assigned by relay, opaque u64)
8       1     assigned_path_id (this path's ID, 0-3)
9       1     max_paths_accepted (relay tells client how many paths it accepted)
10      4     keepalive_interval_ms (how often to send KEEPALIVE)
```

### HANDSHAKE_REJECT (0x3)
```
Offset  Size  Field
0       1     reason_code
1       N     reason_message (UTF-8, rest of payload)
```

Reason codes:
| Code | Meaning |
|------|---------|
| 0x01 | TOKEN_INVALID — relay_token not found or expired |
| 0x02 | TOKEN_USED — relay_token already consumed |
| 0x03 | HWID_MISMATCH — HWID doesn't match token |
| 0x04 | SUBSCRIPTION_EXPIRED — user has no active plan |
| 0x05 | ACCOUNT_BANNED — account is banned |
| 0x06 | AUTH_SERVER_ERROR — relay couldn't reach auth server |
| 0x07 | PROTOCOL_VERSION — client version too old |

### DATA (0x4)
Payload is a raw IPv4 or IPv6 packet, exactly as read from the TUN device. No additional framing.

On receipt at relay: dedup check, then forward raw IP payload to the destination IP in the IP header.
On receipt at client: dedup check, then write raw IP payload to TUN device.

### PING (0x5)
```
Offset  Size  Field
0       8     ping_id (u64, echoed back in PONG)
```

### PONG (0x6)
```
Offset  Size  Field
0       8     ping_id (echoed from PING)
8       4     server_recv_timestamp_ms (relay's clock when it received the PING)
12      4     server_send_timestamp_ms (relay's clock when sending this PONG)
```

RTT = (pong_recv_time - ping_send_time) - (server_send_ts - server_recv_ts)

### DISCONNECT (0x7)
```
Offset  Size  Field
0       1     reason_code (0x00 = clean, 0x01 = kicked, 0x02 = subscription_expired, 0x03 = server_shutdown)
```

### PATH_SWITCH (0x8)
```
Offset  Size  Field
0       1     preferred_path_id (relay suggests this path is best right now)
```

### METRICS (0x9)
```
Offset  Size  Field
0       1     path_count
For each path (12 bytes each):
  0     1     path_id
  1     2     rtt_ms (uint16)
  3     1     loss_pct (0-100, integer percent)
  4     4     bytes_sent (uint32, rolling 1s window)
  8     4     bytes_recv (uint32, rolling 1s window)
```

### KEEPALIVE (0xA)
Empty payload. Sent every `keepalive_interval_ms` (typically 10s) on each path to maintain NAT mappings.

---

## Session Lifecycle

```
Client                              Relay                        Auth Server
  │                                   │                              │
  │──── HANDSHAKE (path 0) ──────────►│                              │
  │──── HANDSHAKE (path 1) ──────────►│                              │
  │──── HANDSHAKE (path 2) ──────────►│                              │
  │                                   │──POST /internal/verify ─────►│
  │                                   │◄─ {valid, user_id, plan} ────│
  │◄─── HANDSHAKE_ACK (path 0) ───────│                              │
  │◄─── HANDSHAKE_ACK (path 1) ───────│                              │
  │◄─── HANDSHAKE_ACK (path 2) ───────│                              │
  │                                   │                              │
  │──── DATA (all paths, same seq) ──►│                              │
  │──── PING (per path) ─────────────►│                              │
  │◄─── PONG ─────────────────────────│                              │
  │◄─── METRICS (every 5s) ───────────│                              │
  │                                   │                              │
  │  [every 60s heartbeat]            │                              │
  │                                   │──POST /internal/heartbeat ──►│
  │                                   │◄─ {valid: false} ────────────│  ← user kicked
  │◄─── DISCONNECT (kicked) ──────────│                              │
```

---

## Multipath Deduplication

The relay maintains a per-session dedup bitmap:
```
session.dedup_bitmap: [256]u64    // 256 * 64 = 16384 bits = 16384 sequence numbers
```

For incoming DATA packet with sequence number S:
```
word_idx = (S / 64) % 256
bit_idx  = S % 64
if bitmap[word_idx] & (1 << bit_idx) != 0:
    drop  // duplicate
else:
    bitmap[word_idx] |= (1 << bit_idx)
    forward packet
```

Window size is 16384 seq numbers. At 1000 pkt/s gaming traffic, this covers ~16s of duplicates. Sufficient for any path delay variance.

---

## Zig Implementation Notes

### Packet encoding (core/src/protocol.zig and relay/src/protocol.zig)
```zig
pub const Header = packed struct {
    ver_type: u8,     // high nibble = version, low nibble = type
    flags: u8,
    path_id: u8,
    reserved: u8,
    session_token: u64,
    seq_num: u32,
    timestamp_ms: u32,
    payload_len: u16,
};

pub fn encode(header: Header, payload: []const u8, buf: []u8) usize {
    // write header fields big-endian into buf[0..22]
    // copy payload into buf[22..]
    // return total length
}

pub fn decode(buf: []const u8) !struct { header: Header, payload: []const u8 } {
    if (buf.len < 22) return error.TooShort;
    // parse header fields from buf[0..22]
    // return slice into buf[22..22+payload_len]
}
```

### Message type constants
```zig
pub const MsgType = enum(u4) {
    handshake        = 0x1,
    handshake_ack    = 0x2,
    handshake_reject = 0x3,
    data             = 0x4,
    ping             = 0x5,
    pong             = 0x6,
    disconnect       = 0x7,
    path_switch      = 0x8,
    metrics          = 0x9,
    keepalive        = 0xA,
};
```

---

## Mobile Compatibility (future)
The protocol is already mobile-ready:
- `path_id` field supports mobile switching between WiFi and cellular as separate paths
- `KEEPALIVE` prevents NAT expiry on mobile networks
- No state in relay beyond session_token + dedup bitmap (relay can be stateless cluster)
- iOS: NetworkExtension PacketTunnelProvider → Zig core via C FFI
- Android: VpnService API → Zig NDK (aarch64-linux target)
