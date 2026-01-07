const std = @import("std");
const proto = @import("protocol.zig");
const sess_mod = @import("session.zig");
const fwd = @import("forward.zig");
const metrics_mod = @import("metrics.zig");
const config_mod = @import("config.zig");

const c = std.c;

pub const ServerContext = struct {
    cfg:       *const config_mod.Config,
    sessions:  *sess_mod.SessionTable,
    reverse:   *sess_mod.ReverseTable,
    metrics:   *metrics_mod.Metrics,
    allocator: std.mem.Allocator,
    io:        std.Io,
    tun_fd:    c.fd_t = -1, // relay TUN device — raw IP in/out
    resp_sock: c.fd_t = -1, // dedicated UDP socket for TUN→client replies
};

// ── TUN reader ───────────────────────────────────────────────────────────────

pub const TunReaderCtx = struct {
    tun_fd:    c.fd_t,
    resp_sock: c.fd_t,
    sessions:  *sess_mod.SessionTable,
    io:        std.Io,
};

/// Thread: reads IP packets the kernel routes out of the relay TUN device
/// (responses from the internet after NAT), then broadcasts them as ZPP DATA
/// back to all active client sessions.
pub fn tunReaderThread(ctx: *TunReaderCtx) void {
    var ip_buf:  [65536]u8                        = undefined;
    var zpp_buf: [65536 + proto.HEADER_SIZE]u8    = undefined;

    while (true) {
        const n = c.read(ctx.tun_fd, &ip_buf, ip_buf.len);
        if (n <= 0) {
            var ts = c.timespec{ .sec = 0, .nsec = 1_000_000 };
            _ = c.nanosleep(&ts, null);
            continue;
        }
        const ip_pkt = ip_buf[0..@intCast(n)];

        // Send to every active session (single-user: always one; multi-user:
        // all share 10.0.0.2/fd00::2 tunnel IP so broadcast is correct).
        ctx.sessions.broadcastToClients(ctx.io, ctx.resp_sock, ip_pkt, &zpp_buf);
    }
}

// ── Worker ───────────────────────────────────────────────────────────────────

/// Entry point for each worker thread.
pub fn workerRun(ctx: *ServerContext, port: u16) void {
    const sock = c.socket(c.AF.INET, c.SOCK.DGRAM, 0);
    if (sock < 0) {
        std.log.err("socket: errno={d}", .{c._errno().*});
        return;
    }
    defer _ = c.close(sock);

    const opt: c_int = 1;
    _ = c.setsockopt(sock, c.SOL.SOCKET, c.SO.REUSEPORT, &opt, @sizeOf(c_int));

    var addr: c.sockaddr.in = .{
        .family = c.AF.INET,
        .port   = std.mem.nativeToBig(u16, port),
        .addr   = 0,
        .zero   = [_]u8{0} ** 8,
    };
    if (c.bind(sock, @ptrCast(&addr), @sizeOf(c.sockaddr.in)) < 0) {
        std.log.err("bind :{d}: errno={d}", .{ port, c._errno().* });
        return;
    }

    std.log.info("worker listening on :{d}", .{port});

    var buf: [65536]u8     = undefined;
    var src_addr: c.sockaddr.in = undefined;
    var src_len: c.socklen_t    = @sizeOf(c.sockaddr.in);

    while (true) {
        const n = c.recvfrom(sock, &buf, buf.len, 0, @ptrCast(&src_addr), &src_len);
        if (n < 0) {
            std.log.warn("recvfrom: errno={d}", .{c._errno().*});
            continue;
        }

        ctx.metrics.addReceived(@intCast(n));

        const packet = buf[0..@intCast(n)];
        const result = proto.decode(packet) catch continue;
        const h = result.header;
        const payload = result.payload;

        processPacket(ctx, sock, &src_addr, src_len, h, payload) catch |err| {
            std.log.warn("process packet: {}", .{err});
        };
    }
}

