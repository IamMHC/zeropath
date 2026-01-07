const std = @import("std");
const c = std.c;
const config_mod = @import("config.zig");
const session_mod = @import("session.zig");
const metrics_mod = @import("metrics.zig");
const server_mod = @import("server.zig");
const tun_mod = @import("tun_relay.zig");

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const allocator = init.gpa;

    // parse args
    var it = try std.process.Args.Iterator.initAllocator(init.minimal.args, allocator);
    defer it.deinit();
    _ = it.skip(); // skip argv[0]

    var config_path: []const u8 = "/etc/zeropath/relay.json";
    while (it.next()) |arg| {
        if (std.mem.eql(u8, arg, "--config") or std.mem.eql(u8, arg, "-c")) {
            config_path = it.next() orelse config_path;
        }
    }

    std.log.info("ZeroPath Relay starting, config: {s}", .{config_path});

    const cfg = config_mod.Config.load(io, allocator, config_path) catch |err| {
        std.log.err("failed to load config {s}: {}", .{ config_path, err });
        return err;
    };

    const n_threads: usize = if (cfg.worker_threads == 0)
        try std.Thread.getCpuCount()
    else
        cfg.worker_threads;

    std.log.info("relay_id={s} port={d} threads={d}", .{ cfg.relay_id, cfg.listen_port, n_threads });

    // shared state
    var sessions = session_mod.SessionTable.init(allocator);
    defer sessions.deinit();

    var reverse = session_mod.ReverseTable.init(allocator);
    defer reverse.deinit();

    var metrics = metrics_mod.Metrics.init();

    // ── TUN device + NAT setup ─────────────────────────────────────────────
    const relay_tun = tun_mod.RelayTun.open("zptun0") catch |err| {
        std.log.err("TUN open failed: {} — is /dev/net/tun available?", .{err});
        return err;
    };
    setupNat(allocator, io) catch |err|
        std.log.warn("NAT setup warning: {}", .{err});

    // Response socket: used by TUN reader to send ZPP DATA back to clients
    const resp_sock = c.socket(c.AF.INET, c.SOCK.DGRAM, 0);
    if (resp_sock < 0) return error.SocketFailed;
    defer _ = c.close(resp_sock);
    {
        const opt: c_int = 1;
        _ = c.setsockopt(resp_sock, c.SOL.SOCKET, c.SO.REUSEPORT, &opt, @sizeOf(c_int));
        var bind_addr: c.sockaddr.in = .{
            .family = c.AF.INET,
            .port   = std.mem.nativeToBig(u16, cfg.listen_port),
            .addr   = 0,
            .zero   = [_]u8{0} ** 8,
        };
        _ = c.bind(resp_sock, @ptrCast(&bind_addr), @sizeOf(c.sockaddr.in));
    }

    var ctx = server_mod.ServerContext{
        .cfg       = &cfg,
        .sessions  = &sessions,
        .reverse   = &reverse,
        .metrics   = &metrics,
        .allocator = allocator,
        .io        = io,
        .tun_fd    = relay_tun.fd,
        .resp_sock = resp_sock,
    };

    // Spawn TUN reader thread
    var tun_reader_ctx = server_mod.TunReaderCtx{
        .tun_fd    = relay_tun.fd,
        .resp_sock = resp_sock,
        .sessions  = &sessions,
        .io        = io,
    };
    const tun_thread = try std.Thread.spawn(.{}, server_mod.tunReaderThread, .{&tun_reader_ctx});
    tun_thread.detach();

    // start metrics reporter
    var reporter = metrics_mod.Reporter{
        .metrics = &metrics,
        .sessions = &sessions,
        .auth_url = cfg.auth_server_url,
        .relay_id = cfg.relay_id,
        .relay_secret = cfg.relay_secret,
        .interval_s = cfg.metrics_interval_s,
        .allocator = allocator,
        .io = io,
    };
    const metrics_thread = try std.Thread.spawn(.{}, metrics_mod.Reporter.run, .{&reporter});
    metrics_thread.detach();

    // spawn N-1 worker threads (main thread is also a worker)
    const workers = try allocator.alloc(std.Thread, n_threads - 1);
    defer allocator.free(workers);

    for (workers) |*w| {
        w.* = try std.Thread.spawn(.{}, server_mod.workerRun, .{ &ctx, cfg.listen_port });
    }

    // main thread is a worker too
    server_mod.workerRun(&ctx, cfg.listen_port);

    for (workers) |w| w.join();
}

