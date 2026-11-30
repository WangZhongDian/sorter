//! Small drawing helpers shared by both pages.
const std = @import("std");
const dvui = @import("dvui");
const theme = @import("theme.zig");

pub const card_radius: f32 = 16;

pub fn card() dvui.Options {
    return .{
        .background = true,
        .border = .all(1),
        .padding = .all(18),
        .corners = .round(card_radius),
        .color_fill = .{ .color = theme.colors.surface },
        .color_border = .{ .color = theme.colors.border_soft },
        .box_shadow = .{
            .color = dvui.Color.black,
            .offset = .{ .x = 0, .y = 6 },
            .fade = 26,
            .alpha = 0.28,
        },
    };
}

pub fn smallFont() dvui.Font {
    return dvui.Font.theme(.body).withSize(9);
}

pub fn titleFont() dvui.Font {
    return dvui.Font.theme(.title).withWeight(.bold);
}

pub fn sectionTitle(src: std.builtin.SourceLocation, text: []const u8) void {
    dvui.labelNoFmt(src, text, .{}, .{
        .font = dvui.Font.theme(.heading),
        .color_text = .{ .color = theme.colors.text },
        .margin = .{},
    });
}

pub fn caption(src: std.builtin.SourceLocation, text: []const u8) void {
    dvui.labelNoFmt(src, text, .{}, .{
        .font = smallFont(),
        .color_text = .{ .color = theme.colors.muted },
        .margin = .{},
    });
}

pub fn hint(src: std.builtin.SourceLocation, text: []const u8) void {
    dvui.labelNoFmt(src, text, .{}, .{
        .font = smallFont(),
        .color_text = .{ .color = theme.colors.faint },
        .margin = .{},
    });
}

pub fn pill(
    src: std.builtin.SourceLocation,
    text: []const u8,
    fill: dvui.Color,
    text_color: dvui.Color,
) void {
    dvui.labelNoFmt(src, text, .{}, .{
        .font = smallFont().withWeight(.bold),
        .background = true,
        .color_fill = .{ .color = fill },
        .color_text = .{ .color = text_color },
        .color_border = .{ .color = dvui.Color.transparent },
        .border = .all(0),
        .corners = .round(1000),
        .padding = .{ .x = 8, .y = 3, .w = 8, .h = 3 },
        .margin = .{},
        .gravity_y = 0.5,
    });
}

pub fn divider(src: std.builtin.SourceLocation) void {
    var line = dvui.box(src, .{}, .{
        .expand = .horizontal,
        .min_size_content = .{ .h = 1 },
        .background = true,
        .color_fill = .{ .color = theme.colors.border_soft },
        .margin = .{ .y = 14, .h = 14 },
        .padding = .{},
        .border = .{},
    });
    line.deinit();
}

pub fn dot(src: std.builtin.SourceLocation, color: dvui.Color, size: f32) void {
    var d = dvui.box(src, .{}, .{
        .min_size_content = .{ .w = size, .h = size },
        .background = true,
        .color_fill = .{ .color = color },
        .corners = .round(1000),
        .margin = .{},
        .padding = .{},
        .border = .{},
        .gravity_y = 0.5,
    });
    d.deinit();
}

pub fn iconTextButton(
    src: std.builtin.SourceLocation,
    label: []const u8,
    icon: []const u8,
    opts: dvui.Options,
) bool {
    var bw: dvui.ButtonWidget = undefined;
    bw.init(src, .{}, opts);
    bw.processEvents();
    bw.drawBackground();

    {
        var row = dvui.box(src, .{ .dir = .horizontal }, .{
            .expand = .horizontal,
            .gravity_y = 0.5,
        });
        defer row.deinit();

        dvui.icon(@src(), label, icon, .{}, .{
            .min_size_content = .{ .w = 15, .h = 15 },
            .color_text = opts.color_text,
            .margin = .{},
            .gravity_y = 0.5,
        });
        dvui.labelNoFmt(@src(), label, .{}, .{
            .expand = .horizontal,
            .font = opts.font orelse dvui.Font.theme(.body),
            .color_text = opts.color_text,
            .margin = .{ .x = 10 },
            .gravity_y = 0.5,
        });
    }

    const clicked = bw.clicked();
    bw.drawFocus();
    bw.deinit();
    return clicked;
}