fn processPacket(
    ctx: *ServerContext,
    sock: c.fd_t,
    src_addr: *const c.sockaddr.in,
    src_len: c.socklen_t,
    h: proto.Header,
    payload: []const u8,
) !void {
    const client_ip   = std.mem.bigToNative(u32, src_addr.addr);
    const client_port = std.mem.bigToNative(u16, src_addr.port);

    switch (h.msg_type) {
        .handshake => {
            const hp = proto.parseHandshake(payload) catch {
                sendReject(sock, src_addr, src_len, .token_invalid, "bad handshake");
                return;
            };

            const vr = verifyWithAuthServer(ctx, hp.relay_token, &hp.hwid) catch {
                sendReject(sock, src_addr, src_len, .auth_server_error, "auth server unreachable");
                return;
            };

            if (!vr.valid) {
                const reason: proto.RejectReason = switch (vr.reason) {
                    .token_used           => .token_used,
                    .hwid_mismatch        => .hwid_mismatch,
                    .subscription_expired => .subscription_expired,
                    else                  => .token_invalid,
                };
                sendReject(sock, src_addr, src_len, reason, "rejected");
                return;
            }

            var session_token: u64 = h.session_token;
            const now_ms = proto.milliTimestamp();

            if (session_token == 0 or ctx.sessions.get(ctx.io, session_token) == null) {
                var rng = std.Random.DefaultPrng.init(@intCast(now_ms));
                session_token = rng.random().int(u64);

                const s = try ctx.sessions.newSession();
                s.last_seen_ms    = now_ms;
                s.connected_at_ms = now_ms;
                s.plan_type       = if (std.mem.eql(u8, vr.plan_type, "pro")) .pro else .trial;
                @memcpy(s.user_id[0..@min(36, vr.user_id.len)], vr.user_id[0..@min(36, vr.user_id.len)]);
                s.updatePath(h.path_id, client_ip, client_port);
                s.path_count = hp.path_count;

                try ctx.sessions.insert(ctx.io, session_token, s);
                ctx.metrics.connUp();
                std.log.info("new session token={d} user={s} path={d}", .{
                    session_token, vr.user_id, h.path_id,
                });
            } else {
                const s = ctx.sessions.get(ctx.io, session_token).?;
                s.updatePath(h.path_id, client_ip, client_port);
            }

            var ack_payload: [14]u8 = undefined;
            const ack_len = proto.buildHandshakeAck(session_token, h.path_id, hp.path_count, 10_000, &ack_payload);

            var out: [proto.HEADER_SIZE + 14]u8 = undefined;
            const out_n = proto.encode(.{
                .version       = proto.VERSION,
                .msg_type      = .handshake_ack,
                .flags         = 0,
                .path_id       = h.path_id,
                .session_token = session_token,
                .seq_num       = 0,
                .timestamp_ms  = proto.timestampMs(),
                .payload_len   = @intCast(ack_len),
            }, ack_payload[0..ack_len], &out);

            _ = c.sendto(sock, &out, out_n, 0, @ptrCast(src_addr), src_len);
        },

        .data => {
            const s = ctx.sessions.get(ctx.io, h.session_token) orelse return;
            s.last_seen_ms = proto.milliTimestamp();
            if (s.isDuplicate(h.seq_num)) return;
            ctx.metrics.addForwarded(@intCast(payload.len));
            // Write raw IP packet into the relay TUN; kernel NATs and forwards.
            fwd.forwardToGame(ctx.tun_fd, payload);
        },

        .ping => {
            const s = ctx.sessions.get(ctx.io, h.session_token) orelse return;
            s.last_seen_ms = proto.milliTimestamp();
            if (payload.len < 8) return;
            const ping_id = std.mem.readInt(u64, payload[0..8], .big);
            const recv_ts = proto.timestampMs();

            var pong_payload: [16]u8 = undefined;
            const pong_len = proto.buildPong(ping_id, recv_ts, proto.timestampMs(), &pong_payload);

            var out: [proto.HEADER_SIZE + 16]u8 = undefined;
            const out_n = proto.encode(.{
                .version       = proto.VERSION,
                .msg_type      = .pong,
                .flags         = 0,
                .path_id       = h.path_id,
                .session_token = h.session_token,
                .seq_num       = s.seq_counter,
                .timestamp_ms  = proto.timestampMs(),
                .payload_len   = @intCast(pong_len),
            }, pong_payload[0..pong_len], &out);

            _ = c.sendto(sock, &out, out_n, 0, @ptrCast(src_addr), src_len);
        },

        .disconnect => {
            ctx.sessions.remove(ctx.io, h.session_token);
            ctx.metrics.connDown();
            std.log.info("session disconnected token={d}", .{h.session_token});
        },

        .keepalive => {
            if (ctx.sessions.get(ctx.io, h.session_token)) |s| {
                s.last_seen_ms = proto.milliTimestamp();
                s.updatePath(h.path_id, client_ip, client_port);
            }
        },

        else => {},
    }
}

