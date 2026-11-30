//! Preset management page: list on the left, editor on the right.
const std = @import("std");
const dvui = @import("dvui");
const st_mod = @import("../state.zig");
const comp = @import("../components.zig");
const theme = @import("../theme.zig");
const drop = @import("../drop.zig");

pub fn draw(state: *st_mod.State) void {
    var page = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .expand = .both,
    });
    defer page.deinit();

    drawList(state);
    drawEditor(state);
}

fn drawList(state: *st_mod.State) void {
    const names = state.names();

    var opts = comp.card();
    opts.min_size_content = .{ .w = 268 };
    opts.max_size_content = .width(268);
    opts.expand = .vertical;
    opts.padding = .all(14);
    opts.margin = .{ .w = 16 };

    var card = dvui.box(@src(), .{ .dir = .vertical }, opts);
    defer card.deinit();

    {
        var head = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .expand = .horizontal,
        });
        defer head.deinit();

        dvui.labelNoFmt(@src(), "预设", .{}, .{
            .font = dvui.Font.theme(.heading).withSize(12),
            .color_text = .{ .color = theme.colors.text },
            .margin = .{ .w = 8 },
            .gravity_y = 0.5,
        });

        var count_buf: [32]u8 = undefined;
        const count_text = std.fmt.bufPrint(&count_buf, "{d} 个", .{names.len}) catch "";
        comp.pill(@src(), count_text, theme.colors.surface_alt, theme.colors.muted);

        _ = dvui.spacer(@src(), .{ .expand = .horizontal });

        if (dvui.buttonIcon(@src(), "刷新预设列表", dvui.entypo.cycle, .{}, .{}, .{
            .min_size_content = .{ .w = 15, .h = 15 },
            .max_size_content = .{ .w = 15, .h = 15 },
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
            state.refreshPresets() catch |err| {
                state.toastFmt("刷新失败：{s}", .{st_mod.describeError(err)});
            };
        }
    }

    drawImportZone();

    {
        var scroll = dvui.scrollArea(@src(), .{
            .vertical = .auto,
            .horizontal = .none,
            .vertical_bar = .auto,
        }, .{
            .expand = .both,
            .margin = .{ .y = 12 },
        });
        defer scroll.deinit();

        if (names.len == 0) {
            var empty = dvui.box(@src(), .{ .dir = .vertical }, .{
                .expand = .horizontal,
                .padding = .{ .y = 28 },
                .gravity_x = 0.5,
            });
            defer empty.deinit();

            dvui.icon(@src(), "empty presets", dvui.entypo.folder, .{}, .{
                .min_size_content = .{ .w = 30, .h = 30 },
                .color_text = .{ .color = theme.colors.faint },
                .gravity_x = 0.5,
                .margin = .{ .h = 8 },
            });
            dvui.labelNoFmt(@src(), "还没有预设", .{}, .{
                .font = dvui.Font.theme(.heading),
                .color_text = .{ .color = theme.colors.muted },
                .gravity_x = 0.5,
                .margin = .{},
            });
            dvui.labelNoFmt(@src(), "点击下方按钮创建第一个预设", .{}, .{
                .font = comp.smallFont(),
                .color_text = .{ .color = theme.colors.faint },
                .gravity_x = 0.5,
                .margin = .{ .y = 4 },
            });
        } else {
            for (names, 0..) |name, index| {
                const selected = state.editor.original_name != null and
                    std.mem.eql(u8, state.editor.original_name.?, name);

                if (comp.iconTextButton(@src(), name, dvui.entypo.folder, .{
                    .id_extra = index,
                    .expand = .horizontal,
                    .margin = .{ .h = 6 },
                    .padding = .{ .x = 11, .y = 9, .w = 10, .h = 9 },
                    .corners = .round(10),
                    .border = .all(0),
                    .style = .control,
                    .color_fill = .{ .color = if (selected) theme.colors.accent_soft else theme.colors.surface_alt },
                    .color_text = .{ .color = if (selected) theme.colors.accent else theme.colors.text },
                    .font = dvui.Font.theme(.body),
                })) {
                    state.selectPreset(index);
                }
            }
        }
    }

    if (dvui.buttonLabelAndIcon(@src(), .{
        .label = "新建预设",
        .tvg_bytes = dvui.entypo.plus,
        .icon_first = true,
        .icon_label = "新建预设",
    }, .{
        .expand = .horizontal,
        .margin = .{ .y = 8 },
        .padding = .{ .x = 12, .y = 9, .w = 12, .h = 9 },
        .corners = .round(10),
        .border = .all(0),
        .style = .control,
        .color_fill = .{ .color = theme.colors.accent },
        .color_text = .{ .color = dvui.Color.white },
        .font = dvui.Font.theme(.body).withWeight(.bold),
    })) {
        state.newPreset();
    }
}

