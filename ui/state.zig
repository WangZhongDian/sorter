//! Application state for the sorter UI: preset editing, the background
//! watcher thread, and the log buffer that connects the two.
const std = @import("std");
const dvui = @import("dvui");
const sorter = @import("sorter");

pub const Page = enum {
    presets,
    run,
};

pub const LogLevel = enum {
    info,
    success,
    warn,
    err,
    scan,
};

pub const LogEntry = struct {
    message: []u8,
    level: LogLevel = .info,
    elapsed_ms: i64 = 0,
};

pub const RuleEdit = struct {
    directory: std.ArrayList(u8) = .empty,
    start: i64 = 0,
    end: i64 = 0,
};

pub const Editor = struct {
    is_new: bool = true,
    original_name: ?[]u8 = null,
    name: std.ArrayList(u8) = .empty,
    work_dir: std.ArrayList(u8) = .empty,
    save_dir: std.ArrayList(u8) = .empty,
    extra_save_dirs: std.ArrayList(std.ArrayList(u8)) = .empty,
    prefix: std.ArrayList(u8) = .empty,
    suffix: std.ArrayList(u8) = .empty,
    rules: std.ArrayList(RuleEdit) = .empty,
    dirty: bool = false,
    confirm_delete_until_ns: i128 = 0,

    pub fn deinit(self: *Editor, gpa: std.mem.Allocator) void {
        self.clear(gpa);
    }

    pub fn clear(self: *Editor, gpa: std.mem.Allocator) void {
        if (self.original_name) |name| gpa.free(name);
        self.original_name = null;
        self.name.deinit(gpa);
        self.work_dir.deinit(gpa);
        self.save_dir.deinit(gpa);
        for (self.extra_save_dirs.items) |*dir| dir.deinit(gpa);
        self.extra_save_dirs.deinit(gpa);
        self.prefix.deinit(gpa);
        self.suffix.deinit(gpa);
        for (self.rules.items) |*rule| rule.directory.deinit(gpa);
        self.rules.deinit(gpa);
        self.* = .{};
    }

    pub fn loadFromConfig(
        self: *Editor,
        gpa: std.mem.Allocator,
        name: []const u8,
        config: *const sorter.Config,
    ) !void {
        self.clear(gpa);
        errdefer self.clear(gpa);

        self.is_new = false;
        self.original_name = try gpa.dupe(u8, name);
        try self.name.appendSlice(gpa, name);
        try self.work_dir.appendSlice(gpa, config.work_dir);
        try self.save_dir.appendSlice(gpa, config.save_dir);
        for (config.extra_save_dirs) |dir| {
            var extra: std.ArrayList(u8) = .empty;
            errdefer extra.deinit(gpa);
            try extra.appendSlice(gpa, dir);
            try self.extra_save_dirs.append(gpa, extra);
        }
        try self.prefix.appendSlice(gpa, config.prefix);
        try self.suffix.appendSlice(gpa, config.suffix);

        for (config.rules) |rule| {
            var edit: RuleEdit = .{ .start = rule.start, .end = rule.end };
            errdefer edit.directory.deinit(gpa);
            try edit.directory.appendSlice(gpa, rule.directory);
            try self.rules.append(gpa, edit);
        }
    }

    pub fn confirmDeleteActive(self: *const Editor) bool {
        return self.confirm_delete_until_ns > dvui.frameTimeNS();
    }
};

const Shared = struct {
    mutex: std.Io.Mutex = .init,
    logs: std.ArrayList(LogEntry) = .empty,
    total: sorter.SortStats = .{},
    scans: usize = 0,
    finished: bool = false,
};

const RunContext = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    config: sorter.Config,
    shared: *Shared,
    stop: *std.atomic.Value(bool),
    output_choice: *std.atomic.Value(usize),
    started_ns: i96,
    preset_name: []u8,
    interval_ns: i96 = sorter.default_interval.nanoseconds,
};

pub const RunStatus = enum {
    idle,
    running,
    stopping,
};