/// Configure the relay server as a NAT gateway for the VPN tunnel.
/// Runs once on startup — idempotent (safe to call multiple times).
fn setupNat(allocator: std.mem.Allocator, io: std.Io) !void {
    const cmds = [_][]const u8{
        // Configure TUN interface
        "ip addr flush dev zptun0 2>/dev/null; ip addr add 10.0.0.1/24 dev zptun0; ip link set zptun0 up",
        // IPv6 address on TUN (allows tunneling IPv6 traffic)
        "ip -6 addr add fd00::1/120 dev zptun0 2>/dev/null || true",
        // Enable kernel IP forwarding
        "echo 1 > /proc/sys/net/ipv4/ip_forward",
        "echo 1 > /proc/sys/net/ipv6/conf/all/forwarding 2>/dev/null || true",
        // Allow forwarded traffic through the tunnel (UFW defaults FORWARD to DROP)
        "iptables -C FORWARD -i zptun0 -o eth0 -j ACCEPT 2>/dev/null || iptables -A FORWARD -i zptun0 -o eth0 -j ACCEPT",
        "iptables -C FORWARD -i eth0 -o zptun0 -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || iptables -A FORWARD -i eth0 -o zptun0 -m state --state RELATED,ESTABLISHED -j ACCEPT",
        "ip6tables -C FORWARD -i zptun0 -o eth0 -j ACCEPT 2>/dev/null || ip6tables -A FORWARD -i zptun0 -o eth0 -j ACCEPT 2>/dev/null || true",
        "ip6tables -C FORWARD -i eth0 -o zptun0 -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || ip6tables -A FORWARD -i eth0 -o zptun0 -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || true",
        // IPv4 masquerade: NAT all tunnel traffic to relay's public IP
        "iptables -t nat -D POSTROUTING -s 10.0.0.0/24 ! -o zptun0 -j MASQUERADE 2>/dev/null; iptables -t nat -A POSTROUTING -s 10.0.0.0/24 ! -o zptun0 -j MASQUERADE",
        // IPv6 masquerade
        "ip6tables -t nat -D POSTROUTING -s fd00::/120 ! -o zptun0 -j MASQUERADE 2>/dev/null; ip6tables -t nat -A POSTROUTING -s fd00::/120 ! -o zptun0 -j MASQUERADE 2>/dev/null || true",
    };
    for (cmds) |cmd| {
        const r = std.process.run(allocator, io, .{
            .argv = &[_][]const u8{ "/bin/sh", "-c", cmd },
        }) catch continue;
        allocator.free(r.stdout);
        allocator.free(r.stderr);
    }
    std.log.info("NAT setup complete: zptun0 10.0.0.1/24 + fd00::1/120, masquerade enabled", .{});
}

test "protocol encode/decode roundtrip" {
    const proto = @import("protocol.zig");
    var buf: [1024]u8 = undefined;
    const payload = "hello";
    const h = proto.Header{
        .version = 1,
        .msg_type = .data,
        .flags = 0,
        .path_id = 2,
        .session_token = 0xDEADBEEFCAFEBABE,
        .seq_num = 42,
        .timestamp_ms = 1234567,
        .payload_len = 5,
    };
    const n = proto.encode(h, payload, &buf);
    const result = try proto.decode(buf[0..n]);
    try std.testing.expectEqual(h.session_token, result.header.session_token);
    try std.testing.expectEqual(h.seq_num, result.header.seq_num);
    try std.testing.expectEqualSlices(u8, payload, result.payload);
}

test "session dedup" {
    const session = @import("session.zig");
    var s = session.SessionState{};
    try std.testing.expect(!s.isDuplicate(0));
    try std.testing.expect(!s.isDuplicate(1));
    try std.testing.expect(s.isDuplicate(0));  // duplicate
    try std.testing.expect(s.isDuplicate(1));  // duplicate
    try std.testing.expect(!s.isDuplicate(2));
}
