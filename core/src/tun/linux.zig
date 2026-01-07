/// Linux TUN device via /dev/net/tun + ioctl TUNSETIFF.
const std = @import("std");

const TUNSETIFF: c_ulong = 0x400454ca;
const IFF_TUN: c_short = 0x0001;
const IFF_NO_PI: c_short = 0x1000;

const ifreq = extern struct {
    ifr_name: [16]u8,
    ifr_flags: c_short,
    _pad: [22]u8 = [_]u8{0} ** 22,
};

pub const LinuxTun = struct {
    fd: std.posix.fd_t,

    pub fn open(name: []const u8) !LinuxTun {
        const fd = try std.posix.open("/dev/net/tun", .{ .ACCMODE = .RDWR }, 0);
        errdefer std.posix.close(fd);

        var ifr = ifreq{ .ifr_name = [_]u8{0} ** 16, .ifr_flags = IFF_TUN | IFF_NO_PI };
        const copy_len = @min(name.len, 15);
        @memcpy(ifr.ifr_name[0..copy_len], name[0..copy_len]);

        const result = std.c.ioctl(fd, TUNSETIFF, &ifr);
        if (result < 0) return error.OpenFailed;

        std.log.info("TUN opened: {s}", .{std.mem.sliceTo(&ifr.ifr_name, 0)});
        return .{ .fd = fd };
    }

    pub fn close(self: *LinuxTun) void {
        std.posix.close(self.fd);
    }

    pub fn read(self: *LinuxTun, buf: []u8) ![]u8 {
        const n = try std.posix.read(self.fd, buf);
        return buf[0..n];
    }

    pub fn write(self: *LinuxTun, packet: []const u8) !void {
        _ = try std.posix.write(self.fd, packet);
    }
};
