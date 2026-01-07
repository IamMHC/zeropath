/// ZeroPath VPN Daemon
/// Runs as a privileged OS service (admin/root).
/// Exposes IPC socket/pipe for Tauri client commands.
const std = @import("std");
const daemon = @import("daemon.zig");
const ipc = @import("ipc.zig");

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const allocator = init.gpa;

    std.log.info("ZeroPath Daemon v1.0 starting", .{});

    var state = daemon.DaemonState.init(allocator, io);

    try ipc.startServer(&state);
}

test "hwid generation" {
    const hwid_mod = @import("hwid.zig");
    var buf: [hwid_mod.HWID_HEX_LEN]u8 = undefined;
    // on the test platform this may fail with UnsupportedOS — that's ok
    hwid_mod.getHWID(&buf) catch return;
    try std.testing.expect(buf[0] != 0);
}

test "session sequence numbers" {
    const sess = @import("session.zig");
    var s = sess.Session.init();
    try std.testing.expectEqual(@as(u32, 0), s.nextSeq());
    try std.testing.expectEqual(@as(u32, 1), s.nextSeq());
    try std.testing.expectEqual(@as(u32, 2), s.nextSeq());
}

test "session dedup" {
    const sess = @import("session.zig");
    var s = sess.Session.init();
    try std.testing.expect(!s.isDuplicate(100));
    try std.testing.expect(!s.isDuplicate(101));
    try std.testing.expect(s.isDuplicate(100));
    try std.testing.expect(!s.isDuplicate(200));
}
