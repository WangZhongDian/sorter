//! Run page: manage several watcher instances, start/stop them, inspect live
//! stats and the log console of the instance currently being managed.
const std = @import("std");
const dvui = @import("dvui");
const st_mod = @import("../state.zig");
const comp = @import("../components.zig");
const theme = @import("../theme.zig");

const hero_stops = [_]dvui.Gradient.Stop{
    .{ .offset = 0.0, .color = dvui.Color.fromHex("#18233C") },
    .{ .offset = 1.0, .color = dvui.Color.fromHex("#112A2B") },
};

pub fn draw(state: *st_mod.State) void {
    var page = dvui.box(@src(), .{ .dir = .vertical }, .{
        .expand = .both,
    });
    defer page.deinit();

    drawHero(state);
    drawRuns(state);
    drawLogs(state);
}

fn drawHero(state: *st_mod.State) void {
    var hero = dvui.box(@src(), .{ .dir = .vertical }, .{
        .expand = .horizontal,
        .background = true,
        .color_fill = .{ .gradient = .{ .linear = .{ .stops = &hero_stops, .angle_degrees = 115 } } },
        .border = .all(1),
        .color_border = .{ .color = theme.colors.accent_soft },
        .corners = .round(18),
        .padding = .all(12),
        .margin = .{ .h = 14 },
        .box_shadow = .{
            .color = dvui.Color.black,
            .offset = .{ .x = 0, .y = 8 },
            .fade = 30,
            .alpha = 0.3,
        },
    });
    defer hero.deinit();

    if (state.activeRun()) |run| {
        drawActiveHero(state, run);
    } else {
        drawLauncherHero(state);
    }
}

fn drawLauncherHero(state: *st_mod.State) void {
    {
        var top = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .expand = .horizontal,
        });
        defer top.deinit();

        {
            var dot_row = dvui.box(@src(), .{}, .{
                .margin = .{ .w = 10, .h = 6 },
                .gravity_y = 0.5,
            });
            defer dot_row.deinit();
            comp.dot(@src(), theme.colors.faint, 9);
        }

        dvui.labelNoFmt(@src(), "准备启动", .{}, .{
            .font = comp.titleFont().withSize(18),
            .color_text = .{ .color = theme.colors.text },
            .margin = .{},
            .gravity_y = 0.5,
        });

        _ = dvui.spacer(@src(), .{ .expand = .horizontal });
    }

    const name = std.mem.trim(u8, state.pending.preset_name.items, " \t\r\n");
    const subtitle = if (name.len > 0 and state.hasPreset(name))
        name
    else if (state.names().len > 0)
        "尚未选择预设"
    else
        "还没有预设";

    dvui.labelNoFmt(@src(), subtitle, .{}, .{
        .font = dvui.Font.theme(.heading),
        .color_text = .{ .color = theme.colors.text },
        .margin = .{ .y = 5 },
    });

    drawSummary(
        state.pending.summary_work.items,
        state.pending.summary_save.items,
        state.pending.summary_prefix.items,
        state.pending.summary_suffix.items,
        state.pending.summary_ok,
        "选择预设后开始监听工作目录",
    );

    {
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .expand = .horizontal,
            .margin = .{ .y = 10 },
        });
        defer row.deinit();

        drawLauncherControls(state, "运行预设", "开始运行");
    }
}

