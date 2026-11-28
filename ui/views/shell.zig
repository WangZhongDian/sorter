//! Sidebar and page header shared by all pages.
const std = @import("std");
const dvui = @import("dvui");
const st_mod = @import("../state.zig");
const comp = @import("../components.zig");
const theme = @import("../theme.zig");

pub fn drawSidebar(state: *st_mod.State) void {
    var side = dvui.box(@src(), .{ .dir = .vertical }, .{
        .min_size_content = .{ .w = 236 },
        .max_size_content = .width(236),
        .expand = .vertical,
        .background = true,
        .color_fill = .{ .color = theme.colors.sidebar },
        .border = .{ .w = 1 },
        .color_border = .{ .color = theme.colors.border_soft },
        .padding = .{ .x = 18, .y = 22, .w = 18, .h = 26 },
    });
    defer side.deinit();

    drawBrand();

    dvui.labelNoFmt(@src(), "导航", .{}, .{
        .font = comp.smallFont().withWeight(.bold),
        .color_text = .{ .color = theme.colors.faint },
        .margin = .{ .y = 26, .h = 8 },
    });

    navButton(@src(), state, .presets, "预设管理", dvui.entypo.folder);
    navButton(@src(), state, .run, "运行", dvui.entypo.controller_play);

    _ = dvui.spacer(@src(), .{ .expand = .vertical });

    drawRunStatus(state);

    dvui.labelNoFmt(@src(), "预设目录", .{}, .{
        .font = comp.smallFont().withWeight(.bold),
        .color_text = .{ .color = theme.colors.faint },
        .margin = .{ .y = 14, .h = 4 },
    });

    {
        var tl = dvui.textLayout(@src(), .{}, .{
            .expand = .horizontal,
            .background = false,
            .margin = .{},
        });
        defer tl.deinit();
        tl.addText(state.store.dir, .{
            .font = comp.smallFont(),
            .color_text = .{ .color = theme.colors.muted },
        });
    }

    dvui.labelNoFmt(@src(), "sorter 0.1.0", .{}, .{
        .font = comp.smallFont(),
        .color_text = .{ .color = theme.colors.faint },
        .margin = .{ .y = 10 },
    });
}

pub fn drawHeader(state: *st_mod.State) void {
    var row = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .expand = .horizontal,
        .margin = .{ .h = 20 },
    });
    defer row.deinit();

    {
        var titles = dvui.box(@src(), .{ .dir = .vertical }, .{
            .expand = .horizontal,
            .gravity_y = 0.5,
        });
        defer titles.deinit();

        const title = switch (state.page) {
            .presets => "预设管理",
            .run => "运行",
        };
        const subtitle = switch (state.page) {
            .presets => "创建和编辑分类规则，或拖入旧版 JSON 直接导入",
            .run => "实时监听工作目录，把匹配的文件移动到对应目录",
        };

        dvui.labelNoFmt(@src(), title, .{}, .{
            .font = comp.titleFont().withSize(20),
            .color_text = .{ .color = theme.colors.text },
            .margin = .{},
        });
        dvui.labelNoFmt(@src(), subtitle, .{}, .{
            .font = comp.smallFont(),
            .color_text = .{ .color = theme.colors.muted },
            .margin = .{ .y = 3 },
        });
    }

    if (state.run.status != .idle and state.page == .presets) {
        var badge = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .background = true,
            .color_fill = .{ .color = theme.colors.accent_faint },
            .border = .all(1),
            .color_border = .{ .color = theme.colors.accent_soft },
            .corners = .round(1000),
            .padding = .{ .x = 12, .y = 6, .w = 12, .h = 6 },
            .gravity_y = 0.5,
        });
        defer badge.deinit();

        dvui.spinner(@src(), .{
            .min_size_content = .{ .w = 12, .h = 12 },
            .max_size_content = .{ .w = 12, .h = 12 },
            .color_text = .{ .color = theme.colors.accent },
            .margin = .{ .w = 7 },
            .gravity_y = 0.5,
        });
        dvui.labelNoFmt(@src(), "后台运行中", .{}, .{
            .font = comp.smallFont().withWeight(.bold),
            .color_text = .{ .color = theme.colors.accent },
            .margin = .{},
        });
    }
}

