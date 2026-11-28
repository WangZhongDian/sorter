const std = @import("std");
const builtin = @import("builtin");

const Allocator = std.mem.Allocator;

/// A sorter configuration.
///
/// `Config` owns all of its memory. Create one with `init`, `fromSpec`,
/// `parse`, `load`, or `clone`, and release it with `deinit`.
///
/// JSON format (compatible with the original Go tool):
///
/// ```json
/// {
///   "work_dir": "in",
///   "save_dir": "out",
///   "extra_save_dirs": ["out-b", "out-c"],
///   "prefix": "shot",
///   "suffix": ".png",
///   "config": [
///     { "directory": "attack", "start": 0, "end": 10 }
///   ]
/// }
/// ```
///
/// `save_dir` is the default (first) output directory. `extra_save_dirs`
/// holds additional choices; both are compatible with old configurations.
///
/// `rules` is accepted as an alias for `config` when reading. The canonical
/// field name written back is `config`.
pub const Config = struct {
    allocator: Allocator,
    work_dir: []u8,
    save_dir: []u8,
    /// Additional output directories. `save_dir` is always the first/default.
    extra_save_dirs: [][]u8,
    prefix: []u8,
    suffix: []u8,
    rules: []Rule,

    pub const Rule = struct {
        directory: []u8,
        start: i64,
        end: i64,
    };

    /// Borrowed input used by `fromSpec`.
    pub const RuleSpec = struct {
        directory: []const u8,
        start: i64,
        end: i64,
    };

    /// Borrowed input used by `fromSpec`.
    pub const Spec = struct {
        work_dir: []const u8 = "",
        save_dir: []const u8 = "",
        /// Additional output directories; `save_dir` remains the default.
        extra_save_dirs: []const []const u8 = &.{},
        prefix: []const u8 = "",
        suffix: []const u8 = "",
        rules: []const RuleSpec = &.{},
    };

    pub const ValidationError = error{
        EmptyWorkDir,
        InvalidWorkDir,
        EmptySaveDir,
        InvalidSaveDir,
        EmptyExtraSaveDir,
        InvalidExtraSaveDir,
        EmptyRuleDirectory,
        InvalidRuleDirectory,
        InvalidRuleRange,
    };

    /// Refuse absurdly large configuration files.
    pub const max_file_bytes = 4 * 1024 * 1024;

    /// Create an empty configuration. Useful as a starting point for a UI.
    pub fn init(allocator: Allocator) Allocator.Error!Config {
        return fromSpec(allocator, .{});
    }

    /// Create a configuration by copying every string in `spec`.
    pub fn fromSpec(allocator: Allocator, spec: Spec) Allocator.Error!Config {
        const work_dir = try allocator.dupe(u8, spec.work_dir);
        errdefer allocator.free(work_dir);

        const save_dir = try allocator.dupe(u8, spec.save_dir);
        errdefer allocator.free(save_dir);

        const extra_save_dirs = try allocator.alloc([]u8, spec.extra_save_dirs.len);
        errdefer allocator.free(extra_save_dirs);

        var initialized_extra_save_dirs: usize = 0;
        errdefer for (extra_save_dirs[0..initialized_extra_save_dirs]) |dir| allocator.free(dir);

        const prefix = try allocator.dupe(u8, spec.prefix);
        errdefer allocator.free(prefix);

        const suffix = try allocator.dupe(u8, spec.suffix);
        errdefer allocator.free(suffix);

        const rules = try allocator.alloc(Rule, spec.rules.len);
        errdefer allocator.free(rules);

        var initialized_rules: usize = 0;
        errdefer for (rules[0..initialized_rules]) |rule| allocator.free(rule.directory);

        for (spec.extra_save_dirs, 0..) |dir, index| {
            extra_save_dirs[index] = try allocator.dupe(u8, dir);
            initialized_extra_save_dirs += 1;
        }

        for (spec.rules, 0..) |rule, index| {
            rules[index] = .{
                .directory = try allocator.dupe(u8, rule.directory),
                .start = rule.start,
                .end = rule.end,
            };
            initialized_rules += 1;
        }

        return .{
            .allocator = allocator,
            .work_dir = work_dir,
            .save_dir = save_dir,
            .extra_save_dirs = extra_save_dirs,
            .prefix = prefix,
            .suffix = suffix,
            .rules = rules,
        };
    }

    pub fn deinit(self: *Config) void {
        const allocator = self.allocator;
        allocator.free(self.work_dir);
        allocator.free(self.save_dir);
        for (self.extra_save_dirs) |dir| allocator.free(dir);
        allocator.free(self.extra_save_dirs);
        allocator.free(self.prefix);
        allocator.free(self.suffix);
        for (self.rules) |rule| allocator.free(rule.directory);
        allocator.free(self.rules);
        self.* = undefined;
    }

    /// Parse a configuration from JSON.
    ///
    /// The legacy capitalized `Start` / `End` keys are accepted, matching the
    /// original Go implementation.
    pub fn parse(allocator: Allocator, source: []const u8) !Config {
        const parsed = try std.json.parseFromSlice(WireConfig, allocator, source, .{
            .ignore_unknown_fields = true,
            .allocate = .alloc_always,
        });
        defer parsed.deinit();

        const wire = parsed.value;
        const wire_rules = wire.config orelse wire.rules orelse &[_]WireRule{};

        const rule_specs = try allocator.alloc(RuleSpec, wire_rules.len);
        defer allocator.free(rule_specs);

        for (wire_rules, 0..) |rule, index| {
            const start = rule.start orelse rule.Start orelse return error.MissingRuleStart;
            const end = rule.end orelse rule.End orelse return error.MissingRuleEnd;
            rule_specs[index] = .{
                .directory = rule.directory,
                .start = start,
                .end = end,
            };
        }

        return fromSpec(allocator, .{
            .work_dir = wire.work_dir,
            .save_dir = wire.save_dir,
            .extra_save_dirs = wire.extra_save_dirs,
            .prefix = wire.prefix,
            .suffix = wire.suffix,
            .rules = rule_specs,
        });
    }

    /// Load and parse a configuration file.
    pub fn load(allocator: Allocator, io: std.Io, path: []const u8) !Config {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(max_file_bytes));
        defer allocator.free(bytes);
        return parse(allocator, bytes);
    }

    /// Serialize to JSON. Caller owns the returned buffer.
    pub fn toJson(self: *const Config, allocator: Allocator) ![]u8 {
        return std.json.Stringify.valueAlloc(allocator, self.*, .{
            .whitespace = .indent_2,
        });
    }

    /// Write the configuration as JSON, creating parent directories and
    /// replacing the destination atomically.
    pub fn save(self: *const Config, io: std.Io, path: []const u8) !void {
        return self.write(io, path, .replace);
    }

    /// Write the configuration only if `path` does not exist yet.
    /// Returns `error.PathAlreadyExists` when it does.
    pub fn saveNew(self: *const Config, io: std.Io, path: []const u8) !void {
        return self.write(io, path, .create);
    }

    const WriteMode = enum { replace, create };

    fn write(self: *const Config, io: std.Io, path: []const u8, mode: WriteMode) !void {
        const bytes = try self.toJson(self.allocator);
        defer self.allocator.free(bytes);

        const cwd = std.Io.Dir.cwd();
        if (std.fs.path.dirname(path)) |dirname| {
            if (dirname.len != 0) try cwd.createDirPath(io, dirname);
        }

        var atomic = try cwd.createFileAtomic(io, path, .{ .replace = mode == .replace });
        defer atomic.deinit(io);
        try atomic.file.writeStreamingAll(io, bytes);
        switch (mode) {
            .replace => try atomic.replace(io),
            .create => try atomic.link(io),
        }
    }

    /// Deep-copy this configuration.
    pub fn clone(self: *const Config, allocator: Allocator) !Config {
        const bytes = try self.toJson(allocator);
        defer allocator.free(bytes);
        return parse(allocator, bytes);
    }

    /// Validate everything needed to actually sort files.
    pub fn validate(self: *const Config) ValidationError!void {
        if (self.work_dir.len == 0) return error.EmptyWorkDir;
        if (std.mem.indexOfScalar(u8, self.work_dir, 0) != null) return error.InvalidWorkDir;
        if (self.save_dir.len == 0) return error.EmptySaveDir;
        if (std.mem.indexOfScalar(u8, self.save_dir, 0) != null) return error.InvalidSaveDir;

        for (self.extra_save_dirs) |dir| {
            if (dir.len == 0) return error.EmptyExtraSaveDir;
            if (std.mem.indexOfScalar(u8, dir, 0) != null) return error.InvalidExtraSaveDir;
        }

        for (self.rules) |rule| {
            if (rule.directory.len == 0) return error.EmptyRuleDirectory;
            if (!isSafeRelativeSubdir(rule.directory)) return error.InvalidRuleDirectory;
            if (rule.start > rule.end) return error.InvalidRuleRange;
        }
    }

    /// Find the first rule matching `number`. Ranges are inclusive, just like
    /// the original Go tool.
    pub fn findRule(self: *const Config, number: i64) ?usize {
        for (self.rules, 0..) |rule, index| {
            if (number >= rule.start and number <= rule.end) return index;
        }
        return null;
    }

    /// Number of usable output directories. `save_dir` always counts as one.
    pub fn outputDirCount(self: *const Config) usize {
        return 1 + self.extra_save_dirs.len;
    }

    /// Output directory by index. Index 0 is always `save_dir` (the default);
    /// indexes 1.. are `extra_save_dirs`.
    pub fn outputDir(self: *const Config, index: usize) ?[]const u8 {
        if (index == 0) return self.save_dir;
        const extra_index = index - 1;
        if (extra_index >= self.extra_save_dirs.len) return null;
        return self.extra_save_dirs[extra_index];
    }

    pub fn eql(a: *const Config, b: *const Config) bool {
        if (!std.mem.eql(u8, a.work_dir, b.work_dir)) return false;
        if (!std.mem.eql(u8, a.save_dir, b.save_dir)) return false;
        if (a.extra_save_dirs.len != b.extra_save_dirs.len) return false;
        for (a.extra_save_dirs, b.extra_save_dirs) |a_dir, b_dir| {
            if (!std.mem.eql(u8, a_dir, b_dir)) return false;
        }
        if (!std.mem.eql(u8, a.prefix, b.prefix)) return false;
        if (!std.mem.eql(u8, a.suffix, b.suffix)) return false;
        if (a.rules.len != b.rules.len) return false;
        for (a.rules, b.rules) |a_rule, b_rule| {
            if (!std.mem.eql(u8, a_rule.directory, b_rule.directory)) return false;
            if (a_rule.start != b_rule.start or a_rule.end != b_rule.end) return false;
        }
        return true;
    }

    /// Custom serializer so the in-memory name `rules` is stored under the
    /// original Go-compatible JSON key `config`.
    pub fn jsonStringify(self: Config, json_writer: anytype) !void {
        try json_writer.beginObject();
        try json_writer.objectField("work_dir");
        try json_writer.write(self.work_dir);
        try json_writer.objectField("save_dir");
        try json_writer.write(self.save_dir);
        try json_writer.objectField("extra_save_dirs");
        try json_writer.write(self.extra_save_dirs);
        try json_writer.objectField("prefix");
        try json_writer.write(self.prefix);
        try json_writer.objectField("suffix");
        try json_writer.write(self.suffix);
        try json_writer.objectField("config");
        try json_writer.write(self.rules);
        try json_writer.endObject();
    }
};

