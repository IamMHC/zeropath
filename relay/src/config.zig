const std = @import("std");

pub const Config = struct {
    relay_id: []const u8,
    auth_server_url: []const u8,
    relay_secret: []const u8,
    listen_port: u16 = 7777,
    fallback_port: u16 = 443,
    worker_threads: u8 = 0,
    max_sessions: u32 = 10000,
    heartbeat_interval_s: u32 = 60,
    metrics_interval_s: u32 = 10,
    session_timeout_s: u32 = 120,

    pub fn load(io: std.Io, allocator: std.mem.Allocator, path: []const u8) !Config {
        const contents = try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, std.Io.Limit.limited(64 * 1024));
        defer allocator.free(contents);

        const parsed = try std.json.parseFromSlice(Config, allocator, contents, .{
            .ignore_unknown_fields = true,
        });
        defer parsed.deinit();

        // deep copy strings since parsed will be freed
        var cfg = parsed.value;
        cfg.relay_id = try allocator.dupe(u8, parsed.value.relay_id);
        cfg.auth_server_url = try allocator.dupe(u8, parsed.value.auth_server_url);
        cfg.relay_secret = try allocator.dupe(u8, parsed.value.relay_secret);
        return cfg;
    }
};
