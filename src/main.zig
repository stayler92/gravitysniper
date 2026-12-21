//! Gravity Sniper desktop application entry point bridging the headless `gravity_sniper`
//! ECS simulation (`zecs 1.2.0`), the `zrend` rendering architecture (`RaylibBackend`),
//! and the Raylib-free `clay.zig` UI shell.
const std = @import("std");
const assets = @import("assets");
const app_build_options = @import("app_build_options");
const clay = @import("clay");
const ecs = @import("ecs");
const gravity_sniper = @import("gravity_sniper");
const zrend = @import("zrend");

const rl = @import("platform/c.zig").rl;
const app_shell = @import("app_shell.zig");
const controls = @import("platform/controls.zig");
const render_raylib = @import("platform/render_raylib.zig");
const storage = @import("platform/storage.zig");
const game_render = @import("game_render/root.zig");
const ui_fonts = @import("ui/fonts.zig");
const ui_hud = @import("ui/screens/hud.zig");
const ui_perf = @import("ui/perf.zig");
const ui_shell = @import("ui/shell.zig");

const Game = gravity_sniper.Game;
const sim_log = gravity_sniper.log;
const AppState = app_shell.AppState;
const KeyBindings = controls.KeyBindings;
const GameAction = controls.GameAction;
const UiShell = ui_shell.UiShell;
const RaylibBackend = render_raylib.RaylibBackend;
const DesktopPipeline = game_render.GamePipeline(RaylibBackend);

/// Route `.sim` and `.zecs` structured logs directly to stdout for AI and developer debugging,
/// or into per-command capture buffers / stderr during `--debug-io` sessions.
pub const std_options: std.Options = .{
    .log_level = .debug,
    .logFn = app_shell.logFn,
};

fn parseEcsLevel(text: []const u8) ?ecs.LogLevel {
    const lvl = sim_log.Level.parse(text) orelse return null;
    return switch (lvl) {
        .off => .off,
        .err => .err,
        .warn => .warn,
        .info => .info,
        .debug => .debug,
        .trace => .trace,
    };
}

fn applyCliFlag(flag: []const u8, value: []const u8) void {
    if (std.mem.eql(u8, flag, "--log-level")) {
        if (sim_log.Level.parse(value)) |lvl| {
            sim_log.setLevel(lvl);
        } else {
            sim_log.warn(.stage, "invalid_cli_arg flag=--log-level value={s}", .{value});
        }
    } else if (std.mem.eql(u8, flag, "--log-categories")) {
        if (sim_log.CategorySet.parseCsv(value)) |cats| {
            sim_log.setCategories(cats);
        } else {
            sim_log.warn(.stage, "invalid_cli_arg flag=--log-categories value={s}", .{value});
        }
    } else if (std.mem.eql(u8, flag, "--ecs-log-level")) {
        if (parseEcsLevel(value)) |lvl| {
            ecs.log.setLevel(lvl);
        } else {
            sim_log.warn(.stage, "invalid_cli_arg flag=--ecs-log-level value={s}", .{value});
        }
    }
}

pub const CliOptions = struct {
    debug_io: bool = false,
    headless: bool = false,
    visible: bool = false,
};

const CliParser = struct {
    pending_flag: ?[]const u8 = null,
    opts: CliOptions = .{},

    fn isValueFlag(arg: []const u8) bool {
        return std.mem.eql(u8, arg, "--log-level") or
            std.mem.eql(u8, arg, "--log-categories") or
            std.mem.eql(u8, arg, "--ecs-log-level");
    }

    pub fn feed(self: *CliParser, arg: []const u8) void {
        if (self.pending_flag) |flag| {
            self.pending_flag = null;
            applyCliFlag(flag, arg);
            return;
        }
        if (std.mem.eql(u8, arg, "--debug-io")) {
            self.opts.debug_io = true;
        } else if (std.mem.eql(u8, arg, "--headless")) {
            self.opts.headless = true;
        } else if (std.mem.eql(u8, arg, "--visible")) {
            self.opts.visible = true;
        } else if (std.mem.indexOfScalar(u8, arg, '=')) |eq_idx| {
            applyCliFlag(arg[0..eq_idx], arg[eq_idx + 1 ..]);
        } else if (isValueFlag(arg)) {
            self.pending_flag = arg;
        }
    }
};

pub fn applyCliLogSlice(args: []const []const u8) CliOptions {
    var parser: CliParser = .{};
    for (args) |arg| parser.feed(arg);
    return parser.opts;
}

