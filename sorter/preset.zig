const std = @import("std");
const builtin = @import("builtin");

const Allocator = std.mem.Allocator;
const Config = @import("config.zig").Config;

/// Environment variable that overrides the preset directory.
pub const override_env = "SORTER_PRESET_DIR";

pub const app_dir_name = "sorter";
pub const presets_dir_name = "presets";
pub const extension = ".json";

/// Longest accepted preset name (before adding `.json`).
pub const max_name_bytes = 200;

pub const NameError = error{
    EmptyName,
    NameTooLong,
    InvalidNameCharacter,
};

/// Validate a user-facing preset name.
///
/// Preset names are also file names, so path separators, control characters,
/// and platform-reserved characters are rejected. Unicode (including Chinese)
/// is allowed as long as it is valid UTF-8.
pub fn validateName(name: []const u8) NameError!void {
    if (name.len == 0) return error.EmptyName;
    if (name.len > max_name_bytes) return error.NameTooLong;
    if (!std.unicode.utf8ValidateSlice(name)) return error.InvalidNameCharacter;

    // Avoid hidden files and confusing names.
    if (name[0] == '.' or name[0] == ' ') return error.InvalidNameCharacter;
    const last = name[name.len - 1];
    if (last == '.' or last == ' ') return error.InvalidNameCharacter;

    for (name) |byte| {
        if (std.ascii.isControl(byte)) return error.InvalidNameCharacter;
        switch (byte) {
            '/', '\\', ':', '*', '?', '"', '<', '>', '|' => return error.InvalidNameCharacter,
            else => {},
        }
    }
}

/// Resolve the default preset directory.
///
/// Precedence:
/// 1. `SORTER_PRESET_DIR`, when set and non-empty.
/// 2. Platform configuration directory:
///    - Linux/BSD: `$XDG_CONFIG_HOME/sorter/presets`, else
///      `$HOME/.config/sorter/presets`.
///    - macOS: `$HOME/Library/Application Support/sorter/presets`.
///    - Windows: `%APPDATA%/sorter/presets`, else
///      `%USERPROFILE%/AppData/Roaming/sorter/presets`.
pub fn defaultDir(allocator: Allocator, environ: *const std.process.Environ.Map) ![]u8 {
    if (environ.get(override_env)) |override| {
        if (override.len != 0) return allocator.dupe(u8, override);
    }

    const base = switch (builtin.os.tag) {
        .windows => blk: {
            if (environ.get("APPDATA")) |appdata| {
                if (appdata.len != 0) break :blk try allocator.dupe(u8, appdata);
            }
            if (environ.get("LOCALAPPDATA")) |local_appdata| {
                if (local_appdata.len != 0) break :blk try allocator.dupe(u8, local_appdata);
            }
            if (environ.get("USERPROFILE")) |profile| {
                if (profile.len != 0) {
                    break :blk try std.fs.path.join(allocator, &.{ profile, "AppData", "Roaming" });
                }
            }
            return error.UserConfigDirUnavailable;
        },
        .macos => blk: {
            const home = environ.get("HOME") orelse return error.UserConfigDirUnavailable;
            if (home.len == 0) return error.UserConfigDirUnavailable;
            break :blk try std.fs.path.join(allocator, &.{ home, "Library", "Application Support" });
        },
        else => blk: {
            if (environ.get("XDG_CONFIG_HOME")) |xdg| {
                if (xdg.len != 0 and std.fs.path.isAbsolute(xdg)) {
                    break :blk try allocator.dupe(u8, xdg);
                }
            }
            const home = environ.get("HOME") orelse return error.UserConfigDirUnavailable;
            if (home.len == 0) return error.UserConfigDirUnavailable;
            break :blk try std.fs.path.join(allocator, &.{ home, ".config" });
        },
    };
    defer allocator.free(base);

    return std.fs.path.join(allocator, &.{ base, app_dir_name, presets_dir_name });
}