pub const RunState = struct {
    status: RunStatus = .idle,
    stop: std.atomic.Value(bool) = .init(false),
    thread: ?std.Thread = null,
    shared: ?*Shared = null,
    stats: sorter.SortStats = .{},
    scans: usize = 0,
    selected_name: std.ArrayList(u8) = .empty,
    running_name: std.ArrayList(u8) = .empty,
    summary_work: std.ArrayList(u8) = .empty,
    summary_save: std.ArrayList(u8) = .empty,
    summary_prefix: std.ArrayList(u8) = .empty,
    summary_suffix: std.ArrayList(u8) = .empty,
    summary_ok: bool = false,
    /// Output directories for the selected/running preset. Index 0 is default.
    output_dirs: std.ArrayList([]u8) = .empty,
    selected_output: usize = 0,
    output_choice: std.atomic.Value(usize) = .init(0),
    auto_scroll: bool = true,
    log_scroll: dvui.ScrollInfo = .{},
    last_log_serial: u64 = 0,
    display_scanned: f32 = 0,
    display_moved: f32 = 0,
    display_failed: f32 = 0,

    pub fn deinit(self: *RunState, gpa: std.mem.Allocator, io: std.Io) void {
        if (self.thread) |thread| {
            self.stop.store(true, .release);
            thread.join();
            self.thread = null;
        }
        if (self.shared) |shared| {
            shared.mutex.lockUncancelable(io);
            for (shared.logs.items) |entry| gpa.free(entry.message);
            shared.logs.deinit(gpa);
            shared.mutex.unlock(io);
            gpa.destroy(shared);
            self.shared = null;
        }
        self.selected_name.deinit(gpa);
        self.running_name.deinit(gpa);
        self.summary_work.deinit(gpa);
        self.summary_save.deinit(gpa);
        self.summary_prefix.deinit(gpa);
        self.summary_suffix.deinit(gpa);
        for (self.output_dirs.items) |dir| gpa.free(dir);
        self.output_dirs.deinit(gpa);
    }

    pub fn updateDisplay(self: *RunState) void {
        const dt = dvui.secondsSinceLastFrame();
        var animating = false;
        animating = approach(&self.display_scanned, @floatFromInt(self.stats.scanned), dt) or animating;
        animating = approach(&self.display_moved, @floatFromInt(self.stats.moved), dt) or animating;
        animating = approach(&self.display_failed, @floatFromInt(self.stats.failed), dt) or animating;
        if (animating) dvui.refresh(null, @src(), null);
    }
};

fn approach(value: *f32, target: f32, dt: f32) bool {
    const diff = target - value.*;
    if (@abs(diff) < 0.5) {
        value.* = target;
        return false;
    }
    value.* += diff * @min(1.0, dt * 9.0);
    return true;
}

