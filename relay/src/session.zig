const std = @import("std");
const c = std.c;
const proto = @import("protocol.zig");
const fwd   = @import("forward.zig");

pub const MAX_PATHS: usize = 4;
pub const DEDUP_WORDS: usize = 256;

pub const PlanType = enum { trial, pro };

pub const PathState = struct {
    ip: u32 = 0,
    port: u16 = 0,
    active: bool = false,
    last_rtt_ms: u16 = 0,
    loss_count: u32 = 0,
    send_count: u32 = 0,
    last_ping_id: u64 = 0,
    last_ping_sent_ms: i64 = 0,
};

pub const SessionState = struct {
    user_id: [36]u8 = [_]u8{0} ** 36,
    session_id: [36]u8 = [_]u8{0} ** 36,
    plan_type: PlanType = .trial,
    paths: [MAX_PATHS]PathState = [_]PathState{.{}} ** MAX_PATHS,
    path_count: u8 = 0,
    dedup_bitmap: [DEDUP_WORDS]u64 = [_]u64{0} ** DEDUP_WORDS,
    seq_counter: u32 = 0,
    last_seen_ms: i64 = 0,
    connected_at_ms: i64 = 0,
    bytes_forwarded: u64 = 0,

    pub fn isDuplicate(self: *SessionState, seq: u32) bool {
        const word: usize = (seq / 64) % DEDUP_WORDS;
        const bit: u6 = @truncate(seq % 64);
        const mask: u64 = @as(u64, 1) << bit;
        if (self.dedup_bitmap[word] & mask != 0) return true;
        self.dedup_bitmap[word] |= mask;
        return false;
    }

    pub fn updatePath(self: *SessionState, path_id: u8, ip: u32, port: u16) void {
        if (path_id >= MAX_PATHS) return;
        self.paths[path_id].ip = ip;
        self.paths[path_id].port = port;
        self.paths[path_id].active = true;
    }

    pub fn recordRTT(self: *SessionState, path_id: u8, rtt_ms: u16) void {
        if (path_id >= MAX_PATHS) return;
        self.paths[path_id].last_rtt_ms = rtt_ms;
    }
};

pub const SessionTable = struct {
    const Map = std.AutoHashMap(u64, *SessionState);

    map: Map,
    mutex: std.Io.Mutex = .init,
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator) SessionTable {
        return .{
            .map = Map.init(allocator),
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *SessionTable) void {
        var it = self.map.iterator();
        while (it.next()) |entry| {
            self.allocator.destroy(entry.value_ptr.*);
        }
        self.map.deinit();
    }

    pub fn insert(self: *SessionTable, io: std.Io, token: u64, session: *SessionState) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        try self.map.put(token, session);
    }

    pub fn get(self: *SessionTable, io: std.Io, token: u64) ?*SessionState {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.map.get(token);
    }

    pub fn remove(self: *SessionTable, io: std.Io, token: u64) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.map.fetchRemove(token)) |kv|
            self.allocator.destroy(kv.value);
    }

    pub fn count(self: *SessionTable, io: std.Io) usize {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.map.count();
    }

    pub fn newSession(self: *SessionTable) !*SessionState {
        const s = try self.allocator.create(SessionState);
        s.* = .{};
        return s;
    }

    /// Send an IP packet (from the relay TUN) to all active client sessions
    /// as a ZPP DATA packet. Uses the caller-supplied buffer for encoding.
    pub fn broadcastToClients(
        self: *SessionTable,
        io: std.Io,
        sock: c.fd_t,
        ip_pkt: []const u8,
        zpp_buf: []u8,
    ) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);

        var it = self.map.iterator();
        while (it.next()) |entry| {
            const s = entry.value_ptr.*;
            const token = entry.key_ptr.*;
            s.seq_counter +%= 1;
            const out_n = proto.encode(.{
                .version       = proto.VERSION,
                .msg_type      = .data,
                .flags         = 0,
                .path_id       = 0,
                .session_token = token,
                .seq_num       = s.seq_counter,
                .timestamp_ms  = proto.timestampMs(),
                .payload_len   = @intCast(ip_pkt.len),
            }, ip_pkt, zpp_buf);
            fwd.forwardToClient(sock, s, zpp_buf[0..out_n]);
        }
    }
};

pub const ReverseTable = struct {
    const Key = struct { ip: u32, port: u16 };
    const Map = std.AutoHashMap(Key, u64);

    map: Map,
    mutex: std.Io.Mutex = .init,

    pub fn init(allocator: std.mem.Allocator) ReverseTable {
        return .{ .map = Map.init(allocator) };
    }

    pub fn deinit(self: *ReverseTable) void {
        self.map.deinit();
    }

    pub fn put(self: *ReverseTable, io: std.Io, ip: u32, port: u16, token: u64) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        try self.map.put(.{ .ip = ip, .port = port }, token);
    }

    pub fn get(self: *ReverseTable, io: std.Io, ip: u32, port: u16) ?u64 {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.map.get(.{ .ip = ip, .port = port });
    }
};
