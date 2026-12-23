//! Gravity Sniper desktop application entry point bridging the headless `gravity_sniper`
//! ECS simulation (`zecs 1.2.0`), the `zrend` rendering architecture (`RaylibBackend`),
//! and the Raylib-free `clay.zig` UI shell.
const std = @import("std");
const assets = @import("assets");
const app_build_options = @import("app_build_options");
const ecs = @import("ecs");
const gravity_sniper = @import("gravity_sniper");

const rl = @import("platform/c.zig").rl;
const app_shell = @import("app_shell.zig");
const audio_raylib = @import("platform/audio_raylib.zig");
const content_storage = @import("platform/content_storage.zig");
const controls = @import("platform/controls.zig");
const display_raylib = @import("platform/display_raylib.zig");
const render_raylib = @import("platform/render_raylib.zig");
const storage = @import("platform/storage.zig");
const game_audio = @import("game_audio/root.zig");
const game_render = @import("game_render/root.zig");
const ui_audio = @import("ui/audio.zig");
const ui_display = @import("ui/display.zig");
const ui_fonts = @import("ui/fonts.zig");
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
        if (app_shell.parseEcsLevel(value)) |lvl| {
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
    editor: bool = false,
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
        } else if (std.mem.eql(u8, arg, "--editor")) {
            self.opts.editor = true;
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

    if (cli_opts.editor and !app_build_options.enable_editor) {
        var err_buf: [256]u8 = undefined;
        var stderr_writer = std.Io.File.stderr().writer(init.io, &err_buf);
        stderr_writer.interface.writeAll(
            "error: --editor is disabled in this build (rebuild with -Denable_editor=true)\n",
        ) catch {};
        stderr_writer.interface.flush() catch {};
        std.process.exit(1);
    }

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

    const loaded_settings = storage.loadSettings(init.io, gpa, storage.DEFAULT_SETTINGS_FILENAME);
    const init_res = loaded_settings.display.window_resolution.clamped();
    const win_w: i32 = @intCast(init_res.width);
    const win_h: i32 = @intCast(init_res.height);

    rl.SetConfigFlags(rl.FLAG_WINDOW_RESIZABLE | rl.FLAG_MSAA_4X_HINT);
    rl.InitWindow(win_w, win_h, "Gravity Sniper");
    defer rl.CloseWindow();
    // Disable Raylib's default ESC-closes-window behavior so Escape drives Pause / Back cleanly.
    rl.SetExitKey(rl.KEY_NULL);
    rl.SetTargetFPS(60);

    var display_mgr = display_raylib.DisplayManager.init(loaded_settings.display);
    if (loaded_settings.display.window_mode != .windowed) {
        display_mgr.applyConfig(loaded_settings.display);
    }

    var backend = RaylibBackend.init(gpa);
    defer backend.deinit();

    var audio_backend = audio_raylib.RaylibAudioBackend.init(gpa, init.io);
    defer audio_backend.deinit();
    var audio = try game_audio.GameAudio(audio_raylib.RaylibAudioBackend).init(gpa, &audio_backend, .{
        .audio_config = loaded_settings.audio,
        .music_paths = game_audio.MusicTrackPaths.shipped_files,
    });
    defer audio.deinit();

    const init_mon = display_raylib.queryCurrentMonitor();
    const init_surf_w: u32 = @intCast(@max(rl.GetScreenWidth(), 1));
    const init_surf_h: u32 = @intCast(@max(rl.GetScreenHeight(), 1));
    const init_metrics = ui_display.resolveDisplayMetrics(init_surf_w, init_surf_h, init_mon.dpi_scale, loaded_settings.display);

    var fonts = try render_raylib.loadFontSet(gpa, &backend, init_metrics.effective_ui_scale);
    defer fonts.deinit(gpa, &backend);
    ui_fonts.setActiveFonts(&fonts);
    defer ui_fonts.setActiveFonts(null);

    var proc_atlas = try game_render.ProceduralAtlas.init(gpa);
    defer proc_atlas.deinit(gpa);

    const init_scene_res = loaded_settings.display.render_scale.resolve(init_surf_w, init_surf_h);
    var pipeline = try DesktopPipeline.init(gpa, &backend, .{
        .initial_width = init_scene_res.width,
        .initial_height = init_scene_res.height,
        .atlases = .{ .vfx = proc_atlas.textureDesc() },
        .shaders = .{
            .starfield = .{ .fragment_src = assets.starfield_fs },
            .gravity_lens = .{ .fragment_src = assets.gravity_lens_fs },
            .black_hole = .{ .fragment_src = assets.black_hole_fs },
            .bloom_extract = .{ .fragment_src = assets.bloom_extract_fs },
            .bloom_blur = .{ .fragment_src = assets.bloom_blur_fs },
            .present = .{ .fragment_src = assets.present_fs },
        },
    }, .{
        .sorted = .{ .initial_verts = 16384, .initial_indices = 32768, .initial_items = 4096 },
        .ordered = .{ .initial_verts = 4096, .initial_indices = 8192, .initial_runs = 512 },
    });
    defer pipeline.deinit(&backend);
    try game_render.resizeSceneTargets(&pipeline, &backend, init_scene_res.width, init_scene_res.height);

    var ui = try UiShell.init(
        gpa,
        .{ .width = init_metrics.logical_width, .height = init_metrics.logical_height },
        ui_fonts.clayMeasureText,
    );
    defer ui.deinit();

    var app: AppState = .{
        .mode = if (comptime app_build_options.enable_editor) (if (cli_opts.editor) .editor else .game) else .game,
        .bindings = loaded_settings.bindings,
        .audio = loaded_settings.audio,
        .display = loaded_settings.display,
        .display_draft = loaded_settings.display,
    };
    defer app.deinit(gpa);
    app.leaderboard = storage.loadLeaderboard(init.io, gpa, storage.DEFAULT_LEADERBOARD_FILENAME);
    var game = try Game.init(gpa, .{});
    defer game.deinit();
    try app.replaceCatalog(gpa, try content_storage.loadCatalogFromDisk(init.io, gpa, content_storage.DEFAULT_LEVELS_DIR), &game);

    const editor_host_mod = @import("editor/host.zig");
    var editor_host: if (app_build_options.enable_editor) ?editor_host_mod.EditorHost else void =
        if (comptime app_build_options.enable_editor) null else {};
    defer if (comptime app_build_options.enable_editor) {
        if (editor_host) |*eh| eh.deinit();
    };

    var vfx_state = game_render.VfxState.init();

    while (!rl.WindowShouldClose() and !game.shouldQuit()) {
        const raw_frame_dt: f32 = rl.GetFrameTime();
        const frame_dt: f32 = @min(raw_frame_dt, 0.25);

        // 0. Tick 10-second display revert countdown and synchronize pending/external display changes.
        _ = app.tickDisplayConfirm(frame_dt);

        // 1. Handle fullscreen toggle, perf window toggle, key capture, name entry, or gameplay input.
        if (app.capturing_action == null) {
            const alt_held = rl.IsKeyDown(rl.KEY_LEFT_ALT) or rl.IsKeyDown(rl.KEY_RIGHT_ALT);
            if (app.display_confirm == null and
                (rl.IsKeyPressed(rl.KEY_F11) or (alt_held and (rl.IsKeyPressed(rl.KEY_ENTER) or rl.IsKeyPressed(rl.KEY_KP_ENTER)))))
            {
                display_mgr.toggleFullscreenShortcut(&app.display, &app.display_draft);
                app.settings_dirty = true;
            }
            if (rl.IsKeyPressed(rl.KEY_F3)) {
                app.show_perf = !app.show_perf;
            }
            if (comptime app_build_options.enable_debug_io) {
                if (rl.IsKeyPressed(rl.KEY_F5)) {
                    const debug_io = @import("debug_io.zig");
                    const app_log = std.log.scoped(.app);
                    const reload_targets = .{
                        .{ .id = .starfield, .path = debug_io.DEFAULT_STARFIELD_SHADER_PATH },
                        .{ .id = .gravity_lens, .path = debug_io.DEFAULT_GRAVITY_LENS_SHADER_PATH },
                        .{ .id = .black_hole, .path = debug_io.DEFAULT_BLACK_HOLE_SHADER_PATH },
                    };
                    inline for (reload_targets) |rt| {
                        if (debug_io.readFileZ(init.io, gpa, rt.path)) |src_z| {
                            defer gpa.free(src_z);
                            if (pipeline.reloadShader(&backend, rt.id, .{ .fragment_src = src_z })) {
                                app_log.info("shader_reloaded id={s} path={s}", .{ @tagName(rt.id), rt.path });
                            } else |err| {
                                app_log.err("shader_reload_failed id={s} err={s}", .{ @tagName(rt.id), @errorName(err) });
                            }
                        } else |err| {
                            app_log.err("shader_read_failed path={s} err={s}", .{ rt.path, @errorName(err) });
                        }
                    }
                }
            }
        }
        if (app.mode == .game) {
            handleKeyboard(&app, &game);
        }

        if (app.display_apply_requested) {
            app.display_apply_requested = false;
            display_mgr.applyConfig(app.display);
        }
        if (display_mgr.syncFromWindow(&app.display, &app.display_draft, app.display_confirm != null)) {
            app.settings_dirty = true;
        }

        const raw_w = rl.GetScreenWidth();
        const raw_h = rl.GetScreenHeight();
        const surf_w: u32 = @intCast(@max(raw_w, 1));
        const surf_h: u32 = @intCast(@max(raw_h, 1));
        const screen_w: f32 = @floatFromInt(surf_w);
        const screen_h: f32 = @floatFromInt(surf_h);
        const mon_info = display_raylib.queryCurrentMonitor();
        var avail_res_buf: [ui_display.STANDARD_RESOLUTIONS.len]ui_display.Resolution = undefined;
        const avail_res = ui_display.filterResolutionsForMonitor(mon_info.width, mon_info.height, &avail_res_buf);
        const metrics = ui_display.resolveDisplayMetrics(surf_w, surf_h, mon_info.dpi_scale, app.display);

        // Re-rasterize crisp native-pixel font atlases only when effective UI scale changes.
        if (@abs(metrics.effective_ui_scale - fonts.raster_scale) > 1e-3) {
            if (render_raylib.loadFontSet(gpa, &backend, metrics.effective_ui_scale)) |new_fonts| {
                ui_fonts.setActiveFonts(null);
                fonts.deinit(gpa, &backend);
                fonts = new_fonts;
                ui_fonts.setActiveFonts(&fonts);
                ui.invalidateTextCache();
            } else |_| {}
        }

        // 2. Step active simulation (Game or Level Editor host).
        const t_sim_start = rl.GetTime();
        var frame_alpha: f32 = 0.0;
        var active_snapshot: *const gravity_sniper.RenderSnapshot = undefined;

        const in_editor = (comptime app_build_options.enable_editor) and app.mode == .editor;
        if (comptime app_build_options.enable_editor) {
            if (in_editor) {
                if (editor_host == null) {
                    editor_host = try editor_host_mod.EditorHost.init(gpa, init.io);
                }
                const eh = &editor_host.?;

                if (eh.submode == .edit) {
                    const ed_in = controls.pollEditorInput();
                    const pf_phys = game_render.resolvePlayfieldSlot(ui.playfieldBoxPhysical(), surf_w, surf_h, metrics.effective_ui_scale);
                    const vp_phys: @import("zlevel_editor").core.ViewportRect = .{
                        .x = pf_phys.x,
                        .y = pf_phys.y,
                        .w = pf_phys.width,
                        .h = pf_phys.height,
                    };
                    const ui_blocked = ui.wantsPointer(ed_in.mouse_pos);
                    try eh.updateEdit(ed_in, vp_phys, ui_blocked, frame_dt);
                } else {
                    const sim_in = app.bindings.pollSimInput();
                    const toggle_pt = rl.IsKeyPressed(rl.KEY_TAB) or rl.IsKeyPressed(rl.KEY_ESCAPE);
                    try eh.updatePlaytest(sim_in, toggle_pt, frame_dt);
                }
                active_snapshot = eh.activeSnapshot();
            } else {
                const frame_report = try game.stepFrame(frame_dt);
                frame_alpha = frame_report.alpha;
                active_snapshot = game.renderSnapshot();
            }
        } else {
            const frame_report = try game.stepFrame(frame_dt);
            frame_alpha = frame_report.alpha;
            active_snapshot = game.renderSnapshot();
        }

        const t_vfx_start = rl.GetTime();
        vfx_state.update(active_snapshot, frame_dt);
        const t_vfx_end = rl.GetTime();

        // 3. Build modular Clay UI layout in logical space and collect widget intents.
        const t_ui_start = rl.GetTime();
        const mouse = rl.GetMousePosition();
        const nav_input: ui_shell.NavInput = if (in_editor) .{} else blk: {
            const phase = game.runState().phase;
            const typing_name = (phase == .course_complete and !game.runState().score_submitted);
            break :blk if (phase != .playing and app.capturing_action == null and !typing_name)
                app.bindings.pollNavInput()
            else if (typing_name)
                .{ .activate = rl.IsKeyPressed(rl.KEY_ENTER) or rl.IsKeyPressed(rl.KEY_KP_ENTER) }
            else
                .{};
        };
        const key_names = app.bindings.keyNames();
        const editor_view: ?ui_shell.EditorView = if (comptime app_build_options.enable_editor)
            (if (in_editor) editor_host.?.buildUiView() else null)
        else
            null;

        ui.buildFrame(
            .{ .width = screen_w, .height = screen_h, .scale = metrics.effective_ui_scale },
            .{
                .mouse_pos = .{ .x = mouse.x, .y = mouse.y },
                .mouse_pressed = rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_LEFT),
                .mouse_down = rl.IsMouseButtonDown(rl.MOUSE_BUTTON_LEFT),
                .mouse_released = rl.IsMouseButtonReleased(rl.MOUSE_BUTTON_LEFT),
                .nav = nav_input,
            },
            app.buildUiView(.{
                .snapshot = active_snapshot,
                .bindings = &key_names,
                .display_metrics = metrics,
                .monitor_resolution = .{ .width = mon_info.width, .height = mon_info.height },
                .available_resolutions = avail_res,
                .fps = rl.GetFPS(),
                .ui_time = vfx_state.elapsed_time,
                .editor = editor_view,
            }),
        );

        // 4. Dispatch UI intents and persist leaderboard/settings updates across both modes.
        // Note: `ui.eventsSlice()` runs unconditionally so global floating tool windows
        // (e.g. F3 Performance close button) remain interactive in Editor mode as well.
        // Any `display_apply_requested` flag raised by UI events applies cleanly at the top
        // of the next frame before surface dimensions, fonts, and Clay layout are resolved.
        try app_shell.handleUiEvents(gpa, &app, &game, ui.eventsSlice());

        var overlay_storage: game_render.EditorRenderOverlay = undefined;
        var maybe_editor_overlay: ?*const game_render.EditorRenderOverlay = null;

        if (comptime app_build_options.enable_editor) {
            if (in_editor) {
                const eh = &editor_host.?;
                try eh.handleEvents(ui.editorEventsSlice());

                if (eh.exit_requested) {
                    eh.exit_requested = false;
                    if (eh.submode == .playtest) try eh.exitPlaytest();
                    if (eh.catalog_dirty) {
                        eh.catalog_dirty = false;
                        try app.replaceCatalog(gpa, try content_storage.loadCatalogFromDisk(init.io, gpa, content_storage.DEFAULT_LEVELS_DIR), &game);
                    }
                    app.mode = .game;
                    game.returnToTitle();
                    active_snapshot = game.renderSnapshot();
                } else {
                    active_snapshot = eh.activeSnapshot();
                    if (eh.submode == .edit) {
                        overlay_storage = .{
                            .camera = eh.editor.camera,
                            .bounds = eh.editor.level.bounds,
                            .gizmos = eh.gizmos.items.items,
                            .pinned_trajectory = if (eh.pinned_shot.enabled) .{
                                .points = eh.pinned_sim.pointSlice(),
                                .outcome = eh.pinned_sim.outcome,
                                .final_pos = eh.pinned_sim.final_pos,
                            } else null,
                        };
                        maybe_editor_overlay = &overlay_storage;
                    }
                }
            } else if (ui.eventsSlice().len > 0) {
                try game.refreshSnapshot(frame_alpha);
                active_snapshot = game.renderSnapshot();
                vfx_state.update(active_snapshot, 0.0);
            }
        } else if (ui.eventsSlice().len > 0) {
            try game.refreshSnapshot(frame_alpha);
            active_snapshot = game.renderSnapshot();
            vfx_state.update(active_snapshot, 0.0);
        }

        if (app.leaderboard_dirty) {
            storage.saveLeaderboard(init.io, gpa, storage.DEFAULT_LEADERBOARD_FILENAME, &app.leaderboard) catch {};
            app.leaderboard_dirty = false;
        }
        if (app.settings_dirty) {
            storage.saveSettings(init.io, gpa, storage.DEFAULT_SETTINGS_FILENAME, app.display, app.audio, &app.bindings) catch {};
            app.settings_dirty = false;
        }
        audio.update(.{
            .snapshot = active_snapshot,
            .audio_config = app.audio,
            .ui_events = ui.eventsSlice(),
            .ui_feedback = ui.feedback(),
            .dt = frame_dt,
        });
        const t_ui_end = rl.GetTime();

        // 5. Resize dynamic offscreen `.scene` + bloom targets and execute the zrend pipeline.
        try game_render.renderGameFrame(&pipeline, &backend, .{
            .surface_width = surf_w,
            .surface_height = surf_h,
            .ui_scale = metrics.effective_ui_scale,
            .render_scale = app.display.render_scale,
            .playfield_box_physical = ui.playfieldBoxPhysical(),
            .snapshot = active_snapshot,
            .clay_commands = ui.renderCommands(),
            .fonts = &fonts,
            .vfx = &vfx_state,
            .editor_overlay = maybe_editor_overlay,
        });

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
                if (app.bindings.rebind(target_action, new_key)) {
                    app.settings_dirty = true;
                }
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
        .settings => {
            game.setInput(.{});
            if (pause_pressed) {
                if (app.display_confirm != null) {
                    app.revertPendingDisplay();
                } else {
                    app.syncDisplayDraft();
                    game.closeSettings();
                }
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
    if (comptime app_build_options.enable_editor) {
        _ = @import("editor/host.zig");
        _ = @import("ui/screens/editor/root.zig");
    }
    _ = controls;
    _ = content_storage;
    _ = audio_raylib;
    _ = display_raylib;
    _ = render_raylib;
    _ = storage;
    _ = game_render;
    _ = game_audio;
    _ = ui_audio;
    _ = ui_display;
    _ = ui_fonts;
    _ = @import("ui/input.zig");
    _ = ui_perf;
    _ = ui_shell;
    _ = @import("ui/widgets.zig");
    _ = @import("ui/screens/perf_window.zig");
    _ = @import("ui/screens/gravity_window.zig");
}

test "End-to-end editor workflow: Hole 9 edit, live pinned arc, reflector handle, t>0 drag, playtest, solver, JSON save/reload, full pipeline" {
    if (comptime !app_build_options.enable_editor) return;

    const testing = std.testing;
    const zrend = @import("zrend");
    const zlevel = @import("zlevel_editor");
    const editor_host_mod = @import("editor/host.zig");
    const types = gravity_sniper.types;
    const alloc = testing.allocator;

    var nb = zrend.NullBackend.init(alloc);
    defer nb.deinit();
    var proc_atlas = try game_render.ProceduralAtlas.init(alloc);
    defer proc_atlas.deinit(alloc);
    const font_tex = try nb.createTexture(.{ .width = 64, .height = 64, .pixels = &.{} });
    defer nb.destroyTexture(font_tex);

    var font_set = try ui_fonts.FontSet.initMonospace(alloc, font_tex, 1.0);
    defer font_set.deinit(alloc, null);
    ui_fonts.setActiveFonts(&font_set);
    defer ui_fonts.setActiveFonts(null);

    const HeadlessPipeline = game_render.GamePipeline(zrend.NullBackend);
    var pipe = try HeadlessPipeline.init(alloc, &nb, .{
        .initial_width = 1280,
        .initial_height = 800,
        .atlases = .{ .vfx = proc_atlas.textureDesc() },
        .shaders = game_render.headlessShaders(),
    }, .{
        .sorted = .{ .initial_verts = 16384, .initial_indices = 32768, .initial_items = 4096 },
        .ordered = .{ .initial_verts = 4096, .initial_indices = 8192, .initial_runs = 512 },
    });
    defer pipe.deinit(&nb);

    var ui = try UiShell.init(alloc, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();
    var vfx_state = game_render.VfxState.init();
    const kb = ui_shell.ActionKeyNames.defaults();

    var host = try editor_host_mod.EditorHost.init(alloc, testing.io);
    defer host.deinit();
    host.editor.camera.grid_snap = false;

    // 1. Load fixture Hole 9 (Black Hole, White Hole, Reflector, Wormhole pair, orbiting Target)
    const hole9 = gravity_sniper.test_fixtures.holeByIndex(9);
    try host.loadHoleSpec(&hole9, "Test Hole 9");
    try host.startSolveCheck();
    host.waitForSolve();
    try testing.expect(host.solver_status == .solvable);
    host.pinSolverWinningShot();
    const orig_arc_end = host.pinned_sim.final_pos;

    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{}, .{
        .snapshot = host.activeSnapshot(),
        .bindings = &kb,
        .editor = host.buildUiView(),
    });
    const pf = ui.playfieldBoxPhysical().?;
    const vp: zlevel.core.ViewportRect = .{ .x = pf.x, .y = pf.y, .w = pf.width, .h = pf.height };

    // 2. Drag Black Hole via synthetic canvas pointer events and verify live pinned trajectory bends
    var bh_id: zlevel.format.EntityId = 0;
    var ref_id: zlevel.format.EntityId = 0;
    var tgt_id: zlevel.format.EntityId = 0;
    for (host.editor.level.entities.items) |*e| {
        if (std.mem.eql(u8, e.kind, "black_hole")) bh_id = e.id;
        if (std.mem.eql(u8, e.kind, "reflector")) ref_id = e.id;
        if (std.mem.eql(u8, e.kind, "target")) tgt_id = e.id;
    }
    try testing.expect(bh_id != 0 and ref_id != 0 and tgt_id != 0);

    const bh_s0 = host.editor.camera.worldToScreen(host.editor.level.findEntity(bh_id).?.pos, vp, host.editor.level.bounds);
    const bh_s1 = host.editor.camera.worldToScreen(host.editor.level.findEntity(bh_id).?.pos.add(.{ .x = 0, .y = 90 }), vp, host.editor.level.bounds);
    try host.updateEdit(.{ .mouse_pos = .{ .x = bh_s0.x, .y = bh_s0.y }, .left_down = true, .left_pressed = true }, vp, false, types.FIXED_DT);
    try host.updateEdit(.{ .mouse_pos = .{ .x = bh_s1.x, .y = bh_s1.y }, .left_down = true }, vp, false, types.FIXED_DT);
    try host.updateEdit(.{ .mouse_pos = .{ .x = bh_s1.x, .y = bh_s1.y }, .left_released = true }, vp, false, types.FIXED_DT);
    try testing.expect(host.pinned_sim.final_pos.dist(orig_arc_end) > 5.0);

    // 3. Edit Reflector endpoint handle (rotates & resizes reflector)
    host.editor.selectEntity(ref_id);
    const ref_before = host.editor.level.findEntity(ref_id).?.*;
    const ref_handles = zlevel.core.handles.computeHandles(&ref_before, 0.0);
    var end_world: zlevel.format.Vec2 = .{};
    for (ref_handles.slice()) |h| {
        if (h.kind == .segment_end) end_world = h.world_pos;
    }
    const ref_s0 = host.editor.camera.worldToScreen(end_world, vp, host.editor.level.bounds);
    const ref_s1 = host.editor.camera.worldToScreen(end_world.add(.{ .x = 30, .y = -25 }), vp, host.editor.level.bounds);
    try host.updateEdit(.{ .mouse_pos = .{ .x = ref_s0.x, .y = ref_s0.y }, .left_down = true, .left_pressed = true }, vp, false, types.FIXED_DT);
    try host.updateEdit(.{ .mouse_pos = .{ .x = ref_s1.x, .y = ref_s1.y }, .left_down = true }, vp, false, types.FIXED_DT);
    try host.updateEdit(.{ .mouse_pos = .{ .x = ref_s1.x, .y = ref_s1.y }, .left_released = true }, vp, false, types.FIXED_DT);
    try testing.expect(@abs(host.editor.level.findEntity(ref_id).?.rot - ref_before.rot) > 0.01);

    // 4. Scrub to t > 0 and drag orbiting Target -> anchor shifts cleanly
    host.editor.setPreviewTime(1.2);
    try host.syncPreview();
    const tgt_anchor_before = host.editor.level.findEntity(tgt_id).?.pos;
    const tgt_eval_before = host.editor.level.findEntity(tgt_id).?.evalPos(1.2);
    const tgt_s0 = host.editor.camera.worldToScreen(tgt_eval_before, vp, host.editor.level.bounds);
    const tgt_s1 = host.editor.camera.worldToScreen(tgt_eval_before.add(.{ .x = -25, .y = 15 }), vp, host.editor.level.bounds);
    host.editor.selectEntity(tgt_id);
    try host.updateEdit(.{ .mouse_pos = .{ .x = tgt_s0.x, .y = tgt_s0.y }, .left_down = true, .left_pressed = true }, vp, false, types.FIXED_DT);
    try host.updateEdit(.{ .mouse_pos = .{ .x = tgt_s1.x, .y = tgt_s1.y }, .left_down = true }, vp, false, types.FIXED_DT);
    try host.updateEdit(.{ .mouse_pos = .{ .x = tgt_s1.x, .y = tgt_s1.y }, .left_released = true }, vp, false, types.FIXED_DT);
    try testing.expect(host.editor.level.findEntity(tgt_id).?.pos.approxEql(tgt_anchor_before.add(.{ .x = -25, .y = 15 }), 1.5));

    // Render full 7-pass pipeline in Edit mode with EditorRenderOverlay
    var overlay: game_render.EditorRenderOverlay = .{
        .camera = host.editor.camera,
        .bounds = host.editor.level.bounds,
        .gizmos = host.gizmos.items.items,
        .pinned_trajectory = .{
            .points = host.pinned_sim.pointSlice(),
            .outcome = host.pinned_sim.outcome,
            .final_pos = host.pinned_sim.final_pos,
        },
    };
    try game_render.renderGameFrame(&pipe, &nb, .{
        .surface_width = 1280,
        .surface_height = 800,
        .playfield_box_physical = ui.playfieldBoxPhysical(),
        .snapshot = host.activeSnapshot(),
        .clay_commands = ui.renderCommands(),
        .fonts = &font_set,
        .vfx = &vfx_state,
        .editor_overlay = &overlay,
    });
    try testing.expectEqual(@as(u32, 0), nb.unbalanced_scissor_passes);
    try testing.expectEqual(@as(u32, 0), nb.invalid_handle_uses);

    // 5. Toggle Playtest, fire shot, exit back to Edit
    try host.togglePlaytest();
    try testing.expectEqual(editor_host_mod.SubMode.playtest, host.submode);
    try host.updatePlaytest(.{ .fire = true }, false, types.FIXED_DT);
    try host.updatePlaytest(.{}, false, types.FIXED_DT);
    try testing.expectEqual(@as(u32, 1), host.preview_game.runState().strokes_this_hole);
    try host.togglePlaytest();
    try testing.expectEqual(editor_host_mod.SubMode.edit, host.submode);

    // 6. Save to `.level.json` and reload -> exact round-trip fidelity!
    const tmp_path = "/tmp/gravity_sniper_e2e_editor_smoke.level.json";
    defer std.Io.Dir.deleteFileAbsolute(testing.io, tmp_path) catch {};

    var expected_copy = try host.editor.level.clone(alloc);
    defer expected_copy.deinit(alloc);

    try content_storage.saveLevelJson(testing.io, alloc, tmp_path, &host.editor.level);
    host.editor.markSaved();
    try testing.expect(!host.editor.isDirty());

    var reloaded = try content_storage.loadLevelJson(testing.io, alloc, tmp_path);
    defer reloaded.deinit(alloc);
    try host.applyLoadedLevel(&reloaded, tmp_path, null);
    try testing.expect(host.editor.level.eql(&expected_copy));
    try testing.expectEqualStrings(tmp_path, host.active_file_path.?);
    try testing.expect(!host.editor.isDirty());
}

test "GameAudio with RaylibAudioBackend streams shipped OGG music files and falls back to synth when missing" {
    const testing = std.testing;
    rl.SetTraceLogLevel(rl.LOG_ERROR);
    defer rl.SetTraceLogLevel(rl.LOG_INFO);

    var backend = audio_raylib.RaylibAudioBackend.init(testing.allocator, testing.io);
    defer backend.deinit();

    // 1. Shipped OGG files in assets/music/ load cleanly as `.file` streams.
    {
        var audio = try game_audio.GameAudio(audio_raylib.RaylibAudioBackend).init(testing.allocator, &backend, .{
            .audio_config = .{ .master_volume = 0 },
            .music_paths = game_audio.MusicTrackPaths.shipped_files,
        });
        defer audio.deinit();

        try testing.expectEqual(game_audio.ActiveStreamSource.file, audio.streamSourceKind(.bgm_title));
        try testing.expectEqual(game_audio.ActiveStreamSource.file, audio.streamSourceKind(.bgm_play));

        const snap: gravity_sniper.RenderSnapshot = .{ .phase = .title };
        audio.update(.{ .snapshot = &snap, .audio_config = .{ .master_volume = 0 }, .dt = 0.016 });
        if (backend.isDeviceReady()) {
            try testing.expect(backend.isPumpThreadRunning());
        }
    }

    // 2. Missing file falls back transparently to procedural synth when audio device is active.
    if (backend.isDeviceReady()) {
        var audio = try game_audio.GameAudio(audio_raylib.RaylibAudioBackend).init(testing.allocator, &backend, .{
            .audio_config = .{ .master_volume = 0 },
            .music_paths = .{
                .bgm_title = "assets/music/nonexistent_track.ogg",
                .bgm_play = game_audio.MusicTrackPaths.shipped_files.bgm_play,
            },
        });
        defer audio.deinit();

        try testing.expectEqual(game_audio.ActiveStreamSource.procedural, audio.streamSourceKind(.bgm_title));
        try testing.expectEqual(game_audio.ActiveStreamSource.file, audio.streamSourceKind(.bgm_play));
    }

    try testing.expectEqual(@as(usize, 0), backend.liveResourceCount());
}
