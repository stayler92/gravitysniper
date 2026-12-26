const std = @import("std");

pub const LogLevel = enum {
    off,
    err,
    warn,
    info,
    debug,
    trace,
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const enable_logging = b.option(
        bool,
        "enable_logging",
        "Compile in simulation and zecs debug logging (default: true in Debug, false in Release modes)",
    ) orelse (optimize == .debug);

    const enable_debug_io = b.option(
        bool,
        "enable_debug_io",
        "Compile in --debug-io JSONL debug session and F5 live shader reload (default: true in Debug, false in Release modes)",
    ) orelse (optimize == .debug);

    const enable_editor = b.option(
        bool,
        "enable_editor",
        "Compile in the interactive in-game Level Editor (default: true in Debug, false in Release modes)",
    ) orelse (optimize == .debug);

    const log_level = b.option(
        LogLevel,
        "log_level",
        "Initial simulation runtime log level when logging is enabled (default: off)",
    ) orelse .off;

    const ecs_log_level = b.option(
        LogLevel,
        "ecs_log_level",
        "Initial zecs runtime log level when logging is enabled (default: off)",
    ) orelse .off;

    const sim_options = b.addOptions();
    sim_options.addOption(bool, "sim_enable_logging", enable_logging);
    sim_options.addOption(LogLevel, "sim_log_level", if (enable_logging) log_level else .off);
    const sim_options_mod = sim_options.createModule();

    const app_options = b.addOptions();
    app_options.addOption(bool, "enable_debug_io", enable_debug_io);
    app_options.addOption(bool, "enable_editor", enable_editor);
    const app_options_mod = app_options.createModule();

    const zecs_dep = b.dependency("zecs", .{
        .target = target,
        .optimize = optimize,
        .enable_logging = enable_logging,
        .log_level = if (enable_logging) ecs_log_level else .off,
    });
    const ecs_mod = zecs_dep.module("ecs");

    const raylib_dep = b.dependency("raylib", .{
        .target = target,
        .optimize = optimize,
    });
    const raylib_mod = raylib_dep.module("raylib");
    const rlgl_mod = raylib_dep.module("rlgl");

    const clay_dep = b.dependency("clay_zig", .{
        .target = target,
        .optimize = optimize,
    });
    const clay_mod = clay_dep.module("clay");

    const zstorage_mod = b.addModule("zstorage", .{
        .root_source_file = b.path("src/zstorage/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const zlevel_mod = b.addModule("zlevel_editor", .{
        .root_source_file = b.path("src/zlevel_editor/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const assets_mod = b.createModule(.{
        .root_source_file = b.path("assets/assets.zig"),
        .target = target,
        .optimize = optimize,
    });

    const zrend_mod = b.addModule("zrend", .{
        .root_source_file = b.path("src/zrend/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const zaudio_mod = b.addModule("zaudio", .{
        .root_source_file = b.path("src/zaudio/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const zscene_mod = b.addModule("zscene", .{
        .root_source_file = b.path("src/zscene/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const mod = b.addModule("gravity_sniper", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "ecs", .module = ecs_mod },
            .{ .name = "sim_build_options", .module = sim_options_mod },
            .{ .name = "zlevel_editor", .module = zlevel_mod },
        },
    });

    const exe = b.addExecutable(.{
        .name = "gravity_sniper",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "gravity_sniper", .module = mod },
                .{ .name = "zrend", .module = zrend_mod },
                .{ .name = "zaudio", .module = zaudio_mod },
                .{ .name = "zscene", .module = zscene_mod },
                .{ .name = "zstorage", .module = zstorage_mod },
                .{ .name = "ecs", .module = ecs_mod },
                .{ .name = "raylib", .module = raylib_mod },
                .{ .name = "rlgl", .module = rlgl_mod },
                .{ .name = "clay", .module = clay_mod },
                .{ .name = "assets", .module = assets_mod },
                .{ .name = "app_build_options", .module = app_options_mod },
                .{ .name = "zlevel_editor", .module = zlevel_mod },
            },
        }),
    });

    b.installArtifact(exe);

    const run_step = b.step("run", "Run Gravity Sniper");
    const run_cmd = b.addRunArtifact(exe);
    run_step.dependOn(&run_cmd.step);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();

    const zstorage_tests = b.addTest(.{ .root_module = zstorage_mod });
    const run_zstorage_tests = b.addRunArtifact(zstorage_tests);
    b.step("zstorage_tests", "Run standalone storage tests").dependOn(&run_zstorage_tests.step);

    const zlevel_tests = b.addTest(.{
        .root_module = zlevel_mod,
    });
    const run_zlevel_tests = b.addRunArtifact(zlevel_tests);

    const zrend_tests = b.addTest(.{
        .root_module = zrend_mod,
    });
    const run_zrend_tests = b.addRunArtifact(zrend_tests);

    const zaudio_tests = b.addTest(.{
        .root_module = zaudio_mod,
    });
    const run_zaudio_tests = b.addRunArtifact(zaudio_tests);

    const zscene_tests = b.addTest(.{
        .root_module = zscene_mod,
    });
    const run_zscene_tests = b.addRunArtifact(zscene_tests);
    b.step("zscene_tests", "Run standalone scene stack tests").dependOn(&run_zscene_tests.step);

    const mod_tests = b.addTest(.{
        .root_module = mod,
    });
    const run_mod_tests = b.addRunArtifact(mod_tests);
    b.step("mod_tests", "Run headless simulation tests").dependOn(&run_mod_tests.step);

    const exe_tests = b.addTest(.{
        .root_module = exe.root_module,
    });
    const run_exe_tests = b.addRunArtifact(exe_tests);
    // Course replays read the editable levels/ tree at runtime, outside the compiler cache.
    run_exe_tests.has_side_effects = true;

    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_zstorage_tests.step);
    test_step.dependOn(&run_zlevel_tests.step);
    test_step.dependOn(&run_zrend_tests.step);
    test_step.dependOn(&run_zaudio_tests.step);
    test_step.dependOn(&run_zscene_tests.step);
    test_step.dependOn(&run_mod_tests.step);
    test_step.dependOn(&run_exe_tests.step);
}
