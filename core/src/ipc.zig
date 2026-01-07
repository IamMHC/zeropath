/// IPC server: listens on named pipe (Windows) or Unix socket (macOS/Linux).
/// Protocol: newline-delimited JSON commands/responses.
const std = @import("std");
const builtin = @import("builtin");
const daemon = @import("daemon.zig");
const c = std.c;

pub const IPC_SOCKET_PATH = "/tmp/zeropath.sock";
pub const IPC_PIPE_NAME   = "\\\\.\\pipe\\zeropath-daemon";

// Manual sockaddr_un definition (std.c.sockaddr.un may not exist in Zig 0.16)
const SockaddrUn = switch (builtin.os.tag) {
    .macos => extern struct {
        len:    u8,
        family: u8,
        path:   [104]u8,
    },
    else => extern struct {
        family: u16,
        path:   [108]u8,
    },
};

pub fn startServer(state: *daemon.DaemonState) !void {
    switch (builtin.os.tag) {
        .windows => try startWindowsPipe(state),
        else     => try startUnixSocket(state),
    }
}

fn startUnixSocket(state: *daemon.DaemonState) !void {
    _ = c.unlink(IPC_SOCKET_PATH);

    const sock = c.socket(c.AF.UNIX, c.SOCK.STREAM, 0);
    if (sock < 0) return error.SocketFailed;
    defer _ = c.close(sock);

    var addr: SockaddrUn = std.mem.zeroes(SockaddrUn);
    if (comptime builtin.os.tag == .macos) {
        addr.len    = @sizeOf(SockaddrUn);
        addr.family = 1; // AF_UNIX
    } else {
        addr.family = 1; // AF_UNIX
    }
    const path_len = @min(IPC_SOCKET_PATH.len, addr.path.len - 1);
    @memcpy(addr.path[0..path_len], IPC_SOCKET_PATH[0..path_len]);

    if (c.bind(sock, @ptrCast(&addr), @sizeOf(SockaddrUn)) < 0) {
        std.log.err("IPC bind failed: errno={d}", .{c._errno().*});
        return error.BindFailed;
    }
    // Allow any local user (Tauri app) to connect even when daemon runs as root.
    _ = c.chmod(IPC_SOCKET_PATH, 0o777);
    if (c.listen(sock, 10) < 0) return error.ListenFailed;

    std.log.info("IPC listening on {s}", .{IPC_SOCKET_PATH});

    while (true) {
        const conn_fd = c.accept(sock, null, null);
        if (conn_fd < 0) {
            std.log.warn("IPC accept: errno={d}", .{c._errno().*});
            continue;
        }
        const thread = std.Thread.spawn(.{}, handleConnection, .{ conn_fd, state }) catch {
            _ = c.close(conn_fd);
            continue;
        };
        thread.detach();
    }
}

fn startWindowsPipe(_: *daemon.DaemonState) !void {
    std.log.info("IPC named pipe: {s}", .{IPC_PIPE_NAME});
    return error.NotImplementedOnWindows;
}

fn handleConnection(fd: c.fd_t, state: *daemon.DaemonState) void {
    defer _ = c.close(fd);

    var line_buf: [4096]u8 = undefined;
    while (true) {
        const line = readLine(fd, &line_buf) orelse return;
        if (line.len == 0) continue;

        const resp = handleCommand(line, state);
        _ = c.write(fd, resp.ptr, resp.len);
        _ = c.write(fd, "\n", 1);
    }
}

fn readLine(fd: c.fd_t, buf: []u8) ?[]const u8 {
    var pos: usize = 0;
    while (pos < buf.len) {
        var ch: u8 = 0;
        const n = c.read(fd, @ptrCast(&ch), 1);
        if (n <= 0) return null;
        if (ch == '\n') return buf[0..pos];
        buf[pos] = ch;
        pos += 1;
    }
    return buf[0..pos];
}

fn handleCommand(line: []const u8, state: *daemon.DaemonState) []const u8 {
    if (std.mem.indexOf(u8, line, "\"GET_HWID\"") != null) {
        return state.handleGetHWID();
    } else if (std.mem.indexOf(u8, line, "\"CONNECT\"") != null) {
        return state.handleConnect(line);
    } else if (std.mem.indexOf(u8, line, "\"DISCONNECT\"") != null) {
        return state.handleDisconnect();
    } else if (std.mem.indexOf(u8, line, "\"GET_STATUS\"") != null) {
        return state.handleGetStatus();
    } else if (std.mem.indexOf(u8, line, "\"SET_MODE\"") != null) {
        return state.handleSetMode(line);
    } else if (std.mem.indexOf(u8, line, "\"SET_APPS\"") != null) {
        return state.handleSetApps(line);
    }
    return "{\"error\":\"UNKNOWN_COMMAND\"}";
}
