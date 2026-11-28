//! Visual identity for the sorter app: a dark, rounded "midnight" theme.
const std = @import("std");
const dvui = @import("dvui");

pub const colors = struct {
    pub const bg = dvui.Color.fromHex("#0B0F17");
    pub const sidebar = dvui.Color.fromHex("#0E1420");
    pub const surface = dvui.Color.fromHex("#141B28");
    pub const surface_alt = dvui.Color.fromHex("#1B2433");
    pub const surface_hover = dvui.Color.fromHex("#243044");
    pub const surface_press = dvui.Color.fromHex("#2C3A52");
    pub const border = dvui.Color.fromHex("#273145");
    pub const border_soft = dvui.Color.fromHex("#1D2637");

    pub const text = dvui.Color.fromHex("#E8EDF7");
    pub const muted = dvui.Color.fromHex("#8D99AF");
    pub const faint = dvui.Color.fromHex("#5E6B82");

    pub const accent = dvui.Color.fromHex("#5B8CFF");
    pub const accent_hover = dvui.Color.fromHex("#7AA2FF");
    pub const accent_press = dvui.Color.fromHex("#4A76E0");
    pub const accent_soft = dvui.Color.fromHex("#1D2C4D");
    pub const accent_faint = dvui.Color.fromHex("#162138");
    pub const cyan = dvui.Color.fromHex("#2DD4BF");

    pub const green = dvui.Color.fromHex("#43D6A0");
    pub const green_soft = dvui.Color.fromHex("#12352B");
    pub const amber = dvui.Color.fromHex("#F1B44C");
    pub const amber_soft = dvui.Color.fromHex("#33270F");
    pub const red = dvui.Color.fromHex("#F07474");
    pub const red_soft = dvui.Color.fromHex("#3A1B23");
    pub const red_border = dvui.Color.fromHex("#5C2833");
};

pub const accent_stops = [_]dvui.Gradient.Stop{
    .{ .offset = 0.0, .color = dvui.Color.fromHex("#5B8CFF") },
    .{ .offset = 1.0, .color = dvui.Color.fromHex("#2DD4BF") },
};

pub const accent_gradient: dvui.ColorOrGradient = .{ .gradient = .{
    .linear = .{ .stops = &accent_stops, .angle_degrees = 115 },
} };

const cjk_candidates = [_][]const u8{
    "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",
    "/usr/share/fonts/noto-cjk/NotoSansCJK-Regular.ttc",
    "/usr/share/fonts/opentype/noto/NotoSansSC-Regular.otf",
    "/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc",
    "/System/Library/Fonts/PingFang.ttc",
    "C:/Windows/Fonts/msyh.ttc",
};

pub fn build(win: *dvui.Window) dvui.Theme {
    var theme = dvui.Theme.builtin.adwaita_dark;

    theme.name = "sorter midnight";
    theme.dark = true;
    theme.focus = colors.accent;
    theme.text_select = colors.accent.opacity(0.35);

    theme.fill = colors.surface;
    theme.fill_hover = colors.surface_alt;
    theme.fill_press = colors.surface_hover;
    theme.text = colors.text;
    theme.text_hover = colors.text;
    theme.text_press = colors.text;
    theme.border = colors.border;

    theme.control = .{
        .fill = colors.surface_alt,
        .fill_hover = colors.surface_hover,
        .fill_press = colors.surface_press,
        .text = colors.text,
        .text_hover = colors.text,
        .text_press = colors.text,
        .border = colors.border,
    };
    theme.window = .{
        .fill = colors.surface,
        .fill_hover = colors.surface_alt,
        .text = colors.text,
        .text_hover = colors.text,
        .text_press = colors.text,
        .border = colors.border,
    };
    theme.highlight = .{
        .fill = colors.accent,
        .fill_hover = colors.accent_hover,
        .fill_press = colors.accent_press,
        .text = dvui.Color.white,
        .text_hover = dvui.Color.white,
        .text_press = dvui.Color.white,
        .border = colors.accent,
    };
    theme.err = .{
        .fill = colors.red_soft,
        .fill_hover = dvui.Color.fromHex("#4A2029"),
        .fill_press = dvui.Color.fromHex("#572530"),
        .text = colors.red,
        .text_hover = colors.red,
        .text_press = colors.red,
        .border = colors.red_border,
    };
    theme.app1 = .{ .fill = colors.accent, .text = dvui.Color.white };
    theme.app2 = .{ .fill = colors.green, .text = colors.bg };
    theme.app3 = .{ .fill = colors.amber, .text = colors.bg };

    theme.corner = .round(10);

    theme.font_body = theme.font_body.withSize(11);
    theme.font_heading = theme.font_heading.withSize(11).withWeight(.bold);
    theme.font_title = theme.font_title.withSize(16);
    theme.font_mono = theme.font_mono.withSize(10);

    // dvui's built-in fonts have no CJK glyphs and no per-glyph fallback, so
    // load a system CJK font and use it for every theme font slot.
    if (loadCjkFont(win)) {
        theme.font_body = theme.font_body.withFamily("cjk");
        theme.font_heading = theme.font_heading.withFamily("cjk");
        theme.font_title = theme.font_title.withFamily("cjk");
        theme.font_mono = theme.font_mono.withFamily("cjk");
    }

    return theme;
}

fn loadCjkFont(win: *dvui.Window) bool {
    for (cjk_candidates) |path| {
        const bytes = std.Io.Dir.cwd().readFileAlloc(dvui.io, path, win.gpa, .unlimited) catch continue;
        dvui.addFont("cjk", bytes, win.gpa) catch {
            win.gpa.free(bytes);
            continue;
        };
        return true;
    }

    std.log.warn("未找到系统中文字体，中文可能显示为方块", .{});
    return false;
}