/// A directory of named preset configuration files.
///
/// Each preset is stored as `<preset-name>.json` in `dir`. The preset name is
/// the file stem; the file contents are exactly a `Config` JSON document.
pub const Store = struct {
    allocator: Allocator,
    io: std.Io,
    dir: []u8,

    pub fn init(allocator: Allocator, io: std.Io, dir: []const u8) !Store {
        if (dir.len == 0) return error.InvalidDirectory;
        if (std.mem.indexOfScalar(u8, dir, 0) != null) return error.InvalidDirectory;
        return .{
            .allocator = allocator,
            .io = io,
            .dir = try allocator.dupe(u8, dir),
        };
    }

    pub fn initDefault(
        allocator: Allocator,
        io: std.Io,
        environ: *const std.process.Environ.Map,
    ) !Store {
        return .{
            .allocator = allocator,
            .io = io,
            .dir = try defaultDir(allocator, environ),
        };
    }

    pub fn deinit(self: *Store) void {
        self.allocator.free(self.dir);
        self.* = undefined;
    }

    /// Create the preset directory if it does not exist yet.
    pub fn ensure(self: *const Store) !void {
        try std.Io.Dir.cwd().createDirPath(self.io, self.dir);
    }

    /// Return the absolute or relative path of a preset file.
    /// Caller owns the returned buffer.
    pub fn filePath(
        self: *const Store,
        allocator: Allocator,
        raw_name: []const u8,
    ) ![]u8 {
        var resolved = try self.resolve(raw_name);
        defer resolved.deinit();
        return allocator.dupe(u8, resolved.path);
    }

    /// List preset names, sorted alphabetically. Files that do not end in
    /// `.json` and names that are not valid preset names are ignored.
    ///
    /// Caller owns the result; release it with `freeNames`.
    pub fn list(self: *const Store, allocator: Allocator) ![][]u8 {
        var dir = std.Io.Dir.cwd().openDir(self.io, self.dir, .{ .iterate = true }) catch |err| switch (err) {
            error.FileNotFound => return allocator.alloc([]u8, 0),
            else => return err,
        };
        defer dir.close(self.io);

        var names: std.ArrayList([]u8) = .empty;
        errdefer {
            for (names.items) |name| allocator.free(name);
            names.deinit(allocator);
        }

        var iterator = dir.iterate();
        while (try iterator.next(self.io)) |entry| {
            switch (entry.kind) {
                .file => {},
                .sym_link, .unknown => {
                    const stat = dir.statFile(self.io, entry.name, .{}) catch continue;
                    if (stat.kind != .file) continue;
                },
                else => continue,
            }
            if (entry.name.len <= extension.len) continue;
            if (!std.mem.endsWith(u8, entry.name, extension)) continue;

            const stem = entry.name[0 .. entry.name.len - extension.len];
            // `resolve` strips the extension from user input, so only
            // single-extension file names can be loaded by name.
            if (std.ascii.endsWithIgnoreCase(stem, extension)) continue;
            validateName(stem) catch continue;

            const copy = try allocator.dupe(u8, stem);
            errdefer allocator.free(copy);
            try names.append(allocator, copy);
        }

        std.mem.sort([]u8, names.items, {}, struct {
            fn lessThan(_: void, lhs: []u8, rhs: []u8) bool {
                return std.mem.lessThan(u8, lhs, rhs);
            }
        }.lessThan);

        return names.toOwnedSlice(allocator);
    }

    pub fn freeNames(allocator: Allocator, names: [][]u8) void {
        for (names) |name| allocator.free(name);
        allocator.free(names);
    }

    pub fn exists(self: *const Store, raw_name: []const u8) !bool {
        var resolved = try self.resolve(raw_name);
        defer resolved.deinit();

        std.Io.Dir.cwd().access(self.io, resolved.path, .{}) catch |err| switch (err) {
            error.FileNotFound => return false,
            else => return err,
        };
        return true;
    }

    /// Create a new preset. Fails with `error.PresetAlreadyExists` instead of
    /// overwriting an existing preset.
    ///
    /// The configuration is stored as-is; call `Config.validate` if you need
    /// to reject configurations that cannot be used for sorting.
    pub fn create(self: *const Store, raw_name: []const u8, config: *const Config) !void {
        var resolved = try self.resolve(raw_name);
        defer resolved.deinit();

        try self.ensure();
        config.saveNew(self.io, resolved.path) catch |err| switch (err) {
            error.PathAlreadyExists => return error.PresetAlreadyExists,
            else => return err,
        };
    }

    /// Persist `config` under `raw_name`, replacing an existing preset.
    ///
    /// The configuration is stored as-is; call `Config.validate` if you need
    /// to reject configurations that cannot be used for sorting.
    pub fn save(self: *const Store, raw_name: []const u8, config: *const Config) !void {
        var resolved = try self.resolve(raw_name);
        defer resolved.deinit();

        try self.ensure();
        try config.save(self.io, resolved.path);
    }

    pub fn load(self: *const Store, raw_name: []const u8) !Config {
        var resolved = try self.resolve(raw_name);
        defer resolved.deinit();

        return Config.load(self.allocator, self.io, resolved.path);
    }

    pub fn delete(self: *const Store, raw_name: []const u8) !void {
        var resolved = try self.resolve(raw_name);
        defer resolved.deinit();

        try std.Io.Dir.cwd().deleteFile(self.io, resolved.path);
    }

    /// Rename a preset without overwriting an existing one.
    pub fn rename(self: *const Store, old_raw_name: []const u8, new_raw_name: []const u8) !void {
        var old = try self.resolve(old_raw_name);
        defer old.deinit();

        var new = try self.resolve(new_raw_name);
        defer new.deinit();

        if (std.mem.eql(u8, old.name, new.name)) return;

        std.Io.Dir.renamePreserve(.cwd(), old.path, .cwd(), new.path, self.io) catch |err| switch (err) {
            error.PathAlreadyExists => return error.PresetAlreadyExists,
            else => return err,
        };
    }

    const Resolved = struct {
        allocator: Allocator,
        name: []u8,
        path: []u8,

        fn deinit(self: *Resolved) void {
            self.allocator.free(self.name);
            self.allocator.free(self.path);
            self.* = undefined;
        }
    };

    fn resolve(self: *const Store, raw_name: []const u8) !Resolved {
        const name = try canonicalName(self.allocator, raw_name);
        errdefer self.allocator.free(name);

        const filename = try std.fmt.allocPrint(self.allocator, "{s}{s}", .{ name, extension });
        errdefer self.allocator.free(filename);

        const path = try std.fs.path.join(self.allocator, &.{ self.dir, filename });
        self.allocator.free(filename);

        return .{
            .allocator = self.allocator,
            .name = name,
            .path = path,
        };
    }
};

