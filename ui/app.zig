const std = @import("std");
const dvui = @import("dvui");
const theme = @import("theme.zig");
const st_mod = @import("state.zig");
const shell = @import("views/shell.zig");
const presets_view = @import("views/presets.zig");
const run_view = @import("views/run.zig");
const drop = @import("drop.zig");

var app_state: ?*st_mod.State = null;

pub const dvui_app: dvui.App = .{
    .config = .{
        .options = .{
            .size = .{ .w = 1240.0, .h = 740.0 },
            .min_size = .{ .w = 1180.0, .h = 720.0 },
            .org = "sorter",
            .app = "sorter",
            .title = "Sorter · 文件分类器",
            // Decoded by dvui and passed to SDL_SetWindowIcon, which sets the
            // title-bar and taskbar icon on every platform.
            .icon = @embedFile("icon.png"),
        },
    },
    .initFn = appInit,
    .frameFn = appFrame,
    .deinitFn = appDeinit,
};

pub const main = dvui.App.main;
pub const panic = dvui.App.panic;
pub const std_options: std.Options = .{
    .logFn = dvui.App.logFn,
};

pub fn appInit(win: *dvui.Window) !void {
    win.themeSet(theme.build(win));
    drop.install();

    const state = try st_mod.State.init(win.gpa, dvui.io);
    app_state = state;
}

pub fn appDeinit(win: *dvui.Window) void {
    _ = win;
    drop.uninstall();
    if (app_state) |state| {
        state.deinit();
        app_state = null;
    }
}

pub fn appFrame() !dvui.App.Result {
    const state = app_state orelse return .close;
    state.update();
    processDrops(state);
    // Show the import affordance as soon as a file drag enters the window.
    if (drop.isDragging() and state.page != .presets) state.setPage(.presets);

    var root = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .expand = .both,
        .background = true,
        .color_fill = .{ .color = theme.colors.bg },
    });
    defer root.deinit();

    shell.drawSidebar(state);

    var content = dvui.box(@src(), .{ .dir = .vertical }, .{
        .expand = .both,
        .padding = .{ .x = 30, .y = 22, .w = 30, .h = 20 },
    });
    defer content.deinit();

    shell.drawHeader(state);

    var page_anim = dvui.animate(@src(), .{
        .kind = .alpha,
        .duration = 220_000,
        .easing = dvui.easing.outCubic,
    }, .{
        .id_extra = state.page_serial,
        .expand = .both,
    });
    defer page_anim.deinit();

    switch (state.page) {
        .presets => presets_view.draw(state),
        .run => run_view.draw(state),
    }

    return .ok;
}

fn processDrops(state: *st_mod.State) void {
    var path_buffer: [4096]u8 = undefined;
    while (drop.takePath(&path_buffer)) |path| {
        if (state.page != .presets) state.setPage(.presets);
        state.importJsonFile(path) catch |err| {
            state.toastFmt("导入「{s}」失败：{s}", .{
                std.fs.path.basename(path),
                st_mod.describeError(err),
            });
        };
    }
}
