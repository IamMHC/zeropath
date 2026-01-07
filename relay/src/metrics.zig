const std = @import("std");
const session = @import("session.zig");

pub const Metrics = struct {
    active_conns: std.atomic.Value(u32),
    total_forwarded: std.atomic.Value(u64),
    bytes_in: std.atomic.Value(u64),
    bytes_out: std.atomic.Value(u64),

    pub fn init() Metrics {
        return .{
            .active_conns    = std.atomic.Value(u32).init(0),
            .total_forwarded = std.atomic.Value(u64).init(0),
            .bytes_in        = std.atomic.Value(u64).init(0),
            .bytes_out       = std.atomic.Value(u64).init(0),
        };
    }

    pub fn connUp(self: *Metrics) void {
        _ = self.active_conns.fetchAdd(1, .monotonic);
    }

    pub fn connDown(self: *Metrics) void {
        _ = self.active_conns.fetchSub(1, .monotonic);
    }

    pub fn addForwarded(self: *Metrics, bytes: u64) void {
        _ = self.total_forwarded.fetchAdd(1, .monotonic);
        _ = self.bytes_out.fetchAdd(bytes, .monotonic);
    }

    pub fn addReceived(self: *Metrics, bytes: u64) void {
        _ = self.bytes_in.fetchAdd(bytes, .monotonic);
    }
};

pub const Reporter = struct {
    metrics: *Metrics,
    sessions: *session.SessionTable,
    auth_url: []const u8,
    relay_id: []const u8,
    relay_secret: []const u8,
    interval_s: u32,
    allocator: std.mem.Allocator,
    io: std.Io,

    pub fn run(self: *Reporter) void {
        while (true) {
            const ts = std.c.timespec{
                .sec  = @as(std.c.time_t, self.interval_s),
                .nsec = 0,
            };
            _ = std.c.nanosleep(&ts, null);
            self.report() catch |err| {
                std.log.warn("metrics report failed: {}", .{err});
            };
        }
    }

    fn report(self: *Reporter) !void {
        const active = self.metrics.active_conns.load(.monotonic);
        const bytes_in = self.metrics.bytes_in.load(.monotonic);
        const bw_mbps = @as(f64, @floatFromInt(bytes_in)) / (1024.0 * 1024.0 * @as(f64, @floatFromInt(self.interval_s)));

        const body = try std.fmt.allocPrint(self.allocator,
            \\{{"relay_id":"{s}","avg_latency_ms":0,"packet_loss_pct":0.0,"active_connections":{d},"bandwidth_mbps":{d:.2},"cpu_pct":0.0}}
        , .{ self.relay_id, active, bw_mbps });
        defer self.allocator.free(body);

        const url_str = try std.fmt.allocPrint(self.allocator, "{s}/internal/metrics", .{self.auth_url});
        defer self.allocator.free(url_str);

        var client = std.http.Client{ .allocator = self.allocator, .io = self.io };
        defer client.deinit();

        _ = try client.fetch(.{
            .location = .{ .url = url_str },
            .method = .POST,
            .payload = body,
            .extra_headers = &.{
                .{ .name = "Content-Type", .value = "application/json" },
                .{ .name = "X-Relay-Id", .value = self.relay_id },
                .{ .name = "X-Relay-Secret", .value = self.relay_secret },
            },
        });

        _ = self.metrics.bytes_in.swap(0, .monotonic);
    }
};
