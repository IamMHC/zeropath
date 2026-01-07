/// Platform-agnostic TUN interface.
const std = @import("std");
const builtin = @import("builtin");

pub const TunDevice = switch (builtin.os.tag) {
    .windows => @import("windows.zig").WinTun,
    .macos   => @import("macos.zig").UTun,
    .linux   => @import("linux.zig").LinuxTun,
    else     => @compileError("unsupported OS for TUN"),
};

pub const TunError = error{
    OpenFailed,
    ConfigFailed,
    ReadFailed,
    WriteFailed,
    NotOpen,
};
