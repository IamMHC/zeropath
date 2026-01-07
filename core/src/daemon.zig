/// Main daemon state machine and event handlers.
const std = @import("std");
const builtin = @import("builtin");
const proto = @import("protocol.zig");
const sess = @import("session.zig");
const multipath = @import("multipath.zig");
const hwid_mod = @import("hwid.zig");
const tun = @import("tun/tun.zig");
const wintun_mod = @import("tun/windows.zig");
const c = std.c;

pub const DaemonState = struct {
    session:           sess.Session,
    allocator:         std.mem.Allocator,
    io:                std.Io,
    tun_fd:            c.fd_t,          // utun fd on macOS/Linux; -1 when closed / on Windows
    tun_dev_opaque:    ?*anyopaque,     // *wintun_mod.WinTun on Windows; null on POSIX
    tun_name:          [16]u8,           // e.g. "utun5\x00..." or "ZeroPath\x00"
    hwid_cache:        ?[hwid_mod.HWID_HEX_LEN]u8,
    lock:              std.Io.Mutex,
    orig_gateway:      [64]u8,           // default gw before tunnel (for teardown)
    orig_gateway_len:  u8,
    relay_ip_route:    u32,              // relay IP stored for route teardown

    pub fn init(allocator: std.mem.Allocator, io: std.Io) DaemonState {
        return .{
            .session          = sess.Session.init(),
            .allocator        = allocator,
            .io               = io,
            .tun_fd           = -1,
            .tun_dev_opaque   = null,
            .tun_name         = [_]u8{0} ** 16,
            .hwid_cache       = null,
            .lock             = std.Io.Mutex.init,
            .orig_gateway     = [_]u8{0} ** 64,
            .orig_gateway_len = 0,
            .relay_ip_route   = 0,
        };
    }

    // ─── IPC command handlers ──────────────────────────────────────────────

    pub fn handleGetHWID(self: *DaemonState) []const u8 {
        if (self.hwid_cache == null) {
            var buf: [hwid_mod.HWID_HEX_LEN]u8 = undefined;
            hwid_mod.getHWID(&buf) catch {
                return "{\"hwid\":\"error\"}";
            };
            self.hwid_cache = buf;
        }
        var resp_buf: [128]u8 = undefined;
        const resp = std.fmt.bufPrint(&resp_buf, "{{\"hwid\":\"{s}\"}}", .{&self.hwid_cache.?}) catch unreachable;
        return self.allocator.dupe(u8, resp) catch "{\"hwid\":\"oom\"}";
    }

    pub fn handleConnect(self: *DaemonState, cmd_json: []const u8) []const u8 {
        self.lock.lockUncancelable(self.io);
        defer self.lock.unlock(self.io);

        if (self.session.state == .tunneling or self.session.state == .connecting) {
            return "{\"error\":\"ALREADY_CONNECTED\"}";
        }

        const server_ip_str  = extractJsonStr(cmd_json, "server_ip")  orelse return "{\"error\":\"MISSING_SERVER_IP\"}";
        const relay_token_str = extractJsonStr(cmd_json, "relay_token") orelse return "{\"error\":\"MISSING_RELAY_TOKEN\"}";
        const port_str       = extractJsonNum(cmd_json, "port");
        const port: u16      = if (port_str) |p| std.fmt.parseInt(u16, p, 10) catch 7777 else 7777;

        const server_ip = parseIpv4(server_ip_str) catch return "{\"error\":\"INVALID_SERVER_IP\"}";
        const token_copy = self.allocator.dupe(u8, relay_token_str) catch return "{\"error\":\"OOM\"}";

        const ctx = self.allocator.create(ConnectCtx) catch {
            self.allocator.free(token_copy);
            return "{\"error\":\"OOM\"}";
        };
        ctx.* = .{
            .state       = self,
            .server_ip   = server_ip,
            .server_port = port,
            .relay_token = token_copy,
        };

        self.session.state = .connecting;

        const thread = std.Thread.spawn(.{}, connectThread, .{ctx}) catch {
            self.session.state = .idle;
            self.allocator.free(token_copy);
            self.allocator.destroy(ctx);
            return "{\"error\":\"THREAD_SPAWN_FAILED\"}";
        };
        thread.detach();

        return "{\"ok\":true,\"state\":\"connecting\"}";
    }

    pub fn handleDisconnect(self: *DaemonState) []const u8 {
        self.lock.lockUncancelable(self.io);
        defer self.lock.unlock(self.io);

        if (self.session.state != .tunneling and self.session.state != .connecting) {
            return "{\"error\":\"NOT_CONNECTED\"}";
        }

        self.session.state = .disconnecting;
        self.teardownTunnel();
        self.session.state = .idle;
        return "{\"ok\":true}";
    }

    pub fn handleGetStatus(self: *DaemonState) []const u8 {
        var buf: [512]u8 = undefined;
        const state_str: []const u8 = switch (self.session.state) {
            .idle          => "idle",
            .connecting    => "connecting",
            .tunneling     => "tunneling",
            .disconnecting => "disconnecting",
        };

        var paths_json: [256]u8 = undefined;
        var paths_len: usize = 0;
        paths_json[paths_len] = '[';
        paths_len += 1;

        for (self.session.paths[0..self.session.path_count], 0..) |path, i| {
            const p = std.fmt.bufPrint(
                paths_json[paths_len..],
                "{s}{{\"path_id\":{d},\"rtt_ms\":{d},\"loss_pct\":{d:.1}}}",
                .{ if (i > 0) "," else "", i, path.rtt_ms, path.loss_pct },
            ) catch break;
            paths_len += p.len;
        }
        paths_json[paths_len] = ']';
        paths_len += 1;

        const resp = std.fmt.bufPrint(&buf,
            \\{{"state":"{s}","paths":{s}}}
        , .{ state_str, paths_json[0..paths_len] }) catch unreachable;
        return self.allocator.dupe(u8, resp) catch "{}";
    }

    pub fn handleSetMode(self: *DaemonState, cmd_json: []const u8) []const u8 {
        const mode = extractJsonStr(cmd_json, "mode") orelse return "{\"error\":\"MISSING_MODE\"}";
        self.session.tunnel_mode = if (std.mem.eql(u8, mode, "app")) .app else .full;
        return "{\"ok\":true}";
    }

    pub fn handleSetApps(_: *DaemonState, _: []const u8) []const u8 {
        return "{\"ok\":true}";
    }

    // ─── Tunnel teardown ───────────────────────────────────────────────────

    pub fn teardownTunnel(self: *DaemonState) void {
        // Save relay IP before clearing paths (needed for route teardown)
        const relay_ip_saved = if (self.session.path_count > 0) self.session.paths[0].relay_ip else 0;
        const gw_len = self.orig_gateway_len;
        const orig_gw = self.orig_gateway[0..gw_len];

        if (self.session.session_token != 0) {
            for (self.session.paths[0..self.session.path_count]) |path| {
                if (!path.active) continue;
                var buf: [proto.HEADER_SIZE + 1]u8 = undefined;
                const n = proto.encode(.{
                    .version       = proto.VERSION,
                    .msg_type      = .disconnect,
                    .flags         = 0,
                    .path_id       = 0,
                    .session_token = self.session.session_token,
                    .seq_num       = 0,
                    .timestamp_ms  = proto.timestampMs(),
                    .payload_len   = 1,
                }, &[_]u8{0x00}, &buf);
                const dst_addr = c.sockaddr.in{
                    .family = c.AF.INET,
                    .port   = std.mem.nativeToBig(u16, path.relay_port),
                    .addr   = std.mem.nativeToBig(u32, path.relay_ip),
                    .zero   = [_]u8{0} ** 8,
                };
                _ = c.sendto(path.sock, buf[0..n].ptr, n, 0,
                    @ptrCast(&dst_addr), @sizeOf(c.sockaddr.in));
                _ = c.close(path.sock);
            }
        }

        if (comptime builtin.os.tag == .windows) {
            if (self.tun_dev_opaque) |ptr| {
                const wt: *wintun_mod.WinTun = @ptrCast(@alignCast(ptr));
                wt.close();
                self.allocator.destroy(wt);
                self.tun_dev_opaque = null;
            }
        } else {
            if (self.tun_fd >= 0) {
                _ = c.close(self.tun_fd);
                self.tun_fd = -1;
            }
        }

        self.session.session_token = 0;
        self.session.path_count    = 0;
        self.orig_gateway_len      = 0;
        self.relay_ip_route        = 0;

        // Restore routing
        if (relay_ip_saved != 0 and gw_len > 0) {
            var relay_ip_buf: [16]u8 = undefined;
            const relay_ip_str = ipToStr(relay_ip_saved, &relay_ip_buf);
            runTeardownRouting(relay_ip_str, orig_gw, self.allocator, self.io);
        }
    }
};

