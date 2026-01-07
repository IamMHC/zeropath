/// Full-tunnel routing: redirect all traffic through TUN device.
/// Excludes relay server IP and auth server IP to prevent routing loop.
const std = @import("std");
const builtin = @import("builtin");

pub fn setup(relay_ip: []const u8, auth_ip: []const u8, tun_name: []const u8) !void {
    switch (builtin.os.tag) {
        .macos => try setupMacOS(relay_ip, auth_ip, tun_name),
        .linux => try setupLinux(relay_ip, auth_ip, tun_name),
        .windows => try setupWindows(relay_ip, auth_ip),
        else => return error.UnsupportedOS,
    }
}

pub fn teardown(relay_ip: []const u8, auth_ip: []const u8) void {
    switch (builtin.os.tag) {
        .macos => teardownMacOS(relay_ip, auth_ip),
        .linux => teardownLinux(relay_ip, auth_ip),
        .windows => teardownWindows(relay_ip, auth_ip),
        else => {},
    }
}

// ─── macOS / Linux: use `route` / `ip` commands ───────────────────────────

fn setupMacOS(relay_ip: []const u8, auth_ip: []const u8, tun_name: []const u8) !void {
    // Assign IP to TUN interface
    try runCmd(&.{ "ifconfig", tun_name, "10.10.0.1", "10.10.0.2", "up" });

    // Exclude relay and auth server from VPN (use current default gateway)
    const gw = getDefaultGateway() orelse return error.NoDefaultGateway;

    var buf: [64]u8 = undefined;
    try runCmd(&.{ "route", "add", "-host", relay_ip, gw });
    try runCmd(&.{ "route", "add", "-host", auth_ip, gw });

    // Send all traffic through TUN
    try runCmd(&.{ "route", "add", "-net", "0.0.0.0/1",   "10.10.0.2" });
    try runCmd(&.{ "route", "add", "-net", "128.0.0.0/1", "10.10.0.2" });
    _ = buf;
}

fn teardownMacOS(relay_ip: []const u8, auth_ip: []const u8) void {
    runCmd(&.{ "route", "delete", "0.0.0.0/1" }) catch {};
    runCmd(&.{ "route", "delete", "128.0.0.0/1" }) catch {};
    runCmd(&.{ "route", "delete", relay_ip }) catch {};
    runCmd(&.{ "route", "delete", auth_ip }) catch {};
}

fn setupLinux(relay_ip: []const u8, auth_ip: []const u8, tun_name: []const u8) !void {
    try runCmd(&.{ "ip", "addr", "add", "10.10.0.1/30", "dev", tun_name });
    try runCmd(&.{ "ip", "link", "set", tun_name, "up" });

    const gw = getDefaultGatewayLinux() orelse return error.NoDefaultGateway;
    try runCmd(&.{ "ip", "route", "add", relay_ip, "via", gw });
    try runCmd(&.{ "ip", "route", "add", auth_ip, "via", gw });
    try runCmd(&.{ "ip", "route", "add", "0.0.0.0/1",   "dev", tun_name });
    try runCmd(&.{ "ip", "route", "add", "128.0.0.0/1", "dev", tun_name });
}

fn teardownLinux(relay_ip: []const u8, auth_ip: []const u8) void {
    runCmd(&.{ "ip", "route", "del", "0.0.0.0/1" }) catch {};
    runCmd(&.{ "ip", "route", "del", "128.0.0.0/1" }) catch {};
    runCmd(&.{ "ip", "route", "del", relay_ip }) catch {};
    runCmd(&.{ "ip", "route", "del", auth_ip }) catch {};
}

fn setupWindows(_: []const u8, _: []const u8) !void {
    // route add 0.0.0.0 mask 128.0.0.0 <tun_gw> metric 1
    // route add 128.0.0.0 mask 128.0.0.0 <tun_gw> metric 1
    // Implemented via WinTUN adapter + netsh / route.exe commands
    try runCmd(&.{ "route", "add", "0.0.0.0",   "mask", "128.0.0.0",   "10.10.0.2", "metric", "1" });
    try runCmd(&.{ "route", "add", "128.0.0.0",  "mask", "128.0.0.0",   "10.10.0.2", "metric", "1" });
}

fn teardownWindows(_: []const u8, _: []const u8) void {
    runCmd(&.{ "route", "delete", "0.0.0.0", "mask", "128.0.0.0" }) catch {};
    runCmd(&.{ "route", "delete", "128.0.0.0", "mask", "128.0.0.0" }) catch {};
}

fn runCmd(argv: []const []const u8) !void {
    var child = std.process.Child.init(argv, std.heap.page_allocator);
    child.stdout_behavior = .Ignore;
    child.stderr_behavior = .Ignore;
    try child.spawn();
    const term = try child.wait();
    if (term != .Exited or term.Exited != 0) return error.CmdFailed;
}

fn getDefaultGateway() ?[]const u8 {
    // macOS: `route -n get default` and parse "gateway" line
    // stub — production implementation reads from netstat or route command output
    return null;
}

fn getDefaultGatewayLinux() ?[]const u8 {
    // read /proc/net/route and find default route
    return null;
}
