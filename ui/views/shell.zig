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
        .margin = .{ .y = 18, .h = 6 },
    });

    navButton(@src(), state, .presets, "预设管理", dvui.entypo.folder);
    {
        var label_buf: [48]u8 = undefined;
        const count = state.runCount();
        const label = if (count > 0)
            std.fmt.bufPrint(&label_buf, "运行  ·  {d}", .{count}) catch "运行"
        else
            "运行";
        navButton(@src(), state, .run, label, dvui.entypo.controller_play);
    }
    drawRunChildren(state);

    _ = dvui.spacer(@src(), .{ .expand = .vertical });

    drawRunStatus(state);

    dvui.labelNoFmt(@src(), "预设目录", .{}, .{
        .font = comp.smallFont().withWeight(.bold),
        .color_text = .{ .color = theme.colors.faint },
        .margin = .{ .y = 10, .h = 4 },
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

    if (state.runCount() < 5) {
        dvui.labelNoFmt(@src(), "sorter 0.1.0", .{}, .{
            .font = comp.smallFont(),
            .color_text = .{ .color = theme.colors.faint },
            .margin = .{ .y = 6 },
        });
    }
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

    if (state.anyRunning() and state.page == .presets) {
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
        var label_buf: [48]u8 = undefined;
        const count = state.runningCount();
        const label = if (count > 1)
            std.fmt.bufPrint(&label_buf, "后台运行中 · {d}", .{count}) catch "后台运行中"
        else
            "后台运行中";
        dvui.labelNoFmt(@src(), label, .{}, .{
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
        .padding = .all(10),
        .margin = .{ .h = 14 },
    });
    defer card.deinit();

    const running = state.runningCount();
    const count = state.runCount();
    const stopping = blk: {
        for (state.runs.items) |run| {
            if (run.status == .stopping) break :blk true;
        }
        break :blk false;
    };

    {
        var head = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .expand = .horizontal,
        });
        defer head.deinit();

        if (running == 0) {
            comp.dot(@src(), if (count > 0) theme.colors.faint else theme.colors.green, 8);
        } else {
            dvui.spinner(@src(), .{
                .min_size_content = .{ .w = 13, .h = 13 },
                .max_size_content = .{ .w = 13, .h = 13 },
                .color_text = .{ .color = if (stopping) theme.colors.amber else theme.colors.accent },
                .margin = .{ .w = 8 },
                .gravity_y = 0.5,
            });
        }

        const status_label = if (running == 0)
            if (count > 0) "已停止" else "空闲"
        else if (stopping)
            "正在停止"
        else if (running > 1)
            "多个实例运行中"
        else
            "运行中";
        const status_color = if (running == 0)
            theme.colors.muted
        else if (stopping)
            theme.colors.amber
        else
            theme.colors.green;
        dvui.labelNoFmt(@src(), status_label, .{}, .{
            .font = comp.smallFont().withWeight(.bold),
            .color_text = .{ .color = status_color },
            .gravity_y = 0.5,
            .margin = .{},
        });

        _ = dvui.spacer(@src(), .{ .expand = .horizontal });

        if (count > 1) {
            var count_buf: [32]u8 = undefined;
            const count_label = std.fmt.bufPrint(&count_buf, "{d} / {d}", .{ running, count }) catch "";
            dvui.labelNoFmt(@src(), count_label, .{}, .{
                .font = comp.smallFont(),
                .color_text = .{ .color = theme.colors.faint },
                .gravity_y = 0.5,
                .margin = .{},
            });
        }
    }

    var detail_buf: [64]u8 = undefined;
    const detail = if (state.activeRun()) |run| blk: {
        var name_buf: [48]u8 = undefined;
        const name_text = comp.shortenPath(&name_buf, run.preset_name.items, 34);
        break :blk std.fmt.bufPrint(&detail_buf, "{s} · #{d}", .{ name_text, run.id }) catch name_text;
    } else if (state.pending.preset_name.items.len > 0)
        comp.shortenPath(&detail_buf, state.pending.preset_name.items, 46)
    else
        "未选择预设";

    dvui.labelNoFmt(@src(), detail, .{}, .{
        .font = comp.smallFont(),
        .color_text = .{ .color = theme.colors.text },
        .margin = .{ .y = 3 },
    });

    if (count > 0) {
        var moved_buf: [64]u8 = undefined;
        const moved_text = std.fmt.bufPrint(&moved_buf, "{d} 个实例 · 已移动 {d} 个文件", .{
            count,
            state.movedTotal(),
        }) catch "";
        dvui.labelNoFmt(@src(), moved_text, .{}, .{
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

fn drawRunChildren(state: *st_mod.State) void {
    if (state.runCount() == 0) return;

    var list = dvui.box(@src(), .{ .dir = .vertical }, .{
        .expand = .horizontal,
        .margin = .{ .x = 20, .y = 2 },
    });
    defer list.deinit();

    for (state.runs.items) |run| {
        drawRunChild(state, run);
    }
}

fn drawRunChild(state: *st_mod.State, run: *st_mod.RunInstance) void {
    const active = state.activeRun() == run;

    var row = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .expand = .horizontal,
        .id_extra = run.id * 29 + 5,
        .padding = .{ .x = 7, .y = 2, .w = 3, .h = 2 },
        .margin = .{},
        .background = true,
        .color_fill = .{ .color = if (active) theme.colors.accent_faint else theme.colors.sidebar },
        .border = .all(1),
        .color_border = .{ .color = if (active) theme.colors.accent_soft else theme.colors.border_soft },
        .corners = .round(8),
    });
    defer row.deinit();

    {
        var bw: dvui.ButtonWidget = undefined;
        bw.init(@src(), .{}, .{
            .id_extra = run.id * 29 + 6,
            .expand = .horizontal,
            .padding = .{},
            .margin = .{},
            .border = .{},
            .background = false,
            .style = .control,
        });
        bw.processEvents();
        bw.drawBackground();

        {
            var content = dvui.box(@src(), .{ .dir = .horizontal }, .{
                .expand = .horizontal,
                .gravity_y = 0.5,
            });
            defer content.deinit();

            if (run.status == .running or run.status == .stopping) {
                dvui.spinner(@src(), .{
                    .min_size_content = .{ .w = 9, .h = 9 },
                    .max_size_content = .{ .w = 9, .h = 9 },
                    .color_text = .{ .color = if (run.status == .stopping) theme.colors.amber else theme.colors.cyan },
                    .margin = .{ .w = 7 },
                    .gravity_y = 0.5,
                });
            } else {
                var dot_box = dvui.box(@src(), .{}, .{
                    .margin = .{ .w = 7 },
                    .gravity_y = 0.5,
                });
                defer dot_box.deinit();
                comp.dot(@src(), theme.colors.faint, 7);
            }

            var name_buf: [40]u8 = undefined;
            const name_text = comp.shortenPath(&name_buf, run.preset_name.items, 28);
            dvui.labelNoFmt(@src(), name_text, .{}, .{
                .font = comp.smallFont(),
                .color_text = .{ .color = if (active) theme.colors.text else theme.colors.muted },
                .expand = .horizontal,
                .margin = .{},
                .gravity_y = 0.5,
            });

            var id_buf: [16]u8 = undefined;
            const id_text = std.fmt.bufPrint(&id_buf, "#{d}", .{run.id}) catch "";
            dvui.labelNoFmt(@src(), id_text, .{}, .{
                .font = dvui.Font.theme(.mono).withSize(8),
                .color_text = .{ .color = theme.colors.faint },
                .margin = .{ .x = 4 },
                .gravity_y = 0.5,
            });
        }

        const clicked = bw.clicked();
        bw.drawFocus();
        bw.deinit();
        if (clicked) {
            state.selectRun(run);
            state.setPage(.run);
        }
    }

    if (run.closing) {
        dvui.spinner(@src(), .{
            .min_size_content = .{ .w = 9, .h = 9 },
            .max_size_content = .{ .w = 9, .h = 9 },
            .color_text = .{ .color = theme.colors.amber },
            .margin = .{ .x = 6 },
            .gravity_y = 0.5,
        });
    } else if (dvui.buttonIcon(@src(), if (run.status == .idle) "关闭实例" else "停止并关闭实例", dvui.entypo.cross, .{}, .{}, .{
        .min_size_content = .{ .w = 11, .h = 11 },
        .max_size_content = .{ .w = 11, .h = 11 },
        .padding = .all(5),
        .margin = .{ .x = 6 },
        .corners = .round(7),
        .background = true,
        .color_fill = .{ .color = dvui.Color.transparent },
        .color_border = .{ .color = dvui.Color.transparent },
        .border = .all(0),
        .color_text = .{ .color = theme.colors.muted },
        .gravity_y = 0.5,
    })) {
        state.closeRun(run);
    }
}
