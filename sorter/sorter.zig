const std = @import("std");

const Allocator = std.mem.Allocator;
const Config = @import("config.zig").Config;
const event_source = @import("event.zig");

const log = std.log.scoped(.sorter);

pub const default_interval: std.Io.Duration = .{ .nanoseconds = std.time.ns_per_s };
pub const default_fallback_interval: std.Io.Duration = .{ .nanoseconds = 30 * std.time.ns_per_s };
pub const default_event_debounce: std.Io.Duration = .{ .nanoseconds = 250 * std.time.ns_per_ms };
pub const default_event_max_debounce: std.Io.Duration = .{ .nanoseconds = 2 * std.time.ns_per_s };

const initial_retry_backoff_ns: i96 = 2 * std.time.ns_per_s;
const max_retry_backoff_ns: i96 = 30 * std.time.ns_per_s;
const event_wait_slice_ns: i96 = 250 * std.time.ns_per_ms;
const poll_sleep_slice_ns: i96 = 50 * std.time.ns_per_ms;

pub const Match = struct {
    number: i64,
    rule_index: usize,
};

/// Match a file name against a configuration.
///
/// A name matches when it starts with `prefix`, is followed by one or more
/// ASCII digits, and ends with `suffix` (unless `suffix` is empty). The digit
/// run is parsed as the file number. The first rule whose inclusive
/// `[start, end]` range contains that number wins.
///
/// This intentionally mirrors the original Go tool, with one fix: the
/// configured suffix is now actually enforced instead of being ignored.
pub fn matchFileName(config: *const Config, file_name: []const u8) ?Match {
    if (!std.mem.startsWith(u8, file_name, config.prefix)) return null;

    const rest = file_name[config.prefix.len..];
    var digit_count: usize = 0;
    while (digit_count < rest.len and std.ascii.isDigit(rest[digit_count])) : (digit_count += 1) {}
    if (digit_count == 0) return null;

    if (config.suffix.len != 0 and !std.mem.endsWith(u8, file_name, config.suffix)) return null;

    const number = std.fmt.parseInt(i64, rest[0..digit_count], 10) catch return null;
    const rule_index = config.findRule(number) orelse return null;

    return .{ .number = number, .rule_index = rule_index };
}

pub const Move = struct {
    number: i64,
    rule_index: usize,
    source: []const u8,
    target: []const u8,
};

pub const MoveFailure = struct {
    number: i64,
    rule_index: usize,
    source: []const u8,
    target: []const u8,
    err: anyerror,
};

pub const Event = union(enum) {
    moved: Move,
    move_failed: MoveFailure,
};

/// Optional callback for UI progress / logging integration.
///
/// Slices passed to the callback are only valid for the duration of the call.
pub const Observer = struct {
    context: ?*anyopaque = null,
    callback: ?*const fn (context: ?*anyopaque, event: Event) void = null,

    fn emit(self: Observer, event: Event) void {
        if (self.callback) |callback| callback(self.context, event);
    }
};

pub const Options = struct {
    observer: Observer = .{},
    /// Use this directory instead of `config.save_dir` for this scan.
    /// The run page uses it to switch output folders without cloning Config.
    save_dir: ?[]const u8 = null,
};

pub const Stats = struct {
    scanned: usize = 0,
    matched: usize = 0,
    moved: usize = 0,
    failed: usize = 0,

    pub fn add(self: *Stats, other: Stats) void {
        self.scanned += other.scanned;
        self.matched += other.matched;
        self.moved += other.moved;
        self.failed += other.failed;
    }
};

/// Ensure `save_dir` and every rule target directory exist.
pub fn ensureDirectories(allocator: Allocator, io: std.Io, config: *const Config) !void {
    return ensureDirectoriesAt(allocator, io, config, config.save_dir);
}

fn ensureDirectoriesAt(
    allocator: Allocator,
    io: std.Io,
    config: *const Config,
    save_dir: []const u8,
) !void {
    try config.validate();

    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, save_dir);

    for (config.rules) |rule| {
        const target_dir = try std.fs.path.join(allocator, &.{ save_dir, rule.directory });
        defer allocator.free(target_dir);
        try cwd.createDirPath(io, target_dir);
    }
}

fn validateSaveDir(save_dir: []const u8) !void {
    if (save_dir.len == 0) return error.EmptySaveDir;
    if (std.mem.indexOfScalar(u8, save_dir, 0) != null) return error.InvalidSaveDir;
}