const WireConfig = struct {
    work_dir: []const u8 = "",
    save_dir: []const u8 = "",
    extra_save_dirs: []const []const u8 = &.{},
    prefix: []const u8 = "",
    suffix: []const u8 = "",
    config: ?[]const WireRule = null,
    rules: ?[]const WireRule = null,
};

const WireRule = struct {
    directory: []const u8 = "",
    start: ?i64 = null,
    end: ?i64 = null,
    // The original Go struct used capitalized keys in its example config.
    Start: ?i64 = null,
    End: ?i64 = null,
};

/// A rule directory must stay below `save_dir`.
fn isSafeRelativeSubdir(path: []const u8) bool {
    if (path.len == 0) return false;
    if (std.mem.indexOfScalar(u8, path, 0) != null) return false;
    if (std.fs.path.isAbsolute(path)) return false;

    for (path) |byte| {
        if (std.ascii.isControl(byte)) return false;
        if (builtin.os.tag == .windows) switch (byte) {
            ':', '*', '?', '"', '<', '>', '|' => return false,
            else => {},
        };
    }

    var parts = std.mem.splitAny(u8, path, "/\\");
    while (parts.next()) |part| {
        if (part.len == 0) return false;
        if (std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return false;
    }
    return true;
}

const legacy_json =
    \\{
    \\  "work_dir": "t",
    \\  "save_dir": "t1",
    \\  "prefix": "nv20",
    \\  "suffix": ".png",
    \\  "config": [
    \\    {
    \\      "directory": "攻击",
    \\      "Start": 0,
    \\      "End": 10
    \\    },
    \\    {
    \\      "directory": "死亡",
    \\      "Start": 11,
    \\      "End": 20
    \\    }
    \\  ]
    \\}
;

test "parse legacy Go config" {
    const allocator = std.testing.allocator;

    var config = try Config.parse(allocator, legacy_json);
    defer config.deinit();

    try std.testing.expectEqualStrings("t", config.work_dir);
    try std.testing.expectEqualStrings("t1", config.save_dir);
    try std.testing.expectEqualStrings("nv20", config.prefix);
    try std.testing.expectEqualStrings(".png", config.suffix);
    try std.testing.expectEqual(@as(usize, 2), config.rules.len);
    try std.testing.expectEqualStrings("攻击", config.rules[0].directory);
    try std.testing.expectEqual(@as(i64, 0), config.rules[0].start);
    try std.testing.expectEqual(@as(i64, 10), config.rules[0].end);
    try std.testing.expectEqualStrings("死亡", config.rules[1].directory);
    try std.testing.expectEqual(@as(i64, 11), config.rules[1].start);
    try std.testing.expectEqual(@as(i64, 20), config.rules[1].end);
}

test "parse lowercase and rules alias" {
    const allocator = std.testing.allocator;
    const source =
        \\{
        \\  "work_dir": "in",
        \\  "save_dir": "out",
        \\  "prefix": "n",
        \\  "config": [
        \\    { "directory": "a", "start": 1, "end": 2 }
        \\  ]
        \\}
    ;

    var config = try Config.parse(allocator, source);
    defer config.deinit();

    try std.testing.expectEqual(@as(usize, 1), config.rules.len);
    try std.testing.expectEqual(@as(i64, 1), config.rules[0].start);
    try std.testing.expectEqual(@as(i64, 2), config.rules[0].end);

    const alias_source =
        \\{
        \\  "work_dir": "in",
        \\  "save_dir": "out",
        \\  "rules": [
        \\    { "directory": "b", "start": 3, "end": 4 }
        \\  ]
        \\}
    ;

    var alias_config = try Config.parse(allocator, alias_source);
    defer alias_config.deinit();

    try std.testing.expectEqual(@as(usize, 1), alias_config.rules.len);
    try std.testing.expectEqualStrings("b", alias_config.rules[0].directory);
}

test "parse rejects a rule without a range" {
    const allocator = std.testing.allocator;
    const source =
        \\{
        \\  "work_dir": "in",
        \\  "save_dir": "out",
        \\  "config": [
        \\    { "directory": "a", "start": 1 }
        \\  ]
        \\}
    ;

    try std.testing.expectError(error.MissingRuleEnd, Config.parse(allocator, source));
}

test "parse and serialize extra output directories" {
    const allocator = std.testing.allocator;
    const source =
        \\{
        \\  "work_dir": "in",
        \\  "save_dir": "out",
        \\  "extra_save_dirs": ["out2", "out3"],
        \\  "config": [
        \\    { "directory": "a", "start": 1, "end": 2 }
        \\  ]
        \\}
    ;

    var config = try Config.parse(allocator, source);
    defer config.deinit();

    try std.testing.expectEqual(@as(usize, 3), config.outputDirCount());
    try std.testing.expectEqualStrings("out", config.outputDir(0).?);
    try std.testing.expectEqualStrings("out2", config.outputDir(1).?);
    try std.testing.expectEqualStrings("out3", config.outputDir(2).?);
    try std.testing.expectEqual(@as(?[]const u8, null), config.outputDir(3));

    const json = try config.toJson(allocator);
    defer allocator.free(json);

    try std.testing.expect(std.mem.indexOf(u8, json, "\"extra_save_dirs\"") != null);

    var round_tripped = try Config.parse(allocator, json);
    defer round_tripped.deinit();
    try std.testing.expect(Config.eql(&config, &round_tripped));

    // Old configurations without the array still mean a single output dir.
    var legacy = try Config.parse(allocator, legacy_json);
    defer legacy.deinit();
    try std.testing.expectEqual(@as(usize, 1), legacy.outputDirCount());
    try std.testing.expectEqualStrings("t1", legacy.outputDir(0).?);
}

test "serialize uses the config key and round-trips" {
    const allocator = std.testing.allocator;

    var original = try Config.parse(allocator, legacy_json);
    defer original.deinit();

    const json = try original.toJson(allocator);
    defer allocator.free(json);

    try std.testing.expect(std.mem.indexOf(u8, json, "\"config\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"rules\"") == null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"start\"") != null);

    var round_tripped = try Config.parse(allocator, json);
    defer round_tripped.deinit();
    try std.testing.expect(Config.eql(&original, &round_tripped));
}

