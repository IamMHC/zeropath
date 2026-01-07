const std = @import("std");

pub const VERSION: u4 = 1;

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
    _,
};

pub const RejectReason = enum(u8) {
    token_invalid       = 0x01,
    token_used          = 0x02,
    hwid_mismatch       = 0x03,
    subscription_expired = 0x04,
    account_banned      = 0x05,
    auth_server_error   = 0x06,
    protocol_version    = 0x07,
};

pub const DisconnectReason = enum(u8) {
    clean               = 0x00,
    kicked              = 0x01,
    subscription_expired = 0x02,
    server_shutdown     = 0x03,
};

/// Fixed 22-byte ZPP header. All multi-byte fields are big-endian.
pub const Header = struct {
    version: u4,
    msg_type: MsgType,
    flags: u8,
    path_id: u8,
    session_token: u64,
    seq_num: u32,
    timestamp_ms: u32,
    payload_len: u16,
};

pub const HEADER_SIZE: usize = 22;

pub fn encode(h: Header, payload: []const u8, buf: []u8) usize {
    const total = HEADER_SIZE + payload.len;
    std.debug.assert(buf.len >= total);

    buf[0] = (@as(u8, h.version) << 4) | @as(u8, @intCast(@intFromEnum(h.msg_type)));
    buf[1] = h.flags;
    buf[2] = h.path_id;
    buf[3] = 0; // reserved
    std.mem.writeInt(u64, buf[4..12], h.session_token, .big);
    std.mem.writeInt(u32, buf[12..16], h.seq_num, .big);
    std.mem.writeInt(u32, buf[16..20], h.timestamp_ms, .big);
    std.mem.writeInt(u16, buf[20..22], h.payload_len, .big);

    @memcpy(buf[HEADER_SIZE..HEADER_SIZE + payload.len], payload);
    return total;
}

pub const DecodeResult = struct {
    header: Header,
    payload: []const u8,
};

pub const DecodeError = error{ TooShort, InvalidVersion, PayloadTruncated };

pub fn decode(buf: []const u8) DecodeError!DecodeResult {
    if (buf.len < HEADER_SIZE) return error.TooShort;

    const ver: u4 = @truncate(buf[0] >> 4);
    const msg_type: MsgType = @enumFromInt(buf[0] & 0x0F);
    const payload_len = std.mem.readInt(u16, buf[20..22], .big);

    if (ver != VERSION) return error.InvalidVersion;
    if (buf.len < HEADER_SIZE + payload_len) return error.PayloadTruncated;

    return .{
        .header = .{
            .version       = ver,
            .msg_type      = msg_type,
            .flags         = buf[1],
            .path_id       = buf[2],
            .session_token = std.mem.readInt(u64, buf[4..12], .big),
            .seq_num       = std.mem.readInt(u32, buf[12..16], .big),
            .timestamp_ms  = std.mem.readInt(u32, buf[16..20], .big),
            .payload_len   = payload_len,
        },
        .payload = buf[HEADER_SIZE..HEADER_SIZE + payload_len],
    };
}

/// Build a HANDSHAKE_ACK payload into buf. Returns bytes written.
pub fn buildHandshakeAck(
    session_token: u64,
    path_id: u8,
    max_paths: u8,
    keepalive_ms: u32,
    buf: []u8,
) usize {
    std.debug.assert(buf.len >= 14);
    std.mem.writeInt(u64, buf[0..8], session_token, .big);
    buf[8] = path_id;
    buf[9] = max_paths;
    std.mem.writeInt(u32, buf[10..14], keepalive_ms, .big);
    return 14;
}

/// Build a HANDSHAKE_REJECT payload. Returns bytes written.
pub fn buildHandshakeReject(reason: RejectReason, msg: []const u8, buf: []u8) usize {
    buf[0] = @intFromEnum(reason);
    const msg_len = @min(msg.len, buf.len - 1);
    @memcpy(buf[1..1 + msg_len], msg[0..msg_len]);
    return 1 + msg_len;
}

/// Build a PONG payload. Returns bytes written.
pub fn buildPong(ping_id: u64, recv_ts: u32, send_ts: u32, buf: []u8) usize {
    std.debug.assert(buf.len >= 16);
    std.mem.writeInt(u64, buf[0..8], ping_id, .big);
    std.mem.writeInt(u32, buf[8..12], recv_ts, .big);
    std.mem.writeInt(u32, buf[12..16], send_ts, .big);
    return 16;
}

/// Parse HANDSHAKE payload. Returns relay_token slice, hwid (32 bytes), path_count.
pub const HandshakePayload = struct {
    relay_token: []const u8,
    hwid: [32]u8,
    path_count: u8,
    client_version: [4]u8,
};

pub fn parseHandshake(payload: []const u8) !HandshakePayload {
    if (payload.len < 2) return error.TooShort;
    const token_len = std.mem.readInt(u16, payload[0..2], .big);
    const min_len = 2 + token_len + 32 + 1 + 4;
    if (payload.len < min_len) return error.TooShort;

    var hp: HandshakePayload = undefined;
    hp.relay_token = payload[2..2 + token_len];
    @memcpy(&hp.hwid, payload[2 + token_len..2 + token_len + 32]);
    hp.path_count = payload[2 + token_len + 32];
    @memcpy(&hp.client_version, payload[2 + token_len + 33..2 + token_len + 37]);
    return hp;
}

pub fn milliTimestamp() i64 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(std.c.CLOCK.REALTIME, &ts);
    return @as(i64, ts.sec) * 1000 + @divTrunc(@as(i64, ts.nsec), 1_000_000);
}

pub fn timestampMs() u32 {
    return @truncate(@as(u64, @intCast(milliTimestamp())));
}