fn drawActiveHero(state: *st_mod.State, run: *st_mod.RunInstance) void {
    const running = run.status != .idle;

    {
        var top = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .expand = .horizontal,
        });
        defer top.deinit();

        {
            var info = dvui.box(@src(), .{ .dir = .vertical }, .{
                .expand = .horizontal,
                .gravity_y = 0.5,
            });
            defer info.deinit();

            {
                var status_row = dvui.box(@src(), .{ .dir = .horizontal }, .{
                    .expand = .horizontal,
                });
                defer status_row.deinit();

                if (running) {
                    dvui.spinner(@src(), .{
                        .min_size_content = .{ .w = 16, .h = 16 },
                        .max_size_content = .{ .w = 16, .h = 16 },
                        .color_text = .{ .color = if (run.status == .stopping) theme.colors.amber else theme.colors.cyan },
                        .margin = .{ .w = 10 },
                        .gravity_y = 0.5,
                    });
                } else {
                    var dot_row = dvui.box(@src(), .{}, .{
                        .margin = .{ .w = 10 },
                        .gravity_y = 0.5,
                    });
                    defer dot_row.deinit();
                    comp.dot(@src(), theme.colors.faint, 9);
                }

                const status_label = switch (run.status) {
                    .idle => "已停止",
                    .running => "正在运行",
                    .stopping => "正在停止",
                };
                const status_color = switch (run.status) {
                    .idle => theme.colors.text,
                    .running => theme.colors.cyan,
                    .stopping => theme.colors.amber,
                };
                dvui.labelNoFmt(@src(), status_label, .{}, .{
                    .font = comp.titleFont().withSize(16),
                    .color_text = .{ .color = status_color },
                    .margin = .{},
                    .gravity_y = 0.5,
                });

                if (running) {
                    _ = dvui.spacer(@src(), .{ .min_size_content = .{ .w = 12 } });
                    const scan_label = if (run.scans == 0 and !run.degraded) "正在启动" else watchModeLabel(run);
                    const scan_color = if (run.degraded)
                        theme.colors.amber
                    else if (run.watch_mode == .events)
                        theme.colors.cyan
                    else
                        theme.colors.muted;
                    comp.pill(@src(), scan_label, dvui.Color.white.opacity(0.08), scan_color);
                }

                {
                    var id_buf: [16]u8 = undefined;
                    const id_text = std.fmt.bufPrint(&id_buf, "#{d}", .{run.id}) catch "";
                    _ = dvui.spacer(@src(), .{ .min_size_content = .{ .w = 8 } });
                    comp.pill(@src(), id_text, dvui.Color.white.opacity(0.06), theme.colors.faint);
                }

                _ = dvui.spacer(@src(), .{ .expand = .horizontal });
            }

            var name_buf: [72]u8 = undefined;
            const name_text = comp.shortenPath(&name_buf, run.preset_name.items, 64);
            dvui.labelNoFmt(@src(), name_text, .{}, .{
                .font = dvui.Font.theme(.heading),
                .color_text = .{ .color = theme.colors.text },
                .margin = .{ .y = 3 },
            });
        }

        if (running) {
            const stopping = run.status == .stopping;
            if (dvui.buttonLabelAndIcon(@src(), .{
                .label = if (stopping) "正在停止…" else "停止运行",
                .tvg_bytes = dvui.entypo.controller_stop,
                .icon_first = true,
                .icon_label = "停止运行",
                .button_opts = .{ .grayed = stopping },
            }, .{
                .padding = .{ .x = 14, .y = 8, .w = 14, .h = 8 },
                .margin = .{ .x = 16 },
                .corners = .round(11),
                .border = .all(1),
                .color_border = .{ .color = theme.colors.red_border },
                .style = .control,
                .color_fill = .{ .color = theme.colors.red_soft },
                .color_text = .{ .color = theme.colors.red },
                .font = dvui.Font.theme(.body).withWeight(.bold),
                .gravity_y = 0.5,
            }) and !stopping) {
                run.requestStop();
            }
        } else {
            if (dvui.buttonLabelAndIcon(@src(), .{
                .label = "关闭实例",
                .tvg_bytes = dvui.entypo.cross,
                .icon_first = true,
                .icon_label = "关闭实例",
            }, .{
                .padding = .{ .x = 14, .y = 8, .w = 14, .h = 8 },
                .margin = .{ .x = 16 },
                .corners = .round(11),
                .border = .all(1),
                .color_border = .{ .color = theme.colors.border },
                .style = .control,
                .color_fill = .{ .color = theme.colors.surface_alt },
                .color_text = .{ .color = theme.colors.muted },
                .font = dvui.Font.theme(.body).withWeight(.bold),
                .gravity_y = 0.5,
            })) {
                state.closeRun(run);
            }
        }
    }

    drawSummary(
        run.summary_work.items,
        run.summary_save.items,
        run.summary_prefix.items,
        run.summary_suffix.items,
        run.summary_ok,
        "这个实例没有可用的配置摘要",
    );

    {
        var picker = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .expand = .horizontal,
            .margin = .{ .y = 6 },
        });
        defer picker.deinit();

        drawOutputPicker(state, run);

        _ = dvui.spacer(@src(), .{ .expand = .horizontal });

        var scanned_buf: [32]u8 = undefined;
        var moved_buf: [32]u8 = undefined;
        var failed_buf: [32]u8 = undefined;
        miniStat(1, "扫描", countText(&scanned_buf, run.display_scanned), theme.colors.text);
        miniStat(2, "已移动", countText(&moved_buf, run.display_moved), theme.colors.green);
        miniStat(3, "失败", countText(&failed_buf, run.display_failed), theme.colors.red);
    }
}