pub const State = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    store: sorter.PresetStore,
    page: Page = .presets,
    page_serial: usize = 1,
    editor_serial: usize = 1,
    presets: ?[][]u8 = null,
    editor: Editor = .{},
    run: RunState = .{},
    logs: std.ArrayList(LogEntry) = .empty,
    log_serial: u64 = 0,
    toast_serial: usize = 0,

    pub const max_logs = 50;
    const max_queued_logs = 600;

    pub fn init(gpa: std.mem.Allocator, io: std.Io) !*State {
        const self = try gpa.create(State);
        errdefer gpa.destroy(self);
        self.* = .{
            .gpa = gpa,
            .io = io,
            .store = undefined,
        };
        self.store = try initStore(gpa, io);

        self.refreshPresets() catch |err| {
            std.log.warn("failed to list presets: {s}", .{@errorName(err)});
        };

        if (self.names().len > 0) {
            self.selectPreset(0);
        } else {
            self.newPreset();
        }
        return self;
    }

    pub fn deinit(self: *State) void {
        self.run.deinit(self.gpa, self.io);
        self.editor.deinit(self.gpa);
        self.freePresets();
        for (self.logs.items) |entry| self.gpa.free(entry.message);
        self.logs.deinit(self.gpa);
        self.store.deinit();
        self.gpa.destroy(self);
    }

    fn initStore(gpa: std.mem.Allocator, io: std.Io) !sorter.PresetStore {
        if (dvui.App.main_init) |main_init| {
            return sorter.PresetStore.initDefault(gpa, io, main_init.environ_map) catch |err| blk: {
                std.log.warn("cannot use default preset dir ({s}), falling back to ./sorter-presets", .{@errorName(err)});
                break :blk sorter.PresetStore.init(gpa, io, "sorter-presets");
            };
        }
        return sorter.PresetStore.init(gpa, io, "sorter-presets");
    }

    pub fn setPage(self: *State, page: Page) void {
        if (self.page == page) return;
        self.page = page;
        self.page_serial +%= 1;
    }

    pub fn names(self: *const State) []const []u8 {
        return self.presets orelse &.{};
    }

    pub fn hasPreset(self: *const State, name: []const u8) bool {
        for (self.names()) |preset| {
            if (std.mem.eql(u8, preset, name)) return true;
        }
        return false;
    }

    pub fn freePresets(self: *State) void {
        if (self.presets) |list| {
            sorter.PresetStore.freeNames(self.gpa, list);
            self.presets = null;
        }
    }

    pub fn refreshPresets(self: *State) !void {
        const preset_names = try self.store.list(self.gpa);
        self.freePresets();
        self.presets = preset_names;
        self.syncRunSelection();
        self.loadRunSummary();
    }

    pub fn selectPreset(self: *State, index: usize) void {
        const list = self.names();
        if (index >= list.len) return;

        const name = list[index];
        var config = self.store.load(name) catch |err| {
            self.toastFmt("读取预设「{s}」失败：{s}", .{ name, describeError(err) });
            return;
        };
        defer config.deinit();

        self.editor.loadFromConfig(self.gpa, name, &config) catch {
            self.toastFmt("内存不足，无法载入预设", .{});
            return;
        };
        self.editor_serial +%= 1;
        if (self.run.status == .idle) self.setRunPreset(name);
    }

    /// Import a JSON configuration (including the legacy Go format) and save
    /// it as a new preset.  The imported configuration becomes the current
    /// editor contents so the user can review it immediately.
    pub fn importJsonFile(self: *State, path: []const u8) !void {
        var config = try sorter.Config.load(self.gpa, self.io, path);
        defer config.deinit();

        const name = try self.importPresetName(path);
        defer self.gpa.free(name);

        try self.store.create(name, &config);

        var warning: ?[]const u8 = null;
        config.validate() catch |err| {
            warning = describeError(err);
        };

        self.editor.loadFromConfig(self.gpa, name, &config) catch {};
        self.editor_serial +%= 1;
        if (self.run.status == .idle) self.setRunPreset(name);

        self.refreshPresets() catch |err| {
            self.toastFmt("已导入预设「{s}」，但刷新列表失败：{s}", .{ name, describeError(err) });
            return;
        };

        if (warning) |message| {
            self.toastFmt("已导入预设「{s}」，请检查配置：{s}", .{ name, message });
        } else {
            self.toastFmt("已导入预设「{s}」", .{name});
        }
    }

    fn importPresetName(self: *State, path: []const u8) ![]u8 {
        const stem = std.fs.path.stem(std.fs.path.basename(path));
        var base = std.mem.trim(u8, stem, " \t\r\n");

        var base_ok = base.len != 0 and base.len <= 190;
        if (base_ok) sorter.validatePresetName(base) catch {
            base_ok = false;
        };
        if (!base_ok) base = "导入的预设";

        var counter: usize = 1;
        while (counter < 1000) : (counter += 1) {
            const candidate = if (counter == 1)
                try std.fmt.allocPrint(self.gpa, "{s}", .{base})
            else
                try std.fmt.allocPrint(self.gpa, "{s} {d}", .{ base, counter });
            defer self.gpa.free(candidate);

            sorter.validatePresetName(candidate) catch continue;
            if (!try self.store.exists(candidate)) {
                return self.gpa.dupe(u8, candidate);
            }
        }
        return error.ImportNameUnavailable;
    }

    pub fn newPreset(self: *State) void {
        self.editor.clear(self.gpa);

        var serial: usize = 1;
        var name_buf: [64]u8 = undefined;
        const candidate = while (serial < 1000) : (serial += 1) {
            if (serial == 1) {
                if (!(self.store.exists("新预设") catch false)) break "新预设";
            } else {
                const buf = std.fmt.bufPrint(&name_buf, "新预设 {d}", .{serial}) catch break "新预设";
                if (!(self.store.exists(buf) catch false)) break buf;
            }
        } else "新预设";

        self.editor.is_new = true;
        self.editor.name.appendSlice(self.gpa, candidate) catch {};
        self.editor.work_dir.appendSlice(self.gpa, "in") catch {};
        self.editor.save_dir.appendSlice(self.gpa, "out") catch {};
        self.editor.prefix.appendSlice(self.gpa, "nv20") catch {};
        self.editor.suffix.appendSlice(self.gpa, ".png") catch {};
        self.editor_serial +%= 1;
        self.syncRunSelection();
    }

    pub fn setRunPreset(self: *State, name: []const u8) void {
        // The running worker owns a snapshot of the preset; changing the
        // selection mid-run would make the run page and the worker disagree.
        if (self.run.status != .idle) return;
        self.run.selected_name.clearRetainingCapacity();
        self.run.selected_name.appendSlice(self.gpa, name) catch {};
        self.loadRunSummary();
    }

    /// Replace the run page's output list with one built from `config`.
    /// `preferred` is kept when still in range; otherwise index 0 is selected.
    fn rebuildRunOutputs(self: *State, config: *const sorter.Config, preferred: usize) !void {
        var fresh: std.ArrayList([]u8) = .empty;
        errdefer {
            for (fresh.items) |dir| self.gpa.free(dir);
            fresh.deinit(self.gpa);
        }

        const default_copy = try self.gpa.dupe(u8, config.save_dir);
        fresh.append(self.gpa, default_copy) catch |err| {
            self.gpa.free(default_copy);
            return err;
        };

        for (config.extra_save_dirs) |dir| {
            const copy = try self.gpa.dupe(u8, dir);
            fresh.append(self.gpa, copy) catch |err| {
                self.gpa.free(copy);
                return err;
            };
        }

        for (self.run.output_dirs.items) |dir| self.gpa.free(dir);
        self.run.output_dirs.deinit(self.gpa);
        self.run.output_dirs = fresh;
        self.run.selected_output = if (preferred < fresh.items.len) preferred else 0;
        self.run.output_choice.store(self.run.selected_output, .release);
    }

    fn currentOutput(self: *const State, config: *const sorter.Config) []const u8 {
        if (self.run.selected_output < self.run.output_dirs.items.len) {
            return self.run.output_dirs.items[self.run.selected_output];
        }
        return config.save_dir;
    }

    /// Switch the output directory used by the current (or next) run.
    pub fn setRunOutput(self: *State, index: usize) void {
        if (index >= self.run.output_dirs.items.len) return;
        self.run.selected_output = index;
        self.run.output_choice.store(index, .release);

        self.run.summary_save.clearRetainingCapacity();
        self.run.summary_save.appendSlice(self.gpa, self.run.output_dirs.items[index]) catch {};
    }

    fn loadRunSummary(self: *State) void {
        const run = &self.run;
        run.summary_work.clearRetainingCapacity();
        run.summary_save.clearRetainingCapacity();
        run.summary_prefix.clearRetainingCapacity();
        run.summary_suffix.clearRetainingCapacity();
        run.summary_ok = false;

        const name = std.mem.trim(u8, run.selected_name.items, " \t\r\n");
        if (name.len == 0 or !self.hasPreset(name)) return;

        var config = self.store.load(name) catch return;
        defer config.deinit();

        if (run.status == .idle) {
            self.rebuildRunOutputs(&config, 0) catch {};
        }

        run.summary_work.appendSlice(self.gpa, config.work_dir) catch return;
        run.summary_save.appendSlice(self.gpa, self.currentOutput(&config)) catch return;
        run.summary_prefix.appendSlice(self.gpa, config.prefix) catch return;
        run.summary_suffix.appendSlice(self.gpa, config.suffix) catch return;
        run.summary_ok = true;
    }

    fn syncRunSelection(self: *State) void {
        const list = self.names();
        if (list.len == 0) {
            self.run.selected_name.clearRetainingCapacity();
            self.loadRunSummary();
            return;
        }
        if (self.run.selected_name.items.len == 0 or !self.hasPreset(self.run.selected_name.items)) {
            self.setRunPreset(list[0]);
        }
    }

    pub fn saveEditor(self: *State) !void {
        const editor = &self.editor;

        const trimmed = std.mem.trim(u8, editor.name.items, " \t\r\n");
        try sorter.validatePresetName(trimmed);
        if (trimmed.len != editor.name.items.len) {
            const copy = try self.gpa.dupe(u8, trimmed);
            defer self.gpa.free(copy);
            editor.name.clearRetainingCapacity();
            try editor.name.appendSlice(self.gpa, copy);
        }

        var config = try self.buildEditorConfig();
        defer config.deinit();
        try config.validate();

        if (editor.is_new) {
            try self.store.create(editor.name.items, &config);
        } else {
            const old_name = editor.original_name orelse editor.name.items;
            if (!std.mem.eql(u8, old_name, editor.name.items)) {
                if (try self.store.exists(editor.name.items)) return error.PresetAlreadyExists;
                try self.store.rename(old_name, editor.name.items);
            }
            try self.store.save(editor.name.items, &config);
        }

        if (editor.original_name) |old| self.gpa.free(old);
        editor.original_name = try self.gpa.dupe(u8, editor.name.items);
        editor.is_new = false;
        editor.dirty = false;
        editor.confirm_delete_until_ns = 0;

        if (self.run.status == .idle) self.setRunPreset(editor.name.items);
        self.refreshPresets() catch |err| {
            self.toastFmt("预设已保存，但刷新列表失败：{s}", .{describeError(err)});
        };
    }

    /// Build an owned Config from the current editor content.
    fn buildEditorConfig(self: *State) !sorter.Config {
        const editor = &self.editor;

        const rule_specs = try self.gpa.alloc(sorter.RuleSpec, editor.rules.items.len);
        defer self.gpa.free(rule_specs);
        for (editor.rules.items, 0..) |rule, index| {
            rule_specs[index] = .{
                .directory = rule.directory.items,
                .start = rule.start,
                .end = rule.end,
            };
        }

        const extra_save_dirs = try self.gpa.alloc([]const u8, editor.extra_save_dirs.items.len);
        defer self.gpa.free(extra_save_dirs);
        for (editor.extra_save_dirs.items, 0..) |dir, index| {
            extra_save_dirs[index] = dir.items;
        }

        return sorter.Config.fromSpec(self.gpa, .{
            .work_dir = editor.work_dir.items,
            .save_dir = editor.save_dir.items,
            .extra_save_dirs = extra_save_dirs,
            .prefix = editor.prefix.items,
            .suffix = editor.suffix.items,
            .rules = rule_specs,
        });
    }

    /// Save the current editor content as a new preset, leaving the original
    /// preset untouched, and switch the editor to the new copy.
    pub fn duplicateCurrent(self: *State) !void {
        const editor = &self.editor;
        if (editor.is_new) return error.NothingToDuplicate;

        var base = std.mem.trim(u8, editor.name.items, " \t\r\n");
        if (base.len == 0) base = editor.original_name orelse return error.EmptyName;
        sorter.validatePresetName(base) catch |err| switch (err) {
            error.NameTooLong => {},
            else => return err,
        };

        const copy_name = try self.copyPresetName(base);
        defer self.gpa.free(copy_name);
        const source = try self.gpa.dupe(u8, base);
        defer self.gpa.free(source);

        var config = try self.buildEditorConfig();
        defer config.deinit();
        try self.store.create(copy_name, &config);

        self.refreshPresets() catch |err| {
            self.toastFmt("副本已创建，但刷新列表失败：{s}", .{describeError(err)});
        };

        self.editor.loadFromConfig(self.gpa, copy_name, &config) catch {
            self.toastFmt("副本已创建，但无法载入编辑器", .{});
            return;
        };
        self.editor_serial +%= 1;
        if (self.run.status == .idle) self.setRunPreset(copy_name);

        self.toastFmt("已从「{s}」创建预设「{s}」", .{ source, copy_name });
    }

    /// Generate a unique name for a duplicate, e.g. "名称 副本" and
    /// "名称 副本 2".
    fn copyPresetName(self: *State, base_in: []const u8) ![]u8 {
        const suffix = " 副本";
        const suffix_with_counter = suffix ++ " ";
        const reserve = 16;
        const max_stem = sorter.preset.max_name_bytes - reserve;

        var base = base_in;
        var first_counter: usize = 1;

        // Duplicating a copy should advance the counter instead of producing
        // names like "foo 副本 副本".
        if (std.mem.endsWith(u8, base, suffix) and base.len > suffix.len) {
            base = base[0 .. base.len - suffix.len];
            first_counter = 2;
        } else if (std.mem.lastIndexOf(u8, base, suffix_with_counter)) |index| {
            const counter_text = base[index + suffix_with_counter.len ..];
            if (counter_text.len > 0 and counter_text.len <= 4) {
                if (std.fmt.parseInt(usize, counter_text, 10)) |number| {
                    if (number > 0 and number < 1000) {
                        base = base[0..index];
                        first_counter = number + 1;
                    }
                } else |_| {}
            }
        }

        var base_len = @min(base.len, max_stem);
        while (base_len > 0 and base_len < base.len and (base[base_len] & 0xc0) == 0x80) : (base_len -= 1) {}
        while (base_len > 0 and (base[base_len - 1] == ' ' or base[base_len - 1] == '.')) : (base_len -= 1) {}
        if (base_len == 0) return error.InvalidNameCharacter;
        const stem = base[0..base_len];

        var counter = first_counter;
        while (counter < 1000) : (counter += 1) {
            const candidate = if (counter == 1)
                try std.fmt.allocPrint(self.gpa, "{s}{s}", .{ stem, suffix })
            else
                try std.fmt.allocPrint(self.gpa, "{s}{s} {d}", .{ stem, suffix, counter });
            defer self.gpa.free(candidate);

            sorter.validatePresetName(candidate) catch continue;
            if (!try self.store.exists(candidate)) return self.gpa.dupe(u8, candidate);
        }
        return error.CopyNameUnavailable;
    }

    pub fn deleteCurrent(self: *State) !void {
        const editor = &self.editor;
        if (editor.is_new) {
            self.newPreset();
            return;
        }
        const name = editor.original_name orelse return;
        try self.store.delete(name);
        self.toastFmt("已删除预设「{s}」", .{name});
        try self.refreshPresets();
        if (self.names().len > 0) {
            self.selectPreset(0);
        } else {
            self.newPreset();
        }
    }

    pub fn startRun(self: *State) !void {
        if (self.run.status != .idle) return error.AlreadyRunning;
        const name = std.mem.trim(u8, self.run.selected_name.items, " \t\r\n");
        if (name.len == 0) return error.NoPresetSelected;
        if (!self.hasPreset(name)) return error.PresetNotFound;

        var config = try self.store.load(name);
        errdefer config.deinit();

        try self.rebuildRunOutputs(&config, self.run.selected_output);
        self.run.summary_save.clearRetainingCapacity();
        self.run.summary_save.appendSlice(self.gpa, self.currentOutput(&config)) catch {};

        const shared = try self.gpa.create(Shared);
        errdefer self.gpa.destroy(shared);
        shared.* = .{};

        const preset_copy = try self.gpa.dupe(u8, name);
        errdefer self.gpa.free(preset_copy);

        const ctx = try self.gpa.create(RunContext);
        errdefer self.gpa.destroy(ctx);

        self.run.stop.store(false, .release);
        ctx.* = .{
            .gpa = self.gpa,
            .io = self.io,
            .config = config,
            .shared = shared,
            .stop = &self.run.stop,
            .output_choice = &self.run.output_choice,
            .started_ns = std.Io.Clock.real.now(self.io).nanoseconds,
            .preset_name = preset_copy,
        };

        self.run.thread = try std.Thread.spawn(.{}, workerMain, .{ctx});
        self.run.shared = shared;
        self.run.status = .running;
        self.run.stats = .{};
        self.run.scans = 0;
        self.run.display_scanned = 0;
        self.run.display_moved = 0;
        self.run.display_failed = 0;
        self.run.running_name.clearRetainingCapacity();
        self.run.running_name.appendSlice(self.gpa, name) catch {};
    }

    pub fn requestStop(self: *State) void {
        if (self.run.status != .running) return;
        self.run.stop.store(true, .release);
        self.run.status = .stopping;
    }

    pub fn clearLogs(self: *State) void {
        for (self.logs.items) |entry| self.gpa.free(entry.message);
        self.logs.clearRetainingCapacity();
        self.run.last_log_serial = self.log_serial;
        self.run.log_scroll = .{};
    }

    pub fn update(self: *State) void {
        self.updateRun();
        self.run.updateDisplay();
    }

    fn updateRun(self: *State) void {
        const shared = self.run.shared orelse return;

        shared.mutex.lockUncancelable(self.io);
        const incoming = shared.logs.items.len;
        for (shared.logs.items) |entry| {
            self.logs.append(self.gpa, entry) catch self.gpa.free(entry.message);
        }
        shared.logs.clearRetainingCapacity();
        self.run.stats = shared.total;
        self.run.scans = shared.scans;
        const finished = shared.finished;
        shared.mutex.unlock(self.io);

        if (incoming > 0) self.log_serial +%= incoming;
        while (self.logs.items.len > max_logs) {
            const old = self.logs.orderedRemove(0);
            self.gpa.free(old.message);
        }

        if (finished) {
            if (self.run.thread) |thread| {
                thread.join();
                self.run.thread = null;
            }
            self.run.shared = null;

            // The worker is gone, so release the log queue's retained capacity
            // before destroying the shared state.
            shared.mutex.lockUncancelable(self.io);
            for (shared.logs.items) |entry| self.gpa.free(entry.message);
            shared.logs.deinit(self.gpa);
            shared.mutex.unlock(self.io);

            self.gpa.destroy(shared);
            self.run.status = .idle;
            self.run.stop.store(false, .release);
        }
    }

    pub fn toastFmt(self: *State, comptime fmt: []const u8, args: anytype) void {
        var buffer: [512]u8 = undefined;
        const message = std.fmt.bufPrint(&buffer, fmt, args) catch "操作失败（消息过长）";
        self.toast_serial +%= 1;
        dvui.toast(@src(), .{
            .message = message,
            .id_extra = self.toast_serial,
            .timeout = 3_500_000,
        });
    }
};

