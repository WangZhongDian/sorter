const std = @import("std");

/// A temporary directory with an absolute path, for tests that need to hand
/// paths to APIs operating on the real filesystem.
pub const TempDir = struct {
    tmp: std.testing.TmpDir,
    base: []u8,

    pub fn init(allocator: std.mem.Allocator) !TempDir {
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();

        var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const len = try tmp.dir.realPath(std.testing.io, &buffer);
        const base = try allocator.dupe(u8, buffer[0..len]);

        return .{ .tmp = tmp, .base = base };
    }

    pub fn deinit(self: *TempDir, allocator: std.mem.Allocator) void {
        allocator.free(self.base);
        self.tmp.cleanup();
        self.* = undefined;
    }

    pub fn join(
        self: *const TempDir,
        allocator: std.mem.Allocator,
        parts: []const []const u8,
    ) ![]u8 {
        var all = std.ArrayList([]const u8).empty;
        defer all.deinit(allocator);

        try all.append(allocator, self.base);
        try all.appendSlice(allocator, parts);

        return std.fs.path.join(allocator, all.items);
    }
};