fn drawBrand() void {
    var row = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .expand = .horizontal,
    });
    defer row.deinit();

    {
        var logo = dvui.box(@src(), .{}, .{
            .min_size_content = .{ .w = 22, .h = 22 },
            .padding = .all(9),
            .background = true,
            .color_fill = theme.accent_gradient,
            .corners = .round(13),
            .margin = .{ .w = 12 },
            .box_shadow = .{
                .color = theme.colors.accent,
                .offset = .{ .x = 0, .y = 3 },
                .fade = 14,
                .alpha = 0.35,
            },
        });
        defer logo.deinit();

        dvui.icon(@src(), "sorter logo", dvui.entypo.swap, .{}, .{
            .min_size_content = .{ .w = 22, .h = 22 },
            .color_text = .{ .color = dvui.Color.white },
            .margin = .{},
        });
    }

    {
        var titles = dvui.box(@src(), .{ .dir = .vertical }, .{
            .gravity_y = 0.5,
            .margin = .{ .x = 2 },
        });
        defer titles.deinit();

        dvui.labelNoFmt(@src(), "Sorter", .{}, .{
            .font = comp.titleFont().withSize(16),
            .color_text = .{ .color = theme.colors.text },
            .margin = .{},
        });
        dvui.labelNoFmt(@src(), "文件分类器", .{}, .{
            .font = comp.smallFont(),
            .color_text = .{ .color = theme.colors.muted },
            .margin = .{ .y = 1 },
        });
    }
}

fn navButton(
    src: std.builtin.SourceLocation,
    state: *st_mod.State,
    page: st_mod.Page,
    label: []const u8,
    icon: []const u8,
) void {
    const selected = state.page == page;
    const fill = if (selected) theme.colors.accent_soft else theme.colors.sidebar;
    const text = if (selected) theme.colors.accent else theme.colors.muted;

    if (comp.iconTextButton(src, label, icon, .{
        .expand = .horizontal,
        .margin = .{ .h = 6 },
        .padding = .{ .x = 12, .y = 9, .w = 12, .h = 9 },
        .corners = .round(11),
        .border = .all(0),
        .style = .control,
        .color_fill = .{ .color = fill },
        .color_text = .{ .color = text },
        .font = dvui.Font.theme(.body).withWeight(.bold),
    })) {
        state.setPage(page);
    }
}

fn drawRunStatus(state: *st_mod.State) void {
    var card = dvui.box(@src(), .{ .dir = .vertical }, .{
        .expand = .horizontal,
        .background = true,
        .color_fill = .{ .color = theme.colors.surface },
        .border = .all(1),
        .color_border = .{ .color = theme.colors.border_soft },
        .corners = .round(14),
        .padding = .all(13),
        .margin = .{ .h = 14 },
    });
    defer card.deinit();

    {
        var head = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .expand = .horizontal,
        });
        defer head.deinit();

        if (state.run.status == .idle) {
            comp.dot(@src(), theme.colors.green, 8);
        } else {
            dvui.spinner(@src(), .{
                .min_size_content = .{ .w = 13, .h = 13 },
                .max_size_content = .{ .w = 13, .h = 13 },
                .color_text = .{ .color = if (state.run.status == .stopping) theme.colors.amber else theme.colors.accent },
                .margin = .{ .w = 8 },
                .gravity_y = 0.5,
            });
        }

        const status_label = switch (state.run.status) {
            .idle => "空闲",
            .running => "运行中",
            .stopping => "正在停止",
        };
        const status_color = switch (state.run.status) {
            .idle => theme.colors.muted,
            .running => theme.colors.green,
            .stopping => theme.colors.amber,
        };
        dvui.labelNoFmt(@src(), status_label, .{}, .{
            .font = comp.smallFont().withWeight(.bold),
            .color_text = .{ .color = status_color },
            .gravity_y = 0.5,
            .margin = .{},
        });
    }

    const detail = if (state.run.status != .idle and state.run.running_name.items.len > 0)
        state.run.running_name.items
    else if (state.run.selected_name.items.len > 0)
        state.run.selected_name.items
    else
        "未选择预设";

    dvui.labelNoFmt(@src(), detail, .{}, .{
        .font = comp.smallFont(),
        .color_text = .{ .color = theme.colors.text },
        .margin = .{ .y = 8 },
    });

    if (state.run.status != .idle) {
        dvui.label(@src(), "已移动 {d} 个文件", .{state.run.stats.moved}, .{
            .font = comp.smallFont(),
            .color_text = .{ .color = theme.colors.muted },
            .margin = .{},
        });
    } else {
        dvui.labelNoFmt(@src(), "等待开始", .{}, .{
            .font = comp.smallFont(),
            .color_text = .{ .color = theme.colors.faint },
            .margin = .{},
        });
    }
}