fn drawImportZone() void {
    const active = drop.isDragging();
    const glow = if (active) comp.wave(@src(), "drop_glow", 900_000) else 0.0;
    const accent = theme.colors.accent.lerp(dvui.Color.white, 0.18 * glow);

    var zone = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .expand = .horizontal,
        .background = true,
        .color_fill = .{ .color = if (active) theme.colors.accent_soft else theme.colors.surface_alt },
        .border = .all(1),
        .color_border = .{ .color = if (active) accent else theme.colors.border },
        .corners = .round(12),
        .padding = .{ .x = 10, .y = 8, .w = 10, .h = 8 },
        .margin = .{ .y = 8 },
    });
    defer zone.deinit();

    dvui.icon(@src(), "import json", dvui.entypo.upload, .{}, .{
        .min_size_content = .{ .w = 17, .h = 17 },
        .color_text = .{ .color = if (active) accent else theme.colors.muted },
        .margin = .{ .w = 10 },
        .gravity_y = 0.5,
    });

    {
        var text = dvui.box(@src(), .{ .dir = .vertical }, .{
            .expand = .horizontal,
            .gravity_y = 0.5,
        });
        defer text.deinit();

        dvui.labelNoFmt(@src(), if (active) "松开以导入 JSON" else "拖入旧版 JSON", .{}, .{
            .font = comp.smallFont().withWeight(.bold),
            .color_text = .{ .color = if (active) accent else theme.colors.text },
            .margin = .{},
        });
        dvui.labelNoFmt(@src(), "自动识别并保存为预设", .{}, .{
            .font = comp.smallFont().withSize(8),
            .color_text = .{ .color = theme.colors.faint },
            .margin = .{ .y = 1 },
        });
    }
}

fn drawEditor(state: *st_mod.State) void {
    var opts = comp.card();
    opts.expand = .both;
    opts.padding = .all(20);

    var card = dvui.box(@src(), .{ .dir = .vertical }, opts);
    defer card.deinit();

    drawEditorHeader(state);
    comp.divider(@src());

    {
        var scroll = dvui.scrollArea(@src(), .{
            .vertical = .auto,
            .horizontal = .none,
            .vertical_bar = .auto,
        }, .{
            .expand = .both,
        });
        defer scroll.deinit();

        drawBasicFields(state);
        comp.divider(@src());
        drawOutputDirs(state);
        comp.divider(@src());
        drawRules(state);
    }
}

