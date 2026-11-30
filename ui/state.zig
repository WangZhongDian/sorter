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
    degraded: bool = false,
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
    mode: sorter.WatchMode,
};

pub const RunStatus = enum {
    idle,
    running,
    stopping,
};

pub const max_runs = 6;

/// A single watcher instance.  Each one owns its own worker thread, output
/// list, statistics and log buffer, so several presets can run concurrently.
/// Instances are heap allocated to keep the atomics referenced by the worker
/// stable even when the run list grows.
pub const RunInstance = struct {
    id: usize,
    status: RunStatus = .running,
    stop: std.atomic.Value(bool) = .init(false),
    thread: ?std.Thread = null,
    shared: ?*Shared = null,
    stats: sorter.SortStats = .{},
    scans: usize = 0,
    preset_name: std.ArrayList(u8) = .empty,
    summary_work: std.ArrayList(u8) = .empty,
    summary_save: std.ArrayList(u8) = .empty,
    summary_prefix: std.ArrayList(u8) = .empty,
    summary_suffix: std.ArrayList(u8) = .empty,
    summary_ok: bool = false,
    /// Output directories for this run. Index 0 is default.
    output_dirs: std.ArrayList([]u8) = .empty,
    selected_output: usize = 0,
    output_choice: std.atomic.Value(usize) = .init(0),
    watch_mode: sorter.WatchMode = .poll,
    degraded: bool = false,
    logs: std.ArrayList(LogEntry) = .empty,
    log_serial: u64 = 0,
    auto_scroll: bool = true,
    log_scroll: dvui.ScrollInfo = .{},
    last_log_serial: u64 = 0,
    display_scanned: f32 = 0,
    display_moved: f32 = 0,
    display_failed: f32 = 0,
    /// Set when the user closes the instance; it is removed once the worker
    /// has finished.
    closing: bool = false,

    pub fn deinit(self: *RunInstance, gpa: std.mem.Allocator, io: std.Io) void {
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
        self.preset_name.deinit(gpa);
        self.summary_work.deinit(gpa);
        self.summary_save.deinit(gpa);
        self.summary_prefix.deinit(gpa);
        self.summary_suffix.deinit(gpa);
        for (self.output_dirs.items) |dir| gpa.free(dir);
        self.output_dirs.deinit(gpa);
        for (self.logs.items) |entry| gpa.free(entry.message);
        self.logs.deinit(gpa);
    }

    pub fn updateDisplay(self: *RunInstance) void {
        const dt = dvui.secondsSinceLastFrame();
        var animating = false;
        animating = approach(&self.display_scanned, @floatFromInt(self.stats.scanned), dt) or animating;
        animating = approach(&self.display_moved, @floatFromInt(self.stats.moved), dt) or animating;
        animating = approach(&self.display_failed, @floatFromInt(self.stats.failed), dt) or animating;
        if (animating) dvui.refresh(null, @src(), null);
    }

    pub fn requestStop(self: *RunInstance) void {
        if (self.status != .running) return;
        self.stop.store(true, .release);
        self.status = .stopping;
    }

    fn resetDisplay(self: *RunInstance) void {
        self.display_scanned = @floatFromInt(self.stats.scanned);
        self.display_moved = @floatFromInt(self.stats.moved);
        self.display_failed = @floatFromInt(self.stats.failed);
    }
};

