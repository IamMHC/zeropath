/// macOS utun interface using BSD socket + UTUN_CONTROL.
/// Does not require root on newer macOS (uses NetworkExtension entitlement
/// for non-privileged use, but daemon runs as root so direct utun works).
const std = @import("std");
const c = std.c;

const AF_SYSTEM: c_int      = 32;
const SYSPROTO_CONTROL: c_int = 2;
const UTUN_OPT_IFNAME: c_int = 2;
const UTUN_CONTROL_NAME      = "com.apple.net.utun_control";
const MAX_KCTL_NAME           = 96;

const sockaddr_ctl = extern struct {
    sc_len:      u8,
    sc_family:   u8,
    ss_sysaddr:  u16,
    sc_id:       u32,
    sc_unit:     u32,
    sc_reserved: [5]u32,
};

const ctl_info = extern struct {
    ctl_id:   u32,
    ctl_name: [MAX_KCTL_NAME]u8,
};

// 0xc0644e03 reinterpreted as signed 32-bit (ioctl request is c_int in Zig 0.16)
const CTLIOCGINFO: c_int = -1_067_168_253;

pub const UTun = struct {
    fd:   c.fd_t,
    name: [16]u8,

    pub fn open(unit: u32) !UTun {
        const sock = c.socket(AF_SYSTEM, c.SOCK.DGRAM, SYSPROTO_CONTROL);
        if (sock < 0) return error.OpenFailed;
        errdefer _ = c.close(sock);

        var info = ctl_info{ .ctl_id = 0, .ctl_name = [_]u8{0} ** MAX_KCTL_NAME };
        const name_bytes = UTUN_CONTROL_NAME;
        @memcpy(info.ctl_name[0..name_bytes.len], name_bytes);

        if (c.ioctl(sock, CTLIOCGINFO, &info) < 0) return error.OpenFailed;

        var addr = sockaddr_ctl{
            .sc_len      = @sizeOf(sockaddr_ctl),
            .sc_family   = AF_SYSTEM,
            .ss_sysaddr  = 2,
            .sc_id       = info.ctl_id,
            .sc_unit     = unit + 1,
            .sc_reserved = [_]u32{0} ** 5,
        };

        if (c.connect(sock, @ptrCast(&addr), @sizeOf(sockaddr_ctl)) < 0) return error.OpenFailed;

        var tun = UTun{ .fd = sock, .name = [_]u8{0} ** 16 };

        var name_buf: [16]u8 = undefined;
        var name_len: u32 = name_buf.len;
        const getsockopt_result = c.getsockopt(
            sock,
            SYSPROTO_CONTROL,
            UTUN_OPT_IFNAME,
            &name_buf,
            &name_len,
        );
        if (getsockopt_result == 0) {
            @memcpy(tun.name[0..@min(name_len, 16)], name_buf[0..@min(name_len, 16)]);
        }

        std.log.info("utun opened: {s}", .{std.mem.sliceTo(&tun.name, 0)});
        return tun;
    }

    pub fn close(self: *UTun) void {
        _ = c.close(self.fd);
    }

    /// Read an IP packet. utun prepends a 4-byte AF header — strip it.
    pub fn read(self: *UTun, buf: []u8) ![]u8 {
        const n = c.read(self.fd, @ptrCast(buf.ptr), buf.len);
        if (n < 4) return error.ReadFailed;
        return buf[4..@as(usize, @intCast(n))];
    }

    /// Write an IP packet. Prepend 4-byte AF_INET or AF_INET6 header.
    pub fn write(self: *UTun, packet: []const u8) !void {
        var buf: [65536 + 4]u8 = undefined;
        const af: u32 = if (packet.len > 0 and (packet[0] >> 4) == 6)
            std.mem.nativeToBig(u32, 30) // AF_INET6
        else
            std.mem.nativeToBig(u32, 2);  // AF_INET
        std.mem.writeInt(u32, buf[0..4], af, .native);
        @memcpy(buf[4..4 + packet.len], packet);
        const total = 4 + packet.len;
        const written = c.write(self.fd, @ptrCast(buf[0..total].ptr), total);
        if (written < 0) return error.WriteFailed;
    }
};