fn drawEditorHeader(state: *st_mod.State) void {
    var save_clicked = false;
    var duplicate_clicked = false;
    var delete_clicked = false;
    var arm_delete = false;

    {
        var head = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .expand = .horizontal,
        });
        defer head.deinit();

        {
            var name_col = dvui.box(@src(), .{ .dir = .vertical }, .{
                .expand = .horizontal,
                .gravity_y = 0.5,
            });
            defer name_col.deinit();

            dvui.labelNoFmt(@src(), "预设名称", .{}, .{
                .font = comp.smallFont(),
                .color_text = .{ .color = theme.colors.muted },
                .margin = .{ .h = 5 },
            });

            var te = dvui.textEntry(@src(), .{
                .text = .{ .array_list = .{ .backing = &state.editor.name, .allocator = state.gpa } },
                .placeholder = "给预设起个名字",
            }, .{
                .expand = .horizontal,
                .font = dvui.Font.theme(.heading).withSize(13),
                .padding = .{ .x = 10, .y = 8, .w = 10, .h = 8 },
                .margin = .{},
                .color_fill = .{ .color = theme.colors.surface_alt },
                .color_border = .{ .color = theme.colors.border },
            });
            const name_changed = te.text_changed;
            te.deinit();
            if (name_changed) state.editor.dirty = true;
        }

        _ = dvui.spacer(@src(), .{ .min_size_content = .{ .w = 10 } });

        if (state.editor.dirty) {
            comp.pill(@src(), "未保存", theme.colors.amber_soft, theme.colors.amber);
        }

        if (dvui.buttonLabelAndIcon(@src(), .{
            .label = "保存",
            .tvg_bytes = dvui.entypo.check,
            .icon_first = true,
            .icon_label = "保存预设",
        }, .{
            .margin = .{ .x = 12 },
            .padding = .{ .x = 14, .y = 9, .w = 14, .h = 9 },
            .corners = .round(10),
            .border = .all(0),
            .style = .control,
            .color_fill = .{ .color = theme.colors.accent },
            .color_text = .{ .color = dvui.Color.white },
            .font = dvui.Font.theme(.body).withWeight(.bold),
            .gravity_y = 0.5,
        })) {
            save_clicked = true;
        }

        if (!state.editor.is_new) {
            if (dvui.button(@src(), "创建副本", .{}, .{
                .margin = .{ .x = 8 },
                .padding = .{ .x = 12, .y = 9, .w = 12, .h = 9 },
                .corners = .round(10),
                .border = .all(1),
                .color_border = .{ .color = theme.colors.border },
                .style = .control,
                .color_fill = .{ .color = theme.colors.surface_alt },
                .color_text = .{ .color = theme.colors.text },
                .font = dvui.Font.theme(.body),
                .gravity_y = 0.5,
            })) {
                duplicate_clicked = true;
            }
        }

        if (!state.editor.is_new) {
            if (state.editor.confirmDeleteActive()) {
                if (dvui.buttonLabelAndIcon(@src(), .{
                    .label = "确认删除",
                    .tvg_bytes = dvui.entypo.trash,
                    .icon_first = true,
                }, .{
                    .margin = .{ .x = 8 },
                    .padding = .{ .x = 12, .y = 9, .w = 12, .h = 9 },
                    .corners = .round(10),
                    .border = .all(1),
                    .color_border = .{ .color = theme.colors.red_border },
                    .style = .control,
                    .color_fill = .{ .color = theme.colors.red_soft },
                    .color_text = .{ .color = theme.colors.red },
                    .font = dvui.Font.theme(.body).withWeight(.bold),
                    .gravity_y = 0.5,
                })) {
                    delete_clicked = true;
                }
            } else if (dvui.buttonIcon(@src(), "删除预设", dvui.entypo.trash, .{}, .{}, .{
                .min_size_content = .{ .w = 15, .h = 15 },
                .max_size_content = .{ .w = 15, .h = 15 },
                .padding = .all(9),
                .margin = .{ .x = 8 },
                .corners = .round(10),
                .background = true,
                .color_fill = .{ .color = theme.colors.surface_alt },
                .color_border = .{ .color = theme.colors.border },
                .border = .all(1),
                .color_text = .{ .color = theme.colors.red },
                .gravity_y = 0.5,
            })) {
                arm_delete = true;
            }
        }
    }

    if (save_clicked) {
        var saved_ok = true;
        state.saveEditor() catch |err| {
            saved_ok = false;
            state.toastFmt("保存失败：{s}", .{st_mod.describeError(err)});
        };
        if (saved_ok) {
            state.toastFmt("已保存预设「{s}」", .{state.editor.name.items});
        }
    }
    if (duplicate_clicked) {
        state.duplicateCurrent() catch |err| {
            state.toastFmt("创建副本失败：{s}", .{st_mod.describeError(err)});
        };
    }
    if (arm_delete) {
        state.editor.confirm_delete_until_ns = dvui.frameTimeNS() + 3 * std.time.ns_per_s;
    }
    if (delete_clicked) {
        state.deleteCurrent() catch |err| {
            state.toastFmt("删除失败：{s}", .{st_mod.describeError(err)});
        };
    }
}