fn parseCliArgs(args: std.process.Args, gpa: std.mem.Allocator) CliOptions {
    var it = std.process.Args.Iterator.initAllocator(args, gpa) catch return .{};
    defer it.deinit();

    _ = it.skip(); // skip argv[0]
    var parser: CliParser = .{};
    while (it.next()) |arg| parser.feed(arg);
    return parser.opts;
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const cli_opts = parseCliArgs(init.minimal.args, gpa);

    const initial_w: i32 = 1280;
    const initial_h: i32 = 800;

    if (cli_opts.debug_io) {
        if (comptime app_build_options.enable_debug_io) {
            const debug_io = @import("debug_io.zig");
            app_shell.setDebugIoLogMode(true);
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
            debug_io.runStdio(gpa, init.io, mode, .{
                .width = @intCast(initial_w),
                .height = @intCast(initial_h),
                .visible = cli_opts.visible,
            }) catch |err| switch (err) {
                error.WindowInitFailed => {
                    var err_buf: [256]u8 = undefined;
                    var stderr_writer = std.Io.File.stderr().writer(init.io, &err_buf);
                    stderr_writer.interface.writeAll(
                        "error: failed to initialize graphical window (missing DISPLAY or GPU context); set DISPLAY or run with --debug-io --headless\n",
                    ) catch {};
                    stderr_writer.interface.flush() catch {};
                    std.process.exit(1);
                },
                else => return err,
            };
            return;
        } else {
            var err_buf: [256]u8 = undefined;
            var stderr_writer = std.Io.File.stderr().writer(init.io, &err_buf);
            stderr_writer.interface.writeAll(
                "error: --debug-io is disabled in this build (rebuild with -Denable_debug_io=true)\n",
            ) catch {};
            stderr_writer.interface.flush() catch {};
            std.process.exit(1);
        }
    }

    sim_log.debug(.stage, "cli_logging level={s} ecs_level={s}", .{
        sim_log.getLevel().asText(),
        ecs.log.getLevel().asText(),
    });

    rl.SetConfigFlags(rl.FLAG_WINDOW_RESIZABLE | rl.FLAG_MSAA_4X_HINT);
    rl.InitWindow(initial_w, initial_h, "Gravity Sniper");
    defer rl.CloseWindow();
    // Disable Raylib's default ESC-closes-window behavior so Escape drives Pause / Back cleanly.
    rl.SetExitKey(rl.KEY_NULL);
    rl.SetTargetFPS(60);

    var backend = RaylibBackend.init(gpa);
    defer backend.deinit();

    var fonts = try render_raylib.loadFontSet(gpa, &backend);
    defer fonts.deinit(gpa, &backend);
    ui_fonts.setActiveFonts(&fonts);
    defer ui_fonts.setActiveFonts(null);

    var proc_atlas = try game_render.ProceduralAtlas.init(gpa);
    defer proc_atlas.deinit(gpa);

    var pipeline = try DesktopPipeline.init(gpa, &backend, .{
        .initial_width = @intCast(initial_w),
        .initial_height = @intCast(initial_h),
        .atlases = .{ .vfx = proc_atlas.textureDesc() },
        .shaders = .{ .black_hole = .{ .fragment_src = assets.black_hole_fs } },
    }, .{
        .sorted = .{ .initial_verts = 16384, .initial_indices = 32768, .initial_items = 4096 },
        .ordered = .{ .initial_verts = 4096, .initial_indices = 8192, .initial_runs = 512 },
    });
    defer pipeline.deinit(&backend);

    var ui = try UiShell.init(
        gpa,
        .{ .width = @floatFromInt(initial_w), .height = @floatFromInt(initial_h) },
        ui_fonts.clayMeasureText,
    );
    defer ui.deinit();

    var app: AppState = .{};
    app.leaderboard = storage.loadLeaderboard(init.io, gpa, storage.DEFAULT_LEADERBOARD_FILENAME);
    var game = try Game.init(gpa, .{});
    defer game.deinit();

    var vfx_state = game_render.VfxState.init();

    while (!rl.WindowShouldClose() and !game.shouldQuit()) {
        const raw_frame_dt: f32 = rl.GetFrameTime();
        const frame_dt: f32 = @min(raw_frame_dt, 0.25);
        const raw_w = rl.GetScreenWidth();
        const raw_h = rl.GetScreenHeight();
        const screen_w: f32 = @floatFromInt(@max(raw_w, 1));
        const screen_h: f32 = @floatFromInt(@max(raw_h, 1));

        // 1. Handle fullscreen toggle, perf window toggle, key capture, name entry, or gameplay input.
        if (app.capturing_action == null) {
            const alt_held = rl.IsKeyDown(rl.KEY_LEFT_ALT) or rl.IsKeyDown(rl.KEY_RIGHT_ALT);
            if (rl.IsKeyPressed(rl.KEY_F11) or (alt_held and (rl.IsKeyPressed(rl.KEY_ENTER) or rl.IsKeyPressed(rl.KEY_KP_ENTER)))) {
                rl.ToggleBorderlessWindowed();
            }
            if (rl.IsKeyPressed(rl.KEY_F3)) {
                app.show_perf = !app.show_perf;
            }
            if (comptime app_build_options.enable_debug_io) {
                if (rl.IsKeyPressed(rl.KEY_F5)) {
                    const debug_io = @import("debug_io.zig");
                    const app_log = std.log.scoped(.app);
                    if (debug_io.readFileZ(init.io, gpa, debug_io.DEFAULT_BLACK_HOLE_SHADER_PATH)) |src_z| {
                        defer gpa.free(src_z);
                        if (pipeline.reloadShader(&backend, .black_hole, .{ .fragment_src = src_z })) {
                            app_log.info("shader_reloaded id=black_hole path={s}", .{debug_io.DEFAULT_BLACK_HOLE_SHADER_PATH});
                        } else |err| {
                            app_log.err("shader_reload_failed id=black_hole err={s}", .{@errorName(err)});
                        }
                    } else |err| {
                        app_log.err("shader_read_failed path={s} err={s}", .{
                            debug_io.DEFAULT_BLACK_HOLE_SHADER_PATH,
                            @errorName(err),
                        });
                    }
                }
            }
        }
        handleKeyboard(&app, &game);

        // 2. Step fixed-timestep ECS simulation and update read-only RenderSnapshot + cosmetic VFX.
        const t_sim_start = rl.GetTime();
        const frame_report = try game.stepFrame(frame_dt);
        const t_vfx_start = rl.GetTime();
        vfx_state.update(game.renderSnapshot(), frame_dt);
        const t_vfx_end = rl.GetTime();

        // 3. Build modular Clay UI layout and collect button click / keyboard nav events.
        const t_ui_start = rl.GetTime();
        const mouse = rl.GetMousePosition();
        const phase = game.runState().phase;
        const typing_name = (phase == .course_complete and !game.runState().score_submitted);
        const nav_input: ui_shell.NavInput = if (phase != .playing and app.capturing_action == null and !typing_name)
            app.bindings.pollNavInput()
        else if (typing_name)
            .{ .activate = rl.IsKeyPressed(rl.KEY_ENTER) or rl.IsKeyPressed(rl.KEY_KP_ENTER) }
        else
            .{};
        const key_names = app.bindings.keyNames();
        ui.buildFrame(
            .{ .width = screen_w, .height = screen_h },
            .{
                .mouse_pos = .{ .x = mouse.x, .y = mouse.y },
                .mouse_pressed = rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_LEFT),
                .mouse_down = rl.IsMouseButtonDown(rl.MOUSE_BUTTON_LEFT),
                .mouse_released = rl.IsMouseButtonReleased(rl.MOUSE_BUTTON_LEFT),
                .nav = nav_input,
            },
            .{
                .snapshot = game.renderSnapshot(),
                .bindings = &key_names,
                .leaderboard = &app.leaderboard,
                .leaderboard_tab = app.leaderboard_tab,
                .player_name = app.playerName(),
                .capturing_action = app.capturing_action,
                .fps = rl.GetFPS(),
                .ui_time = vfx_state.elapsed_time,
                .perf_metrics = if (app.show_perf) &app.perf_metrics else null,
                .show_gravity_window = false,
            },
        );

        // 4. Dispatch UI events collected from widgets this frame and persist leaderboard updates.
        try app_shell.handleUiEvents(&app, &game, ui.eventsSlice());
        if (app.leaderboard_dirty) {
            storage.saveLeaderboard(init.io, gpa, storage.DEFAULT_LEADERBOARD_FILENAME, &app.leaderboard) catch {};
            app.leaderboard_dirty = false;
        }
        if (ui.eventsSlice().len > 0) {
            try game.refreshSnapshot(frame_report.alpha);
            vfx_state.update(game.renderSnapshot(), 0.0);
        }
        const t_ui_end = rl.GetTime();

        // 5. Execute the comptime-verified zrend pipeline (WorldPass -> VfxPass -> ClayUiPass).
        const playfield_slot = game_render.toZrendRect(ui.playfieldBox()) orelse zrend.Rect{
            .x = 0,
            .y = ui_hud.TOP_BAR_HEIGHT,
            .width = screen_w,
            .height = @max(@as(f32, 1.0), screen_h - ui_hud.TOP_BAR_HEIGHT - ui_hud.BOTTOM_BAR_HEIGHT),
        };
        const frame_ctx: game_render.FrameCtx = .{
            .snapshot = game.renderSnapshot(),
            .playfield_slot = playfield_slot,
            .shake_offset = vfx_state.shakeOffset(),
            .display_time = vfx_state.elapsed_time,
            .clay_commands = ui.renderCommands(),
            .fonts = &fonts,
            .vfx = &vfx_state,
        };
        try pipeline.renderFrame(
            &backend,
            @intCast(@max(raw_w, 1)),
            @intCast(@max(raw_h, 1)),
            &frame_ctx,
        );

        // 6. Record per-frame timing & CPU phase breakdown for the F3 performance window.
        if (raw_frame_dt > 0.0) {
            app.perf_metrics.record(.{
                .frame_ms = raw_frame_dt * 1000.0,
                .sim_ms = @floatCast(@max(0.0, (t_vfx_start - t_sim_start) * 1000.0)),
                .vfx_ms = @floatCast(@max(0.0, (t_vfx_end - t_vfx_start) * 1000.0)),
                .ui_ms = @floatCast(@max(0.0, (t_ui_end - t_ui_start) * 1000.0)),
                .render_ms = backend.last_render_ms,
            });
        }
    }
}