// ─── Connection context (heap-allocated, freed by connectThread) ────────────

const ConnectCtx = struct {
    state:       *DaemonState,
    server_ip:   u32,
    server_port: u16,
    relay_token: []u8,
};

fn connectThread(ctx: *ConnectCtx) void {
    const allocator = ctx.state.allocator;
    defer {
        allocator.free(ctx.relay_token);
        allocator.destroy(ctx);
    }

    connectInner(ctx) catch |err| {
        std.log.err("connect failed: {}", .{err});
        ctx.state.lock.lockUncancelable(ctx.state.io);
        if (ctx.state.session.state == .connecting) {
            ctx.state.session.state = .idle;
        }
        ctx.state.lock.unlock(ctx.state.io);
    };
}

fn connectInner(ctx: *ConnectCtx) !void {
    const state     = ctx.state;
    const allocator = state.allocator;

    // ── 1. UDP socket ──────────────────────────────────────────────────────
    const sock = c.socket(c.AF.INET, c.SOCK.DGRAM, 0);
    if (sock < 0) return error.SocketFailed;
    var sock_stored = false;
    defer if (!sock_stored) { _ = c.close(sock); };

    // 5s recv timeout for handshake phase
    const tv5 = c.timeval{ .sec = 5, .usec = 0 };
    _ = c.setsockopt(sock, c.SOL.SOCKET, c.SO.RCVTIMEO, &tv5, @sizeOf(c.timeval));

    // ── 2. HANDSHAKE payload ───────────────────────────────────────────────
    var hwid_hex: [hwid_mod.HWID_HEX_LEN]u8 = undefined;
    hwid_mod.getHWID(&hwid_hex) catch @memset(&hwid_hex, '0');
    var hwid_bytes: [32]u8 = undefined;
    _ = std.fmt.hexToBytes(&hwid_bytes, hwid_hex[0..64]) catch @memset(&hwid_bytes, 0);

    const token_len: u16 = @intCast(ctx.relay_token.len);
    const hs_size = 2 + ctx.relay_token.len + 32 + 1 + 4;
    const hs_payload = try allocator.alloc(u8, hs_size);
    defer allocator.free(hs_payload);
    std.mem.writeInt(u16, hs_payload[0..2], token_len, .big);
    @memcpy(hs_payload[2..2 + ctx.relay_token.len], ctx.relay_token);
    @memcpy(hs_payload[2 + ctx.relay_token.len ..][0..32], &hwid_bytes);
    hs_payload[2 + ctx.relay_token.len + 32] = 1; // path_count
    std.mem.writeInt(u32, hs_payload[2 + ctx.relay_token.len + 33 ..][0..4], 0x01000000, .big);

    const hs_buf = try allocator.alloc(u8, proto.HEADER_SIZE + hs_size);
    defer allocator.free(hs_buf);
    const hs_n = proto.encode(.{
        .version       = proto.VERSION,
        .msg_type      = .handshake,
        .flags         = 0,
        .path_id       = 0,
        .session_token = 0,
        .seq_num       = 0,
        .timestamp_ms  = proto.timestampMs(),
        .payload_len   = @intCast(hs_size),
    }, hs_payload, hs_buf);

    const relay_sa = c.sockaddr.in{
        .family = c.AF.INET,
        .port   = std.mem.nativeToBig(u16, ctx.server_port),
        .addr   = std.mem.nativeToBig(u32, ctx.server_ip),
        .zero   = [_]u8{0} ** 8,
    };

    // ── 3. Send HANDSHAKE, await ACK (3 attempts × 5s) ───────────────────
    var session_token: u64 = 0;
    var recv_buf: [2048]u8 = undefined;

    var attempt: u8 = 0;
    while (attempt < 3 and session_token == 0) : (attempt += 1) {
        _ = c.sendto(sock, hs_buf.ptr, hs_n, 0,
            @ptrCast(&relay_sa), @sizeOf(c.sockaddr.in));

        while (true) {
            const n = c.recv(sock, &recv_buf, recv_buf.len, 0);
            if (n < 0) break; // timeout → retry
            const res = proto.decode(recv_buf[0..@intCast(n)]) catch continue;
            switch (res.header.msg_type) {
                .handshake_ack => {
                    if (res.payload.len >= 8)
                        session_token = std.mem.readInt(u64, res.payload[0..8], .big);
                    break;
                },
                .handshake_reject => {
                    std.log.warn("relay rejected handshake", .{});
                    return error.HandshakeRejected;
                },
                else => {},
            }
            if (session_token != 0) break;
        }
    }
    if (session_token == 0) return error.HandshakeTimeout;
    std.log.info("session_token={d}", .{session_token});

    // ── 4. Open TUN (platform-specific) ────────────────────────────────────
    var tun_fd: c.fd_t = -1;
    var tun_dev_ptr: ?*anyopaque = null;
    var tun_name_buf: [16]u8 = [_]u8{0} ** 16;

    if (comptime builtin.os.tag == .windows) {
        const wt = try allocator.create(wintun_mod.WinTun);
        errdefer allocator.destroy(wt);
        wt.* = try wintun_mod.WinTun.open();
        tun_dev_ptr = wt;
        const wname = "ZeroPath";
        @memcpy(tun_name_buf[0..wname.len], wname);
    } else {
        var unit: u32 = 5;
        while (unit < 15) : (unit += 1) {
            if (tun.TunDevice.open(unit)) |td| {
                tun_fd = td.fd;
                @memcpy(&tun_name_buf, &td.name);
                break;
            } else |_| {}
        }
        if (tun_fd < 0) return error.TunOpenFailed;
    }
    var tun_stored = false;
    defer if (!tun_stored) {
        if (comptime builtin.os.tag == .windows) {
            if (tun_dev_ptr) |ptr| {
                const wt: *wintun_mod.WinTun = @ptrCast(@alignCast(ptr));
                wt.close();
                allocator.destroy(wt);
            }
        } else {
            _ = c.close(tun_fd);
        }
    };

    const tun_name_str = std.mem.sliceTo(&tun_name_buf, 0);

    // ── 5. Get original gateway, set up routing via osascript ─────────────
    var gw_buf: [64]u8 = [_]u8{0} ** 64;
    const orig_gw = try getDefaultGateway(allocator, state.io, &gw_buf);

    var relay_ip_str_buf: [16]u8 = undefined;
    const relay_ip_str = ipToStr(ctx.server_ip, &relay_ip_str_buf);

    try runSetupRouting(relay_ip_str, tun_name_str, orig_gw, allocator, state.io);

    // ── 6. Commit session state ────────────────────────────────────────────
    {
        state.lock.lockUncancelable(state.io);
        defer state.lock.unlock(state.io);

        if (state.session.state != .connecting) {
            runTeardownRouting(relay_ip_str, orig_gw, allocator, state.io);
            return; // disconnect called while we were setting up
        }

        state.tun_fd          = tun_fd;
        state.tun_dev_opaque  = tun_dev_ptr;
        @memcpy(&state.tun_name, &tun_name_buf);
        state.session.session_token = session_token;
        state.session.path_count    = 1;
        state.session.paths[0] = .{
            .sock        = sock,
            .relay_ip    = ctx.server_ip,
            .relay_port  = ctx.server_port,
            .active      = true,
        };
        @memcpy(state.orig_gateway[0..orig_gw.len], orig_gw);
        state.orig_gateway_len  = @intCast(orig_gw.len);
        state.relay_ip_route    = ctx.server_ip;
        state.session.connected_at_ms = proto.milliTimestamp();
        state.session.state     = .tunneling;

        tun_stored  = true;
        sock_stored = true;
    }

    // Set 1s recv timeout for the data loop
    const tv1 = c.timeval{ .sec = 1, .usec = 0 };
    _ = c.setsockopt(sock, c.SOL.SOCKET, c.SO.RCVTIMEO, &tv1, @sizeOf(c.timeval));

    // ── 7. TUN→relay thread ────────────────────────────────────────────────
    const tun_thread = std.Thread.spawn(.{}, tunToRelayLoop, .{ state, tun_fd }) catch {
        state.lock.lockUncancelable(state.io);
        state.teardownTunnel();
        state.session.state = .idle;
        state.lock.unlock(state.io);
        return error.ThreadFailed;
    };
    tun_thread.detach();

    // ── 8. Relay→TUN loop (this thread) ────────────────────────────────────
    relayToTunLoop(state, sock, tun_fd);
}