/// Scan the work directory once and move every matching file.
pub fn sortOnce(
    allocator: Allocator,
    io: std.Io,
    config: *const Config,
    options: Options,
) !Stats {
    try config.validate();

    const save_dir = options.save_dir orelse config.save_dir;
    try validateSaveDir(save_dir);

    const cwd = std.Io.Dir.cwd();
    var work = cwd.openDir(io, config.work_dir, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return error.WorkDirNotFound,
        error.NotDir => return error.WorkDirNotDir,
        else => return err,
    };
    defer work.close(io);

    try ensureDirectoriesAt(allocator, io, config, save_dir);

    var stats: Stats = .{};
    var iterator = work.iterate();

    while (try iterator.next(io)) |entry| {
        stats.scanned += 1;

        if (entry.kind == .directory) continue;
        if (entry.kind == .unknown) {
            const stat = work.statFile(io, entry.name, .{ .follow_symlinks = false }) catch continue;
            if (stat.kind == .directory) continue;
        }

        const matched = matchFileName(config, entry.name) orelse continue;
        stats.matched += 1;

        const rule = config.rules[matched.rule_index];
        const source = try std.fs.path.join(allocator, &.{ config.work_dir, entry.name });
        defer allocator.free(source);
        const target_dir = try std.fs.path.join(allocator, &.{ save_dir, rule.directory });
        defer allocator.free(target_dir);
        const target = try std.fs.path.join(allocator, &.{ target_dir, entry.name });
        defer allocator.free(target);

        cwd.rename(source, cwd, target, io) catch |err| {
            stats.failed += 1;
            log.warn("failed to move '{s}' to '{s}': {t}", .{ source, target, err });
            options.observer.emit(.{ .move_failed = .{
                .number = matched.number,
                .rule_index = matched.rule_index,
                .source = source,
                .target = target,
                .err = err,
            } });
            continue;
        };

        stats.moved += 1;
        log.info("moved '{s}' to '{s}'", .{ source, target });
        options.observer.emit(.{ .moved = .{
            .number = matched.number,
            .rule_index = matched.rule_index,
            .source = source,
            .target = target,
        } });
    }

    return stats;
}

pub const WatchMode = enum {
    /// Fixed-interval scans.  This is the default and matches the original
    /// behavior.
    poll,
    /// Experimental system event based watching (Linux inotify / Windows
    /// `ReadDirectoryChangesW`).  Falls back to polling when unavailable.
    events,
};

pub const ScanReason = enum {
    initial,
    event,
    fallback,
    poll,
    retry,
};

pub const ScanResult = union(enum) {
    ok: Stats,
    failed: anyerror,
};

pub const WatchStatus = enum {
    poll,
    events,
    degraded,
};

/// Optional integration hooks.  The CLI ignores them; the UI uses them to
/// update live statistics and to resolve the output directory for each scan.
pub const WatchHooks = struct {
    context: ?*anyopaque = null,
    on_scan: ?*const fn (context: ?*anyopaque, reason: ScanReason, result: ScanResult) void = null,
    save_dir: ?*const fn (context: ?*anyopaque) []const u8 = null,
    on_status: ?*const fn (context: ?*anyopaque, status: WatchStatus, err: ?anyerror) void = null,

    fn emitScan(self: WatchHooks, reason: ScanReason, result: ScanResult) void {
        if (self.on_scan) |callback| callback(self.context, reason, result);
    }

    fn resolveSaveDir(self: WatchHooks, fallback: []const u8) []const u8 {
        if (self.save_dir) |callback| {
            const dir = callback(self.context);
            if (dir.len > 0) return dir;
        }
        return fallback;
    }

    fn emitStatus(self: WatchHooks, status: WatchStatus, err: ?anyerror) void {
        if (self.on_status) |callback| callback(self.context, status, err);
    }
};

pub const WatchOptions = struct {
    /// Defaults to fixed-interval polling while event watching is
    /// experimental.
    mode: WatchMode = .poll,
    interval: std.Io.Duration = default_interval,
    /// Safety scan while event watching is active.
    fallback_interval: std.Io.Duration = default_fallback_interval,
    /// Wait for this much quiet time after a change before scanning.
    debounce: std.Io.Duration = default_event_debounce,
    /// Force a scan if changes never go quiet for this long.
    max_debounce: std.Io.Duration = default_event_max_debounce,
    /// Optional flag checked between scans. Set it to `true` to stop.
    stop: ?*const std.atomic.Value(bool) = null,
    /// Stop after this many scans (useful for tests or one-shot jobs).
    max_scans: ?usize = null,
    observer: Observer = .{},
    /// Override `config.save_dir` for every scan.
    save_dir: ?[]const u8 = null,
    hooks: WatchHooks = .{},
    log_scan_errors: bool = true,
    /// `false` keeps retrying when the work directory does not exist yet.
    strict_start: bool = true,
};

pub const WatchStats = struct {
    scans: usize = 0,
    failed_scans: usize = 0,
    /// Successful scans triggered by a file-system event.
    event_scans: usize = 0,
    /// Successful fallback/overflow scans.
    fallback_scans: usize = 0,
    total: Stats = .{},
};

/// Watch `config.work_dir` and sort matching files until stopped.
///
/// `WatchMode.poll` keeps the original one-second polling behavior.
/// `WatchMode.events` is experimental and only supported on Linux and
/// Windows; it automatically falls back to polling when the event source is
/// unavailable.
///
/// This blocks the calling thread; run it on a worker thread when integrating
/// with a UI.
pub fn watch(
    allocator: Allocator,
    io: std.Io,
    config: *const Config,
    options: WatchOptions,
) !WatchStats {
    try config.validate();
    if (options.strict_start) try checkWorkDir(io, config.work_dir);

    log.info("watching '{s}' (mode {s}, prefix '{s}', suffix '{s}')", .{
        config.work_dir,
        @tagName(options.mode),
        config.prefix,
        config.suffix,
    });
    defer log.info("stopped watching '{s}'", .{config.work_dir});

    var runner = WatchRunner{
        .allocator = allocator,
        .io = io,
        .config = config,
        .options = options,
        .max_scans = options.max_scans orelse std.math.maxInt(usize),
    };

    return switch (options.mode) {
        .poll => watchPoll(&runner),
        .events => watchEvents(&runner),
    };
}