fn drawBasicFields(state: *st_mod.State) void {
    comp.sectionTitle(@src(), "基本设置");

    {
        var rows = dvui.box(@src(), .{ .dir = .vertical }, .{
            .expand = .horizontal,
            .margin = .{ .y = 12 },
        });
        defer rows.deinit();

        if (field(@src(), state, "工作目录", &state.editor.work_dir, "例如 in", 0, true)) {
            state.editor.dirty = true;
        }

        _ = dvui.spacer(@src(), .{ .min_size_content = .{ .h = 8 } });

        if (field(@src(), state, "默认输出目录", &state.editor.save_dir, "例如 out", 0, true)) {
            state.editor.dirty = true;
        }
    }

    {
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .expand = .horizontal,
            .margin = .{ .h = 6 },
        });
        defer row.deinit();

        if (field(@src(), state, "文件名前缀", &state.editor.prefix, "例如 nv20", 14, false)) {
            state.editor.dirty = true;
        }
        if (field(@src(), state, "文件名后缀", &state.editor.suffix, "例如 .png，留空表示不限", 0, false)) {
            state.editor.dirty = true;
        }
    }
}

fn field(
    src: std.builtin.SourceLocation,
    state: *st_mod.State,
    label_text: []const u8,
    backing: *std.ArrayList(u8),
    placeholder: []const u8,
    margin_right: f32,
    keep_tail: bool,
) bool {
    var col = dvui.box(src, .{ .dir = .vertical }, .{
        .expand = .horizontal,
        .margin = .{ .w = margin_right },
    });
    defer col.deinit();

    dvui.labelNoFmt(@src(), label_text, .{}, .{
        .font = comp.smallFont(),
        .color_text = .{ .color = theme.colors.muted },
        .margin = .{ .h = 5 },
    });

    var te = textEntryBacked(@src(), state.gpa, backing, placeholder, .{
        .expand = .horizontal,
        .id_extra = state.editor_serial,
        .padding = .{ .x = 10, .y = 8, .w = 10, .h = 8 },
        .margin = .{},
        .color_fill = .{ .color = theme.colors.surface_alt },
        .color_border = .{ .color = theme.colors.border },
    }, keep_tail);
    const changed = te.text_changed;
    if (keep_tail) {
        comp.pathTooltip(@src(), te.data().borderRectScale().r, te.textGet());
    }
    te.deinit();
    return changed;
}

/// A text entry backed by an ArrayList.  When `keep_tail` is true and the
/// widget is not focused, the cursor is placed at the end so long paths show
/// their most useful (rightmost) part.
fn textEntryBacked(
    src: std.builtin.SourceLocation,
    allocator: std.mem.Allocator,
    backing: *std.ArrayList(u8),
    placeholder: []const u8,
    opts: dvui.Options,
    keep_tail: bool,
) *dvui.TextEntryWidget {
    var te = dvui.widgetAlloc(dvui.TextEntryWidget);
    te.init(src, .{
        .text = .{ .array_list = .{ .backing = backing, .allocator = allocator } },
        .placeholder = placeholder,
    }, opts);

    const focused = te.data().id == dvui.focusedWidgetId();
    const pressed = pointerPressedInside(te);

    if (keep_tail) {
        if (focused) {
            // Focused fields keep the cursor wherever the user put it.  Reset
            // the flag so losing focus snaps back to the tail once.
            dvui.dataSet(null, te.data().id, "_sorter_tail_done", false);
        } else if (!pressed) {
            const done = dvui.dataGet(null, te.data().id, "_sorter_tail_done", bool) orelse false;
            const end = te.textGet().len;
            if (!done or te.textLayout.selection.cursor != end) {
                te.textLayout.selection.moveCursor(end, false);
                // Scroll on the next frame, after the text layout has measured
                // the content width.  Doing it immediately is too early.
                te.textLayout.scroll_to_cursor_next_frame = true;
                dvui.dataSet(null, te.data().id, "_sorter_tail_done", true);
            }
        }
    }

    te.processEvents();
    te.draw();
    return te;
}

