//! Run page: start/stop the watcher, live stats and the log console.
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
        .padding = .all(18),
        .margin = .{ .h = 14 },
        .box_shadow = .{
            .color = dvui.Color.black,
            .offset = .{ .x = 0, .y = 8 },
            .fade = 30,
            .alpha = 0.3,
        },
    });
    defer hero.deinit();

    const running = state.run.status != .idle;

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
                        .color_text = .{ .color = if (state.run.status == .stopping) theme.colors.amber else theme.colors.cyan },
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

                const status_label = switch (state.run.status) {
                    .idle => "已停止",
                    .running => "正在运行",
                    .stopping => "正在停止",
                };
                const status_color = switch (state.run.status) {
                    .idle => theme.colors.text,
                    .running => theme.colors.cyan,
                    .stopping => theme.colors.amber,
                };
                dvui.labelNoFmt(@src(), status_label, .{}, .{
                    .font = comp.titleFont().withSize(18),
                    .color_text = .{ .color = status_color },
                    .margin = .{},
                    .gravity_y = 0.5,
                });

                if (running) {
                    _ = dvui.spacer(@src(), .{ .min_size_content = .{ .w = 12 } });
                    const scan_label = if (state.run.scans > 0) "每 1 秒扫描一次" else "正在启动";
                    comp.pill(@src(), scan_label, dvui.Color.white.opacity(0.08), theme.colors.muted);
                }
            }

            const subtitle = if (running)
                if (state.run.running_name.items.len > 0)
                    state.run.running_name.items
                else
                    "正在监听工作目录"
            else if (state.run.selected_name.items.len > 0)
                state.run.selected_name.items
            else
                "尚未选择预设";

            dvui.labelNoFmt(@src(), subtitle, .{}, .{
                .font = dvui.Font.theme(.heading),
                .color_text = .{ .color = theme.colors.text },
                .margin = .{ .y = 5 },
            });
        }

        if (running) {
            const stopping = state.run.status == .stopping;
            if (dvui.buttonLabelAndIcon(@src(), .{
                .label = if (stopping) "正在停止…" else "停止运行",
                .tvg_bytes = dvui.entypo.controller_stop,
                .icon_first = true,
                .icon_label = "停止运行",
                .button_opts = .{ .grayed = stopping },
            }, .{
                .padding = .{ .x = 18, .y = 11, .w = 18, .h = 11 },
                .margin = .{ .x = 16 },
                .corners = .round(12),
                .border = .all(1),
                .color_border = .{ .color = theme.colors.red_border },
                .style = .control,
                .color_fill = .{ .color = theme.colors.red_soft },
                .color_text = .{ .color = theme.colors.red },
                .font = dvui.Font.theme(.body).withWeight(.bold),
                .gravity_y = 0.5,
            })) {
                state.requestStop();
            }
        } else {
            const has_preset = state.names().len > 0;
            if (dvui.buttonLabelAndIcon(@src(), .{
                .label = "开始运行",
                .tvg_bytes = dvui.entypo.controller_play,
                .icon_first = true,
                .icon_label = "开始运行",
                .button_opts = .{ .grayed = !has_preset },
            }, .{
                .padding = .{ .x = 20, .y = 12, .w = 20, .h = 12 },
                .margin = .{ .x = 16 },
                .corners = .round(12),
                .border = .all(0),
                .style = .control,
                .color_fill = .{ .color = theme.colors.accent },
                .color_text = .{ .color = dvui.Color.white },
                .font = dvui.Font.theme(.body).withWeight(.bold),
                .gravity_y = 0.5,
            })) {
                if (!has_preset) {
                    state.toastFmt("还没有预设，请先创建并保存一个预设", .{});
                } else {
                    state.startRun() catch |err| {
                        state.toastFmt("无法启动：{s}", .{st_mod.describeError(err)});
                    };
                }
            }
        }
    }

    {
        var summary_row = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .expand = .horizontal,
            .margin = .{ .y = 8 },
        });
        defer summary_row.deinit();

        if (state.run.summary_ok) {
            const prefix_text = if (state.run.summary_prefix.items.len > 0) state.run.summary_prefix.items else "（空）";
            const suffix_text = if (state.run.summary_suffix.items.len > 0) state.run.summary_suffix.items else "（空）";
            var work_buf: [64]u8 = undefined;
            var save_buf: [64]u8 = undefined;
            const work_text = comp.shortenPath(&work_buf, state.run.summary_work.items, 48);
            const save_text = comp.shortenPath(&save_buf, state.run.summary_save.items, 48);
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
            dvui.labelNoFmt(@src(), "选择预设后开始监听工作目录", .{}, .{
                .font = comp.smallFont(),
                .color_text = .{ .color = theme.colors.faint },
                .margin = .{},
            });
        }
    }

    {
        var picker = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .expand = .horizontal,
            .margin = .{ .y = 10 },
        });
        defer picker.deinit();

        dvui.labelNoFmt(@src(), "运行预设", .{}, .{
            .font = comp.smallFont(),
            .color_text = .{ .color = theme.colors.muted },
            .margin = .{ .w = 10 },
            .gravity_y = 0.5,
        });

        const names = state.names();
        if (names.len > 0) {
            if (dvui.currentWindow().arena().alloc([]const u8, names.len)) |entries| {
                for (names, 0..) |name, index| entries[index] = name;

                var selected: usize = 0;
                for (names, 0..) |name, index| {
                    if (std.mem.eql(u8, name, state.run.selected_name.items)) {
                        selected = index;
                        break;
                    }
                }
                if (selected >= names.len) selected = 0;

                const changed = dvui.dropdown(@src(), entries, .{ .choice = &selected }, .{}, .{
                    .min_size_content = .{ .w = 300 },
                    .max_size_content = .width(300),
                    .padding = .{ .x = 11, .y = 8, .w = 11, .h = 8 },
                    .margin = .{},
                    .corners = .round(10),
                    .color_fill = .{ .color = dvui.Color.white.opacity(0.07) },
                    .color_border = .{ .color = theme.colors.border },
                    .border = .all(1),
                    .font = dvui.Font.theme(.body),
                });
                if (changed and state.run.status == .idle) state.setRunPreset(names[selected]);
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

        if (names.len > 0 and state.run.output_dirs.items.len > 0) {
            _ = dvui.spacer(@src(), .{ .min_size_content = .{ .w = 18 } });

            dvui.labelNoFmt(@src(), "输出目录", .{}, .{
                .font = comp.smallFont(),
                .color_text = .{ .color = theme.colors.muted },
                .margin = .{ .w = 10 },
                .gravity_y = 0.5,
            });

            const outputs = state.run.output_dirs.items;
            if (dvui.currentWindow().arena().alloc([]const u8, outputs.len)) |entries| {
                for (outputs, 0..) |output, index| {
                    entries[index] = output;
                    if (dvui.currentWindow().arena().alloc(u8, 34)) |buf| {
                        entries[index] = comp.shortenPath(buf, output, 34);
                    } else |_| {}
                }

                var output_selected = @min(state.run.selected_output, outputs.len - 1);
                const output_changed = dvui.dropdown(@src(), entries, .{ .choice = &output_selected }, .{}, .{
                    .min_size_content = .{ .w = 280 },
                    .max_size_content = .width(280),
                    .padding = .{ .x = 11, .y = 8, .w = 11, .h = 8 },
                    .margin = .{},
                    .corners = .round(10),
                    .color_fill = .{ .color = dvui.Color.white.opacity(0.07) },
                    .color_border = .{ .color = theme.colors.border },
                    .border = .all(1),
                    .font = dvui.Font.theme(.body),
                });
                if (output_changed) state.setRunOutput(output_selected);
            } else |_| {}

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
                    state.setRunOutput((state.run.selected_output + 1) % outputs.len);
                }
            }

            if (state.run.selected_output == 0) {
                comp.pill(@src(), "默认", theme.colors.accent_soft, theme.colors.accent);
            }
        }

        _ = dvui.spacer(@src(), .{ .expand = .horizontal });
    }

    if (running) {
        const wave = comp.wave(@src(), "scan_wave", 1_600_000);
        dvui.progress(@src(), .{
            .percent = 0.14 + 0.28 * wave,
            .color = theme.colors.accent.opacity(0.85),
        }, .{
            .expand = .horizontal,
            .min_size_content = .{ .h = 4 },
            .max_size_content = .height(4),
            .corners = .round(1000),
            .margin = .{ .y = 10 },
            .color_fill = .{ .color = dvui.Color.white.opacity(0.10) },
        });
    }

    var scanned_buf: [32]u8 = undefined;
    var moved_buf: [32]u8 = undefined;
    var failed_buf: [32]u8 = undefined;

    {
        var stats_row = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .expand = .horizontal,
            .margin = .{ .y = 10 },
        });
        defer stats_row.deinit();

        comp.statTile(@src(), "扫描文件", countText(&scanned_buf, state.run.display_scanned), theme.colors.text, 12);
        comp.statTile(@src(), "已移动", countText(&moved_buf, state.run.display_moved), theme.colors.green, 12);
        comp.statTile(@src(), "失败", countText(&failed_buf, state.run.display_failed), theme.colors.red, 0);
    }
}