const ScanOutcome = enum {
    scanned,
    failed,
    canceled,
};

const WatchRunner = struct {
    allocator: Allocator,
    io: std.Io,
    config: *const Config,
    options: WatchOptions,
    result: WatchStats = .{},
    max_scans: usize,

    fn stopRequested(self: *const WatchRunner) bool {
        if (self.options.stop) |stop| return stop.load(.acquire);
        return false;
    }

    fn maxReached(self: *const WatchRunner) bool {
        return self.result.scans + self.result.failed_scans >= self.max_scans;
    }

    fn attemptScan(self: *WatchRunner, reason: ScanReason) ScanOutcome {
        const fallback_save_dir = self.options.save_dir orelse self.config.save_dir;
        const save_dir = self.options.hooks.resolveSaveDir(fallback_save_dir);

        const stats = sortOnce(self.allocator, self.io, self.config, .{
            .observer = self.options.observer,
            .save_dir = save_dir,
        }) catch |err| {
            if (err == error.Canceled) {
                self.options.hooks.emitScan(reason, .{ .failed = err });
                return .canceled;
            }

            self.result.failed_scans += 1;
            if (self.options.log_scan_errors) log.warn("scan failed: {t}", .{err});
            self.options.hooks.emitScan(reason, .{ .failed = err });
            return .failed;
        };

        self.result.scans += 1;
        self.result.total.add(stats);
        switch (reason) {
            .event => self.result.event_scans += 1,
            .fallback => self.result.fallback_scans += 1,
            else => {},
        }
        self.options.hooks.emitScan(reason, .{ .ok = stats });
        return .scanned;
    }
};

fn watchPoll(runner: *WatchRunner) WatchStats {
    runner.options.hooks.emitStatus(.poll, null);

    while (!runner.maxReached()) {
        if (runner.stopRequested()) break;

        const outcome = runner.attemptScan(.poll);
        if (outcome == .canceled) break;
        if (runner.maxReached()) break;
        if (runner.stopRequested()) break;
        if (!sleepInterval(runner.io, runner.options.interval, runner.options.stop)) break;
    }

    return runner.result;
}

