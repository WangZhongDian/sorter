//! Windows `ReadDirectoryChangesW` implementation of `event.Source`.
//!
//! Zig's standard library does not expose `ReadDirectoryChangesW` and the
//! `OVERLAPPED` structure, so the small Win32 surface used here is declared
//! locally.

const std = @import("std");
const windows = std.os.windows;
const event = @import("event.zig");

const FILE_LIST_DIRECTORY: u32 = 0x0001;
const FILE_SHARE_READ: u32 = 0x0001;
const FILE_SHARE_WRITE: u32 = 0x0002;
const FILE_SHARE_DELETE: u32 = 0x0004;
const OPEN_EXISTING: u32 = 3;
const FILE_FLAG_BACKUP_SEMANTICS: u32 = 0x02000000;
const FILE_FLAG_OVERLAPPED: u32 = 0x40000000;

const FILE_NOTIFY_CHANGE_FILE_NAME: u32 = 0x00000001;
const FILE_NOTIFY_CHANGE_SIZE: u32 = 0x00000008;
const FILE_NOTIFY_CHANGE_LAST_WRITE: u32 = 0x00000010;
const notify_filter: u32 = FILE_NOTIFY_CHANGE_FILE_NAME |
    FILE_NOTIFY_CHANGE_SIZE |
    FILE_NOTIFY_CHANGE_LAST_WRITE;

const FILE_ACTION_ADDED: u32 = 1;
const FILE_ACTION_REMOVED: u32 = 2;
const FILE_ACTION_MODIFIED: u32 = 3;
const FILE_ACTION_RENAMED_OLD_NAME: u32 = 4;
const FILE_ACTION_RENAMED_NEW_NAME: u32 = 5;

const WAIT_OBJECT_0: u32 = 0;
const WAIT_TIMEOUT: u32 = 258;
const wait_failed: u32 = 0xffffffff;
const infinite: u32 = 0xffffffff;

const OVERLAPPED = extern struct {
    Internal: usize = 0,
    InternalHigh: usize = 0,
    Offset: u32 = 0,
    OffsetHigh: u32 = 0,
    hEvent: ?windows.HANDLE = null,
};

extern "kernel32" fn CreateFileW(
    lpFileName: [*:0]const u16,
    dwDesiredAccess: u32,
    dwShareMode: u32,
    lpSecurityAttributes: ?*anyopaque,
    dwCreationDisposition: u32,
    dwFlagsAndAttributes: u32,
    hTemplateFile: ?windows.HANDLE,
) callconv(.winapi) windows.HANDLE;

extern "kernel32" fn CreateEventW(
    lpEventAttributes: ?*anyopaque,
    bManualReset: windows.BOOL,
    bInitialState: windows.BOOL,
    lpName: ?[*:0]const u16,
) callconv(.winapi) ?windows.HANDLE;

extern "kernel32" fn ReadDirectoryChangesW(
    hDirectory: windows.HANDLE,
    lpBuffer: ?*anyopaque,
    nBufferLength: u32,
    bWatchSubtree: windows.BOOL,
    dwNotifyFilter: u32,
    lpBytesReturned: ?*u32,
    lpOverlapped: ?*OVERLAPPED,
    lpCompletionRoutine: ?*anyopaque,
) callconv(.winapi) windows.BOOL;

extern "kernel32" fn WaitForSingleObject(
    hHandle: windows.HANDLE,
    dwMilliseconds: u32,
) callconv(.winapi) u32;

extern "kernel32" fn GetOverlappedResult(
    hFile: windows.HANDLE,
    lpOverlapped: *OVERLAPPED,
    lpNumberOfBytesTransferred: *u32,
    bWait: windows.BOOL,
) callconv(.winapi) windows.BOOL;

extern "kernel32" fn CancelIoEx(
    hFile: windows.HANDLE,
    lpOverlapped: ?*OVERLAPPED,
) callconv(.winapi) windows.BOOL;

const Impl = struct {
    handle: windows.HANDLE,
    event_handle: windows.HANDLE,
    overlapped: OVERLAPPED = .{},
    buffer: []u8,
    pending: bool = false,

    fn issueRead(self: *Impl) !void {
        std.debug.assert(!self.pending);
        self.overlapped = .{ .hEvent = self.event_handle };
        const ok = ReadDirectoryChangesW(
            self.handle,
            @ptrCast(self.buffer.ptr),
            @intCast(self.buffer.len),
            .FALSE,
            notify_filter,
            null,
            &self.overlapped,
            null,
        );
        if (!ok.toBool()) {
            const err = windows.GetLastError();
            if (err != .IO_PENDING) return win32Error(err);
        }
        self.pending = true;
    }
};