fn countText(buffer: []u8, value: f32) []const u8 {
    const count: u64 = @intFromFloat(@max(value, 0));
    return std.fmt.bufPrint(buffer, "{d}", .{count}) catch "0";
}

fn drawLogs(state: *st_mod.State) void {
    var opts = comp.card();
    opts.expand = .both;
    opts.padding = .all(16);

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

        var count_buf: [32]u8 = undefined;
        const count_text = std.fmt.bufPrint(&count_buf, "{d} 条", .{state.logs.items.len}) catch "";
        comp.pill(@src(), count_text, theme.colors.surface_alt, theme.colors.muted);

        var limit_buf: [48]u8 = undefined;
        const limit_text = std.fmt.bufPrint(&limit_buf, "最多保留 {d} 条", .{st_mod.State.max_logs}) catch "";
        dvui.labelNoFmt(@src(), limit_text, .{}, .{
            .font = comp.smallFont(),
            .color_text = .{ .color = theme.colors.faint },
            .margin = .{ .x = 8 },
            .gravity_y = 0.5,
        });

        _ = dvui.spacer(@src(), .{ .expand = .horizontal });

        _ = dvui.checkbox(@src(), &state.run.auto_scroll, "自动滚动", .{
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

    comp.divider(@src());

    {
        var scroll = dvui.scrollArea(@src(), .{
            .scroll_info = &state.run.log_scroll,
            .vertical_bar = .auto_overlay,
        }, .{
            .expand = .both,
        });

        if (state.logs.items.len == 0) {
            var empty = dvui.box(@src(), .{ .dir = .vertical }, .{
                .expand = .horizontal,
                .padding = .{ .y = 14 },
            });
            defer empty.deinit();

            dvui.icon(@src(), "empty logs", dvui.entypo.clock, .{}, .{
                .min_size_content = .{ .w = 26, .h = 26 },
                .color_text = .{ .color = theme.colors.faint },
                .gravity_x = 0.5,
                .margin = .{ .h = 8 },
            });
            dvui.labelNoFmt(@src(), "还没有日志", .{}, .{
                .font = dvui.Font.theme(.heading),
                .color_text = .{ .color = theme.colors.muted },
                .gravity_x = 0.5,
                .margin = .{},
            });
            dvui.labelNoFmt(@src(), "开始运行后，文件移动和错误会显示在这里", .{}, .{
                .font = comp.smallFont(),
                .color_text = .{ .color = theme.colors.faint },
                .gravity_x = 0.5,
                .margin = .{ .y = 4 },
            });
        } else {
            for (state.logs.items, 0..) |entry, index| {
                drawLogRow(@src(), entry, index);
            }
        }

        scroll.deinit();
    }

    if (state.run.auto_scroll and state.log_serial != state.run.last_log_serial) {
        state.run.log_scroll.scrollToFraction(.vertical, 1.0);
    }
    state.run.last_log_serial = state.log_serial;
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