pub fn pulse(src: std.builtin.SourceLocation, key: []const u8, period_us: i32) f32 {
    const id = dvui.parentGet().extendId(src, 0);
    const seed: dvui.Animation = .{
        .start_val = 0,
        .end_val = 1,
        .end_time = period_us,
        .easing = dvui.easing.inOutSine,
    };

    if (dvui.animationGet(id, key)) |anim| {
        var a = anim;
        if (a.done()) {
            a = seed;
            a.start_time = anim.end_time;
            a.end_time += anim.end_time;
            dvui.animation(id, key, a);
        }
        return a.value();
    }

    dvui.animation(id, key, seed);
    return 0;
}

/// Smooth 0 -> 1 -> 0 wave, safe to loop forever.
pub fn wave(src: std.builtin.SourceLocation, key: []const u8, period_us: i32) f32 {
    const t = pulse(src, key, period_us);
    return 0.5 - 0.5 * @cos(t * 2.0 * std.math.pi);
}

pub fn formatElapsed(buffer: []u8, elapsed_ms: i64) []const u8 {
    const safe_ms = @max(elapsed_ms, 0);
    const total_seconds: i64 = @divFloor(safe_ms, 1000);
    const minutes = @min(@divFloor(total_seconds, 60), 99);
    const seconds = @mod(total_seconds, 60);
    return std.fmt.bufPrint(buffer, "{d}{d}:{d}{d}", .{
        @divTrunc(minutes, 10),
        @mod(minutes, 10),
        @divTrunc(seconds, 10),
        @mod(seconds, 10),
    }) catch "--:--";
}

/// Shorten a path so it fits `max_width` logical pixels while keeping its
/// tail.  The beginning of the path is dropped and replaced with an ellipsis,
/// so the leaf folder/file name always stays visible.
///
/// `buffer` must be at least `path.len + 3` bytes long.  The returned slice
/// points into `buffer` when shortening happened.
pub fn shortenPathTail(buffer: []u8, path: []const u8, max_width: f32, font: dvui.Font) []const u8 {
    if (path.len == 0) return path;
    if (font.textSize(path).w <= max_width) return path;

    const ellipsis = "…";
    const ellipsis_width = font.textSize(ellipsis).w;
    const min_buffer = ellipsis.len + 1;
    if (buffer.len < min_buffer or max_width <= ellipsis_width) return lastCodepoint(path);

    // Walk backwards through UTF-8 code points and keep the longest suffix
    // that still fits.  Measuring the real font (instead of using a byte
    // budget) keeps CJK and ASCII paths equally readable.
    var start = path.len;
    var best = path.len;
    while (start > 0) {
        start -= 1;
        while (start > 0 and (path[start] & 0xc0) == 0x80) start -= 1;
        if (ellipsis_width + font.textSize(path[start..]).w > max_width) break;
        best = start;
    }

    if (best == path.len) return lastCodepoint(path);

    // Start at a nearby path separator when possible so we don't begin in
    // the middle of a folder name.  Only a small jump is worth it; otherwise
    // we would throw away a whole component for cosmetic reasons.
    if (std.mem.indexOfAnyPos(u8, path, best, "\\/")) |separator| {
        if (separator > best and separator - best <= 6) best = separator;
    }

    @memcpy(buffer[0..ellipsis.len], ellipsis);
    @memcpy(buffer[ellipsis.len..][0 .. path.len - best], path[best..]);
    return buffer[0 .. ellipsis.len + path.len - best];
}

fn lastCodepoint(path: []const u8) []const u8 {
    var start = path.len - 1;
    while (start > 0 and (path[start] & 0xc0) == 0x80) start -= 1;
    return path[start..];
}

/// Copy `path` into `buffer`, inserting a line break before path components
/// when a line would exceed `max_width` logical pixels.  The whole path is
/// preserved, which is what the tooltip needs to show.
///
/// `buffer` must be at least `path.len * 2 + 1` bytes long.  The returned
/// slice points into `buffer` when wrapping happened.
pub fn wrapPath(buffer: []u8, path: []const u8, max_width: f32, font: dvui.Font) []const u8 {
    if (path.len == 0) return path;
    if (font.textSize(path).w <= max_width) return path;
    if (buffer.len < path.len * 2 + 1) return path;

    var out: usize = 0;
    var line_start: usize = 0;
    var segment_start: usize = 0;
    var search_from: usize = 0;
    while (true) {
        const separator = std.mem.indexOfAnyPos(u8, path, search_from, "\\/") orelse path.len;
        const fits = segment_start == line_start or
            font.textSize(path[line_start..separator]).w <= max_width;

        if (!fits) {
            // Keep the current line and start a new one at this separator.
            @memcpy(buffer[out..][0 .. segment_start - line_start], path[line_start..segment_start]);
            out += segment_start - line_start;
            buffer[out] = '\n';
            out += 1;
            line_start = segment_start;
            continue;
        }

        if (separator == path.len) break;
        segment_start = separator;
        search_from = separator + 1;
    }

    @memcpy(buffer[out..][0 .. path.len - line_start], path[line_start..]);
    out += path.len - line_start;
    return buffer[0..out];
}

