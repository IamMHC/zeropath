/// ZPP protocol encode/decode — identical to relay/src/protocol.zig.
/// Kept as a separate copy (no symlinks needed since Zig build handles this).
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
    token_invalid        = 0x01,
    token_used           = 0x02,
    hwid_mismatch        = 0x03,
    subscription_expired = 0x04,
    account_banned       = 0x05,
    auth_server_error    = 0x06,
    protocol_version     = 0x07,
};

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
    buf[0] = (@as(u8, h.version) << 4) | @as(u8, @intCast(@intFromEnum(h.msg_type)));
    buf[1] = h.flags;
    buf[2] = h.path_id;
    buf[3] = 0;
    std.mem.writeInt(u64, buf[4..12], h.session_token, .big);
    std.mem.writeInt(u32, buf[12..16], h.seq_num, .big);
    std.mem.writeInt(u32, buf[16..20], h.timestamp_ms, .big);
    std.mem.writeInt(u16, buf[20..22], h.payload_len, .big);
    @memcpy(buf[HEADER_SIZE..HEADER_SIZE + payload.len], payload);
    return HEADER_SIZE + payload.len;
}

pub const DecodeResult = struct { header: Header, payload: []const u8 };
pub const DecodeError = error{ TooShort, InvalidVersion, PayloadTruncated };

pub fn decode(buf: []const u8) DecodeError!DecodeResult {
    if (buf.len < HEADER_SIZE) return error.TooShort;
    const payload_len = std.mem.readInt(u16, buf[20..22], .big);
    if (buf.len < HEADER_SIZE + payload_len) return error.PayloadTruncated;
    return .{
        .header = .{
            .version       = @truncate(buf[0] >> 4),
            .msg_type      = @enumFromInt(buf[0] & 0x0F),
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

pub fn milliTimestamp() i64 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(std.c.CLOCK.REALTIME, &ts);
    return @as(i64, ts.sec) * 1000 + @divTrunc(@as(i64, ts.nsec), 1_000_000);
}

pub fn timestampMs() u32 {
    return @truncate(@as(u64, @intCast(milliTimestamp())));
}