// ─── I/O loops ───────────────────────────────────────────────────────────────

fn tunToRelayLoop(state: *DaemonState, tun_fd: c.fd_t) void {
    if (comptime builtin.os.tag == .windows) {
        // WinTUN ring-buffer polling — no fd, no AF header
        const wt: *wintun_mod.WinTun = @ptrCast(@alignCast(state.tun_dev_opaque.?));
        while (state.session.state == .tunneling) {
            if (wt.read()) |pkt| {
                multipath.sendData(&state.session, pkt);
                wt.releaseRead(pkt.ptr);
            } else {
                std.time.sleep(100_000); // 100 µs — avoid busy-loop
            }
        }
    } else {
        // POSIX poll-based loop (macOS utun / Linux tun)
        var buf: [65540]u8 = undefined;
        while (state.session.state == .tunneling) {
            var fds = [1]c.pollfd{.{
                .fd      = tun_fd,
                .events  = c.POLL.IN,
                .revents = 0,
            }};
            const ready = c.poll(&fds, 1, 500);
            if (ready <= 0) continue;
            if (fds[0].revents & (c.POLL.HUP | c.POLL.ERR) != 0) break;
            if (fds[0].revents & c.POLL.IN == 0) continue;

            const n = c.read(tun_fd, &buf, buf.len);
            if (n < 4) continue; // utun prepends a 4-byte AF header
            multipath.sendData(&state.session, buf[4..@intCast(n)]);
        }
    }
}

