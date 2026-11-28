const std = @import("std");

const Allocator = std.mem.Allocator;
const Config = @import("config.zig").Config;

const log = std.log.scoped(.sorter);

pub const default_interval: std.Io.Duration = .{ .nanoseconds = std.time.ns_per_s };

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

pub const WatchOptions = struct {
    interval: std.Io.Duration = default_interval,
    /// Optional flag checked between scans. Set it to `true` to stop.
    stop: ?*const std.atomic.Value(bool) = null,
    /// Stop after this many scans (useful for tests or one-shot jobs).
    max_scans: ?usize = null,
    observer: Observer = .{},
    /// Override `config.save_dir` for every scan.
    save_dir: ?[]const u8 = null,
    log_scan_errors: bool = true,
};

pub const WatchStats = struct {
    scans: usize = 0,
    failed_scans: usize = 0,
    total: Stats = .{},
};

/// Poll `config.work_dir` and sort new files until stopped.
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
    try checkWorkDir(io, config.work_dir);

    log.info("watching '{s}' (prefix '{s}', suffix '{s}')", .{
        config.work_dir,
        config.prefix,
        config.suffix,
    });
    defer log.info("stopped watching '{s}'", .{config.work_dir});

    var result: WatchStats = .{};
    const max_scans = options.max_scans orelse std.math.maxInt(usize);

    while (result.scans + result.failed_scans < max_scans) {
        if (options.stop) |stop| {
            if (stop.load(.acquire)) break;
        }

        const stats = sortOnce(allocator, io, config, .{
            .observer = options.observer,
            .save_dir = options.save_dir,
        }) catch |err| switch (err) {
            error.Canceled => break,
            else => {
                result.failed_scans += 1;
                if (options.log_scan_errors) log.warn("scan failed: {t}", .{err});
                if (result.scans + result.failed_scans >= max_scans) break;
                if (!sleepInterval(io, options.interval)) break;
                continue;
            },
        };

        result.scans += 1;
        result.total.add(stats);

        if (result.scans + result.failed_scans >= max_scans) break;
        if (options.stop) |stop| {
            if (stop.load(.acquire)) break;
        }
        if (!sleepInterval(io, options.interval)) break;
    }

    return result;
}

fn sleepInterval(io: std.Io, interval: std.Io.Duration) bool {
    if (interval.nanoseconds <= 0) return true;
    std.Io.sleep(io, interval, .awake) catch return false;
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
