const std = @import("std");
const sorter = @import("sorter");

const Allocator = std.mem.Allocator;

const usage =
    \\sorter-cli - 文件分类器与预设管理
    \\
    \\用法:
    \\  sorter-cli run [config.json] [--once] [--events|--poll]
    \\  sorter-cli preset list
    \\  sorter-cli preset dir
    \\  sorter-cli preset create <name> <config.json>
    \\  sorter-cli preset save <name> <config.json>
    \\  sorter-cli preset show <name>
    \\  sorter-cli preset run <name> [--once] [--events|--poll]
    \\  sorter-cli preset rename <old-name> <new-name>
    \\  sorter-cli preset delete <name>
    \\
    \\选项:
    \\  --once    只扫描一次；默认持续监听（与原 Go 程序一致）
    \\  --poll    使用每秒轮询（默认）
    \\  --events  实验性：使用系统事件监听（Linux/Windows），失败时自动轮询
    \\
;

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);

    if (args.len < 2) {
        try writeOut(init.io, allocator, "{s}", .{usage});
        std.process.exit(2);
    }

    const command = args[1];
    if (std.mem.eql(u8, command, "run")) {
        try runConfigCommand(init, allocator, args[2..]);
    } else if (std.mem.eql(u8, command, "preset")) {
        try runPresetCommand(init, allocator, args[2..]);
    } else if (std.mem.eql(u8, command, "help") or
        std.mem.eql(u8, command, "--help") or
        std.mem.eql(u8, command, "-h"))
    {
        try writeOut(init.io, allocator, "{s}", .{usage});
    } else {
        printErr(init.io, allocator, "未知命令: {s}\n", .{command});
        try writeOut(init.io, allocator, "{s}", .{usage});
        std.process.exit(2);
    }
}

fn runConfigCommand(
    init: std.process.Init,
    allocator: Allocator,
    args: []const [:0]const u8,
) !void {
    const flags = parseRunFlags(args, "config.json") catch {
        printErr(init.io, allocator, "参数错误\n", .{});
        try writeOut(init.io, allocator, "{s}", .{usage});
        std.process.exit(2);
    };

    var config = sorter.Config.load(allocator, init.io, flags.target) catch |err| {
        printErr(init.io, allocator, "读取配置失败 '{s}': {t}\n", .{ flags.target, err });
        std.process.exit(1);
    };
    defer config.deinit();

    execute(init, allocator, &config, flags.once, flags.mode) catch |err| {
        printErr(init.io, allocator, "运行失败: {t}\n", .{err});
        std.process.exit(1);
    };
}

fn runPresetCommand(
    init: std.process.Init,
    allocator: Allocator,
    args: []const [:0]const u8,
) !void {
    if (args.len == 0) {
        try writeOut(init.io, allocator, "{s}", .{usage});
        std.process.exit(2);
    }

    var store = sorter.PresetStore.initDefault(allocator, init.io, init.environ_map) catch |err| {
        printErr(init.io, allocator, "无法确定预设目录: {t}\n", .{err});
        std.process.exit(1);
    };
    defer store.deinit();

    const subcommand = args[0];
    const rest = args[1..];

    if (std.mem.eql(u8, subcommand, "list")) {
        requireArgs(init, allocator, rest, 0);
        const names = store.list(allocator) catch |err| {
            printErr(init.io, allocator, "读取预设列表失败: {t}\n", .{err});
            std.process.exit(1);
        };
        defer sorter.PresetStore.freeNames(allocator, names);

        for (names) |name| {
            try writeOut(init.io, allocator, "{s}\n", .{name});
        }
    } else if (std.mem.eql(u8, subcommand, "dir")) {
        requireArgs(init, allocator, rest, 0);
        try writeOut(init.io, allocator, "{s}\n", .{store.dir});
    } else if (std.mem.eql(u8, subcommand, "save") or std.mem.eql(u8, subcommand, "create")) {
        if (rest.len != 2) {
            printErr(init.io, allocator, "用法: sorter-cli preset save <name> <config.json>\n", .{});
            std.process.exit(2);
        }

        var config = sorter.Config.load(allocator, init.io, rest[1]) catch |err| {
            printErr(init.io, allocator, "读取配置失败 '{s}': {t}\n", .{ rest[1], err });
            std.process.exit(1);
        };
        defer config.deinit();

        config.validate() catch |err| {
            printErr(init.io, allocator, "配置校验失败: {t}\n", .{err});
            std.process.exit(1);
        };

        if (std.mem.eql(u8, subcommand, "create")) {
            store.create(rest[0], &config) catch |err| {
                printErr(init.io, allocator, "创建预设失败: {t}\n", .{err});
                std.process.exit(1);
            };
            try writeOut(init.io, allocator, "已创建预设 '{s}' 到 {s}\n", .{ rest[0], store.dir });
        } else {
            store.save(rest[0], &config) catch |err| {
                printErr(init.io, allocator, "保存预设失败: {t}\n", .{err});
                std.process.exit(1);
            };
            try writeOut(init.io, allocator, "已保存预设 '{s}' 到 {s}\n", .{ rest[0], store.dir });
        }
    } else if (std.mem.eql(u8, subcommand, "show")) {
        requireArgs(init, allocator, rest, 1);

        var config = store.load(rest[0]) catch |err| {
            printErr(init.io, allocator, "读取预设失败: {t}\n", .{err});
            std.process.exit(1);
        };
        defer config.deinit();

        const json = config.toJson(allocator) catch |err| {
            printErr(init.io, allocator, "序列化失败: {t}\n", .{err});
            std.process.exit(1);
        };
        try writeOut(init.io, allocator, "{s}\n", .{json});
    } else if (std.mem.eql(u8, subcommand, "delete")) {
        requireArgs(init, allocator, rest, 1);
        store.delete(rest[0]) catch |err| {
            printErr(init.io, allocator, "删除预设失败: {t}\n", .{err});
            std.process.exit(1);
        };
        try writeOut(init.io, allocator, "已删除预设 '{s}'\n", .{rest[0]});
    } else if (std.mem.eql(u8, subcommand, "rename")) {
        requireArgs(init, allocator, rest, 2);
        store.rename(rest[0], rest[1]) catch |err| {
            printErr(init.io, allocator, "重命名预设失败: {t}\n", .{err});
            std.process.exit(1);
        };
        try writeOut(init.io, allocator, "已将预设 '{s}' 重命名为 '{s}'\n", .{ rest[0], rest[1] });
    } else if (std.mem.eql(u8, subcommand, "run")) {
        const flags = parseRunFlags(rest, null) catch {
            printErr(init.io, allocator, "用法: sorter-cli preset run <name> [--once] [--events|--poll]\n", .{});
            std.process.exit(2);
        };

        var config = store.load(flags.target) catch |err| {
            printErr(init.io, allocator, "读取预设失败: {t}\n", .{err});
            std.process.exit(1);
        };
        defer config.deinit();

        execute(init, allocator, &config, flags.once, flags.mode) catch |err| {
            printErr(init.io, allocator, "运行失败: {t}\n", .{err});
            std.process.exit(1);
        };
    } else {
        printErr(init.io, allocator, "未知 preset 命令: {s}\n", .{subcommand});
        try writeOut(init.io, allocator, "{s}", .{usage});
        std.process.exit(2);
    }
}