fn watchEvents(runner: *WatchRunner) WatchStats {
    var source: ?event_source.Source = null;
    var effective_events = false;
    var degraded = false;
    var retry_backoff_ns: i96 = initial_retry_backoff_ns;
    var retry_due: ?i96 = null;
    var fallback_due: i96 = 0;
    var scan_retry_due: ?i96 = null;
    var dirty_since: ?i96 = null;
    var last_event_ns: i96 = 0;
    var poll_due: i96 = 0;

    defer if (source) |*src| src.deinit(runner.allocator);

    var now = clockNow(runner.io);

    if (event_source.supported()) {
        if (event_source.init(runner.allocator, runner.config.work_dir)) |src| {
            source = src;
            effective_events = true;
            runner.options.hooks.emitStatus(.events, null);
        } else |err| {
            degraded = true;
            log.warn("event watching unavailable ({t}); falling back to polling", .{err});
            runner.options.hooks.emitStatus(.degraded, err);
            retry_due = now + retry_backoff_ns;
            retry_backoff_ns = @min(retry_backoff_ns * 2, max_retry_backoff_ns);
        }
    } else {
        degraded = true;
        log.info("event watching is not supported on this platform; using polling", .{});
        runner.options.hooks.emitStatus(.degraded, error.UnsupportedPlatform);
    }

    if (runner.stopRequested() or runner.maxReached()) return runner.result;

    var outcome = runner.attemptScan(.initial);
    now = clockNow(runner.io);
    if (outcome == .canceled) return runner.result;

    fallback_due = now + runner.options.fallback_interval.nanoseconds;
    poll_due = now + runner.options.interval.nanoseconds;
    if (outcome == .failed and effective_events) {
        scan_retry_due = now + runner.options.interval.nanoseconds;
    }
    if (runner.stopRequested() or runner.maxReached()) return runner.result;

    while (true) {
        if (runner.stopRequested() or runner.maxReached()) break;
        now = clockNow(runner.io);

        if (effective_events) {
            // A previous scan failed; retry it before waiting for events.
            if (scan_retry_due) |due| {
                if (now >= due) {
                    outcome = runner.attemptScan(.retry);
                    now = clockNow(runner.io);
                    dirty_since = null;
                    if (outcome == .canceled) break;
                    if (outcome == .failed) {
                        scan_retry_due = now + runner.options.interval.nanoseconds;
                    } else {
                        scan_retry_due = null;
                        fallback_due = now + runner.options.fallback_interval.nanoseconds;
                    }
                    if (runner.maxReached()) break;
                    continue;
                }
            }

            // Wait until the event stream has been quiet for `debounce`.
            if (dirty_since) |since| {
                if (eventScanDue(
                    now,
                    since,
                    last_event_ns,
                    runner.options.debounce.nanoseconds,
                    runner.options.max_debounce.nanoseconds,
                )) {
                    outcome = runner.attemptScan(.event);
                    now = clockNow(runner.io);
                    dirty_since = null;
                    fallback_due = now + runner.options.fallback_interval.nanoseconds;
                    if (outcome == .canceled) break;
                    if (outcome == .failed) {
                        scan_retry_due = now + runner.options.interval.nanoseconds;
                    } else {
                        scan_retry_due = null;
                    }
                    if (runner.maxReached()) break;
                    continue;
                }
            }

            // Periodic safety scan.
            if (now >= fallback_due) {
                outcome = runner.attemptScan(.fallback);
                now = clockNow(runner.io);
                dirty_since = null;
                fallback_due = now + runner.options.fallback_interval.nanoseconds;
                if (outcome == .canceled) break;
                if (outcome == .failed) {
                    scan_retry_due = now + runner.options.interval.nanoseconds;
                } else {
                    scan_retry_due = null;
                }
                if (runner.maxReached()) break;
                continue;
            }

            var wait_ns = fallback_due - now;
            if (dirty_since) |since| {
                wait_ns = @min(wait_ns, eventScanWait(
                    now,
                    since,
                    last_event_ns,
                    runner.options.debounce.nanoseconds,
                    runner.options.max_debounce.nanoseconds,
                ));
            }
            if (scan_retry_due) |due| wait_ns = @min(wait_ns, due - now);
            wait_ns = @max(0, @min(wait_ns, event_wait_slice_ns));

            const maybe_event = source.?.wait(wait_ns) catch |err| {
                source.?.deinit(runner.allocator);
                source = null;
                effective_events = false;
                dirty_since = null;

                now = clockNow(runner.io);
                retry_due = now + retry_backoff_ns;
                retry_backoff_ns = @min(retry_backoff_ns * 2, max_retry_backoff_ns);
                log.warn("event watching failed ({t}); falling back to polling", .{err});
                if (!degraded) {
                    degraded = true;
                    runner.options.hooks.emitStatus(.degraded, err);
                }

                // Do not leave a gap while switching to polling.
                outcome = runner.attemptScan(.fallback);
                now = clockNow(runner.io);
                fallback_due = now + runner.options.fallback_interval.nanoseconds;
                poll_due = now + runner.options.interval.nanoseconds;
                scan_retry_due = null;
                if (outcome == .canceled) break;
                if (runner.maxReached()) break;
                continue;
            };

            if (maybe_event) |ev| {
                now = clockNow(runner.io);
                switch (ev) {
                    .changed => {
                        if (dirty_since == null) dirty_since = now;
                        last_event_ns = now;
                    },
                    .overflow => {
                        dirty_since = null;
                        outcome = runner.attemptScan(.fallback);
                        now = clockNow(runner.io);
                        fallback_due = now + runner.options.fallback_interval.nanoseconds;
                        if (outcome == .canceled) break;
                        if (outcome == .failed) {
                            scan_retry_due = now + runner.options.interval.nanoseconds;
                        } else {
                            scan_retry_due = null;
                        }
                        if (runner.maxReached()) break;
                    },
                }
            }
            continue;
        }

        // Event source unavailable: poll, and try to restore event watching
        // with exponential backoff.
        if (retry_due) |due| {
            if (now >= due) {
                if (event_source.init(runner.allocator, runner.config.work_dir)) |src| {
                    source = src;
                    effective_events = true;
                    retry_due = null;
                    retry_backoff_ns = initial_retry_backoff_ns;
                    if (degraded) {
                        degraded = false;
                        log.info("event watching recovered", .{});
                        runner.options.hooks.emitStatus(.events, null);
                    }
                    // Cover the small gap between the last poll and re-arming.
                    fallback_due = now;
                    continue;
                } else |_| {
                    retry_due = now + retry_backoff_ns;
                    retry_backoff_ns = @min(retry_backoff_ns * 2, max_retry_backoff_ns);
                }
            }
        }

        if (now >= poll_due) {
            outcome = runner.attemptScan(.retry);
            now = clockNow(runner.io);
            poll_due = now + runner.options.interval.nanoseconds;
            if (outcome == .canceled) break;
            if (runner.maxReached()) break;
            continue;
        }

        var wait_ns = poll_due - now;
        if (retry_due) |due| wait_ns = @min(wait_ns, due - now);
        wait_ns = @max(0, @min(wait_ns, poll_sleep_slice_ns));
        if (!sleepFor(runner.io, wait_ns)) break;
    }

    return runner.result;
}

fn eventScanDue(
    now: i96,
    dirty_since: i96,
    last_event_ns: i96,
    debounce_ns: i96,
    max_debounce_ns: i96,
) bool {
    return now - last_event_ns >= debounce_ns or
        now - dirty_since >= max_debounce_ns;
}

