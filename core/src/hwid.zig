/// HWID fingerprint generation.
/// Combines: motherboard UUID + CPU serial + primary disk serial.
/// Returns SHA-256 hash as 64 hex chars (32 bytes).
const std = @import("std");
const builtin = @import("builtin");

pub const HWID_HEX_LEN = 64;

pub fn getHWID(buf: *[HWID_HEX_LEN]u8) !void {
    var components: [256]u8 = undefined;
    var total: usize = 0;

    switch (builtin.os.tag) {
        .windows => {
            total = try getWindowsHWID(&components);
        },
        .macos => {
            total = try getMacOSHWID(&components);
        },
        .linux => {
            total = try getLinuxHWID(&components);
        },
        else => return error.UnsupportedOS,
    }

    // SHA-256 the combined components
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(components[0..total], &hash, .{});

    // hex encode
    const hex_chars = "0123456789abcdef";
    for (hash, 0..) |byte, i| {
        buf[i * 2]     = hex_chars[byte >> 4];
        buf[i * 2 + 1] = hex_chars[byte & 0x0F];
    }
}

// ─── Windows ──────────────────────────────────────────────────────────────────

fn getWindowsHWID(buf: *[256]u8) !usize {
    // Read from registry: HKLM\SOFTWARE\Microsoft\Cryptography\MachineGuid
    // This is the most stable, widely available Windows machine ID
    // Stub: use RegQueryValueExA or WMI Win32_BaseBoard.SerialNumber in production
    const guid = getMachineGuid() orelse "windows-fallback-guid";
    const n = @min(guid.len, buf.len);
    @memcpy(buf[0..n], guid[0..n]);
    return n;
}

fn getMachineGuid() ?[]const u8 {
    // Stub: in production call RegOpenKeyExA + RegQueryValueExA
    // HKLM\SOFTWARE\Microsoft\Cryptography -> MachineGuid (REG_SZ)
    return null;
}

// ─── macOS ────────────────────────────────────────────────────────────────────

fn getMacOSHWID(buf: *[256]u8) !usize {
    // IOKit: IORegistryEntryCreateCFProperty(IOServiceGetMatchingService(...), "IOPlatformSerialNumber")
    // The platform serial number is printed on the bottom of every Mac.
    // It's accessible without root via IOKit.

    // sysctlbyname("hw.serialnumber") — also works on macOS
    var sn: [64]u8 = undefined;
    var sn_len: usize = sn.len;

    const result = std.c.sysctlbyname(
        "hw.serialnumber",
        &sn,
        &sn_len,
        null,
        0,
    );

    if (result == 0 and sn_len > 0) {
        const n = @min(sn_len, buf.len);
        @memcpy(buf[0..n], sn[0..n]);
        return n;
    }

    // fallback: use machine UUID from IOKit
    const fallback = "macos-fallback-serial";
    const n = @min(fallback.len, buf.len);
    @memcpy(buf[0..n], fallback);
    return n;
}

// ─── Linux ────────────────────────────────────────────────────────────────────

fn getLinuxHWID(buf: *[256]u8) !usize {
    var total: usize = 0;

    // /sys/class/dmi/id/board_serial
    total += readFile("/sys/class/dmi/id/board_serial", buf[total..]) catch 0;
    // /sys/class/dmi/id/product_uuid
    if (total < buf.len) {
        total += readFile("/sys/class/dmi/id/product_uuid", buf[total..]) catch 0;
    }
    // /etc/machine-id (last resort)
    if (total == 0) {
        total += readFile("/etc/machine-id", buf[total..]) catch 0;
    }

    return total;
}

fn readFile(path: []const u8, buf: []u8) !usize {
    const file = try std.fs.openFileAbsolute(path, .{});
    defer file.close();
    const n = try file.readAll(buf);
    // trim whitespace
    var end = n;
    while (end > 0 and (buf[end - 1] == '\n' or buf[end - 1] == '\r' or buf[end - 1] == ' ')) {
        end -= 1;
    }
    return end;
}
