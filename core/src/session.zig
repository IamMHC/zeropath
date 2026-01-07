/// Client-side ZPP session state.
const std = @import("std");
const c = std.c;

pub const MAX_PATHS = 4;

pub const PathState = struct {
    sock: c.fd_t = -1,
    relay_ip: u32 = 0,
    relay_port: u16 = 0,
    active: bool = false,
    rtt_ms: u16 = 0,
    loss_pct: f32 = 0.0,
    weight: f32 = 1.0,
    last_ping_id: u64 = 0,
    last_ping_sent_ms: i64 = 0,
    last_pong_recv_ms: i64 = 0,
};

pub const VpnState = enum { idle, connecting, tunneling, disconnecting };

pub const Session = struct {
    state: VpnState = .idle,
    session_token: u64 = 0,
    seq_counter: std.atomic.Value(u32),
    dedup_bitmap: [256]u64 = [_]u64{0} ** 256,
    paths: [MAX_PATHS]PathState = [_]PathState{.{}} ** MAX_PATHS,
    path_count: u8 = 0,
    server_ip: [16]u8 = [_]u8{0} ** 16,
    server_port: u16 = 0,
    tunnel_mode: enum { full, app } = .full,
    connected_at_ms: i64 = 0,

    pub fn init() Session {
        return .{
            .seq_counter = std.atomic.Value(u32).init(0),
        };
    }

    pub fn nextSeq(self: *Session) u32 {
        return self.seq_counter.fetchAdd(1, .monotonic);
    }

    pub fn isDuplicate(self: *Session, seq: u32) bool {
        const word: usize = (seq / 64) % 256;
        const bit: u6 = @truncate(seq % 64);
        const mask: u64 = @as(u64, 1) << bit;
        if (self.dedup_bitmap[word] & mask != 0) return true;
        self.dedup_bitmap[word] |= mask;
        return false;
    }
};