fn workerMain(ctx: *RunContext) void {
    const gpa = ctx.gpa;
    const io = ctx.io;

    defer {
        signalFinished(ctx);
        ctx.config.deinit();
        gpa.free(ctx.preset_name);
        gpa.destroy(ctx);
    }

    pushLog(ctx, .info, "开始监听「{s}」", .{ctx.config.work_dir});

    var moved_total: usize = 0;

    while (!ctx.stop.load(.acquire)) {
        const output_index = ctx.output_choice.load(.acquire);
        const save_dir = ctx.config.outputDir(output_index) orelse ctx.config.save_dir;
        const stats = sorter.sortOnce(gpa, io, &ctx.config, .{
            .observer = .{ .context = ctx, .callback = onSortEvent },
            .save_dir = save_dir,
        }) catch |err| {
            pushLog(ctx, .err, "扫描失败：{s}", .{describeError(err)});
            if (!sleepInterval(ctx)) break;
            continue;
        };

        moved_total += stats.moved;
        {
            ctx.shared.mutex.lockUncancelable(io);
            ctx.shared.total.add(stats);
            ctx.shared.scans += 1;
            ctx.shared.mutex.unlock(io);
        }

        if (!sleepInterval(ctx)) break;
    }

    pushLog(ctx, .info, "已停止运行，共移动 {d} 个文件", .{moved_total});
}