fn miniStat(key: usize, label: []const u8, value: []const u8, color: dvui.Color) void {
    var box = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .id_extra = key,
        .margin = .{ .w = 12 },
        .gravity_y = 0.5,
    });
    defer box.deinit();

    dvui.labelNoFmt(@src(), label, .{}, .{
        .id_extra = key,
        .font = comp.smallFont(),
        .color_text = .{ .color = theme.colors.muted },
        .margin = .{},
        .gravity_y = 0.5,
    });
    dvui.labelNoFmt(@src(), value, .{}, .{
        .id_extra = key,
        .font = dvui.Font.theme(.title).withSize(14).withWeight(.bold),
        .color_text = .{ .color = color },
        .margin = .{ .x = 5 },
        .gravity_y = 0.5,
    });
}

fn drawSummary(
    work: []const u8,
    save: []const u8,
    prefix: []const u8,
    suffix: []const u8,
    ok: bool,
    fallback: []const u8,
) void {
    {
        var summary_row = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .expand = .horizontal,
            .margin = .{ .y = 4 },
        });
        defer summary_row.deinit();

        if (ok) {
            const prefix_text = if (prefix.len > 0) prefix else "（空）";
            const suffix_text = if (suffix.len > 0) suffix else "（空）";
            var work_buf: [64]u8 = undefined;
            var save_buf: [64]u8 = undefined;
            const work_text = comp.shortenPath(&work_buf, work, 48);
            const save_text = comp.shortenPath(&save_buf, save, 48);
            dvui.label(@src(), "{s} → {s} · 前缀 {s} · 后缀 {s}", .{
                work_text,
                save_text,
                prefix_text,
                suffix_text,
            }, .{
                .font = dvui.Font.theme(.body).withSize(10),
                .color_text = .{ .color = theme.colors.muted },
                .expand = .horizontal,
                .margin = .{},
            });
        } else {
            dvui.labelNoFmt(@src(), fallback, .{}, .{
                .font = comp.smallFont(),
                .color_text = .{ .color = theme.colors.faint },
                .margin = .{},
            });
        }
    }
}

/// Output-directory dropdown.  The closed button keeps the *end* of the path
/// visible (that is the part users recognize), while the open menu lists the
/// full paths and hovering the button shows the full path as a tooltip.
fn outputDropdown(
    outputs: []const []const u8,
    selected: usize,
    width: f32,
) ?usize {
    if (outputs.len == 0) return null;

    const current = @min(selected, outputs.len - 1);
    const font = dvui.Font.theme(.body);
    var label: []const u8 = outputs[current];
    if (dvui.currentWindow().arena().alloc(u8, label.len + "…".len)) |buf| {
        label = comp.shortenPathTail(buf, label, width - 44, font);
    } else |_| {}

    var dd: dvui.DropdownWidget = undefined;
    dd.init(@src(), .{ .selected_index = current, .label = label }, .{
        .min_size_content = .{ .w = width },
        .max_size_content = .width(width),
        .padding = .{ .x = 11, .y = 8, .w = 11, .h = 8 },
        .margin = .{},
        .corners = .round(10),
        .color_fill = .{ .color = dvui.Color.white.opacity(0.07) },
        .color_border = .{ .color = theme.colors.border },
        .border = .all(1),
        .font = font,
    });
    defer dd.deinit();

    var chosen: ?usize = null;
    if (dd.dropped()) {
        for (outputs, 0..) |output, index| {
            if (dd.addChoiceLabel(output)) chosen = index;
        }
    } else {
        comp.pathTooltip(@src(), dd.data().borderRectScale().r, outputs[current]);
    }
    return chosen;
}

fn drawOutputPicker(state: *st_mod.State, run: *st_mod.RunInstance) void {
    const outputs = run.output_dirs.items;
    if (outputs.len == 0) return;

    dvui.labelNoFmt(@src(), "输出目录", .{}, .{
        .font = comp.smallFont(),
        .color_text = .{ .color = theme.colors.muted },
        .margin = .{ .w = 10 },
        .gravity_y = 0.5,
    });

    const output_selected = @min(run.selected_output, outputs.len - 1);
    if (outputDropdown(outputs, output_selected, 280)) |index| {
        state.setRunOutput(index);
    }

    if (outputs.len > 1) {
        if (dvui.buttonIcon(@src(), "切换到下一个输出目录", dvui.entypo.cycle, .{}, .{}, .{
            .min_size_content = .{ .w = 14, .h = 14 },
            .max_size_content = .{ .w = 14, .h = 14 },
            .padding = .all(7),
            .margin = .{ .x = 8 },
            .corners = .round(9),
            .background = true,
            .color_fill = .{ .color = theme.colors.surface_alt },
            .color_border = .{ .color = theme.colors.border },
            .border = .all(1),
            .color_text = .{ .color = theme.colors.muted },
            .gravity_y = 0.5,
        })) {
            state.setRunOutput((run.selected_output + 1) % outputs.len);
        }
    }

    if (run.selected_output == 0) {
        comp.pill(@src(), "默认", theme.colors.accent_soft, theme.colors.accent);
    }
}