fn handleKeyboard(app: *AppState, game: *Game) void {
    const phase = game.runState().phase;

    if (app.capturing_action) |target_action| {
        switch (KeyBindings.pollCaptureKey()) {
            .none => {},
            .cancel => app.capturing_action = null,
            .key => |new_key| {
                _ = app.bindings.rebind(target_action, new_key);
                app.capturing_action = null;
            },
        }
        game.setInput(.{});
        return;
    }

    const pause_pressed = app.bindings.isPressed(.pause) or rl.IsKeyPressed(rl.KEY_ESCAPE);

    switch (phase) {
        .playing => {
            if (pause_pressed) {
                game.togglePause();
                game.setInput(.{});
            } else {
                game.setInput(app.bindings.pollSimInput());
            }
        },
        .paused => {
            game.setInput(.{});
            if (pause_pressed) {
                game.togglePause();
            }
        },
        .controls => {
            game.setInput(.{});
            if (pause_pressed) {
                game.closeControls();
            }
        },
        .practice_select, .leaderboard => {
            game.setInput(.{});
            if (pause_pressed) {
                game.returnToTitle();
            }
        },
        .course_complete => {
            game.setInput(.{});
            if (!game.runState().score_submitted) {
                if (rl.IsKeyPressed(rl.KEY_BACKSPACE)) {
                    app.popNameChar();
                }
                while (true) {
                    const ch = rl.GetCharPressed();
                    if (ch <= 0) break;
                    if (ch < 128) app.pushNameChar(@intCast(ch));
                }
            }
        },
        .title, .hole_clear => {
            game.setInput(.{});
        },
    }
}