fn pathTooltipFont() dvui.Font {
    return dvui.Font.theme(.mono).withSize(10);
}

/// Show the full path in a floating tooltip when the pointer hovers over
/// `rect`.  Long paths are the reason the field shortens its content, so the
/// tooltip is the place where the complete value stays available.
pub fn pathTooltip(
    src: std.builtin.SourceLocation,
    rect: dvui.Rect.Physical,
    path: []const u8,
) void {
    if (path.len == 0) return;

    const arena = dvui.currentWindow().arena();
    var text: []const u8 = path;
    if (arena.alloc(u8, path.len * 2 + 1)) |buf| {
        text = wrapPath(buf, path, 520, pathTooltipFont());
    } else |_| {}

    dvui.tooltip(src, .{
        .active_rect = rect,
        .position = .vertical,
        .delay = 400_000,
    }, "{s}", .{text}, .{
        .font = pathTooltipFont(),
        .color_fill = .{ .color = theme.colors.surface_alt },
        .color_text = .{ .color = theme.colors.text },
        .color_border = .{ .color = theme.colors.border },
        .border = .all(1),
        .corners = .round(8),
        .padding = .{ .x = 9, .y = 6, .w = 9, .h = 6 },
    });
}

/// Shorten a long path by replacing its middle with an ellipsis.  A small
/// prefix and most of the suffix stay visible, which is the useful part when
/// paths share long parent directories.
///
/// `buffer` must be at least `max_bytes` long.  The returned slice always
/// points into `buffer` when shortening happened.
pub fn shortenPath(buffer: []u8, path: []const u8, max_bytes: usize) []const u8 {
    const limit = @min(max_bytes, buffer.len);
    if (path.len <= limit or limit < 12) return path;

    const ellipsis = "…";
    var prefix_len = @min(14, limit / 5);
    while (prefix_len > 0 and (path[prefix_len] & 0xc0) == 0x80) : (prefix_len -= 1) {}

    var suffix_start = path.len - (limit - prefix_len - ellipsis.len);
    while (suffix_start < path.len and (path[suffix_start] & 0xc0) == 0x80) : (suffix_start += 1) {}

    if (suffix_start <= prefix_len) return path[0..limit];

    const suffix_len = path.len - suffix_start;
    @memcpy(buffer[0..prefix_len], path[0..prefix_len]);
    @memcpy(buffer[prefix_len..][0..ellipsis.len], ellipsis);
    @memcpy(buffer[prefix_len + ellipsis.len ..][0..suffix_len], path[suffix_start..]);
    return buffer[0 .. prefix_len + ellipsis.len + suffix_len];
}

pub fn statTile(
    src: std.builtin.SourceLocation,
    label: []const u8,
    value_text: []const u8,
    value_color: dvui.Color,
    margin_right: f32,
) void {
    var tile = dvui.box(src, .{ .dir = .vertical }, .{
        .expand = .horizontal,
        .background = true,
        .color_fill = .{ .color = dvui.Color.white.opacity(0.07) },
        .border = .all(1),
        .color_border = .{ .color = dvui.Color.white.opacity(0.08) },
        .corners = .round(12),
        .padding = .{ .x = 14, .y = 8, .w = 14, .h = 8 },
        .margin = .{ .w = margin_right },
    });
    defer tile.deinit();

    dvui.labelNoFmt(@src(), label, .{}, .{
        .font = smallFont(),
        .color_text = .{ .color = dvui.Color.white.opacity(0.62) },
        .margin = .{},
    });
    dvui.labelNoFmt(@src(), value_text, .{}, .{
        .font = dvui.Font.theme(.title).withSize(19).withWeight(.bold),
        .color_text = .{ .color = value_color },
        .margin = .{ .y = 1 },
    });
}