fn relayToTunLoop(state: *DaemonState, sock: c.fd_t, tun_fd: c.fd_t) void {
    var buf: [proto.HEADER_SIZE + 65536]u8 = undefined;

    while (state.session.state == .tunneling) {
        const n = c.recv(sock, &buf, buf.len, 0);
        if (n < 0) {
            const err = c._errno().*;
            // EAGAIN(35) = recv timeout, EINTR(4) = signal — both are normal
            if (err == 35 or err == 4) continue;
            break; // socket closed or fatal error
        }
        if (n == 0) break;

        const res = proto.decode(buf[0..@intCast(n)]) catch continue;
        switch (res.header.msg_type) {
            .data => {
                if (state.session.isDuplicate(res.header.seq_num)) continue;
                writeTun(tun_fd, res.payload, state);
            },
            .pong       => multipath.processPong(&state.session, res.header.path_id, res.payload),
            .disconnect => break,
            else        => {},
        }
    }
}

fn writeTun(fd: c.fd_t, ip_pkt: []const u8, state: *DaemonState) void {
    if (ip_pkt.len == 0 or ip_pkt.len > 65535) return;
    if (comptime builtin.os.tag == .windows) {
        const wt: *wintun_mod.WinTun = @ptrCast(@alignCast(state.tun_dev_opaque.?));
        wt.write(ip_pkt) catch {};
    } else {
        var buf: [65540]u8 = undefined;
        // utun requires a 4-byte AF header before the IP packet
        const af: u32 = if ((ip_pkt[0] >> 4) == 6)
            std.mem.nativeToBig(u32, 30)  // AF_INET6 = 30 on macOS
        else
            std.mem.nativeToBig(u32, 2);  // AF_INET  = 2
        std.mem.writeInt(u32, buf[0..4], af, .native);
        @memcpy(buf[4..4 + ip_pkt.len], ip_pkt);
        _ = c.write(fd, @ptrCast(buf[0..4 + ip_pkt.len].ptr), 4 + ip_pkt.len);
        _ = fd; // suppress unused warning on Windows compilation paths
    }
}