fn eventScanWait(
    now: i96,
    dirty_since: i96,
    last_event_ns: i96,
    debounce_ns: i96,
    max_debounce_ns: i96,
) i96 {
    const quiet_wait = debounce_ns - (now - last_event_ns);
    const force_wait = max_debounce_ns - (now - dirty_since);
    return @max(0, @min(quiet_wait, force_wait));
}

fn clockNow(io: std.Io) i96 {
    return std.Io.Clock.awake.now(io).nanoseconds;
}

fn sleepFor(io: std.Io, duration_ns: i96) bool {
    if (duration_ns <= 0) return true;
    std.Io.sleep(io, .{ .nanoseconds = duration_ns }, .awake) catch return false;
    return true;
}

/// Sleep in small chunks so a stop request is observed promptly even in
/// polling mode.
fn sleepInterval(
    io: std.Io,
    interval: std.Io.Duration,
    stop: ?*const std.atomic.Value(bool),
) bool {
    var remaining = interval.nanoseconds;
    while (remaining > 0) {
        if (stop) |flag| {
            if (flag.load(.acquire)) return false;
        }
        const chunk = @min(remaining, poll_sleep_slice_ns);
        if (!sleepFor(io, chunk)) return false;
        remaining -= chunk;
    }
    return true;
}

fn checkWorkDir(io: std.Io, work_dir: []const u8) !void {
    var dir = std.Io.Dir.cwd().openDir(io, work_dir, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return error.WorkDirNotFound,
        error.NotDir => return error.WorkDirNotDir,
        else => return err,
    };
    dir.close(io);
}

test "matchFileName handles prefix, digits, suffix, and ranges" {
    const allocator = std.testing.allocator;

    var config = try Config.fromSpec(allocator, .{
        .prefix = "nv20",
        .suffix = ".png",
        .rules = &.{
            .{ .directory = "attack", .start = 0, .end = 10 },
            .{ .directory = "death", .start = 11, .end = 20 },
        },
    });
    defer config.deinit();

    {
        const matched = matchFileName(&config, "nv20001.png").?;
        try std.testing.expectEqual(@as(i64, 1), matched.number);
        try std.testing.expectEqual(@as(usize, 0), matched.rule_index);
    }
    {
        const matched = matchFileName(&config, "nv20015.png").?;
        try std.testing.expectEqual(@as(i64, 15), matched.number);
        try std.testing.expectEqual(@as(usize, 1), matched.rule_index);
    }
    {
        const matched = matchFileName(&config, "nv20010-extra.png").?;
        try std.testing.expectEqual(@as(i64, 10), matched.number);
    }

    try std.testing.expectEqual(@as(?Match, null), matchFileName(&config, "nv20021.png"));
    try std.testing.expectEqual(@as(?Match, null), matchFileName(&config, "nv20.png"));
    try std.testing.expectEqual(@as(?Match, null), matchFileName(&config, "nv20abc.png"));
    try std.testing.expectEqual(@as(?Match, null), matchFileName(&config, "other001.png"));
    try std.testing.expectEqual(@as(?Match, null), matchFileName(&config, "nv20001.jpg"));
    try std.testing.expectEqual(@as(?Match, null), matchFileName(&config, "nv209999999999999999999999.png"));
}

test "empty suffix accepts any trailing text" {
    const allocator = std.testing.allocator;

    var config = try Config.fromSpec(allocator, .{
        .prefix = "shot",
        .rules = &.{
            .{ .directory = "keep", .start = 3, .end = 4 },
        },
    });
    defer config.deinit();

    try std.testing.expect(matchFileName(&config, "shot3.jpg") != null);
    try std.testing.expect(matchFileName(&config, "shot4") != null);
}

