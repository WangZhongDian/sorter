//! File drag-and-drop bridge for the SDL3 backend.
//!
//! dvui's SDL backend ignores OS drop events, so we observe them through
//! `SDL_AddEventWatch` and queue copies of the dropped paths for the UI
//! thread.  SDL3 owns the strings inside `SDL_DropEvent` (they are temporary
//! event memory), so they must never be freed here.
const std = @import("std");
const dvui = @import("dvui");

const sdl_drop_file: u32 = 4096;
const sdl_drop_begin: u32 = 4098;
const sdl_drop_complete: u32 = 4099;
const sdl_drop_position: u32 = 4100;

const path_cap = 4096;
const queue_cap = 8;

/// The leading fields of SDL3's `SDL_Event`, which are identical to
/// `SDL_DropEvent` for drop events.  Keep this in sync with the SDL3 ABI.
const SdlEvent = extern struct {
    type: u32,
    reserved: u32 = 0,
    timestamp: u64 = 0,
    window_id: u32 = 0,
    x: f32 = 0,
    y: f32 = 0,
    source: ?[*:0]const u8 = null,
    data: ?[*:0]const u8 = null,
};

const SdlEventFilter = *const fn (?*anyopaque, [*c]const SdlEvent) callconv(.c) bool;

// Symbols provided by the SDL3 library that dvui links for its backend.
extern fn SDL_AddEventWatch(filter: SdlEventFilter, userdata: ?*anyopaque) bool;
extern fn SDL_RemoveEventWatch(filter: SdlEventFilter, userdata: ?*anyopaque) void;

const Slot = struct {
    path: [path_cap]u8 = undefined,
    len: usize = 0,
};

var lock: std.atomic.Mutex = .unlocked;
var dragging = false;
var slots: [queue_cap]Slot = @splat(.{});
var head: usize = 0;
var tail: usize = 0;

pub fn install() void {
    if (!SDL_AddEventWatch(watch, null)) {
        dvui.log.warn("SDL_AddEventWatch failed; JSON drag-and-drop disabled", .{});
    }
}

pub fn uninstall() void {
    SDL_RemoveEventWatch(watch, null);

    lockSpin();
    for (&slots) |*slot| {
        slot.len = 0;
    }
    head = 0;
    tail = 0;
    dragging = false;
    lock.unlock();
}

/// True while a file drag is over the window.  Used for drop-zone feedback.
pub fn isDragging() bool {
    lockSpin();
    defer lock.unlock();
    return dragging;
}

/// Copy the next dropped path into `buffer`.
/// Call once per frame after SDL has pumped events.
pub fn takePath(buffer: []u8) ?[]const u8 {
    var result: ?[]const u8 = null;

    lockSpin();
    if (head != tail) {
        const slot = &slots[head];
        const len = @min(slot.len, buffer.len);
        @memcpy(buffer[0..len], slot.path[0..len]);
        result = buffer[0..len];
        head = (head + 1) % queue_cap;
    }
    lock.unlock();

    return result;
}

fn watch(_: ?*anyopaque, event: [*c]const SdlEvent) callconv(.c) bool {
    if (event == null) return true;

    switch (event[0].type) {
        sdl_drop_begin, sdl_drop_position => {
            setDragging(true);
        },
        sdl_drop_complete => {
            setDragging(false);
        },
        sdl_drop_file => {
            setDragging(false);
            if (event[0].data) |data| {
                // SDL3 owns the string in SDL_DropEvent.data.
                enqueue(std.mem.span(data));
            }
        },
        else => {},
    }
    return true;
}

fn enqueue(path: []const u8) void {
    if (path.len == 0) return;

    lockSpin();
    defer lock.unlock();

    const next = (tail + 1) % queue_cap;
    if (next == head) return; // queue full; drop the event

    const slot = &slots[tail];
    const len = @min(path.len, path_cap - 1);
    @memcpy(slot.path[0..len], path[0..len]);
    slot.path[len] = 0;
    slot.len = len;
    tail = next;
}

fn setDragging(value: bool) void {
    lockSpin();
    dragging = value;
    lock.unlock();
}

fn lockSpin() void {
    while (!lock.tryLock()) std.atomic.spinLoopHint();
}