// ─── Routing helpers ─────────────────────────────────────────────────────────

fn getDefaultGateway(allocator: std.mem.Allocator, io: std.Io, buf: []u8) ![]const u8 {
    if (comptime builtin.os.tag == .windows) {
        // `route print 0.0.0.0` — find line with destination 0.0.0.0 / mask 0.0.0.0
        const result = try std.process.run(allocator, io, .{
            .argv = &[_][]const u8{ "route", "print", "0.0.0.0" },
        });
        defer { allocator.free(result.stdout); allocator.free(result.stderr); }
        var lines = std.mem.splitScalar(u8, result.stdout, '\n');
        while (lines.next()) |line| {
            // Each line looks like: "       0.0.0.0          0.0.0.0      1.2.3.4   ..."
            var tok = std.mem.tokenizeScalar(u8, line, ' ');
            const dst = tok.next() orelse continue;
            const mask = tok.next() orelse continue;
            const gw  = tok.next() orelse continue;
            if (std.mem.eql(u8, dst, "0.0.0.0") and std.mem.eql(u8, mask, "0.0.0.0")) {
                const trimmed = std.mem.trim(u8, gw, &std.ascii.whitespace);
                if (trimmed.len == 0 or trimmed.len >= buf.len) continue;
                @memcpy(buf[0..trimmed.len], trimmed);
                return buf[0..trimmed.len];
            }
        }
        return error.NoGateway;
    } else {
        const result = try std.process.run(allocator, io, .{
            .argv = &[_][]const u8{ "/sbin/route", "-n", "get", "default" },
        });
        defer { allocator.free(result.stdout); allocator.free(result.stderr); }
        const needle = "gateway: ";
        const pos    = std.mem.indexOf(u8, result.stdout, needle) orelse return error.NoGateway;
        const start  = pos + needle.len;
        var end = start;
        while (end < result.stdout.len) : (end += 1) {
            const ch = result.stdout[end];
            if (ch == '\n' or ch == '\r' or ch == ' ' or ch == '\t') break;
        }
        const gw = result.stdout[start..end];
        if (gw.len == 0 or gw.len >= buf.len) return error.NoGateway;
        @memcpy(buf[0..gw.len], gw);
        return buf[0..gw.len];
    }
}