fn drawLauncherControls(
    state: *st_mod.State,
    preset_label: []const u8,
    start_label: []const u8,
) void {
    const names = state.names();
    const full = state.runCount() >= st_mod.max_runs;

    dvui.labelNoFmt(@src(), preset_label, .{}, .{
        .font = comp.smallFont(),
        .color_text = .{ .color = theme.colors.muted },
        .margin = .{ .w = 10 },
        .gravity_y = 0.5,
    });

    if (names.len > 0) {
        if (dvui.currentWindow().arena().alloc([]const u8, names.len)) |entries| {
            for (names, 0..) |name, index| entries[index] = name;

            var selected: usize = 0;
            for (names, 0..) |name, index| {
                if (std.mem.eql(u8, name, state.pending.preset_name.items)) {
                    selected = index;
                    break;
                }
            }
            if (selected >= names.len) selected = 0;

            const changed = dvui.dropdown(@src(), entries, .{ .choice = &selected }, .{}, .{
                .min_size_content = .{ .w = 160 },
                .max_size_content = .width(160),
                .padding = .{ .x = 11, .y = 8, .w = 11, .h = 8 },
                .margin = .{},
                .corners = .round(10),
                .color_fill = .{ .color = dvui.Color.white.opacity(0.07) },
                .color_border = .{ .color = theme.colors.border },
                .border = .all(1),
                .font = dvui.Font.theme(.body),
            });
            if (changed) state.setPendingPreset(names[selected]);
        } else |_| {}
    } else {
        dvui.labelNoFmt(@src(), "还没有预设", .{}, .{
            .font = comp.smallFont(),
            .color_text = .{ .color = theme.colors.amber },
            .margin = .{},
            .gravity_y = 0.5,
        });
        if (dvui.button(@src(), "去创建", .{}, .{
            .padding = .{ .x = 10, .y = 5, .w = 10, .h = 5 },
            .margin = .{ .x = 10 },
            .corners = .round(8),
            .font = comp.smallFont(),
        })) {
            state.setPage(.presets);
        }
    }

    const outputs = state.pending.output_dirs.items;
    if (names.len > 0 and outputs.len > 0) {
        _ = dvui.spacer(@src(), .{ .min_size_content = .{ .w = 12 } });

        dvui.labelNoFmt(@src(), "输出目录", .{}, .{
            .font = comp.smallFont(),
            .color_text = .{ .color = theme.colors.muted },
            .margin = .{ .w = 8 },
            .gravity_y = 0.5,
        });

        const output_selected = @min(state.pending.selected_output, outputs.len - 1);
        if (outputDropdown(outputs, output_selected, 170)) |index| {
            state.setPendingOutput(index);
        }

        if (outputs.len > 1) {
            if (dvui.buttonIcon(@src(), "切换到下一个输出目录", dvui.entypo.cycle, .{}, .{}, .{
                .min_size_content = .{ .w = 13, .h = 13 },
                .max_size_content = .{ .w = 13, .h = 13 },
                .padding = .all(7),
                .margin = .{ .x = 7 },
                .corners = .round(9),
                .background = true,
                .color_fill = .{ .color = theme.colors.surface_alt },
                .color_border = .{ .color = theme.colors.border },
                .border = .all(1),
                .color_text = .{ .color = theme.colors.muted },
                .gravity_y = 0.5,
            })) {
                state.setPendingOutput((state.pending.selected_output + 1) % outputs.len);
            }
        }
    }

    {
        _ = dvui.spacer(@src(), .{ .min_size_content = .{ .w = 12 } });

        dvui.labelNoFmt(@src(), "监听", .{}, .{
            .font = comp.smallFont(),
            .color_text = .{ .color = theme.colors.muted },
            .margin = .{ .w = 8 },
            .gravity_y = 0.5,
        });

        const mode_entries = [_][]const u8{ "事件监听", "定时扫描" };
        var mode_choice: usize = switch (state.pending.watch_mode) {
            .events => 0,
            .poll => 1,
        };
        const mode_changed = dvui.dropdown(@src(), mode_entries[0..], .{ .choice = &mode_choice }, .{}, .{
            .min_size_content = .{ .w = 100 },
            .max_size_content = .width(100),
            .padding = .{ .x = 11, .y = 8, .w = 11, .h = 8 },
            .margin = .{},
            .corners = .round(10),
            .color_fill = .{ .color = dvui.Color.white.opacity(0.07) },
            .color_border = .{ .color = theme.colors.border },
            .border = .all(1),
            .font = dvui.Font.theme(.body),
        });
        if (mode_changed) {
            state.pending.watch_mode = if (mode_choice == 0) .events else .poll;
        }
    }

    _ = dvui.spacer(@src(), .{ .expand = .horizontal });

    const can_start = names.len > 0 and !full;
    if (dvui.buttonLabelAndIcon(@src(), .{
        .label = if (full) "实例已满" else start_label,
        .tvg_bytes = dvui.entypo.plus,
        .icon_first = true,
        .icon_label = start_label,
        .button_opts = .{ .grayed = !can_start },
    }, .{
        .padding = .{ .x = 14, .y = 9, .w = 14, .h = 9 },
        .margin = .{ .x = 12 },
        .corners = .round(12),
        .border = .all(0),
        .style = .control,
        .color_fill = .{ .color = if (can_start) theme.colors.accent else theme.colors.surface_alt },
        .color_text = .{ .color = if (can_start) dvui.Color.white else theme.colors.muted },
        .font = dvui.Font.theme(.body).withWeight(.bold),
        .gravity_y = 0.5,
    })) {
        if (!can_start) {
            if (names.len == 0) {
                state.toastFmt("还没有预设，请先创建并保存一个预设", .{});
            } else {
                state.toastFmt("同时管理的实例已达上限（{d} 个），请先关闭一个", .{st_mod.max_runs});
            }
        } else {
            state.startRun() catch |err| {
                state.toastFmt("无法启动：{s}", .{st_mod.describeError(err)});
            };
        }
    }
}

