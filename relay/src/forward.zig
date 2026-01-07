const std = @import("std");
const session = @import("session.zig");
const c = std.c;

/// Write a raw IP packet (v4 or v6) from the client directly into the relay's
/// TUN device. The Linux kernel handles routing, NAT (masquerade), and
/// forwarding to the real destination. Works for TCP, UDP, ICMP, etc.
pub fn forwardToGame(
    tun_fd: c.fd_t,
    ip_payload: []const u8,
) void {
    if (tun_fd < 0 or ip_payload.len < 20) return;
    _ = c.write(tun_fd, ip_payload.ptr, ip_payload.len);
}

/// Forward a ZPP packet to all active paths of a session.
pub fn forwardToClient(
    socket: c.fd_t,
    sess: *session.SessionState,
    zpp_packet: []const u8,
) void {
    for (sess.paths[0..sess.path_count]) |path| {
        if (!path.active) continue;
        const addr = c.sockaddr.in{
            .family = c.AF.INET,
            .port   = std.mem.nativeToBig(u16, path.port),
            .addr   = std.mem.nativeToBig(u32, path.ip),
            .zero   = [_]u8{0} ** 8,
        };
        _ = c.sendto(socket, zpp_packet.ptr, zpp_packet.len, 0,
            @ptrCast(&addr), @sizeOf(c.sockaddr.in));
    }
}