fn canonicalName(allocator: Allocator, raw_name: []const u8) ![]u8 {
    var name = std.mem.trim(u8, raw_name, " \t\r\n");

    // A user-friendly convenience: accept "foo.json" as the preset name "foo".
    while (std.ascii.endsWithIgnoreCase(name, extension)) {
        name = std.mem.trimEnd(u8, name[0 .. name.len - extension.len], " \t\r\n");
    }

    try validateName(name);
    return allocator.dupe(u8, name);
}

test "validateName accepts unicode and rejects unsafe names" {
    try validateName("默认预设");
    try validateName("boss phase 2");
    try validateName("a.b");

    try std.testing.expectError(error.EmptyName, validateName(""));
    try std.testing.expectError(error.InvalidNameCharacter, validateName("../escape"));
    try std.testing.expectError(error.InvalidNameCharacter, validateName("a/b"));
    try std.testing.expectError(error.InvalidNameCharacter, validateName("a\\b"));
    try std.testing.expectError(error.InvalidNameCharacter, validateName(".hidden"));
    try std.testing.expectError(error.InvalidNameCharacter, validateName(" leading"));
    try std.testing.expectError(error.InvalidNameCharacter, validateName("trailing "));
    try std.testing.expectError(error.InvalidNameCharacter, validateName("bad:name"));
    try std.testing.expectError(error.InvalidNameCharacter, validateName("bad\nname"));

    const too_long: [max_name_bytes + 1]u8 = @splat('x');
    try std.testing.expectError(error.NameTooLong, validateName(&too_long));
}

test "preset store CRUD" {
    const test_support = @import("test_support.zig");
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var tmp = try test_support.TempDir.init(allocator);
    defer tmp.deinit(allocator);

    var store = try Store.init(allocator, io, tmp.base);
    defer store.deinit();

    var config = try Config.fromSpec(allocator, .{
        .work_dir = "in",
        .save_dir = "out",
        .prefix = "shot",
        .suffix = ".png",
        .rules = &.{
            .{ .directory = "攻击", .start = 0, .end = 10 },
        },
    });
    defer config.deinit();

    try store.create("默认预设.json", &config);
    try std.testing.expect(try store.exists("默认预设"));
    try std.testing.expect(try store.exists(" 默认预设 "));
    try std.testing.expectError(error.PresetAlreadyExists, store.create("默认预设", &config));

    // `save` updates an existing preset.
    try store.save("默认预设", &config);

    const names = try store.list(allocator);
    defer Store.freeNames(allocator, names);
    try std.testing.expectEqual(@as(usize, 1), names.len);
    try std.testing.expectEqualStrings("默认预设", names[0]);

    var loaded = try store.load("默认预设");
    defer loaded.deinit();
    try std.testing.expect(Config.eql(&config, &loaded));

    try store.rename("默认预设", "final");
    try std.testing.expect(!try store.exists("默认预设"));
    try std.testing.expect(try store.exists("final"));

    try store.save("other", &config);
    try std.testing.expectError(
        error.PresetAlreadyExists,
        store.rename("final", "other"),
    );

    try store.delete("other");
    try store.delete("final");
    try std.testing.expect(!try store.exists("final"));
}

