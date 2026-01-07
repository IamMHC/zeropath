/// Multipath connection manager.
/// Sends duplicate ZPP DATA packets on all active paths.
/// Measures per-path RTT and adjusts weights.
const std = @import("std");
const proto = @import("protocol.zig");
const sess = @import("session.zig");
const c = std.c;

/// Send a ZPP DATA packet on all active paths simultaneously.
pub fn sendData(session: *sess.Session, ip_packet: []const u8) void {
    const seq = session.nextSeq();
    const ts = proto.timestampMs();

    var header = proto.Header{
        .version       = proto.VERSION,
        .msg_type      = .data,
        .flags         = 0,
        .path_id       = 0,
        .session_token = session.session_token,
        .seq_num       = seq,
        .timestamp_ms  = ts,
        .payload_len   = @intCast(ip_packet.len),
    };

    var buf: [65536 + proto.HEADER_SIZE]u8 = undefined;

    for (session.paths[0..session.path_count], 0..) |path, i| {
        if (!path.active) continue;
        header.path_id = @intCast(i);
        const n = proto.encode(header, ip_packet, &buf);
        const dst_addr = c.sockaddr.in{
            .family = c.AF.INET,
            .port   = std.mem.nativeToBig(u16, path.relay_port),
            .addr   = std.mem.nativeToBig(u32, path.relay_ip),
            .zero   = [_]u8{0} ** 8,
        };
        _ = c.sendto(path.sock, buf[0..n].ptr, n, 0, @ptrCast(&dst_addr), @sizeOf(c.sockaddr.in));
    }
}

/// Send PING on each active path to measure RTT.
pub fn sendPings(session: *sess.Session) void {
    const now_ms = proto.milliTimestamp();

    for (session.paths[0..session.path_count], 0..) |*path, i| {
        if (!path.active) continue;

        var rng = std.Random.DefaultPrng.init(@intCast(now_ms + @as(i64, @intCast(i))));
        const ping_id = rng.random().int(u64);
        path.last_ping_id = ping_id;
        path.last_ping_sent_ms = now_ms;

        var ping_payload: [8]u8 = undefined;
        std.mem.writeInt(u64, &ping_payload, ping_id, .big);

        var buf: [proto.HEADER_SIZE + 8]u8 = undefined;
        const n = proto.encode(.{
            .version       = proto.VERSION,
            .msg_type      = .ping,
            .flags         = 0,
            .path_id       = @intCast(i),
            .session_token = session.session_token,
            .seq_num       = session.nextSeq(),
            .timestamp_ms  = proto.timestampMs(),
            .payload_len   = 8,
        }, &ping_payload, &buf);

        const dst_addr = c.sockaddr.in{
            .family = c.AF.INET,
            .port   = std.mem.nativeToBig(u16, path.relay_port),
            .addr   = std.mem.nativeToBig(u32, path.relay_ip),
            .zero   = [_]u8{0} ** 8,
        };
        _ = c.sendto(path.sock, buf[0..n].ptr, n, 0, @ptrCast(&dst_addr), @sizeOf(c.sockaddr.in));
    }
}

/// Process a PONG response to update path RTT.
pub fn processPong(session: *sess.Session, path_id: u8, payload: []const u8) void {
    if (path_id >= sess.MAX_PATHS) return;
    if (payload.len < 16) return;

    const ping_id    = std.mem.readInt(u64, payload[0..8],   .big);
    const srv_recv_ts = std.mem.readInt(u32, payload[8..12],  .big);
    const srv_send_ts = std.mem.readInt(u32, payload[12..16], .big);

    var path = &session.paths[path_id];
    if (path.last_ping_id != ping_id) return;

    const now_ms = proto.milliTimestamp();
    const diff: i64 = (now_ms - path.last_ping_sent_ms) -
        @as(i64, @intCast(srv_send_ts -% srv_recv_ts));
    const rtt_ms: u16 = if (diff <= 0) 0 else @truncate(@as(u64, @intCast(diff)));

    path.rtt_ms = rtt_ms;
    path.last_pong_recv_ms = now_ms;

    if (rtt_ms > 0) {
        path.weight = 1000.0 / @as(f32, @floatFromInt(rtt_ms));
    }
}

/// Send KEEPALIVE on all paths to prevent NAT expiry.
pub fn sendKeepalives(session: *sess.Session) void {
    for (session.paths[0..session.path_count], 0..) |path, i| {
        if (!path.active) continue;
        var buf: [proto.HEADER_SIZE]u8 = undefined;
        const n = proto.encode(.{
            .version       = proto.VERSION,
            .msg_type      = .keepalive,
            .flags         = 0,
            .path_id       = @intCast(i),
            .session_token = session.session_token,
            .seq_num       = 0,
            .timestamp_ms  = proto.timestampMs(),
            .payload_len   = 0,
        }, &.{}, &buf);
        const dst_addr = c.sockaddr.in{
            .family = c.AF.INET,
            .port   = std.mem.nativeToBig(u16, path.relay_port),
            .addr   = std.mem.nativeToBig(u32, path.relay_ip),
            .zero   = [_]u8{0} ** 8,
        };
        _ = c.sendto(path.sock, buf[0..n].ptr, n, 0, @ptrCast(&dst_addr), @sizeOf(c.sockaddr.in));
    }
}