fn runSetupRouting(relay_ip: []const u8, tun_name: []const u8, orig_gw: []const u8, allocator: std.mem.Allocator, io: std.Io) !void {
    if (comptime builtin.os.tag == .windows) {
        return runSetupRoutingWindows(relay_ip, orig_gw, allocator, io);
    }
    const script = try std.fmt.allocPrint(allocator,
        "#!/bin/sh\nset -e\n" ++
        // Clean up any stale routes from previous connections
        "route delete -host 10.0.0.1 2>/dev/null || true\n" ++
        "route delete -host {s} 2>/dev/null || true\n" ++
        // IPv4 tunnel address + gateway
        "ifconfig {s} 10.0.0.2 10.0.0.1 up\n" ++
        // IPv6 tunnel address (fd00::2 → fd00::1), ignore if interface doesn't support it
        "ifconfig {s} inet6 fd00::2 fd00::1 prefixlen 128 up 2>/dev/null || true\n" ++
        // Protect relay IP from being routed through the tunnel itself
        "route add -host {s} {s}\n" ++
        // Replace IPv4 default route
        "route delete default\n" ++
        "route add default 10.0.0.1\n" ++
        // Override IPv6 default with two /1 routes (more specific than any /0 default).
        // Uses -inet6 flag (macOS syntax) and -interface to avoid needing fd00::1 as a
        // routable gateway address. Errors are ignored if the system has no IPv6.
        "route add -inet6 -net :: -prefixlen 1 -interface {s} 2>/dev/null || true\n" ++
        "route add -inet6 -net 8000:: -prefixlen 1 -interface {s} 2>/dev/null || true\n",
        .{ relay_ip, tun_name, tun_name, relay_ip, orig_gw, tun_name, tun_name },
    );
    defer allocator.free(script);

    try writeScript("/tmp/zp_setup.sh", script);

    // Daemon runs as root (elevated at launch), so run directly.
    const sh_result = try std.process.run(allocator, io, .{
        .argv = &[_][]const u8{ "/bin/sh", "/tmp/zp_setup.sh" },
    });
    defer {
        allocator.free(sh_result.stdout);
        allocator.free(sh_result.stderr);
    }
    const ok = switch (sh_result.term) {
        .exited => |code| code == 0,
        else    => false,
    };
    if (!ok) {
        std.log.err("routing setup failed: {s}", .{sh_result.stderr});
        return error.RoutingSetupFailed;
    }
}