test "sortOnce moves matching files and leaves the rest" {
    const test_support = @import("test_support.zig");
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var tmp = try test_support.TempDir.init(allocator);
    defer tmp.deinit(allocator);

    try tmp.tmp.dir.createDirPath(io, "work");
    try tmp.tmp.dir.createDirPath(io, "work/nv20006.png");

    try tmp.tmp.dir.writeFile(io, .{ .sub_path = "work/nv20005.png", .data = "five" });
    try tmp.tmp.dir.writeFile(io, .{ .sub_path = "work/nv20012.png", .data = "twelve" });
    try tmp.tmp.dir.writeFile(io, .{ .sub_path = "work/nv20015.png", .data = "fifteen" });
    try tmp.tmp.dir.writeFile(io, .{ .sub_path = "work/nv20099.png", .data = "out-of-range" });
    try tmp.tmp.dir.writeFile(io, .{ .sub_path = "work/nv20abc.png", .data = "no-number" });
    try tmp.tmp.dir.writeFile(io, .{ .sub_path = "work/nv20007.jpg", .data = "wrong-suffix" });
    try tmp.tmp.dir.writeFile(io, .{ .sub_path = "work/other001.png", .data = "wrong-prefix" });

    const work_dir = try tmp.join(allocator, &.{"work"});
    defer allocator.free(work_dir);
    const save_dir = try tmp.join(allocator, &.{"save"});
    defer allocator.free(save_dir);

    var config = try Config.fromSpec(allocator, .{
        .work_dir = work_dir,
        .save_dir = save_dir,
        .prefix = "nv20",
        .suffix = ".png",
        .rules = &.{
            .{ .directory = "attack", .start = 0, .end = 10 },
            .{ .directory = "death", .start = 11, .end = 20 },
        },
    });
    defer config.deinit();

    const stats = try sortOnce(allocator, io, &config, .{});

    try std.testing.expect(stats.scanned >= 8);
    try std.testing.expectEqual(@as(usize, 3), stats.matched);
    try std.testing.expectEqual(@as(usize, 3), stats.moved);
    try std.testing.expectEqual(@as(usize, 0), stats.failed);

    try tmp.tmp.dir.access(io, "save/attack/nv20005.png", .{});
    try tmp.tmp.dir.access(io, "save/death/nv20012.png", .{});
    try tmp.tmp.dir.access(io, "save/death/nv20015.png", .{});

    try std.testing.expectError(error.FileNotFound, tmp.tmp.dir.access(io, "work/nv20005.png", .{}));
    try std.testing.expectError(error.FileNotFound, tmp.tmp.dir.access(io, "work/nv20012.png", .{}));
    try std.testing.expectError(error.FileNotFound, tmp.tmp.dir.access(io, "work/nv20015.png", .{}));

    // Unmatched files stay in the work directory.
    try tmp.tmp.dir.access(io, "work/nv20099.png", .{});
    try tmp.tmp.dir.access(io, "work/nv20abc.png", .{});
    try tmp.tmp.dir.access(io, "work/nv20007.jpg", .{});
    try tmp.tmp.dir.access(io, "work/other001.png", .{});
    try tmp.tmp.dir.access(io, "work/nv20006.png", .{});
}

test "sortOnce can use an alternate output directory" {
    const test_support = @import("test_support.zig");
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var tmp = try test_support.TempDir.init(allocator);
    defer tmp.deinit(allocator);

    try tmp.tmp.dir.createDirPath(io, "work");
    try tmp.tmp.dir.writeFile(io, .{ .sub_path = "work/nv20005.png", .data = "five" });

    const work_dir = try tmp.join(allocator, &.{"work"});
    defer allocator.free(work_dir);
    const default_save_dir = try tmp.join(allocator, &.{"save-default"});
    defer allocator.free(default_save_dir);
    const alt_save_dir = try tmp.join(allocator, &.{"save-alt"});
    defer allocator.free(alt_save_dir);

    const extra_save_dirs = [_][]const u8{alt_save_dir};
    var config = try Config.fromSpec(allocator, .{
        .work_dir = work_dir,
        .save_dir = default_save_dir,
        .extra_save_dirs = &extra_save_dirs,
        .prefix = "nv20",
        .suffix = ".png",
        .rules = &.{
            .{ .directory = "attack", .start = 0, .end = 10 },
        },
    });
    defer config.deinit();

    try std.testing.expectEqual(@as(usize, 2), config.outputDirCount());
    try std.testing.expectEqualStrings(default_save_dir, config.outputDir(0).?);
    try std.testing.expectEqualStrings(alt_save_dir, config.outputDir(1).?);

    const stats = try sortOnce(allocator, io, &config, .{ .save_dir = config.outputDir(1) });
    try std.testing.expectEqual(@as(usize, 1), stats.moved);

    try tmp.tmp.dir.access(io, "save-alt/attack/nv20005.png", .{});
    try std.testing.expectError(
        error.FileNotFound,
        tmp.tmp.dir.access(io, "save-default/attack/nv20005.png", .{}),
    );
}

test "sortOnce reports moves to an observer" {
    const test_support = @import("test_support.zig");
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const Collector = struct {
        const Self = @This();

        moved: usize = 0,
        failed: usize = 0,

        fn onEvent(context: ?*anyopaque, event: Event) void {
            const self: *Self = @ptrCast(@alignCast(context.?));
            switch (event) {
                .moved => self.moved += 1,
                .move_failed => self.failed += 1,
            }
        }
    };

    var tmp = try test_support.TempDir.init(allocator);
    defer tmp.deinit(allocator);

    try tmp.tmp.dir.createDirPath(io, "work");
    try tmp.tmp.dir.writeFile(io, .{ .sub_path = "work/nv20001.png", .data = "one" });

    const work_dir = try tmp.join(allocator, &.{"work"});
    defer allocator.free(work_dir);
    const save_dir = try tmp.join(allocator, &.{"save"});
    defer allocator.free(save_dir);

    var config = try Config.fromSpec(allocator, .{
        .work_dir = work_dir,
        .save_dir = save_dir,
        .prefix = "nv20",
        .suffix = ".png",
        .rules = &.{
            .{ .directory = "attack", .start = 0, .end = 10 },
        },
    });
    defer config.deinit();

    var collector: Collector = .{};
    const stats = try sortOnce(allocator, io, &config, .{
        .observer = .{
            .context = &collector,
            .callback = Collector.onEvent,
        },
    });

    try std.testing.expectEqual(@as(usize, 1), stats.moved);
    try std.testing.expectEqual(@as(usize, 1), collector.moved);
    try std.testing.expectEqual(@as(usize, 0), collector.failed);
}