fn sendReject(
    sock: c.fd_t,
    dst: *const c.sockaddr.in,
    dst_len: c.socklen_t,
    reason: proto.RejectReason,
    msg: []const u8,
) void {
    var reject_payload: [64]u8 = undefined;
    const reject_len = proto.buildHandshakeReject(reason, msg, &reject_payload);

    var out: [proto.HEADER_SIZE + 64]u8 = undefined;
    const out_n = proto.encode(.{
        .version       = proto.VERSION,
        .msg_type      = .handshake_reject,
        .flags         = 0,
        .path_id       = 0,
        .session_token = 0,
        .seq_num       = 0,
        .timestamp_ms  = proto.timestampMs(),
        .payload_len   = @intCast(reject_len),
    }, reject_payload[0..reject_len], &out);

    _ = c.sendto(sock, &out, out_n, 0, @ptrCast(dst), dst_len);
}

const VerifyResult = struct {
    valid:     bool,
    user_id:   []const u8 = "",
    plan_type: []const u8 = "",
    reason:    enum { none, token_invalid, token_used, hwid_mismatch, subscription_expired, auth_error } = .none,
};

fn verifyWithAuthServer(ctx: *ServerContext, relay_token: []const u8, hwid: *const [32]u8) !VerifyResult {
    var arena = std.heap.ArenaAllocator.init(ctx.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const hwid_hex_arr = std.fmt.bytesToHex(hwid.*, .lower);
    const hwid_hex = hwid_hex_arr[0..64];
    const body = try std.fmt.allocPrint(alloc,
        \\{{"relay_token":"{s}","hwid":"{s}","relay_id":"{s}"}}
    , .{ relay_token, hwid_hex, ctx.cfg.relay_id });

    const url_str = try std.fmt.allocPrint(alloc, "{s}/internal/verify-session", .{ctx.cfg.auth_server_url});

    var resp_buf: [4096]u8 = undefined;
    var resp_writer = std.Io.Writer.fixed(&resp_buf);

    var client = std.http.Client{ .allocator = alloc, .io = ctx.io };
    defer client.deinit();

    const result = try client.fetch(.{
        .location       = .{ .url = url_str },
        .method         = .POST,
        .payload        = body,
        .extra_headers  = &.{
            .{ .name = "Content-Type",   .value = "application/json" },
            .{ .name = "X-Relay-Id",     .value = ctx.cfg.relay_id },
            .{ .name = "X-Relay-Secret", .value = ctx.cfg.relay_secret },
        },
        .response_writer = &resp_writer,
    });

    if (result.status != .ok) return VerifyResult{ .valid = false, .reason = .auth_error };

    const resp_body = resp_writer.buffered();

    const parsed = try std.json.parseFromSlice(struct {
        valid:     bool,
        user_id:   ?[]const u8 = null,
        plan_type: ?[]const u8 = null,
        reason:    ?[]const u8 = null,
    }, alloc, resp_body, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();

    if (!parsed.value.valid) return VerifyResult{ .valid = false, .reason = .token_invalid };

    return VerifyResult{
        .valid     = true,
        .user_id   = if (parsed.value.user_id)   |uid| try ctx.allocator.dupe(u8, uid) else "",
        .plan_type = if (parsed.value.plan_type) |pt|  try ctx.allocator.dupe(u8, pt)  else "trial",
    };
}