/// True if a pointer press in this frame landed on `te`.  In that case the
/// click should decide the cursor position; do not snap it to the end.
fn pointerPressedInside(te: *dvui.TextEntryWidget) bool {
    const rect = te.data().borderRectScale().r;
    for (dvui.events()) |*event| {
        switch (event.evt) {
            .mouse => |mouse| {
                if (mouse.action == .press and mouse.button.pointer() and rect.contains(mouse.p)) {
                    return true;
                }
            },
            else => {},
        }
    }
    return false;
}

fn drawOutputDirs(state: *st_mod.State) void {
    var add_requested = false;

    {
        var head = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .expand = .horizontal,
        });
        defer head.deinit();

        {
            var titles = dvui.box(@src(), .{ .dir = .vertical }, .{
                .expand = .horizontal,
                .gravity_y = 0.5,
            });
            defer titles.deinit();

            comp.sectionTitle(@src(), "其他输出目录");
            comp.hint(@src(), "第一个输出目录为默认；运行时可在运行页快速切换");
        }

        if (dvui.buttonLabelAndIcon(@src(), .{
            .label = "添加输出目录",
            .tvg_bytes = dvui.entypo.plus,
            .icon_first = true,
            .icon_label = "添加输出目录",
        }, .{
            .padding = .{ .x = 12, .y = 7, .w = 12, .h = 7 },
            .margin = .{},
            .corners = .round(10),
            .border = .all(1),
            .color_border = .{ .color = theme.colors.border },
            .style = .control,
            .color_fill = .{ .color = theme.colors.surface_alt },
            .color_text = .{ .color = theme.colors.text },
            .font = dvui.Font.theme(.body),
            .gravity_y = 0.5,
        })) {
            add_requested = true;
        }
    }

    if (state.editor.extra_save_dirs.items.len == 0) {
        dvui.labelNoFmt(@src(), "还没有其他输出目录，默认只使用上面的输出目录。", .{}, .{
            .font = comp.smallFont(),
            .color_text = .{ .color = theme.colors.faint },
            .margin = .{ .y = 10, .h = 6 },
        });
    }

    var remove_index: ?usize = null;
    for (state.editor.extra_save_dirs.items, 0..) |*dir, index| {
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .expand = .horizontal,
            .background = true,
            .color_fill = .{ .color = theme.colors.surface_alt },
            .border = .all(1),
            .color_border = .{ .color = theme.colors.border_soft },
            .corners = .round(10),
            .padding = .all(8),
            .margin = .{ .h = 6 },
            .id_extra = index,
        });
        defer row.deinit();

        var label_buf: [32]u8 = undefined;
        const label_text = std.fmt.bufPrint(&label_buf, "备选 {d}", .{index + 2}) catch "备选";
        dvui.labelNoFmt(@src(), label_text, .{}, .{
            .font = comp.smallFont(),
            .color_text = .{ .color = theme.colors.muted },
            .min_size_content = .{ .w = 50 },
            .margin = .{ .x = 6 },
            .gravity_y = 0.5,
        });

        var te = textEntryBacked(@src(), state.gpa, dir, "例如 out2", .{
            .expand = .horizontal,
            .id_extra = state.editor_serial * 1000 + index,
            .padding = .{ .x = 8, .y = 6, .w = 8, .h = 6 },
            .margin = .{ .x = 8 },
            .color_fill = .{ .color = theme.colors.surface },
            .color_border = .{ .color = theme.colors.border },
            .font = dvui.Font.theme(.body),
        }, true);
        const changed = te.text_changed;
        comp.pathTooltip(@src(), te.data().borderRectScale().r, dir.items);
        te.deinit();
        if (changed) state.editor.dirty = true;

        if (dvui.buttonIcon(@src(), "删除这个输出目录", dvui.entypo.trash, .{}, .{}, .{
            .id_extra = index,
            .min_size_content = .{ .w = 13, .h = 13 },
            .max_size_content = .{ .w = 13, .h = 13 },
            .padding = .all(7),
            .margin = .{ .x = 8 },
            .corners = .round(8),
            .background = true,
            .color_fill = .{ .color = theme.colors.surface },
            .color_border = .{ .color = theme.colors.border },
            .border = .all(1),
            .color_text = .{ .color = theme.colors.red },
            .gravity_y = 0.5,
        })) {
            remove_index = index;
        }
    }

    if (add_requested) {
        var dir: std.ArrayList(u8) = .empty;
        state.editor.extra_save_dirs.append(state.gpa, dir) catch {
            dir.deinit(state.gpa);
            state.toastFmt("内存不足，无法添加输出目录", .{});
        };
        state.editor.dirty = true;
    }

    if (remove_index) |index| {
        var removed = state.editor.extra_save_dirs.orderedRemove(index);
        removed.deinit(state.gpa);
        state.editor.dirty = true;
    }
}