fn drawRuns(state: *st_mod.State) void {
    const count = state.runCount();
    if (count == 0) return;

    var opts = comp.card();
    opts.expand = .horizontal;
    opts.padding = .{ .x = 14, .y = 8, .w = 14, .h = 8 };
    opts.margin = .{ .h = 14 };

    var card = dvui.box(@src(), .{ .dir = .vertical }, opts);
    defer card.deinit();

    {
        var head = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .expand = .horizontal,
        });
        defer head.deinit();

        dvui.labelNoFmt(@src(), "运行实例", .{}, .{
            .font = dvui.Font.theme(.heading).withSize(12),
            .color_text = .{ .color = theme.colors.text },
            .margin = .{ .w = 8 },
            .gravity_y = 0.5,
        });

        var count_buf: [32]u8 = undefined;
        const count_text = std.fmt.bufPrint(&count_buf, "{d} 个", .{count}) catch "";
        comp.pill(@src(), count_text, theme.colors.surface_alt, theme.colors.muted);

        const running = state.runningCount();
        if (running > 0) {
            _ = dvui.spacer(@src(), .{ .min_size_content = .{ .w = 8 } });
            var running_buf: [32]u8 = undefined;
            const running_text = std.fmt.bufPrint(&running_buf, "{d} 个运行中", .{running}) catch "";
            comp.pill(@src(), running_text, theme.colors.green_soft, theme.colors.green);
        }

        _ = dvui.spacer(@src(), .{ .expand = .horizontal });

        dvui.labelNoFmt(@src(), "点击实例切换管理", .{}, .{
            .font = comp.smallFont(),
            .color_text = .{ .color = theme.colors.faint },
            .margin = .{ .w = 4 },
            .gravity_y = 0.5,
        });
    }

    if (count <= 3) {
        var list = dvui.box(@src(), .{ .dir = .vertical }, .{
            .expand = .horizontal,
            .margin = .{ .y = 6 },
        });
        defer list.deinit();

        for (state.runs.items) |run| {
            drawRunRow(state, run);
        }
    } else {
        const list_height: f32 = 3 * 32 + 16;
        var scroll = dvui.scrollArea(@src(), .{
            .scroll_info = &state.runs_scroll,
            .vertical_bar = .auto,
        }, .{
            .expand = .horizontal,
            .min_size_content = .{ .h = list_height },
            .max_size_content = .height(list_height),
            .margin = .{ .y = 6 },
            .padding = .{},
            .background = false,
            .border = .{},
        });

        for (state.runs.items) |run| {
            drawRunRow(state, run);
        }

        scroll.deinit();
        scrollRunsToActive(state, 32, list_height);
    }

    thinDivider();

    {
        var launch = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .expand = .horizontal,
        });
        defer launch.deinit();

        drawLauncherControls(state, "新建运行", "启动实例");
    }
}

