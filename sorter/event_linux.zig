//! Linux inotify implementation of `event.Source`.
//!
//! Only the work directory itself is watched.  `sortOnce` only looks at
//! top-level files, so nested directories do not matter.

const std = @import("std");
const linux = std.os.linux;
const event = @import("event.zig");

const Impl = struct {
    fd: std.posix.fd_t,
};

const vtable: event.Source.VTable = .{
    .wait = wait,
    .deinit = deinit,
};

pub fn init(allocator: std.mem.Allocator, work_dir: []const u8) !event.Source {
    const fd_rc = linux.inotify_init1(@intCast(linux.IN.NONBLOCK | linux.IN.CLOEXEC));
    if (linux.errno(fd_rc) != .SUCCESS) return initError(linux.errno(fd_rc));
    const fd: std.posix.fd_t = @intCast(fd_rc);
    errdefer _ = linux.close(fd);

    const path_z = try allocator.allocSentinel(u8, work_dir.len, 0);
    defer allocator.free(path_z);
    @memcpy(path_z, work_dir);

    const mask: u32 = linux.IN.CLOSE_WRITE |
        linux.IN.MOVED_TO |
        linux.IN.DELETE_SELF |
        linux.IN.MOVE_SELF |
        linux.IN.ONLYDIR;
    const wd_rc = linux.inotify_add_watch(fd, path_z.ptr, mask);
    if (linux.errno(wd_rc) != .SUCCESS) return initError(linux.errno(wd_rc));

    const self = try allocator.create(Impl);
    self.* = .{ .fd = fd };
    return .{ .ptr = self, .vtable = &vtable };
}

fn initError(err: linux.E) anyerror {
    return switch (err) {
        .ACCES, .PERM => error.AccessDenied,
        .NOENT => error.FileNotFound,
        .NOTDIR => error.NotDir,
        .NOMEM, .NFILE, .MFILE => error.SystemResources,
        .NOSPC => error.WatchLimitReached,
        else => error.WatchInitFailed,
    };
}

fn wait(ptr: *anyopaque, timeout_ns: i96) anyerror!?event.Event {
    const self: *Impl = @ptrCast(@alignCast(ptr));

    var fds = [_]std.posix.pollfd{.{
        .fd = self.fd,
        .events = std.posix.POLL.IN,
        .revents = 0,
    }};
    const ready = std.posix.poll(&fds, timeoutMillis(timeout_ns)) catch return error.WatchFailed;
    if (ready == 0) return null;

    const revents = fds[0].revents;
    if (revents & (std.posix.POLL.ERR | std.posix.POLL.HUP | std.posix.POLL.NVAL) != 0) {
        return error.WatchInvalid;
    }
    if (revents & std.posix.POLL.IN == 0) return null;

    var buffer: [4096]u8 align(@alignOf(linux.inotify_event)) = undefined;
    const length = std.posix.read(self.fd, &buffer) catch |err| switch (err) {
        error.WouldBlock => return null,
        else => return error.WatchFailed,
    };
    if (length == 0) return error.WatchInvalid;

    var changed = false;
    var offset: usize = 0;
    while (offset + @sizeOf(linux.inotify_event) <= length) {
        const record: *align(@alignOf(linux.inotify_event)) const linux.inotify_event =
            @ptrCast(@alignCast(&buffer[offset]));

        if (record.mask & linux.IN.Q_OVERFLOW != 0) return .overflow;
        if (record.mask & linux.IN.IGNORED != 0) return error.WatchInvalid;
        if (record.mask & (linux.IN.DELETE_SELF | linux.IN.MOVE_SELF) != 0) {
            return error.WatchInvalid;
        }
        if (record.mask & linux.IN.ISDIR == 0 and
            record.mask & (linux.IN.CLOSE_WRITE | linux.IN.MOVED_TO) != 0)
        {
            changed = true;
        }

        const step = @sizeOf(linux.inotify_event) + record.len;
        if (step == 0 or offset + step > length) break;
        offset += step;
    }

    return if (changed) .changed else null;
}

fn deinit(ptr: *anyopaque, allocator: std.mem.Allocator) void {
    const self: *Impl = @ptrCast(@alignCast(ptr));
    _ = linux.close(self.fd);
    allocator.destroy(self);
}

fn timeoutMillis(timeout_ns: i96) i32 {
    if (timeout_ns <= 0) return 0;
    const ms = @divTrunc(timeout_ns + std.time.ns_per_ms - 1, std.time.ns_per_ms);
    return @intCast(@min(ms, std.math.maxInt(i32)));
}
