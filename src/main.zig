//! Gravity Sniper executable entry point.
//! Parses CLI flags, dispatches optional `--debug-io` sessions, or boots `DesktopApp`
//! and runs the interactive frame loop.
const std = @import("std");
const app_build_options = @import("app_build_options");
const ecs = @import("ecs");
const gravity_sniper = @import("gravity_sniper");

const app_shell = @import("app_shell.zig");
const cli = @import("cli.zig");
const desktop_app = @import("desktop_app.zig");
const log_router = @import("log_router.zig");

const sim_log = gravity_sniper.log;

/// Route `.sim` and `.zecs` structured logs directly to stdout for AI and developer debugging,
/// or into per-command capture buffers / stderr during `--debug-io` sessions.
pub const std_options: std.Options = .{
    .log_level = .debug,
    .logFn = log_router.logFn,
};

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const cli_opts = cli.parseArgs(init.minimal.args, gpa);

    if (cli_opts.editor and !app_build_options.enable_editor) {
        cli.exitWithError(
            init.io,
            "error: --editor is disabled in this build (rebuild with -Denable_editor=true)\n",
        );
    }

    if (cli_opts.debug_io) {
        try runDebugIo(init, cli_opts);
        return;
    }

    sim_log.debug(.stage, "cli_logging level={s} ecs_level={s}", .{
        sim_log.getLevel().asText(),
        ecs.log.getLevel().asText(),
    });

    const app = try desktop_app.DesktopApp.create(gpa, init.io, .{
        .start_in_editor = cli_opts.editor,
        .log_render_perf = cli_opts.log_render_perf,
        .storage_options = .{ .env = init.environ_map, .portable = cli_opts.portable },
    });
    defer app.destroy();
    try app.run();
}

fn runDebugIo(init: std.process.Init, cli_opts: cli.CliOptions) !void {
    const io = init.io;
    const gpa = init.gpa;
    if (comptime !app_build_options.enable_debug_io) {
        cli.exitWithError(
            io,
            "error: --debug-io is disabled in this build (rebuild with -Denable_debug_io=true)\n",
        );
    }

    const debug_io = @import("debug_io.zig");
    log_router.setDebugIoLogMode(true);
    sim_log.debug(.stage, "cli_logging level={s} ecs_level={s}", .{
        sim_log.getLevel().asText(),
        ecs.log.getLevel().asText(),
    });

    const mode: debug_io.RunMode = if (cli_opts.headless)
        .headless
    else if (cli_opts.visible)
        .visible
    else
        .hidden;

    debug_io.runStdio(gpa, io, mode, .{
        .visible = cli_opts.visible,
        .storage_options = .{ .env = init.environ_map, .portable = cli_opts.portable },
    }) catch |err| switch (err) {
        error.WindowInitFailed => cli.exitWithError(
            io,
            "error: failed to initialize graphical window (missing DISPLAY or GPU context); set DISPLAY or run with --debug-io --headless\n",
        ),
        else => return err,
    };
}

test "executable modules test discovery" {
    _ = app_shell;
    _ = cli;
    _ = desktop_app;
    _ = log_router;
    if (comptime app_build_options.enable_debug_io) {
        _ = @import("debug_io.zig");
    }
    if (comptime app_build_options.enable_editor) {
        _ = @import("editor/canvas_tools_tests.zig");
        _ = @import("editor/workspace_tests.zig");
        _ = @import("editor/content_authoring.zig");
        _ = @import("editor/host.zig");
        _ = @import("editor/inspector_events.zig");
        _ = @import("editor/library.zig");
        _ = @import("ui/screens/editor/root.zig");
    }
    _ = @import("platform/audio_raylib.zig");
    _ = @import("platform/content_storage.zig");
    _ = @import("platform/reference_clear_storage.zig");
    _ = @import("platform/campaign_test.zig");
    _ = @import("platform/controls.zig");
    _ = @import("platform/display_raylib.zig");
    _ = @import("platform/font_raylib.zig");
    _ = @import("platform/log_raylib.zig");
    _ = @import("platform/render_raylib.zig");
    _ = @import("platform/storage.zig");
    _ = @import("game_audio/root.zig");
    _ = @import("game_render/root.zig");
    _ = @import("ui/audio.zig");
    _ = @import("ui/contract.zig");
    _ = @import("ui/display.zig");
    _ = @import("ui/focus.zig");
    _ = @import("ui/fonts.zig");
    _ = @import("ui/input.zig");
    _ = @import("ui/perf.zig");
    _ = @import("ui/shell.zig");
    _ = @import("ui/shell_tests.zig");
    _ = @import("ui/widgets.zig");
    _ = @import("ui/screens/perf_window.zig");
    _ = @import("ui/screens/gravity_window.zig");
}