fn drawRules(state: *st_mod.State) void {
    var add_requested = false;

    {
        var head = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .expand = .horizontal,
        });
        defer head.deinit();

        {
            var titles = dvui.box(@src(), .{ .dir = .vertical }, .{
                .expand = .horizontal,
                .gravity_y = 0.5,
            });
            defer titles.deinit();

            comp.sectionTitle(@src(), "分类规则");
            comp.hint(@src(), "编号是闭区间，多条规则重叠时第一条生效");
        }

        if (dvui.buttonLabelAndIcon(@src(), .{
            .label = "添加规则",
            .tvg_bytes = dvui.entypo.plus,
            .icon_first = true,
            .icon_label = "添加分类规则",
        }, .{
            .padding = .{ .x = 12, .y = 7, .w = 12, .h = 7 },
            .margin = .{},
            .corners = .round(10),
            .border = .all(1),
            .color_border = .{ .color = theme.colors.border },
            .style = .control,
            .color_fill = .{ .color = theme.colors.surface_alt },
            .color_text = .{ .color = theme.colors.text },
            .font = dvui.Font.theme(.body),
            .gravity_y = 0.5,
        })) {
            add_requested = true;
        }
    }

    {
        var header = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .expand = .horizontal,
            .margin = .{ .y = 12, .h = 4 },
        });
        defer header.deinit();

        dvui.labelNoFmt(@src(), "目录", .{}, .{
            .font = comp.smallFont(),
            .color_text = .{ .color = theme.colors.faint },
            .expand = .horizontal,
            .margin = .{ .x = 8 },
        });
        dvui.labelNoFmt(@src(), "起始编号", .{}, .{
            .font = comp.smallFont(),
            .color_text = .{ .color = theme.colors.faint },
            .min_size_content = .{ .w = 74 },
            .margin = .{ .x = 16 },
        });
        dvui.labelNoFmt(@src(), "结束编号", .{}, .{
            .font = comp.smallFont(),
            .color_text = .{ .color = theme.colors.faint },
            .min_size_content = .{ .w = 74 },
            .margin = .{},
        });
        _ = dvui.spacer(@src(), .{ .min_size_content = .{ .w = 38 } });
    }

    if (state.editor.rules.items.len == 0) {
        dvui.labelNoFmt(@src(), "还没有规则，添加一条来定义编号区间。", .{}, .{
            .font = comp.smallFont(),
            .color_text = .{ .color = theme.colors.faint },
            .margin = .{ .y = 10, .h = 6 },
        });
    }

    var remove_index: ?usize = null;
    for (state.editor.rules.items, 0..) |*rule, index| {
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .expand = .horizontal,
            .background = true,
            .color_fill = .{ .color = theme.colors.surface_alt },
            .border = .all(1),
            .color_border = .{ .color = theme.colors.border_soft },
            .corners = .round(10),
            .padding = .all(8),
            .margin = .{ .h = 6 },
            .id_extra = index,
        });
        defer row.deinit();

        var dir_entry = dvui.textEntry(@src(), .{
            .text = .{ .array_list = .{ .backing = &rule.directory, .allocator = state.gpa } },
            .placeholder = "目录名，例如 攻击",
        }, .{
            .expand = .horizontal,
            .id_extra = index,
            .padding = .{ .x = 8, .y = 6, .w = 8, .h = 6 },
            .margin = .{},
            .color_fill = .{ .color = theme.colors.surface },
            .color_border = .{ .color = theme.colors.border },
            .font = dvui.Font.theme(.body),
        });
        const dir_changed = dir_entry.text_changed;
        dir_entry.deinit();
        if (dir_changed) state.editor.dirty = true;

        const start_result = dvui.textEntryNumber(@src(), i64, .{
            .value = &rule.start,
            .placeholder = "0",
        }, .{
            .id_extra = state.editor_serial * 100 + index,
            .min_size_content = .{ .w = 74 },
            .max_size_content = .width(74),
            .padding = .{ .x = 8, .y = 6, .w = 8, .h = 6 },
            .margin = .{ .x = 8 },
            .color_fill = .{ .color = theme.colors.surface },
            .color_border = .{ .color = theme.colors.border },
            .font = dvui.Font.theme(.body),
        });
        if (start_result.changed) state.editor.dirty = true;

        const end_result = dvui.textEntryNumber(@src(), i64, .{
            .value = &rule.end,
            .placeholder = "99",
        }, .{
            .id_extra = state.editor_serial * 100 + index,
            .min_size_content = .{ .w = 74 },
            .max_size_content = .width(74),
            .padding = .{ .x = 8, .y = 6, .w = 8, .h = 6 },
            .margin = .{},
            .color_fill = .{ .color = theme.colors.surface },
            .color_border = .{ .color = theme.colors.border },
            .font = dvui.Font.theme(.body),
        });
        if (end_result.changed) state.editor.dirty = true;

        if (dvui.buttonIcon(@src(), "删除这条规则", dvui.entypo.trash, .{}, .{}, .{
            .id_extra = index,
            .min_size_content = .{ .w = 13, .h = 13 },
            .max_size_content = .{ .w = 13, .h = 13 },
            .padding = .all(7),
            .margin = .{ .x = 8 },
            .corners = .round(8),
            .background = true,
            .color_fill = .{ .color = theme.colors.surface },
            .color_border = .{ .color = theme.colors.border },
            .border = .all(1),
            .color_text = .{ .color = theme.colors.red },
            .gravity_y = 0.5,
        })) {
            remove_index = index;
        }
    }

    if (add_requested) {
        var rule: st_mod.RuleEdit = .{ .start = 0, .end = 99 };
        state.editor.rules.append(state.gpa, rule) catch {
            rule.directory.deinit(state.gpa);
            state.toastFmt("内存不足，无法添加规则", .{});
        };
        state.editor.dirty = true;
    }

    if (remove_index) |index| {
        var removed = state.editor.rules.orderedRemove(index);
        removed.directory.deinit(state.gpa);
        state.editor.dirty = true;
    }

    {
        var hint_layout = dvui.textLayout(@src(), .{}, .{
            .expand = .horizontal,
            .margin = .{ .y = 12 },
        });
        defer hint_layout.deinit();
        hint_layout.addText(
            "文件名需要以「前缀 + 数字 + 后缀」命名，数字落在某个规则的闭区间内时，" ++
                "文件会被移动到「输出目录 / 规则目录 / 原文件名」。",
            .{
                .font = comp.smallFont(),
                .color_text = .{ .color = theme.colors.faint },
            },
        );
    }
}