fn drawRunRow(state: *st_mod.State, run: *st_mod.RunInstance) void {
    const active = state.activeRun() == run;

    var row = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .expand = .horizontal,
        .id_extra = run.id * 17 + 3,
        .padding = .{ .x = 8, .y = 2, .w = 5, .h = 2 },
        .margin = .{ .y = 1 },
        .background = true,
        .color_fill = .{ .color = if (active) theme.colors.accent_faint else theme.colors.surface_alt },
        .border = .all(1),
        .color_border = .{ .color = if (active) theme.colors.accent_soft else theme.colors.border_soft },
        .corners = .round(11),
    });
    defer row.deinit();

    {
        var bw: dvui.ButtonWidget = undefined;
        bw.init(@src(), .{}, .{
            .id_extra = run.id,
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
                    .min_size_content = .{ .w = 13, .h = 13 },
                    .max_size_content = .{ .w = 13, .h = 13 },
                    .color_text = .{ .color = if (run.status == .stopping) theme.colors.amber else theme.colors.cyan },
                    .margin = .{ .w = 8 },
                    .gravity_y = 0.5,
                });
            } else {
                var dot_box = dvui.box(@src(), .{}, .{
                    .margin = .{ .w = 8 },
                    .gravity_y = 0.5,
                });
                defer dot_box.deinit();
                comp.dot(@src(), theme.colors.faint, 8);
            }

            var name_buf: [64]u8 = undefined;
            const name_text = comp.shortenPath(&name_buf, run.preset_name.items, 56);
            var id_buf: [16]u8 = undefined;
            const id_text = std.fmt.bufPrint(&id_buf, "#{d}", .{run.id}) catch "";
            dvui.labelNoFmt(@src(), id_text, .{}, .{
                .font = dvui.Font.theme(.mono).withSize(9),
                .color_text = .{ .color = theme.colors.faint },
                .margin = .{ .w = 4 },
                .gravity_y = 0.5,
            });
            dvui.labelNoFmt(@src(), name_text, .{}, .{
                .font = dvui.Font.theme(.body).withWeight(.bold),
                .color_text = .{ .color = if (active) theme.colors.text else theme.colors.muted },
                .min_size_content = .{ .w = 150 },
                .margin = .{ .w = 4 },
                .gravity_y = 0.5,
            });

            if (run.output_dirs.items.len > 0) {
                var output_buf: [48]u8 = undefined;
                const index = @min(run.selected_output, run.output_dirs.items.len - 1);
                const output_text = comp.shortenPath(&output_buf, run.output_dirs.items[index], 34);
                dvui.labelNoFmt(@src(), output_text, .{}, .{
                    .font = comp.smallFont(),
                    .color_text = .{ .color = theme.colors.faint },
                    .min_size_content = .{ .w = 150 },
                    .margin = .{ .w = 10 },
                    .gravity_y = 0.5,
                });
            }

            _ = dvui.spacer(@src(), .{ .expand = .horizontal });

            var moved_buf: [32]u8 = undefined;
            const moved_text = std.fmt.bufPrint(&moved_buf, "已移动 {d}", .{run.stats.moved}) catch "";
            dvui.labelNoFmt(@src(), moved_text, .{}, .{
                .font = comp.smallFont(),
                .color_text = .{ .color = theme.colors.green },
                .margin = .{ .w = 8 },
                .gravity_y = 0.5,
            });

            if (run.stats.failed > 0) {
                var failed_buf: [32]u8 = undefined;
                const failed_text = std.fmt.bufPrint(&failed_buf, "失败 {d}", .{run.stats.failed}) catch "";
                dvui.labelNoFmt(@src(), failed_text, .{}, .{
                    .font = comp.smallFont(),
                    .color_text = .{ .color = theme.colors.red },
                    .margin = .{ .w = 8 },
                    .gravity_y = 0.5,
                });
            }

            if (active and run.status == .running) {
                comp.pill(@src(), "管理中", theme.colors.accent_soft, theme.colors.accent);
            } else {
                const status_text = switch (run.status) {
                    .idle => "已停止",
                    .running => "运行中",
                    .stopping => "正在停止",
                };
                const status_color = switch (run.status) {
                    .idle => theme.colors.faint,
                    .running => theme.colors.green,
                    .stopping => theme.colors.amber,
                };
                comp.pill(@src(), status_text, theme.colors.surface, status_color);
            }
        }

        const clicked = bw.clicked();
        bw.drawFocus();
        bw.deinit();
        if (clicked) state.selectRun(run);
    }

    if (run.closing) {
        dvui.spinner(@src(), .{
            .min_size_content = .{ .w = 12, .h = 12 },
            .max_size_content = .{ .w = 12, .h = 12 },
            .color_text = .{ .color = theme.colors.amber },
            .margin = .{ .x = 8 },
            .gravity_y = 0.5,
        });
    } else {
        if (dvui.buttonIcon(@src(), if (run.status == .idle) "关闭实例" else "停止并关闭实例", dvui.entypo.cross, .{}, .{}, .{
            .min_size_content = .{ .w = 12, .h = 12 },
            .max_size_content = .{ .w = 12, .h = 12 },
            .padding = .all(6),
            .margin = .{ .x = 8 },
            .corners = .round(8),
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
}

fn scrollRunsToActive(state: *st_mod.State, row_height: f32, viewport_height: f32) void {
    if (!state.runs_scroll_to_active) return;
    state.runs_scroll_to_active = false;

    const active = state.activeRun() orelse return;
    var index: usize = 0;
    for (state.runs.items, 0..) |run, i| {
        if (run == active) {
            index = i;
            break;
        }
    }

    const max = state.runs_scroll.scrollMax(.vertical);
    const idx: f32 = @floatFromInt(index);
    const target = @max(0, @min(max, idx * row_height - (viewport_height - row_height) * 0.5));
    state.runs_scroll.viewport.y = target;
    dvui.refresh(null, @src(), null);
}

fn thinDivider() void {
    var line = dvui.box(@src(), .{}, .{
        .expand = .horizontal,
        .min_size_content = .{ .h = 1 },
        .background = true,
        .color_fill = .{ .color = theme.colors.border_soft },
        .margin = .{ .y = 6 },
        .padding = .{},
        .border = .{},
    });
    line.deinit();
}

fn countText(buffer: []u8, value: f32) []const u8 {
    const count: u64 = @intFromFloat(@max(value, 0));
    return std.fmt.bufPrint(buffer, "{d}", .{count}) catch "0";
}

fn watchModeLabel(run: *const st_mod.RunInstance) []const u8 {
    if (run.watch_mode == .events) {
        return if (run.degraded) "已降级为轮询" else "事件监听";
    }
    return "每 1 秒扫描";
}

fn drawLogs(state: *st_mod.State) void {
    const run = state.activeRun();

    var opts = comp.card();
    opts.expand = .both;
    opts.padding = .all(10);

    var card = dvui.box(@src(), .{ .dir = .vertical }, opts);
    defer card.deinit();

    {
        var head = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .expand = .horizontal,
        });
        defer head.deinit();

        dvui.labelNoFmt(@src(), "运行日志", .{}, .{
            .font = dvui.Font.theme(.heading).withSize(12),
            .color_text = .{ .color = theme.colors.text },
            .margin = .{ .w = 8 },
            .gravity_y = 0.5,
        });

        if (run) |active| {
            var name_buf: [48]u8 = undefined;
            const name_text = comp.shortenPath(&name_buf, active.preset_name.items, 32);
            comp.pill(@src(), name_text, theme.colors.surface_alt, theme.colors.muted);

            var count_buf: [32]u8 = undefined;
            const count_text = std.fmt.bufPrint(&count_buf, "{d} 条", .{active.logs.items.len}) catch "";
            _ = dvui.spacer(@src(), .{ .min_size_content = .{ .w = 8 } });
            comp.pill(@src(), count_text, theme.colors.surface_alt, theme.colors.muted);
        }

        var limit_buf: [48]u8 = undefined;
        const limit_text = std.fmt.bufPrint(&limit_buf, "每个实例最多保留 {d} 条", .{st_mod.State.max_logs}) catch "";
        dvui.labelNoFmt(@src(), limit_text, .{}, .{
            .font = comp.smallFont(),
            .color_text = .{ .color = theme.colors.faint },
            .margin = .{ .x = 8 },
            .gravity_y = 0.5,
        });

        _ = dvui.spacer(@src(), .{ .expand = .horizontal });

        if (run) |active| {
            _ = dvui.checkbox(@src(), &active.auto_scroll, "自动滚动", .{
                .font = comp.smallFont(),
                .color_text = .{ .color = theme.colors.muted },
                .margin = .{ .w = 14 },
                .gravity_y = 0.5,
            });

            if (dvui.buttonIcon(@src(), "清空日志", dvui.entypo.trash, .{}, .{}, .{
                .min_size_content = .{ .w = 14, .h = 14 },
                .max_size_content = .{ .w = 14, .h = 14 },
                .padding = .all(7),
                .margin = .{},
                .corners = .round(9),
                .background = true,
                .color_fill = .{ .color = theme.colors.surface_alt },
                .color_border = .{ .color = theme.colors.border },
                .border = .all(1),
                .color_text = .{ .color = theme.colors.muted },
                .gravity_y = 0.5,
            })) {
                state.clearLogs();
            }
        }
    }

    thinDivider();

    {
        var scroll = dvui.scrollArea(@src(), .{
            .scroll_info = if (run) |active| &active.log_scroll else null,
            .vertical_bar = .auto_overlay,
        }, .{
            .expand = .both,
        });

        if (run == null) {
            drawEmptyLogs("还没有运行实例", "在页面上方选择预设并启动一个实例", dvui.entypo.controller_play);
        } else if (run.?.logs.items.len == 0) {
            drawEmptyLogs("还没有日志", "开始运行后，文件移动和错误会显示在这里", dvui.entypo.clock);
        } else {
            for (run.?.logs.items, 0..) |entry, index| {
                drawLogRow(@src(), entry, index);
            }
        }

        scroll.deinit();
    }

    if (run) |active| {
        if (active.auto_scroll and active.log_serial != active.last_log_serial) {
            active.log_scroll.scrollToFraction(.vertical, 1.0);
            dvui.refresh(null, @src(), null);
        }
        active.last_log_serial = active.log_serial;
    }
}

fn drawEmptyLogs(title: []const u8, hint_text: []const u8, icon: []const u8) void {
    var empty = dvui.box(@src(), .{ .dir = .vertical }, .{
        .expand = .horizontal,
        .padding = .{ .y = 14 },
    });
    defer empty.deinit();

    dvui.icon(@src(), "empty logs", icon, .{}, .{
        .min_size_content = .{ .w = 26, .h = 26 },
        .color_text = .{ .color = theme.colors.faint },
        .gravity_x = 0.5,
        .margin = .{ .h = 8 },
    });
    dvui.labelNoFmt(@src(), title, .{}, .{
        .font = dvui.Font.theme(.heading),
        .color_text = .{ .color = theme.colors.muted },
        .gravity_x = 0.5,
        .margin = .{},
    });
    dvui.labelNoFmt(@src(), hint_text, .{}, .{
        .font = comp.smallFont(),
        .color_text = .{ .color = theme.colors.faint },
        .gravity_x = 0.5,
        .margin = .{ .y = 4 },
    });
}

fn drawLogRow(src: std.builtin.SourceLocation, entry: st_mod.LogEntry, index: usize) void {
    const color = switch (entry.level) {
        .info => theme.colors.muted,
        .success => theme.colors.green,
        .warn => theme.colors.amber,
        .err => theme.colors.red,
        .scan => theme.colors.accent,
    };
    const has_background = entry.level == .err;

    var row = dvui.box(src, .{ .dir = .horizontal }, .{
        .expand = .horizontal,
        .id_extra = index,
        .padding = .{ .x = 8, .y = 4, .w = 8, .h = 4 },
        .margin = .{ .h = 2 },
        .corners = .round(7),
        .background = has_background,
        .color_fill = .{ .color = theme.colors.red.opacity(0.10) },
        .border = if (has_background) .all(1) else .{},
        .color_border = .{ .color = theme.colors.red_border.opacity(0.6) },
    });
    defer row.deinit();

    var time_buf: [8]u8 = undefined;
    const time_text = comp.formatElapsed(&time_buf, entry.elapsed_ms);
    dvui.labelNoFmt(@src(), time_text, .{}, .{
        .font = dvui.Font.theme(.mono).withSize(9),
        .color_text = .{ .color = theme.colors.faint },
        .min_size_content = .{ .w = 42 },
        .margin = .{ .w = 8 },
        .gravity_y = 0.5,
    });

    comp.dot(@src(), color, 6);

    dvui.labelNoFmt(@src(), entry.message, .{}, .{
        .font = dvui.Font.theme(.body).withSize(10),
        .color_text = .{ .color = color },
        .expand = .horizontal,
        .margin = .{ .x = 8 },
        .gravity_y = 0.5,
    });
}