const vtable: event.Source.VTable = .{
    .wait = wait,
    .deinit = deinit,
};

pub fn init(allocator: std.mem.Allocator, work_dir: []const u8) !event.Source {
    const absolute = try std.fs.path.resolveAlloc(allocator, &.{work_dir});
    defer allocator.free(absolute);
    const path_w = try std.unicode.utf8ToUtf16LeAllocZ(allocator, absolute);
    defer allocator.free(path_w);

    const handle = CreateFileW(
        path_w.ptr,
        FILE_LIST_DIRECTORY,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
        null,
        OPEN_EXISTING,
        FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OVERLAPPED,
        null,
    );
    if (handle == windows.INVALID_HANDLE_VALUE) return win32Error(windows.GetLastError());
    errdefer windows.CloseHandle(handle);

    const event_handle = CreateEventW(null, .FALSE, .FALSE, null) orelse
        return error.WatchInitFailed;
    errdefer windows.CloseHandle(event_handle);

    const buffer = try allocator.alloc(u8, 64 * 1024);
    errdefer allocator.free(buffer);

    const self = try allocator.create(Impl);
    errdefer allocator.destroy(self);
    self.* = .{
        .handle = handle,
        .event_handle = event_handle,
        .buffer = buffer,
    };

    try self.issueRead();
    return .{ .ptr = self, .vtable = &vtable };
}

fn wait(ptr: *anyopaque, timeout_ns: i96) anyerror!?event.Event {
    const self: *Impl = @ptrCast(@alignCast(ptr));

    if (!self.pending) try self.issueRead();

    const status = WaitForSingleObject(self.event_handle, timeoutMillis(timeout_ns));
    if (status == WAIT_TIMEOUT) return null;
    if (status == wait_failed) return error.WatchFailed;
    if (status != WAIT_OBJECT_0) return error.WatchFailed;

    var bytes: u32 = 0;
    const ok = GetOverlappedResult(self.handle, &self.overlapped, &bytes, .FALSE);
    if (!ok.toBool()) {
        const err = windows.GetLastError();
        self.pending = false;
        return switch (err) {
            .OPERATION_ABORTED => error.WatchClosed,
            else => error.WatchFailed,
        };
    }
    self.pending = false;

    const result = parseChanges(self.buffer[0..bytes]);
    try self.issueRead();
    return result;
}

fn parseChanges(bytes: []const u8) ?event.Event {
    // A zero-length completion means the notification buffer overflowed.
    if (bytes.len == 0) return .overflow;

    var offset: usize = 0;
    while (offset + 12 <= bytes.len) {
        const next = std.mem.readInt(u32, bytes[offset..][0..4], .little);
        const action = std.mem.readInt(u32, bytes[offset + 4 ..][0..4], .little);

        switch (action) {
            FILE_ACTION_ADDED,
            FILE_ACTION_MODIFIED,
            FILE_ACTION_RENAMED_NEW_NAME,
            => return .changed,
            FILE_ACTION_REMOVED,
            FILE_ACTION_RENAMED_OLD_NAME,
            => {},
            else => return .changed,
        }

        if (next == 0) break;
        if (next < 12 or offset + next > bytes.len) break;
        offset += next;
    }
    return null;
}

fn deinit(ptr: *anyopaque, allocator: std.mem.Allocator) void {
    const self: *Impl = @ptrCast(@alignCast(ptr));

    if (self.pending) {
        _ = CancelIoEx(self.handle, &self.overlapped);
        _ = WaitForSingleObject(self.event_handle, infinite);
        var bytes: u32 = 0;
        _ = GetOverlappedResult(self.handle, &self.overlapped, &bytes, .FALSE);
        self.pending = false;
    }

    windows.CloseHandle(self.event_handle);
    windows.CloseHandle(self.handle);
    allocator.free(self.buffer);
    allocator.destroy(self);
}

fn win32Error(err: windows.Win32Error) anyerror {
    return switch (err) {
        .FILE_NOT_FOUND, .PATH_NOT_FOUND => error.FileNotFound,
        .ACCESS_DENIED => error.AccessDenied,
        .NOT_ENOUGH_MEMORY, .OUTOFMEMORY => error.SystemResources,
        else => error.WatchInitFailed,
    };
}

fn timeoutMillis(timeout_ns: i96) u32 {
    if (timeout_ns <= 0) return 0;
    const ms = @divTrunc(timeout_ns + std.time.ns_per_ms - 1, std.time.ns_per_ms);
    return @intCast(@min(ms, infinite - 1));
}