test "CLI log flags configure sim and zecs runtime filters" {
    if (comptime !sim_log.compiled_in) return;

    const prev_sim_lvl = sim_log.getLevel();
    const prev_sim_cats = sim_log.getCategories();
    const prev_ecs_lvl = ecs.log.getLevel();
    defer {
        sim_log.setLevel(prev_sim_lvl);
        sim_log.setCategories(prev_sim_cats);
        ecs.log.setLevel(prev_ecs_lvl);
    }

    _ = applyCliLogSlice(&.{
        "--log-level=debug",
        "--log-categories=physics,damage",
        "--ecs-log-level",
        "info",
    });

    try std.testing.expectEqual(sim_log.Level.debug, sim_log.getLevel());
    const cats = sim_log.getCategories();
    try std.testing.expect(cats.physics);
    try std.testing.expect(cats.damage);
    try std.testing.expect(!cats.render);
    try std.testing.expectEqual(ecs.LogLevel.info, ecs.log.getLevel());

    // Also verify `--flag value` and `--flag=value` alias forms share `sim_log.Level.parse`,
    // and verify `--debug-io` / `--headless` / `--visible` mode flags parse cleanly.
    const opts = applyCliLogSlice(&.{
        "--log-level",
        "warning",
        "--ecs-log-level=error",
        "--debug-io",
        "--headless",
    });
    try std.testing.expectEqual(sim_log.Level.warn, sim_log.getLevel());
    try std.testing.expectEqual(ecs.LogLevel.err, ecs.log.getLevel());
    try std.testing.expect(opts.debug_io);
    try std.testing.expect(opts.headless);
    try std.testing.expect(!opts.visible);
}

test "platform, game_render, and Clay UI modules" {
    _ = app_shell;
    if (comptime app_build_options.enable_debug_io) {
        _ = @import("debug_io.zig");
    }
    _ = controls;
    _ = render_raylib;
    _ = storage;
    _ = game_render;
    _ = ui_fonts;
    _ = @import("ui/input.zig");
    _ = ui_perf;
    _ = ui_shell;
    _ = @import("ui/widgets.zig");
    _ = @import("ui/screens/perf_window.zig");
    _ = @import("ui/screens/gravity_window.zig");
}
