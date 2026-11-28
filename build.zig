const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const windows_console = b.option(
        bool,
        "windows-console",
        "Keep the terminal window for Windows UI builds (useful for debugging)",
    ) orelse false;

    const dvui_dep = b.dependency("dvui", .{ .target = target, .optimize = optimize, .backend = .sdl3 });

    const libsorter = loadSorterModule(b, target, optimize);

    const app_exe = b.addExecutable(.{
        .name = "sorter",
        .root_module = b.createModule(.{ .root_source_file = b.path("ui/app.zig"), .target = target, .optimize = optimize, .imports = &.{
            .{ .name = "dvui", .module = dvui_dep.module("dvui_sdl3") },
            .{ .name = "sorter", .module = libsorter },
        } }),
    });

    b.installArtifact(app_exe);

    if (target.result.os.tag == .windows) {
        // GUI executable: launching from Explorer does not open a console.
        if (!windows_console) app_exe.subsystem = .windows;

        // Explorer/taskbar icon resource embedded in the .exe.
        // The window icon itself is set at runtime via `StartOptions.icon`.
        app_exe.root_module.addWin32ResourceFile(.{
            .file = b.path("ui/windows/sorter.rc"),
            .include_paths = &.{b.path("ui/windows")},
        });
    }

    const run_step = b.step("run", "run the app");

    const app_cmd = b.addRunArtifact(app_exe);
    run_step.dependOn(&app_cmd.step);

    // Command-line frontend for the library. The UI will use the same library
    // APIs later, so this gives us an executable way to exercise them now.
    const cli_exe = b.addExecutable(.{
        .name = "sorter-cli",
        .root_module = b.createModule(.{
            .root_source_file = b.path("cli/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "sorter", .module = libsorter },
            },
        }),
    });
    b.installArtifact(cli_exe);

    const cli_run_step = b.step("run-cli", "run the sorter command-line interface");
    const cli_cmd = b.addRunArtifact(cli_exe);
    cli_cmd.addPassthruArgs();
    cli_run_step.dependOn(&cli_cmd.step);

    const test_module = b.createModule(.{
        .root_source_file = b.path("sorter/tests.zig"),
        .target = target,
        .optimize = optimize,
    });
    const sorter_tests = b.addTest(.{ .root_module = test_module });
    const run_sorter_tests = b.addRunArtifact(sorter_tests);
    const test_step = b.step("test", "run the sorter library tests");
    test_step.dependOn(&run_sorter_tests.step);
}

fn loadSorterModule(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.Optimize,
) *std.Build.Module {
    return b.addModule("sorter", .{
        .root_source_file = b.path("sorter/root.zig"),
        .target = target,
        .optimize = optimize,
    });
}