fn onSortEvent(context: ?*anyopaque, event: sorter.SortEvent) void {
    const ctx: *RunContext = @ptrCast(@alignCast(context.?));
    switch (event) {
        .moved => |move| {
            const target = if (move.rule_index < ctx.config.rules.len)
                ctx.config.rules[move.rule_index].directory
            else
                "?";
            pushLog(ctx, .success, "已移动 {s} → {s}/", .{
                std.fs.path.basename(move.source),
                target,
            });
        },
        .move_failed => |failure| {
            pushLog(ctx, .err, "移动失败 {s}：{s}", .{
                std.fs.path.basename(failure.source),
                describeError(failure.err),
            });
        },
    }
}

fn sleepInterval(ctx: *RunContext) bool {
    var remaining = ctx.interval_ns;
    const chunk_max = 50 * std.time.ns_per_ms;
    while (remaining > 0) {
        if (ctx.stop.load(.acquire)) return false;
        const chunk = @min(remaining, chunk_max);
        std.Io.sleep(ctx.io, .{ .nanoseconds = chunk }, .awake) catch return false;
        remaining -= chunk;
    }
    return true;
}

fn pushLog(ctx: *RunContext, level: LogLevel, comptime fmt: []const u8, args: anytype) void {
    const gpa = ctx.gpa;
    const message = std.fmt.allocPrint(gpa, fmt, args) catch return;
    const now_ns = std.Io.Clock.real.now(ctx.io).nanoseconds;
    const elapsed_ms: i64 = @intCast(@divFloor(now_ns - ctx.started_ns, std.time.ns_per_ms));

    ctx.shared.mutex.lockUncancelable(ctx.io);
    defer ctx.shared.mutex.unlock(ctx.io);

    if (ctx.shared.logs.items.len >= State.max_queued_logs) {
        const old = ctx.shared.logs.orderedRemove(0);
        gpa.free(old.message);
    }
    ctx.shared.logs.append(gpa, .{
        .message = message,
        .level = level,
        .elapsed_ms = elapsed_ms,
    }) catch gpa.free(message);
}

