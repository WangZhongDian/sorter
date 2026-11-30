//! Platform file-system change sources used by the experimental event watcher.
//!
//! Linux uses inotify and Windows uses `ReadDirectoryChangesW`.  Other
//! platforms report `error.UnsupportedPlatform` and the public watcher falls
//! back to polling.

const std = @import("std");
const builtin = @import("builtin");

pub const Event = enum {
    /// Something that can affect a scan happened.
    changed,
    /// The kernel dropped events; a full scan is required.
    overflow,
};

pub const Source = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        wait: *const fn (ptr: *anyopaque, timeout_ns: i96) anyerror!?Event,
        deinit: *const fn (ptr: *anyopaque, allocator: std.mem.Allocator) void,
    };

    pub fn wait(self: *Source, timeout_ns: i96) !?Event {
        return self.vtable.wait(self.ptr, timeout_ns);
    }

    pub fn deinit(self: *Source, allocator: std.mem.Allocator) void {
        self.vtable.deinit(self.ptr, allocator);
        self.* = undefined;
    }
};

pub fn supported() bool {
    return switch (builtin.os.tag) {
        .linux, .windows => true,
        else => false,
    };
}

pub fn init(allocator: std.mem.Allocator, work_dir: []const u8) !Source {
    return switch (builtin.os.tag) {
        .linux => @import("event_linux.zig").init(allocator, work_dir),
        .windows => @import("event_windows.zig").init(allocator, work_dir),
        else => error.UnsupportedPlatform,
    };
}