test "save and load round-trip" {
    const test_support = @import("test_support.zig");
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var tmp = try test_support.TempDir.init(allocator);
    defer tmp.deinit(allocator);

    var original = try Config.parse(allocator, legacy_json);
    defer original.deinit();

    const path = try tmp.join(allocator, &.{ "nested", "config.json" });
    defer allocator.free(path);

    try original.save(io, path);

    var loaded = try Config.load(allocator, io, path);
    defer loaded.deinit();

    try std.testing.expect(Config.eql(&original, &loaded));
}

test "validate catches bad configurations" {
    const allocator = std.testing.allocator;

    var empty = try Config.init(allocator);
    defer empty.deinit();
    try std.testing.expectError(error.EmptyWorkDir, empty.validate());

    var reversed = try Config.fromSpec(allocator, .{
        .work_dir = "in",
        .save_dir = "out",
        .rules = &.{
            .{ .directory = "a", .start = 10, .end = 1 },
        },
    });
    defer reversed.deinit();
    try std.testing.expectError(error.InvalidRuleRange, reversed.validate());

    var escaping = try Config.fromSpec(allocator, .{
        .work_dir = "in",
        .save_dir = "out",
        .rules = &.{
            .{ .directory = "../escape", .start = 0, .end = 1 },
        },
    });
    defer escaping.deinit();
    try std.testing.expectError(error.InvalidRuleDirectory, escaping.validate());

    var absolute = try Config.fromSpec(allocator, .{
        .work_dir = "in",
        .save_dir = "out",
        .rules = &.{
            .{ .directory = "/tmp", .start = 0, .end = 1 },
        },
    });
    defer absolute.deinit();
    try std.testing.expectError(error.InvalidRuleDirectory, absolute.validate());

    var nul_path = try Config.fromSpec(allocator, .{
        .work_dir = "in\x00bad",
        .save_dir = "out",
    });
    defer nul_path.deinit();
    try std.testing.expectError(error.InvalidWorkDir, nul_path.validate());

    var control_dir = try Config.fromSpec(allocator, .{
        .work_dir = "in",
        .save_dir = "out",
        .rules = &.{
            .{ .directory = "bad\nname", .start = 0, .end = 1 },
        },
    });
    defer control_dir.deinit();
    try std.testing.expectError(error.InvalidRuleDirectory, control_dir.validate());

    var empty_extra = try Config.fromSpec(allocator, .{
        .work_dir = "in",
        .save_dir = "out",
        .extra_save_dirs = &.{""},
    });
    defer empty_extra.deinit();
    try std.testing.expectError(error.EmptyExtraSaveDir, empty_extra.validate());

    var nul_extra = try Config.fromSpec(allocator, .{
        .work_dir = "in",
        .save_dir = "out",
        .extra_save_dirs = &.{"out\x00bad"},
    });
    defer nul_extra.deinit();
    try std.testing.expectError(error.InvalidExtraSaveDir, nul_extra.validate());
}

test "findRule uses inclusive ranges and first match wins" {
    const allocator = std.testing.allocator;

    var config = try Config.fromSpec(allocator, .{
        .work_dir = "in",
        .save_dir = "out",
        .rules = &.{
            .{ .directory = "first", .start = 0, .end = 10 },
            .{ .directory = "second", .start = 5, .end = 20 },
        },
    });
    defer config.deinit();

    try std.testing.expectEqual(@as(?usize, 0), config.findRule(0));
    try std.testing.expectEqual(@as(?usize, 0), config.findRule(10));
    try std.testing.expectEqual(@as(?usize, 0), config.findRule(7));
    try std.testing.expectEqual(@as(?usize, 1), config.findRule(11));
    try std.testing.expectEqual(@as(?usize, 1), config.findRule(20));
    try std.testing.expectEqual(@as(?usize, null), config.findRule(21));
}
