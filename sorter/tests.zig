const std = @import("std");
const sorter = @import("root.zig");

test {
    _ = sorter;
    _ = @import("config.zig");
    _ = @import("preset.zig");
    _ = @import("sorter.zig");
    _ = @import("event.zig");
    _ = std;
}

test "public API is usable together" {
    const test_support = @import("test_support.zig");
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var tmp = try test_support.TempDir.init(allocator);
    defer tmp.deinit(allocator);

    try tmp.tmp.dir.createDirPath(io, "in");
    try tmp.tmp.dir.writeFile(io, .{ .sub_path = "in/demo7.png", .data = "demo" });

    const work_dir = try tmp.join(allocator, &.{"in"});
    defer allocator.free(work_dir);
    const save_dir = try tmp.join(allocator, &.{"out"});
    defer allocator.free(save_dir);
    const preset_dir = try tmp.join(allocator, &.{"presets"});
    defer allocator.free(preset_dir);

    var config = try sorter.Config.fromSpec(allocator, .{
        .work_dir = work_dir,
        .save_dir = save_dir,
        .prefix = "demo",
        .suffix = ".png",
        .rules = &.{
            .{ .directory = "keep", .start = 1, .end = 9 },
        },
    });
    defer config.deinit();

    var store = try sorter.PresetStore.init(allocator, io, preset_dir);
    defer store.deinit();

    try store.save("demo preset", &config);

    var loaded = try store.load("demo preset");
    defer loaded.deinit();
    try std.testing.expect(sorter.Config.eql(&config, &loaded));

    const stats = try sorter.sortOnce(allocator, io, &loaded, .{});
    try std.testing.expectEqual(@as(usize, 1), stats.moved);
    try tmp.tmp.dir.access(io, "out/keep/demo7.png", .{});
}