test "sortOnce reports failed moves and keeps the source" {
    const test_support = @import("test_support.zig");
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    // The move is expected to fail; keep the test output clean.
    const previous_log_level = std.testing.log_level;
    std.testing.log_level = .err;
    defer std.testing.log_level = previous_log_level;

    const Collector = struct {
        const Self = @This();

        moved: usize = 0,
        failed: usize = 0,

        fn onEvent(context: ?*anyopaque, event: Event) void {
            const self: *Self = @ptrCast(@alignCast(context.?));
            switch (event) {
                .moved => self.moved += 1,
                .move_failed => self.failed += 1,
            }
        }
    };

    var tmp = try test_support.TempDir.init(allocator);
    defer tmp.deinit(allocator);

    try tmp.tmp.dir.createDirPath(io, "work");
    try tmp.tmp.dir.createDirPath(io, "save/attack/nv20001.png");
    try tmp.tmp.dir.writeFile(io, .{ .sub_path = "work/nv20001.png", .data = "one" });

    const work_dir = try tmp.join(allocator, &.{"work"});
    defer allocator.free(work_dir);
    const save_dir = try tmp.join(allocator, &.{"save"});
    defer allocator.free(save_dir);

    var config = try Config.fromSpec(allocator, .{
        .work_dir = work_dir,
        .save_dir = save_dir,
        .prefix = "nv20",
        .suffix = ".png",
        .rules = &.{
            .{ .directory = "attack", .start = 0, .end = 10 },
        },
    });
    defer config.deinit();

    var collector: Collector = .{};
    const stats = try sortOnce(allocator, io, &config, .{
        .observer = .{
            .context = &collector,
            .callback = Collector.onEvent,
        },
    });

    try std.testing.expectEqual(@as(usize, 1), stats.matched);
    try std.testing.expectEqual(@as(usize, 0), stats.moved);
    try std.testing.expectEqual(@as(usize, 1), stats.failed);
    try std.testing.expectEqual(@as(usize, 1), collector.failed);
    try tmp.tmp.dir.access(io, "work/nv20001.png", .{});
}

test "sortOnce surfaces missing work directories" {
    const test_support = @import("test_support.zig");
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var tmp = try test_support.TempDir.init(allocator);
    defer tmp.deinit(allocator);

    const work_dir = try tmp.join(allocator, &.{"missing"});
    defer allocator.free(work_dir);
    const save_dir = try tmp.join(allocator, &.{"save"});
    defer allocator.free(save_dir);

    var config = try Config.fromSpec(allocator, .{
        .work_dir = work_dir,
        .save_dir = save_dir,
    });
    defer config.deinit();

    try std.testing.expectError(
        error.WorkDirNotFound,
        sortOnce(allocator, io, &config, .{}),
    );
    // A failed preflight should not create the output directory.
    try std.testing.expectError(error.FileNotFound, tmp.tmp.dir.access(io, "save", .{}));
}

test "watch performs one scan with max_scans" {
    const test_support = @import("test_support.zig");
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var tmp = try test_support.TempDir.init(allocator);
    defer tmp.deinit(allocator);

    try tmp.tmp.dir.createDirPath(io, "work");
    try tmp.tmp.dir.writeFile(io, .{ .sub_path = "work/nv20002.png", .data = "two" });

    const work_dir = try tmp.join(allocator, &.{"work"});
    defer allocator.free(work_dir);
    const save_dir = try tmp.join(allocator, &.{"save"});
    defer allocator.free(save_dir);

    var config = try Config.fromSpec(allocator, .{
        .work_dir = work_dir,
        .save_dir = save_dir,
        .prefix = "nv20",
        .suffix = ".png",
        .rules = &.{
            .{ .directory = "attack", .start = 0, .end = 10 },
        },
    });
    defer config.deinit();

    const result = try watch(allocator, io, &config, .{ .max_scans = 1 });

    try std.testing.expectEqual(@as(usize, 1), result.scans);
    try std.testing.expectEqual(@as(usize, 0), result.failed_scans);
    try std.testing.expectEqual(@as(usize, 1), result.total.moved);
    try tmp.tmp.dir.access(io, "save/attack/nv20002.png", .{});
}

test "watch honors a pre-set stop flag" {
    const test_support = @import("test_support.zig");
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var tmp = try test_support.TempDir.init(allocator);
    defer tmp.deinit(allocator);

    try tmp.tmp.dir.createDirPath(io, "work");
    try tmp.tmp.dir.writeFile(io, .{ .sub_path = "work/nv20002.png", .data = "two" });

    const work_dir = try tmp.join(allocator, &.{"work"});
    defer allocator.free(work_dir);
    const save_dir = try tmp.join(allocator, &.{"save"});
    defer allocator.free(save_dir);

    var config = try Config.fromSpec(allocator, .{
        .work_dir = work_dir,
        .save_dir = save_dir,
        .prefix = "nv20",
        .suffix = ".png",
        .rules = &.{
            .{ .directory = "attack", .start = 0, .end = 10 },
        },
    });
    defer config.deinit();

    var stop = std.atomic.Value(bool).init(true);
    const result = try watch(allocator, io, &config, .{
        .stop = &stop,
        .max_scans = 1,
    });

    try std.testing.expectEqual(@as(usize, 0), result.scans);
    try tmp.tmp.dir.access(io, "work/nv20002.png", .{});
}