const RunFlags = struct {
    target: []const u8,
    once: bool,
    mode: sorter.WatchMode,
};

fn parseRunFlags(args: []const [:0]const u8, default_target: ?[]const u8) !RunFlags {
    var target: ?[]const u8 = null;
    var once = false;
    var mode: sorter.WatchMode = .poll;

    for (args) |arg| {
        if (std.mem.eql(u8, arg, "--once")) {
            once = true;
        } else if (std.mem.eql(u8, arg, "--watch")) {
            once = false;
        } else if (std.mem.eql(u8, arg, "--events")) {
            mode = .events;
        } else if (std.mem.eql(u8, arg, "--poll")) {
            mode = .poll;
        } else if (target == null) {
            target = arg;
        } else {
            return error.TooManyArguments;
        }
    }

    return .{
        .target = target orelse default_target orelse return error.MissingTarget,
        .once = once,
        .mode = mode,
    };
}

fn execute(
    init: std.process.Init,
    allocator: Allocator,
    config: *const sorter.Config,
    once: bool,
    mode: sorter.WatchMode,
) !void {
    if (once) {
        const stats = try sorter.sortOnce(allocator, init.io, config, .{});
        try printStats(init.io, allocator, stats);
    } else {
        const stats = try sorter.watch(allocator, init.io, config, .{ .mode = mode });
        try printStats(init.io, allocator, stats.total);
    }
}

fn printStats(io: std.Io, allocator: Allocator, stats: sorter.SortStats) !void {
    try writeOut(io, allocator, "扫描 {d}，匹配 {d}，移动 {d}，失败 {d}\n", .{
        stats.scanned,
        stats.matched,
        stats.moved,
        stats.failed,
    });
}

fn requireArgs(
    init: std.process.Init,
    allocator: Allocator,
    args: []const [:0]const u8,
    expected: usize,
) void {
    if (args.len == expected) return;
    printErr(init.io, allocator, "参数数量错误\n", .{});
    writeOut(init.io, allocator, "{s}", .{usage}) catch {};
    std.process.exit(2);
}

fn writeOut(io: std.Io, allocator: Allocator, comptime fmt: []const u8, args: anytype) !void {
    var buffer: std.Io.Writer.Allocating = .init(allocator);
    defer buffer.deinit();
    try buffer.writer.print(fmt, args);
    try std.Io.File.stdout().writeStreamingAll(io, buffer.written());
}

fn printErr(io: std.Io, allocator: Allocator, comptime fmt: []const u8, args: anytype) void {
    var buffer: std.Io.Writer.Allocating = .init(allocator);
    defer buffer.deinit();
    buffer.writer.print(fmt, args) catch return;
    std.Io.File.stderr().writeStreamingAll(io, buffer.written()) catch {};
}
