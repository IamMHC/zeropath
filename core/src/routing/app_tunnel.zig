/// App-specific routing: only route selected app processes through TUN.
/// Windows: WFP (Windows Filtering Platform) callouts per process.
/// macOS: NetworkExtension NEAppProxyProvider or per-app routing rules.
const std = @import("std");
const builtin = @import("builtin");

pub const AppFilter = struct {
    exe_paths: []const []const u8,
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator, exe_paths: []const []const u8) !AppFilter {
        const paths = try allocator.dupe([]const u8, exe_paths);
        return .{ .exe_paths = paths, .allocator = allocator };
    }

    pub fn deinit(self: *AppFilter) void {
        self.allocator.free(self.exe_paths);
    }

    pub fn install(self: *AppFilter) !void {
        switch (builtin.os.tag) {
            .windows => try installWFP(self.exe_paths),
            .macos   => try installMacOS(self.exe_paths),
            else     => return error.UnsupportedOS,
        }
    }

    pub fn uninstall(_: *AppFilter) void {
        switch (builtin.os.tag) {
            .windows => uninstallWFP(),
            .macos   => uninstallMacOS(),
            else     => {},
        }
    }
};

// ─── Windows WFP ──────────────────────────────────────────────────────────

fn installWFP(exe_paths: []const []const u8) !void {
    // WFP implementation:
    // 1. FwpmEngineOpen → get engine handle
    // 2. FwpmSubLayerAdd → create sub-layer
    // 3. For each exe: FwpmFilterAdd with FWPM_CONDITION_ALE_APP_ID matching exe path
    //    → action: PERMIT with route mark that sends to TUN adapter
    // 4. Mark matching packets, route marked packets to TUN
    // Full implementation uses Win32 API via Zig C interop
    std.log.info("WFP app filter: installing for {d} apps", .{exe_paths.len});
    for (exe_paths) |path| {
        std.log.info("  + {s}", .{path});
    }
    // stub: full WFP implementation in Phase 3
}

fn uninstallWFP() void {
    // FwpmFilterDeleteById + FwpmSubLayerDeleteByKey + FwpmEngineClose
    std.log.info("WFP app filter: uninstalled", .{});
}

// ─── macOS NetworkExtension ───────────────────────────────────────────────

fn installMacOS(exe_paths: []const []const u8) !void {
    // macOS app-specific routing using NEAppProxyProvider or
    // packet filter (pfctl) rules matching by process name.
    // Requires system extension entitlement (signed app).
    std.log.info("macOS app filter: {d} apps", .{exe_paths.len});
    for (exe_paths) |path| {
        std.log.info("  + {s}", .{path});
    }
    // stub: full implementation via pfctl in Phase 3
}

fn uninstallMacOS() void {
    std.log.info("macOS app filter: uninstalled", .{});
}