test "linux event source reports a closed file" {
    const builtin = @import("builtin");
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const test_support = @import("test_support.zig");
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var tmp = try test_support.TempDir.init(allocator);
    defer tmp.deinit(allocator);

    try tmp.tmp.dir.createDirPath(io, "work");
    const work_dir = try tmp.join(allocator, &.{"work"});
    defer allocator.free(work_dir);

    var source = try event_source.init(allocator, work_dir);
    defer source.deinit(allocator);

    try tmp.tmp.dir.writeFile(io, .{ .sub_path = "work/nv20001.png", .data = "one" });

    const changed = try source.wait(2 * std.time.ns_per_s);
    try std.testing.expectEqual(event_source.Event.changed, changed.?);
}

test "event debounce waits for quiet but forces a slow stream" {
    const debounce = default_event_debounce.nanoseconds;
    const max_debounce = default_event_max_debounce.nanoseconds;

    try std.testing.expect(!eventScanDue(0, 0, 0, debounce, max_debounce));
    try std.testing.expect(eventScanDue(debounce, 0, 0, debounce, max_debounce));
    try std.testing.expect(!eventScanDue(500 * std.time.ns_per_ms, 0, 400 * std.time.ns_per_ms, debounce, max_debounce));
    try std.testing.expect(eventScanDue(max_debounce, 0, max_debounce - 10, debounce, max_debounce));
    try std.testing.expectEqual(debounce, eventScanWait(0, 0, 0, debounce, max_debounce));
}

test "watch event mode still performs fallback scans" {
    const test_support = @import("test_support.zig");
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var tmp = try test_support.TempDir.init(allocator);
    defer tmp.deinit(allocator);

    try tmp.tmp.dir.createDirPath(io, "work");
    try tmp.tmp.dir.writeFile(io, .{ .sub_path = "work/nv20002.png", .data = "two" });

    const work_dir = try tmp.join(allocator, &.{"work"});
    defer allocator.free(work_dir);
    const save_dir = try tmp.join(allocator, &.{"save"});
    defer allocator.free(save_dir);

    var config = try Config.fromSpec(allocator, .{
        .work_dir = work_dir,
        .save_dir = save_dir,
        .prefix = "nv20",
        .suffix = ".png",
        .rules = &.{
            .{ .directory = "attack", .start = 0, .end = 10 },
        },
    });
    defer config.deinit();

    const result = try watch(allocator, io, &config, .{
        .mode = .events,
        .interval = .{ .nanoseconds = 50 * std.time.ns_per_ms },
        .fallback_interval = .{ .nanoseconds = 50 * std.time.ns_per_ms },
        .debounce = .{ .nanoseconds = 10 * std.time.ns_per_ms },
        .max_debounce = .{ .nanoseconds = 20 * std.time.ns_per_ms },
        .max_scans = 2,
    });

    try std.testing.expect(result.scans >= 2);
    try std.testing.expectEqual(@as(usize, 1), result.total.moved);
    try tmp.tmp.dir.access(io, "save/attack/nv20002.png", .{});
}

test "event mode degrades to polling when the work directory is missing" {
    const test_support = @import("test_support.zig");
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    // The event source is expected to fail in this test.
    const previous_log_level = std.testing.log_level;
    std.testing.log_level = .err;
    defer std.testing.log_level = previous_log_level;

    var tmp = try test_support.TempDir.init(allocator);
    defer tmp.deinit(allocator);

    const work_dir = try tmp.join(allocator, &.{"missing"});
    defer allocator.free(work_dir);
    const save_dir = try tmp.join(allocator, &.{"save"});
    defer allocator.free(save_dir);

    var config = try Config.fromSpec(allocator, .{
        .work_dir = work_dir,
        .save_dir = save_dir,
    });
    defer config.deinit();

    const Collector = struct {
        status: ?WatchStatus = null,
        failed: bool = false,

        fn onStatus(context: ?*anyopaque, status: WatchStatus, _: ?anyerror) void {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            self.status = status;
        }

        fn onScan(context: ?*anyopaque, _: ScanReason, result: ScanResult) void {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            switch (result) {
                .failed => self.failed = true,
                .ok => {},
            }
        }
    };

    var collector: Collector = .{};
    const result = try watch(allocator, io, &config, .{
        .mode = .events,
        .strict_start = false,
        .max_scans = 1,
        .log_scan_errors = false,
        .hooks = .{
            .context = &collector,
            .on_status = Collector.onStatus,
            .on_scan = Collector.onScan,
        },
    });

    try std.testing.expectEqual(@as(usize, 1), result.failed_scans);
    try std.testing.expect(collector.failed);
    try std.testing.expectEqual(@as(?WatchStatus, .degraded), collector.status);
}