fn runTeardownRouting(relay_ip: []const u8, orig_gw: []const u8, allocator: std.mem.Allocator, io: std.Io) void {
    if (comptime builtin.os.tag == .windows) {
        runTeardownRoutingWindows(relay_ip, orig_gw, allocator, io);
        return;
    }
    const script = std.fmt.allocPrint(allocator,
        "#!/bin/sh\n" ++
        "route delete default 2>/dev/null || true\n" ++
        "route delete -inet6 :: -prefixlen 1 2>/dev/null || true\n" ++
        "route delete -inet6 8000:: -prefixlen 1 2>/dev/null || true\n" ++
        "route delete -host {s} 2>/dev/null || true\n" ++
        "route add default {s}\n",
        .{ relay_ip, orig_gw },
    ) catch return;
    defer allocator.free(script);

    writeScript("/tmp/zp_teardown.sh", script) catch return;

    const result = std.process.run(allocator, io, .{
        .argv = &[_][]const u8{ "/bin/sh", "/tmp/zp_teardown.sh" },
    }) catch return;
    allocator.free(result.stdout);
    allocator.free(result.stderr);
}

fn runSetupRoutingWindows(relay_ip: []const u8, orig_gw: []const u8, allocator: std.mem.Allocator, io: std.Io) !void {
    _ = orig_gw; // saved in state; used in teardown
    const cmds = [_][]const u8{
        // Assign IP to WinTUN adapter (netsh handles the adapter name "ZeroPath")
        try std.fmt.allocPrint(allocator, "netsh interface ip set address \"ZeroPath\" static 10.0.0.2 255.255.255.0 10.0.0.1", .{}),
        // Protect relay IP from being routed through the tunnel
        try std.fmt.allocPrint(allocator, "route add {s} mask 255.255.255.255 {s}", .{ relay_ip, orig_gw }),
        // Override default route via two /1 routes (avoids deleting the real default)
        "route add 0.0.0.0 mask 128.0.0.0 10.0.0.1",
        "route add 128.0.0.0 mask 128.0.0.0 10.0.0.1",
    };
    // Free only the allocPrint strings
    defer allocator.free(cmds[0]);
    defer allocator.free(cmds[1]);

    for (cmds) |cmd| {
        const r = std.process.run(allocator, io, .{
            .argv = &[_][]const u8{ "cmd.exe", "/c", cmd },
        }) catch continue;
        allocator.free(r.stdout);
        allocator.free(r.stderr);
    }
    std.log.info("Windows routing: ZeroPath 10.0.0.2, relay={s} via {s}", .{ relay_ip, orig_gw });
}