/// Configuration selected on the run page for the *next* instance.  The
/// already running instances keep their own snapshots.
pub const PendingRun = struct {
    preset_name: std.ArrayList(u8) = .empty,
    output_dirs: std.ArrayList([]u8) = .empty,
    selected_output: usize = 0,
    watch_mode: sorter.WatchMode = .poll,
    summary_work: std.ArrayList(u8) = .empty,
    summary_save: std.ArrayList(u8) = .empty,
    summary_prefix: std.ArrayList(u8) = .empty,
    summary_suffix: std.ArrayList(u8) = .empty,
    summary_ok: bool = false,

    pub fn deinit(self: *PendingRun, gpa: std.mem.Allocator) void {
        self.preset_name.deinit(gpa);
        for (self.output_dirs.items) |dir| gpa.free(dir);
        self.output_dirs.deinit(gpa);
        self.summary_work.deinit(gpa);
        self.summary_save.deinit(gpa);
        self.summary_prefix.deinit(gpa);
        self.summary_suffix.deinit(gpa);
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
    runs: std.ArrayList(*RunInstance) = .empty,
    active_run: ?*RunInstance = null,
    next_run_id: usize = 1,
    runs_scroll: dvui.ScrollInfo = .{},
    runs_scroll_to_active: bool = false,
    pending: PendingRun = .{},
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
        // Signal every worker first so their sleeps end in parallel, then join.
        for (self.runs.items) |run| run.stop.store(true, .release);
        for (self.runs.items) |run| {
            run.deinit(self.gpa, self.io);
            self.gpa.destroy(run);
        }
        self.runs.deinit(self.gpa);
        self.pending.deinit(self.gpa);
        self.editor.deinit(self.gpa);
        self.freePresets();
        self.store.deinit();
        self.gpa.destroy(self);
    }

    pub fn runCount(self: *const State) usize {
        return self.runs.items.len;
    }

    pub fn runningCount(self: *const State) usize {
        var count: usize = 0;
        for (self.runs.items) |run| {
            if (run.status != .idle) count += 1;
        }
        return count;
    }

    pub fn anyRunning(self: *const State) bool {
        return self.runningCount() > 0;
    }

    pub fn movedTotal(self: *const State) u64 {
        var total: u64 = 0;
        for (self.runs.items) |run| total += @intCast(run.stats.moved);
        return total;
    }

    pub fn selectRun(self: *State, run: *RunInstance) void {
        if (!self.hasRun(run)) return;
        self.active_run = run;
        self.runs_scroll_to_active = true;
        run.resetDisplay();
    }

    pub fn activeRun(self: *const State) ?*RunInstance {
        return self.active_run;
    }

    fn hasRun(self: *const State, target: *RunInstance) bool {
        for (self.runs.items) |run| {
            if (run == target) return true;
        }
        return false;
    }

    /// Mark an instance for closing.  The actual removal happens at the start
    /// of the next frame so UI code can safely call this while iterating over
    /// the run list.
    pub fn closeRun(self: *State, run: *RunInstance) void {
        if (!self.hasRun(run)) return;
        run.closing = true;
        run.requestStop();
        // Guarantee a frame that removes the instance even if it was already
        // stopped and no animation is running.
        dvui.refresh(null, @src(), null);
    }

    fn removeRunAt(self: *State, index: usize) void {
        const run = self.runs.orderedRemove(index);
        if (self.active_run == run) {
            self.active_run = if (self.runs.items.len == 0)
                null
            else
                self.runs.items[@min(index, self.runs.items.len - 1)];
            self.runs_scroll_to_active = true;
            if (self.active_run) |next| next.resetDisplay();
        }
        run.deinit(self.gpa, self.io);
        self.gpa.destroy(run);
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
        if (page == .run) self.runs_scroll_to_active = true;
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
        self.syncPendingSelection();
        self.loadPendingSummary();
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
        self.setPendingPreset(name);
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
        self.setPendingPreset(name);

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
        self.syncPendingSelection();
    }

    /// Choose the preset for the next run.  Running instances keep their own
    /// snapshot, so this never interferes with them.
    pub fn setPendingPreset(self: *State, name: []const u8) void {
        self.pending.preset_name.clearRetainingCapacity();
        self.pending.preset_name.appendSlice(self.gpa, name) catch {};
        self.loadPendingSummary();
    }

    /// Replace the run page's pending output list with one built from
    /// `config`.  `preferred` is kept when still in range; otherwise index 0
    /// is selected.
    fn rebuildPendingOutputs(self: *State, config: *const sorter.Config, preferred: usize) !void {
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

        for (self.pending.output_dirs.items) |dir| self.gpa.free(dir);
        self.pending.output_dirs.deinit(self.gpa);
        self.pending.output_dirs = fresh;
        self.pending.selected_output = if (preferred < fresh.items.len) preferred else 0;
    }

    fn pendingOutput(self: *const State, config: *const sorter.Config) []const u8 {
        if (self.pending.selected_output < self.pending.output_dirs.items.len) {
            return self.pending.output_dirs.items[self.pending.selected_output];
        }
        return config.save_dir;
    }

    /// Switch the output directory used by the next run.
    pub fn setPendingOutput(self: *State, index: usize) void {
        if (index >= self.pending.output_dirs.items.len) return;
        self.pending.selected_output = index;

        self.pending.summary_save.clearRetainingCapacity();
        self.pending.summary_save.appendSlice(self.gpa, self.pending.output_dirs.items[index]) catch {};
    }

    /// Switch the output directory of the currently managed instance.  The
    /// worker picks the new index up before its next scan.
    pub fn setRunOutput(self: *State, index: usize) void {
        const run = self.active_run orelse {
            self.setPendingOutput(index);
            return;
        };
        if (index >= run.output_dirs.items.len) return;
        run.selected_output = index;
        run.output_choice.store(index, .release);

        run.summary_save.clearRetainingCapacity();
        run.summary_save.appendSlice(self.gpa, run.output_dirs.items[index]) catch {};
    }

    fn loadPendingSummary(self: *State) void {
        const pending = &self.pending;
        pending.summary_work.clearRetainingCapacity();
        pending.summary_save.clearRetainingCapacity();
        pending.summary_prefix.clearRetainingCapacity();
        pending.summary_suffix.clearRetainingCapacity();
        pending.summary_ok = false;

        const name = std.mem.trim(u8, pending.preset_name.items, " \t\r\n");
        if (name.len == 0 or !self.hasPreset(name)) {
            for (pending.output_dirs.items) |dir| self.gpa.free(dir);
            pending.output_dirs.clearRetainingCapacity();
            pending.selected_output = 0;
            return;
        }

        var config = self.store.load(name) catch return;
        defer config.deinit();

        self.rebuildPendingOutputs(&config, pending.selected_output) catch {};

        pending.summary_work.appendSlice(self.gpa, config.work_dir) catch return;
        pending.summary_save.appendSlice(self.gpa, self.pendingOutput(&config)) catch return;
        pending.summary_prefix.appendSlice(self.gpa, config.prefix) catch return;
        pending.summary_suffix.appendSlice(self.gpa, config.suffix) catch return;
        pending.summary_ok = true;
    }

    fn syncPendingSelection(self: *State) void {
        const list = self.names();
        if (list.len == 0) {
            self.pending.preset_name.clearRetainingCapacity();
            self.loadPendingSummary();
            return;
        }
        if (self.pending.preset_name.items.len == 0 or !self.hasPreset(self.pending.preset_name.items)) {
            self.setPendingPreset(list[0]);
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

        self.setPendingPreset(editor.name.items);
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
        self.setPendingPreset(copy_name);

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
        if (self.runs.items.len >= max_runs) return error.TooManyRuns;
        const name = std.mem.trim(u8, self.pending.preset_name.items, " \t\r\n");
        if (name.len == 0) return error.NoPresetSelected;
        if (!self.hasPreset(name)) return error.PresetNotFound;

        var config = try self.store.load(name);
        var config_moved = false;
        defer if (!config_moved) config.deinit();

        const run = try createRunInstance(
            self.gpa,
            self.io,
            self.next_run_id,
            name,
            &config,
            self.pending.selected_output,
            self.pending.watch_mode,
        );
        errdefer {
            run.deinit(self.gpa, self.io);
            self.gpa.destroy(run);
        }

        const shared = try self.gpa.create(Shared);
        errdefer self.gpa.destroy(shared);
        shared.* = .{};

        const ctx = try self.gpa.create(RunContext);
        errdefer self.gpa.destroy(ctx);

        ctx.* = .{
            .gpa = self.gpa,
            .io = self.io,
            .config = config,
            .shared = shared,
            .stop = &run.stop,
            .output_choice = &run.output_choice,
            .started_ns = std.Io.Clock.real.now(self.io).nanoseconds,
            .mode = run.watch_mode,
        };
        // The worker now owns the configuration.
        config_moved = true;
        errdefer ctx.config.deinit();

        try self.runs.ensureUnusedCapacity(self.gpa, 1);
        run.thread = try std.Thread.spawn(.{}, workerMain, .{ctx});
        run.shared = shared;
        run.status = .running;
        self.runs.appendAssumeCapacity(run);
        self.active_run = run;
        self.runs_scroll_to_active = true;
        self.next_run_id += 1;
        dvui.refresh(null, @src(), null);
    }

    pub fn requestStop(self: *State) void {
        const run = self.active_run orelse return;
        run.requestStop();
    }

    pub fn clearLogs(self: *State) void {
        const run = self.active_run orelse return;
        for (run.logs.items) |entry| self.gpa.free(entry.message);
        run.logs.clearRetainingCapacity();
        run.last_log_serial = run.log_serial;
        run.log_scroll = .{};
    }

    pub fn update(self: *State) void {
        self.updateRuns();
        if (self.active_run) |run| {
            if (run.status != .idle) run.updateDisplay();
        }
    }

    fn updateRuns(self: *State) void {
        var index: usize = 0;
        while (index < self.runs.items.len) {
            const run = self.runs.items[index];
            self.pollRun(run);
            if (run.status == .idle and run.closing) {
                self.removeRunAt(index);
                continue;
            }
            index += 1;
        }

        if (self.active_run == null and self.runs.items.len > 0) {
            self.active_run = self.runs.items[0];
            self.active_run.?.resetDisplay();
        }
    }

    fn pollRun(self: *State, run: *RunInstance) void {
        const shared = run.shared orelse return;

        shared.mutex.lockUncancelable(self.io);
        const incoming = shared.logs.items.len;
        for (shared.logs.items) |entry| {
            run.logs.append(self.gpa, entry) catch self.gpa.free(entry.message);
        }
        shared.logs.clearRetainingCapacity();
        run.stats = shared.total;
        run.scans = shared.scans;
        run.degraded = shared.degraded;
        const finished = shared.finished;
        shared.mutex.unlock(self.io);

        if (incoming > 0) run.log_serial +%= incoming;
        while (run.logs.items.len > max_logs) {
            const old = run.logs.orderedRemove(0);
            self.gpa.free(old.message);
        }

        if (finished) {
            if (run.thread) |thread| {
                thread.join();
                run.thread = null;
            }
            run.shared = null;

            // The worker is gone, so release the log queue's retained capacity
            // before destroying the shared state.
            shared.mutex.lockUncancelable(self.io);
            for (shared.logs.items) |entry| self.gpa.free(entry.message);
            shared.logs.deinit(self.gpa);
            shared.mutex.unlock(self.io);

            self.gpa.destroy(shared);
            run.status = .idle;
            run.stop.store(false, .release);
            run.resetDisplay();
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

fn createRunInstance(
    gpa: std.mem.Allocator,
    io: std.Io,
    id: usize,
    name: []const u8,
    config: *const sorter.Config,
    preferred_output: usize,
    watch_mode: sorter.WatchMode,
) !*RunInstance {
    const run = try gpa.create(RunInstance);
    errdefer gpa.destroy(run);
    run.* = .{ .id = id, .watch_mode = watch_mode };
    errdefer run.deinit(gpa, io);

    try run.preset_name.appendSlice(gpa, name);
    try run.summary_work.appendSlice(gpa, config.work_dir);
    try run.summary_prefix.appendSlice(gpa, config.prefix);
    try run.summary_suffix.appendSlice(gpa, config.suffix);

    try appendOutput(gpa, &run.output_dirs, config.save_dir);
    for (config.extra_save_dirs) |dir| {
        try appendOutput(gpa, &run.output_dirs, dir);
    }

    const index = if (preferred_output < run.output_dirs.items.len) preferred_output else 0;
    run.selected_output = index;
    run.output_choice.store(index, .release);
    try run.summary_save.appendSlice(gpa, run.output_dirs.items[index]);
    run.summary_ok = true;
    return run;
}

fn appendOutput(gpa: std.mem.Allocator, list: *std.ArrayList([]u8), path: []const u8) !void {
    const copy = try gpa.dupe(u8, path);
    errdefer gpa.free(copy);
    try list.append(gpa, copy);
}

fn workerMain(ctx: *RunContext) void {
    const gpa = ctx.gpa;
    const io = ctx.io;

    defer {
        signalFinished(ctx);
        ctx.config.deinit();
        gpa.destroy(ctx);
    }

    pushLog(ctx, .info, "开始监听「{s}」 · {s}", .{
        ctx.config.work_dir,
        watchModeLabel(ctx.mode),
    });

    if (sorter.watch(gpa, io, &ctx.config, .{
        .mode = ctx.mode,
        .stop = ctx.stop,
        .observer = .{ .context = ctx, .callback = onSortEvent },
        .hooks = .{
            .context = ctx,
            .on_scan = onScan,
            .save_dir = currentSaveDir,
            .on_status = onWatchStatus,
        },
        .strict_start = false,
        .log_scan_errors = false,
    })) |_| {} else |err| {
        pushLog(ctx, .err, "监听失败：{s}", .{describeError(err)});
    }

    var moved_total: usize = 0;
    ctx.shared.mutex.lockUncancelable(io);
    moved_total = ctx.shared.total.moved;
    ctx.shared.mutex.unlock(io);

    pushLog(ctx, .info, "已停止运行，共移动 {d} 个文件", .{moved_total});
}

fn onScan(context: ?*anyopaque, reason: sorter.ScanReason, result: sorter.ScanResult) void {
    const ctx: *RunContext = @ptrCast(@alignCast(context.?));
    _ = reason;

    switch (result) {
        .ok => |stats| {
            ctx.shared.mutex.lockUncancelable(ctx.io);
            ctx.shared.total.add(stats);
            ctx.shared.scans += 1;
            ctx.shared.mutex.unlock(ctx.io);
        },
        .failed => |err| {
            if (err == error.Canceled) return;
            pushLog(ctx, .err, "扫描失败：{s}", .{describeError(err)});
        },
    }
}

fn currentSaveDir(context: ?*anyopaque) []const u8 {
    const ctx: *RunContext = @ptrCast(@alignCast(context.?));
    const output_index = ctx.output_choice.load(.acquire);
    return ctx.config.outputDir(output_index) orelse ctx.config.save_dir;
}

fn onWatchStatus(context: ?*anyopaque, status: sorter.WatchStatus, err: ?anyerror) void {
    const ctx: *RunContext = @ptrCast(@alignCast(context.?));

    var was_degraded = false;
    ctx.shared.mutex.lockUncancelable(ctx.io);
    was_degraded = ctx.shared.degraded;
    ctx.shared.degraded = status == .degraded;
    ctx.shared.mutex.unlock(ctx.io);

    switch (status) {
        .degraded => {
            if (!was_degraded) {
                const reason = if (err) |e| describeError(e) else "未知原因";
                pushLog(ctx, .warn, "事件监听不可用，已降级为定时扫描：{s}", .{reason});
            }
        },
        .events => {
            if (was_degraded) pushLog(ctx, .info, "事件监听已恢复", .{});
        },
        .poll => {},
    }
}

fn watchModeLabel(mode: sorter.WatchMode) []const u8 {
    return switch (mode) {
        .poll => "定时扫描",
        .events => "事件监听（实验）",
    };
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
        error.TooManyRuns => "同时管理的实例已达上限（6 个），请先关闭一个",
        error.UnsupportedPlatform => "当前系统不支持事件监听",
        error.WatchInitFailed => "无法启动事件监听",
        error.WatchInvalid => "事件监听已失效",
        error.WatchFailed => "事件监听读取失败",
        error.WatchClosed => "事件监听已关闭",
        error.WatchLimitReached => "系统监听数量已达上限",
        error.SystemResources => "系统资源不足",
        error.NotDir => "目录无效",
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
