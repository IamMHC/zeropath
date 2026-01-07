/// WinTUN adapter for Windows full-tunnel mode.
/// Uses wintun.dll (bundled with installer).
/// Reference: https://www.wintun.net/
const std = @import("std");

const WINTUN_ADAPTER_NAME = "ZeroPath";
const WINTUN_TUNNEL_TYPE  = "ZeroPath";

pub const WinTun = struct {
    // Type aliases must come before fields in Zig 0.16
    const WintunCreateAdapterFn        = *const fn ([*:0]const u16, [*:0]const u16, ?*const [16]u8) callconv(.C) ?*anyopaque;
    const WintunStartSessionFn         = *const fn (?*anyopaque, u32) callconv(.C) ?*anyopaque;
    const WintunEndSessionFn           = *const fn (?*anyopaque) callconv(.C) void;
    const WintunCloseAdapterFn         = *const fn (?*anyopaque) callconv(.C) void;
    const WintunAllocateSendPacketFn   = *const fn (?*anyopaque, u32) callconv(.C) ?[*]u8;
    const WintunSendPacketFn           = *const fn (?*anyopaque, [*]u8) callconv(.C) void;
    const WintunReceivePacketFn        = *const fn (?*anyopaque, *u32) callconv(.C) ?[*]u8;
    const WintunReleaseReceivePacketFn = *const fn (?*anyopaque, [*]u8) callconv(.C) void;

    // Fields
    dll:                    std.DynLib,
    adapter:                ?*anyopaque,
    session:                ?*anyopaque,
    ring_capacity:          u32,
    create_adapter:         WintunCreateAdapterFn,
    start_session:          WintunStartSessionFn,
    end_session:            WintunEndSessionFn,
    close_adapter:          WintunCloseAdapterFn,
    alloc_send_packet:      WintunAllocateSendPacketFn,
    send_packet:            WintunSendPacketFn,
    receive_packet:         WintunReceivePacketFn,
    release_receive_packet: WintunReleaseReceivePacketFn,

    pub fn open() !WinTun {
        var lib = try std.DynLib.open("wintun.dll");

        var tun = WinTun{
            .dll            = lib,
            .adapter        = null,
            .session        = null,
            .ring_capacity  = 0x400000, // 4MB
            .create_adapter         = undefined,
            .start_session          = undefined,
            .end_session            = undefined,
            .close_adapter          = undefined,
            .alloc_send_packet      = undefined,
            .send_packet            = undefined,
            .receive_packet         = undefined,
            .release_receive_packet = undefined,
        };

        tun.create_adapter         = lib.lookup(WintunCreateAdapterFn,       "WintunCreateAdapter")        orelse return error.OpenFailed;
        tun.start_session          = lib.lookup(WintunStartSessionFn,         "WintunStartSession")         orelse return error.OpenFailed;
        tun.end_session            = lib.lookup(WintunEndSessionFn,           "WintunEndSession")           orelse return error.OpenFailed;
        tun.close_adapter          = lib.lookup(WintunCloseAdapterFn,         "WintunCloseAdapter")         orelse return error.OpenFailed;
        tun.alloc_send_packet      = lib.lookup(WintunAllocateSendPacketFn,   "WintunAllocateSendPacket")   orelse return error.OpenFailed;
        tun.send_packet            = lib.lookup(WintunSendPacketFn,           "WintunSendPacket")           orelse return error.OpenFailed;
        tun.receive_packet         = lib.lookup(WintunReceivePacketFn,        "WintunReceivePacket")        orelse return error.OpenFailed;
        tun.release_receive_packet = lib.lookup(WintunReleaseReceivePacketFn, "WintunReleaseReceivePacket") orelse return error.OpenFailed;

        const name  = std.unicode.utf8ToUtf16LeStringLiteral(WINTUN_ADAPTER_NAME);
        const ttype = std.unicode.utf8ToUtf16LeStringLiteral(WINTUN_TUNNEL_TYPE);
        tun.adapter = tun.create_adapter(name, ttype, null) orelse return error.OpenFailed;

        tun.session = tun.start_session(tun.adapter, tun.ring_capacity) orelse {
            tun.close_adapter(tun.adapter);
            return error.OpenFailed;
        };

        return tun;
    }

    pub fn close(self: *WinTun) void {
        if (self.session) |s| { self.end_session(s);   self.session = null; }
        if (self.adapter) |a| { self.close_adapter(a); self.adapter = null; }
        self.dll.close();
    }

    /// Read an IP packet from the TUN device. Returns slice into packet data.
    pub fn read(self: *WinTun) ?[]u8 {
        var size: u32 = 0;
        const ptr = self.receive_packet(self.session, &size) orelse return null;
        return ptr[0..size];
    }

    /// Release packet buffer after processing.
    pub fn releaseRead(self: *WinTun, ptr: [*]u8) void {
        self.release_receive_packet(self.session, ptr);
    }

    /// Write an IP packet to the TUN device (inject into OS network stack).
    pub fn write(self: *WinTun, packet: []const u8) !void {
        const buf = self.alloc_send_packet(self.session, @intCast(packet.len)) orelse return error.WriteFailed;
        @memcpy(buf[0..packet.len], packet);
        self.send_packet(self.session, buf);
    }
};