fn runTeardownRoutingWindows(relay_ip: []const u8, orig_gw: []const u8, allocator: std.mem.Allocator, io: std.Io) void {
    _ = orig_gw;
    const cmds = [_][]const u8{
        try std.fmt.allocPrint(allocator, "route delete {s}", .{relay_ip}) catch return,
        "route delete 0.0.0.0 mask 128.0.0.0",
        "route delete 128.0.0.0 mask 128.0.0.0",
    };
    defer allocator.free(cmds[0]);
    for (cmds) |cmd| {
        const r = std.process.run(allocator, io, .{
            .argv = &[_][]const u8{ "cmd.exe", "/c", cmd },
        }) catch continue;
        allocator.free(r.stdout);
        allocator.free(r.stderr);
    }
}

fn writeScript(path: []const u8, content: []const u8) !void {
    // O_WRONLY(1)|O_CREAT(0x200)|O_TRUNC(0x400) as c.O packed struct(u32)
    const open_flags: c.O = @bitCast(@as(u32, 1 | 0x200 | 0x400));
    // Null-terminate the path for libc open()
    var path_buf: [256:0]u8 = undefined;
    if (path.len >= path_buf.len) return error.PathTooLong;
    @memcpy(path_buf[0..path.len], path);
    path_buf[path.len] = 0;
    const fd = c.open(&path_buf, open_flags, @as(c_uint, 0o644));
    if (fd < 0) return error.ScriptWriteFailed;
    defer _ = c.close(fd);
    var off: usize = 0;
    while (off < content.len) {
        const n = c.write(fd, @ptrCast(content[off..].ptr), content.len - off);
        if (n <= 0) return error.ScriptWriteFailed;
        off += @intCast(n);
    }
}

// ─── Misc helpers ────────────────────────────────────────────────────────────

fn parseIpv4(s: []const u8) !u32 {
    var ip: u32 = 0;
    var octet: u32 = 0;
    var dots: u8 = 0;
    for (s) |ch| {
        if (ch == '.') {
            if (dots >= 3) return error.InvalidIp;
            ip = (ip << 8) | (octet & 0xFF);
            octet = 0;
            dots += 1;
        } else if (ch >= '0' and ch <= '9') {
            octet = octet * 10 + (ch - '0');
        } else break;
    }
    ip = (ip << 8) | (octet & 0xFF);
    return ip;
}

fn ipToStr(ip: u32, buf: []u8) []const u8 {
    return std.fmt.bufPrint(buf, "{d}.{d}.{d}.{d}", .{
        (ip >> 24) & 0xFF,
        (ip >> 16) & 0xFF,
        (ip >> 8)  & 0xFF,
        ip         & 0xFF,
    }) catch buf[0..0];
}

fn extractJsonStr(json: []const u8, key: []const u8) ?[]const u8 {
    const needle = std.fmt.allocPrint(std.heap.page_allocator, "\"{s}\":", .{key}) catch return null;
    defer std.heap.page_allocator.free(needle);

    const pos = std.mem.indexOf(u8, json, needle) orelse return null;
    var start = pos + needle.len;
    while (start < json.len and json[start] != '"') start += 1;
    start += 1;
    var end = start;
    while (end < json.len and json[end] != '"') end += 1;
    if (start >= end) return null;
    return json[start..end];
}

fn extractJsonNum(json: []const u8, key: []const u8) ?[]const u8 {
    const needle = std.fmt.allocPrint(std.heap.page_allocator, "\"{s}\":", .{key}) catch return null;
    defer std.heap.page_allocator.free(needle);

    const pos = std.mem.indexOf(u8, json, needle) orelse return null;
    var start = pos + needle.len;
    while (start < json.len and (json[start] == ' ' or json[start] == '\t')) start += 1;
    var end = start;
    while (end < json.len and json[end] >= '0' and json[end] <= '9') end += 1;
    if (start >= end) return null;
    return json[start..end];
}