fn signalFinished(ctx: *RunContext) void {
    ctx.shared.mutex.lockUncancelable(ctx.io);
    ctx.shared.finished = true;
    ctx.shared.mutex.unlock(ctx.io);
}

pub fn describeError(err: anyerror) []const u8 {
    return switch (err) {
        error.EmptyWorkDir => "工作目录不能为空",
        error.InvalidWorkDir => "工作目录无效",
        error.EmptySaveDir => "输出目录不能为空",
        error.InvalidSaveDir => "输出目录无效",
        error.EmptyExtraSaveDir => "其他输出目录不能为空",
        error.InvalidExtraSaveDir => "其他输出目录无效",
        error.EmptyRuleDirectory => "规则的目录名不能为空",
        error.InvalidRuleDirectory => "规则目录必须是输出目录下的相对路径",
        error.InvalidRuleRange => "规则的起始编号不能大于结束编号",
        error.EmptyName => "预设名称不能为空",
        error.NameTooLong => "预设名称太长",
        error.InvalidNameCharacter => "预设名称包含不允许的字符",
        error.PresetAlreadyExists => "同名预设已存在",
        error.NothingToDuplicate => "当前预设还没有保存，无法创建副本",
        error.CopyNameUnavailable => "无法为副本生成唯一名称",
        error.WorkDirNotFound => "工作目录不存在",
        error.WorkDirNotDir => "工作目录不是文件夹",
        error.UserConfigDirUnavailable => "无法确定预设目录",
        error.NoPresetSelected => "请先选择一个预设",
        error.PresetNotFound => "预设不存在，请刷新列表",
        error.AlreadyRunning => "已经在运行中",
        error.AccessDenied => "没有访问权限",
        error.FileNotFound => "文件或目录不存在",
        error.IsDir => "请拖入 JSON 文件，而不是文件夹",
        error.StreamTooLong => "配置文件太大（上限 4 MB）",
        error.MissingRuleStart => "旧配置的规则缺少起始编号（start / Start）",
        error.MissingRuleEnd => "旧配置的规则缺少结束编号（end / End）",
        error.SyntaxError => "JSON 格式错误",
        error.UnexpectedEndOfInput => "JSON 内容不完整",
        error.UnexpectedToken => "JSON 中有无法识别的字段或符号",
        error.InvalidUtf8 => "文件不是有效的 UTF-8 文本",
        error.ImportNameUnavailable => "无法生成唯一的预设名称",
        else => @errorName(err),
    };
}