test "preset store rejects traversal and supports file paths" {
    const test_support = @import("test_support.zig");
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var tmp = try test_support.TempDir.init(allocator);
    defer tmp.deinit(allocator);

    var store = try Store.init(allocator, io, tmp.base);
    defer store.deinit();

    try std.testing.expectError(error.InvalidNameCharacter, store.filePath(allocator, "../escape"));
    try std.testing.expectError(error.InvalidNameCharacter, store.filePath(allocator, "sub/dir"));

    const path = try store.filePath(allocator, "  名字.JSON ");
    defer allocator.free(path);
    try std.testing.expect(std.mem.endsWith(u8, path, "名字.json"));

    try std.testing.expectError(error.InvalidDirectory, Store.init(allocator, io, ""));
    try std.testing.expectError(error.InvalidDirectory, Store.init(allocator, io, "bad\x00path"));
}

test "store list ignores unrelated files" {
    const test_support = @import("test_support.zig");
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var tmp = try test_support.TempDir.init(allocator);
    defer tmp.deinit(allocator);

    var store = try Store.init(allocator, io, tmp.base);
    defer store.deinit();
    try store.ensure();

    try tmp.tmp.dir.writeFile(io, .{ .sub_path = "notes.txt", .data = "x" });
    try tmp.tmp.dir.writeFile(io, .{ .sub_path = ".hidden.json", .data = "{}" });
    try tmp.tmp.dir.writeFile(io, .{ .sub_path = "upper.JSON", .data = "{}" });
    try tmp.tmp.dir.writeFile(io, .{ .sub_path = "double.json.json", .data = "{}" });
    try tmp.tmp.dir.writeFile(io, .{ .sub_path = "valid.json", .data = "{}" });
    try tmp.tmp.dir.createDirPath(io, "folder.json");

    const names = try store.list(allocator);
    defer Store.freeNames(allocator, names);

    try std.testing.expectEqual(@as(usize, 1), names.len);
    try std.testing.expectEqualStrings("valid", names[0]);
}

test "defaultDir honors SORTER_PRESET_DIR" {
    const allocator = std.testing.allocator;

    var environ = std.process.Environ.Map.init(allocator);
    defer environ.deinit();

    try environ.put(override_env, "/tmp/custom-sorter-presets");

    const dir = try defaultDir(allocator, &environ);
    defer allocator.free(dir);

    try std.testing.expectEqualStrings("/tmp/custom-sorter-presets", dir);
}

test "defaultDir uses XDG_CONFIG_HOME and HOME on linux" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;

    const allocator = std.testing.allocator;

    {
        var environ = std.process.Environ.Map.init(allocator);
        defer environ.deinit();
        try environ.put("XDG_CONFIG_HOME", "/tmp/xdg-config");

        const dir = try defaultDir(allocator, &environ);
        defer allocator.free(dir);
        try std.testing.expectEqualStrings("/tmp/xdg-config/sorter/presets", dir);
    }

    {
        var environ = std.process.Environ.Map.init(allocator);
        defer environ.deinit();
        try environ.put("HOME", "/home/tester");

        const dir = try defaultDir(allocator, &environ);
        defer allocator.free(dir);
        try std.testing.expectEqualStrings("/home/tester/.config/sorter/presets", dir);
    }
}

test "defaultDir fails without a home directory" {
    const allocator = std.testing.allocator;

    var environ = std.process.Environ.Map.init(allocator);
    defer environ.deinit();

    try std.testing.expectError(
        error.UserConfigDirUnavailable,
        defaultDir(allocator, &environ),
    );
}
