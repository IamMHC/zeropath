/// Linux TUN device for the relay — receives raw IP packets from the kernel
/// after it routes/NATed them, and sends client IP packets in for forwarding.
const std = @import("std");
const c = std.c;

// _IOW('T', 202, int) = 0x400454CA on Linux x86_64
const TUNSETIFF: c_uint = 0x400454CA;
const IFF_TUN:   u16    = 0x0001;
const IFF_NO_PI: u16    = 0x1000; // strip 4-byte protocol info header

const IfReqFlags = extern struct {
    name:  [16]u8 = [_]u8{0} ** 16,
    flags: u16    = 0,
    _pad:  [22]u8 = [_]u8{0} ** 22,
};

pub const RelayTun = struct {
    fd: c.fd_t,

    /// Open or create a TUN interface with the given name (e.g. "zptun0").
    pub fn open(name: []const u8) !RelayTun {
        const rdwr: c.O = @bitCast(@as(u32, 2)); // O_RDWR
        const fd = c.open("/dev/net/tun", rdwr, @as(c.mode_t, 0));
        if (fd < 0) return error.OpenFailed;
        errdefer _ = c.close(fd);

        var ifr = IfReqFlags{};
        const n = @min(name.len, 15);
        @memcpy(ifr.name[0..n], name[0..n]);
        ifr.flags = IFF_TUN | IFF_NO_PI;

        if (c.ioctl(fd, TUNSETIFF, &ifr) < 0) return error.IoctlFailed;
        return RelayTun{ .fd = fd };
    }

    pub fn read(self: RelayTun, buf: []u8) !usize {
        const n = c.read(self.fd, buf.ptr, buf.len);
        if (n <= 0) return error.ReadFailed;
        return @intCast(n);
    }

    pub fn write(self: RelayTun, pkt: []const u8) void {
        _ = c.write(self.fd, pkt.ptr, pkt.len);
    }

    pub fn close(self: RelayTun) void {
        _ = c.close(self.fd);
    }
};
