//! Interactive desktop application shell (`DesktopApp`) bridging the Raylib platform
//! backends, `game_render` pipeline, `game_audio`, Clay `UiShell`, and the shared
//! platform-agnostic `AppHost` scene stack.
const std = @import("std");
const app_build_options = @import("app_build_options");
const gravity_sniper = @import("gravity_sniper");

const app_shell = @import("app_shell.zig");
const audio_raylib = @import("platform/audio_raylib.zig");
const controls = @import("platform/controls.zig");
const display_raylib = @import("platform/display_raylib.zig");
const font_raylib = @import("platform/font_raylib.zig");
const render_raylib = @import("platform/render_raylib.zig");
const storage = @import("platform/storage.zig");
const game_audio = @import("game_audio/root.zig");
const game_render = @import("game_render/root.zig");
const ui_fonts = @import("ui/fonts.zig");
const ui_perf = @import("ui/perf.zig");
const ui_shell = @import("ui/shell.zig");

const AppHost = app_shell.AppHost;
const UiShell = ui_shell.UiShell;
const RaylibBackend = render_raylib.RaylibBackend;
const DesktopPipeline = game_render.GamePipeline(RaylibBackend);
const DesktopAudio = game_audio.GameAudio(audio_raylib.RaylibAudioBackend);

pub const InitOptions = struct {
    storage_options: storage.Options = .{},
    start_in_editor: bool = false,
    log_render_perf: bool = false,
};

pub const DesktopApp = struct {
    files: *storage.GameStorage,
    gpa: std.mem.Allocator,

    display_mgr: display_raylib.DisplayManager,
    backend: RaylibBackend,
    audio_backend: audio_raylib.RaylibAudioBackend,
    audio: DesktopAudio,
    fonts: ui_fonts.FontSet,
    proc_atlas: game_render.ProceduralAtlas,
    pipeline: DesktopPipeline,
    ui: UiShell,
    host: AppHost,
    vfx_state: game_render.VfxState,
    log_render_perf: bool = false,
    render_perf_log_accum: f32 = 0.0,

    /// Heap-allocates and initializes `DesktopApp` in place so internal pointers
    /// (`&self.audio_backend` held by `DesktopAudio`, `&self.fonts` registered with
    /// `ui_fonts`) remain address-stable for the entire lifetime of the app.
    pub fn create(gpa: std.mem.Allocator, io: std.Io, opts: InitOptions) !*DesktopApp {
        const self = try gpa.create(DesktopApp);
        errdefer gpa.destroy(self);

        self.files = try storage.GameStorage.create(gpa, io, opts.storage_options);
        errdefer self.files.destroy();
        const loaded_settings = self.files.persistence.loadSettings();
        const init_res = loaded_settings.display.window_resolution.clamped();

        try display_raylib.openWindow(.{
            .width = init_res.width,
            .height = init_res.height,
            .title = "Gravity Sniper",
            .target_fps = 60,
        });
        errdefer display_raylib.closeWindow();

        self.gpa = gpa;
        self.display_mgr = display_raylib.DisplayManager.init(loaded_settings.display, opts.storage_options.env);
        if (loaded_settings.display.window_mode != .windowed) {
            _ = self.display_mgr.updateWindow(loaded_settings.display, true);
        }

        self.backend = RaylibBackend.init(gpa);
        errdefer self.backend.deinit();

        self.audio_backend = audio_raylib.RaylibAudioBackend.init(gpa, io);
        errdefer self.audio_backend.deinit();

        self.audio = try DesktopAudio.init(gpa, &self.audio_backend, .{
            .audio_config = loaded_settings.audio,
            .music_paths = game_audio.MusicTrackPaths.shipped_files,
        });
        errdefer self.audio.deinit();

        const init_surface = self.display_mgr.queryFrameSurface(loaded_settings.display);
        self.fonts = try font_raylib.loadFontSet(gpa, &self.backend, self.files.assets(), init_surface.metrics.effective_ui_scale);
        errdefer self.fonts.deinit(gpa, &self.backend);
        ui_fonts.setActiveFonts(&self.fonts);
        errdefer ui_fonts.setActiveFonts(null);

        self.proc_atlas = try game_render.ProceduralAtlas.init(gpa);
        errdefer self.proc_atlas.deinit(gpa);

        const init_scene_res = loaded_settings.display.render_scale.resolve(init_surface.width, init_surface.height);
        var shader_arena = std.heap.ArenaAllocator.init(gpa);
        defer shader_arena.deinit();
        self.pipeline = try game_render.initGamePipeline(
            RaylibBackend,
            gpa,
            &self.backend,
            &self.proc_atlas,
            init_scene_res.width,
            init_scene_res.height,
            try self.files.assets().shaders(shader_arena.allocator()),
        );
        errdefer self.pipeline.deinit(&self.backend);

        self.ui = try UiShell.init(
            gpa,
            .{ .width = init_surface.metrics.logical_width, .height = init_surface.metrics.logical_height },
            ui_fonts.clayMeasureText,
        );
        errdefer self.ui.deinit();

        self.host = try AppHost.init(gpa, .{
            .content_store = self.files.content(),
            .start_in_editor = opts.start_in_editor,
            .bindings = loaded_settings.bindings,
            .audio = loaded_settings.audio,
            .display = loaded_settings.display,
        });
        errdefer self.host.deinit();

        self.host.services.leaderboard = self.files.persistence.loadLeaderboard();
        try self.host.replaceCatalog(try self.files.content().loadCatalog());

        self.vfx_state = game_render.VfxState.init();
        self.log_render_perf = opts.log_render_perf;
        self.render_perf_log_accum = 0.0;
        return self;
    }

    pub fn destroy(self: *DesktopApp) void {
        const gpa = self.gpa;
        self.host.deinit();
        self.files.destroy();
        self.ui.deinit();
        self.pipeline.deinit(&self.backend);
        self.proc_atlas.deinit(gpa);
        ui_fonts.setActiveFonts(null);
        self.fonts.deinit(gpa, &self.backend);
        self.audio.deinit();
        self.audio_backend.deinit();
        self.backend.deinit();
        display_raylib.closeWindow();
        gpa.destroy(self);
    }

    /// Runs the desktop frame loop until the window closes or the user quits.
    pub fn run(self: *DesktopApp) !void {
        while (!self.host.shouldQuit()) {
            if (display_raylib.shouldClose()) {
                if (!self.host.isEditorTop()) break;
                try self.host.dispatchEvents(&.{.quit_game}, &.{});
                if (self.host.shouldQuit()) break;
            }
            try self.stepFrame();
        }
    }

    fn stepFrame(self: *DesktopApp) !void {
        const raw_frame_dt = display_raylib.frameTime();
        const frame_dt: f32 = @min(raw_frame_dt, 0.25);

        const chars = controls.pollCharacters(self.host.isTypingPlayerName());

        // 1. Apply pending display config, query surface/monitor metrics, and re-rasterize fonts on DPI/scale change.
        const surface = self.syncDisplayAndFonts();

        // 2. Poll scene-appropriate input and step the active scene stack + VFX.
        const t_sim_start = display_raylib.wallTime();
        const frame_input = self.pollSceneInput(&surface, chars.player);
        if (!self.ui.capturesKeyboard()) self.handleGlobalShortcuts();
        try self.host.stepFrame(frame_input, frame_dt);

        const t_vfx_start = display_raylib.wallTime();
        self.vfx_state.update(self.host.activeSnapshot(), frame_dt);
        const t_vfx_end = display_raylib.wallTime();

        // 3. Build layered Clay UI, dispatch typed scene/service events, persist dirty state, and update audio.
        const t_ui_start = display_raylib.wallTime();
        self.buildUiFrame(&surface, chars.ui);
        try self.host.dispatchEvents(self.ui.eventsSlice(), self.ui.editorEventsSlice());
        if (self.ui.eventsSlice().len > 0) {
            if (self.host.activeGame()) |g| {
                try g.refreshSnapshot(self.host.last_sim_alpha);
            }
            self.vfx_state.update(self.host.activeSnapshot(), 0.0);
        }

        self.flushPersistence();

        const active_snapshot = self.host.activeSnapshot();
        self.audio.update(.{
            .snapshot = active_snapshot,
            .directive = self.host.resolveAudioDirective(),
            .audio_config = self.host.services.audio,
            .ui_events = self.ui.eventsSlice(),
            .ui_feedback = self.ui.feedback(),
            .dt = frame_dt,
        });
        const t_ui_end = display_raylib.wallTime();

        // 4. Resize offscreen render targets and execute the zrend pipeline.
        const overlay = self.host.activeEditorOverlay();
        try game_render.renderGameFrame(&self.pipeline, &self.backend, .{
            .surface_width = surface.width,
            .surface_height = surface.height,
            .ui_scale = surface.metrics.effective_ui_scale,
            .render_scale = self.host.services.display.render_scale,
            .playfield_box_physical = self.ui.playfieldBoxPhysical(),
            .snapshot = active_snapshot,
            .clay_commands = self.ui.renderCommands(),
            .fonts = &self.fonts,
            .vfx = &self.vfx_state,
            .editor_overlay = if (overlay) |*ov| ov else null,
        });

        // 5. Record per-frame timing, CPU phases, and per-pass render metrics.
        const pass_metrics = self.pipeline.lastFrameMetrics().slice();
        var pass_samples: [ui_perf.MAX_RENDER_PASSES]ui_perf.RenderPassSample = undefined;
        const pass_count = @min(pass_metrics.len, ui_perf.MAX_RENDER_PASSES);
        for (pass_metrics[0..pass_count], 0..) |pm, i| {
            pass_samples[i] = .{
                .name = pm.name,
                .target = pm.target,
                .build_ms = pm.build_ms,
                .flush_ms = pm.flush_ms,
                .pass_io_ms = pm.pass_io_ms,
                .total_ms = pm.total_ms,
                .vertices = pm.vertices,
                .triangles = pm.triangles,
                .draw_calls = pm.draw_calls,
            };
        }
        self.host.services.perf_metrics.recordRenderPasses(pass_samples[0..pass_count]);

        if (raw_frame_dt > 0.0) {
            self.host.services.perf_metrics.record(.{
                .frame_ms = raw_frame_dt * 1000.0,
                .sim_ms = @floatCast(@max(0.0, (t_vfx_start - t_sim_start) * 1000.0)),
                .vfx_ms = @floatCast(@max(0.0, (t_vfx_end - t_vfx_start) * 1000.0)),
                .ui_ms = @floatCast(@max(0.0, (t_ui_end - t_ui_start) * 1000.0)),
                .render_ms = self.backend.last_render_ms,
            });
        }

        if (self.log_render_perf) {
            self.render_perf_log_accum += frame_dt;
            if (self.render_perf_log_accum >= 1.0) {
                self.render_perf_log_accum = 0.0;
                self.emitRenderPerfLog();
            }
        }
    }

    fn emitRenderPerfLog(self: *const DesktopApp) void {
        const render_log = std.log.scoped(.render);
        const s = &self.host.services.perf_metrics.summary;
        const scene_sz = self.pipeline.targetSize(.scene);
        render_log.info(
            "frame_perf fps={d:.1} frame_ms={d:.2} cpu_ms={d:.2} sim_ms={d:.2} vfx_ms={d:.2} ui_ms={d:.2} render_ms={d:.2} (build={d:.2} flush={d:.2} io={d:.2}) scene={d}x{d} tris={d} verts={d} draws={d}",
            .{
                s.fps_avg,
                s.avg_frame_ms,
                s.avg_cpu_ms,
                s.avg_sim_ms,
                s.avg_vfx_ms,
                s.avg_ui_ms,
                s.avg_render_ms,
                s.avg_render_build_ms,
                s.avg_render_flush_ms,
                s.avg_render_io_ms,
                scene_sz[0],
                scene_sz[1],
                s.total_triangles,
                s.total_vertices,
                s.total_draw_calls,
            },
        );
        for (s.passSlice()) |p| {
            render_log.info(
                "  pass={s:<12} target={s:<9} total={d:.3}ms build={d:.3}ms flush={d:.3}ms io={d:.3}ms tris={d} verts={d} draws={d}",
                .{
                    p.name,
                    p.target,
                    p.total_ms,
                    p.build_ms,
                    p.flush_ms,
                    p.pass_io_ms,
                    p.triangles,
                    p.vertices,
                    p.draw_calls,
                },
            );
        }
    }

    fn handleGlobalShortcuts(self: *DesktopApp) void {
        if (self.host.services.capturing_action != null) return;
        const shortcuts = controls.pollGlobalShortcuts();
        if (self.host.services.display_confirm == null and shortcuts.toggle_fullscreen) {
            self.host.services.display_apply_requested = true;
            self.display_mgr.toggleFullscreenShortcut(&self.host.services.display, &self.host.services.display_draft);
            self.host.services.settings_dirty = true;
        }
        if (shortcuts.toggle_perf) {
            self.host.services.show_perf = !self.host.services.show_perf;
        }
        if (comptime app_build_options.enable_debug_io) {
            if (shortcuts.reload_shaders) {
                self.reloadShaders();
            }
        }
    }

    fn pollSceneInput(self: *DesktopApp, surface: *const display_raylib.FrameSurface, player: controls.TextInput) app_shell.FrameInput {
        if (self.host.isEditorEditActive()) {
            return self.host.editorFrameInput(&self.ui, controls.pollEditorInput(surface.pointer), layoutSurface(surface));
        }
        if (self.host.isEditorPlaytestActive()) {
            return .{
                .game_input = .{ .sim_input = self.host.services.bindings.pollSimInput() },
                .playtest_action = controls.pollEditorInput(surface.pointer).playtestAction(),
            };
        }
        return .{
            .game_input = self.host.services.bindings.pollGameInput(
                self.host.services.capturing_action != null,
                player,
            ),
        };
    }

    fn layoutSurface(surface: *const display_raylib.FrameSurface) ui_shell.LayoutSurface {
        return .{
            .width = surface.screenWidthF32(),
            .height = surface.screenHeightF32(),
            .scale = surface.metrics.effective_ui_scale,
        };
    }

    fn reloadShaders(self: *DesktopApp) void {
        const app_log = std.log.scoped(.app);
        for (std.meta.tags(game_render.ShaderId)) |id| {
            const path = storage.AssetStore.shaderKey(id);
            if (self.files.assets().shader(self.gpa, id)) |src_z| {
                defer self.gpa.free(src_z);
                if (game_render.reloadShaderById(&self.pipeline, &self.backend, id, src_z)) {
                    app_log.info("shader_reloaded id={s} path={s}", .{ @tagName(id), path });
                } else |err| {
                    app_log.err("shader_reload_failed id={s} err={s}", .{ @tagName(id), @errorName(err) });
                }
            } else |err| {
                app_log.err("shader_read_failed path={s} err={s}", .{ path, @errorName(err) });
            }
        }
    }

    fn syncDisplayAndFonts(self: *DesktopApp) display_raylib.FrameSurface {
        const applying = self.display_mgr.updateWindow(self.host.services.display, self.host.services.display_apply_requested);
        self.host.services.display_apply_requested = false;
        const surface = self.display_mgr.queryFrameSurface(self.host.services.display);
        if (!applying and self.display_mgr.syncFromWindow(
            &surface,
            &self.host.services.display,
            &self.host.services.display_draft,
            self.host.services.display_confirm != null,
        )) self.host.services.settings_dirty = true;

        // Re-rasterize crisp native-pixel font atlases only when effective UI scale changes.
        if (font_raylib.syncFontSetForScale(self.gpa, &self.backend, self.files.assets(), &self.fonts, surface.metrics.effective_ui_scale) catch false) {
            self.ui.invalidateTextCache();
        }
        return surface;
    }

    fn buildUiFrame(self: *DesktopApp, surface: *const display_raylib.FrameSurface, text: @import("ui/input.zig").TextFrame) void {
        const nav_input: ui_shell.NavInput = switch (self.host.navInputMode()) {
            .none => .{},
            .menu => self.host.services.bindings.pollNavInput(),
            .text_submit => .{ .activate = controls.isEnterPressed() },
        };
        const key_names = self.host.services.bindings.keyNames();

        self.host.buildUi(
            &self.ui,
            layoutSurface(surface),
            controls.pollUiInput(nav_input, surface.pointer, text),
            .{
                .snapshot = self.host.activeSnapshot(),
                .bindings = &key_names,
                .display_metrics = surface.metrics,
                .fullscreen_native = self.display_mgr.fullscreen_native,
                .monitor_resolution = surface.monitorResolution(),
                .available_resolutions = surface.availableResolutions(),
                .fps = display_raylib.currentFps(),
                .ui_time = self.vfx_state.elapsed_time,
            },
        );
    }

    fn flushPersistence(self: *DesktopApp) void {
        const app_log = std.log.scoped(.app);
        if (self.host.services.leaderboard_dirty) {
            self.files.persistence.saveLeaderboard(&self.host.services.leaderboard) catch |err|
                app_log.err("save_failed target=save/leaderboard.txt err={s}", .{@errorName(err)});
            self.host.services.leaderboard_dirty = false;
        }
        if (self.host.services.settings_dirty and self.host.services.display_confirm == null and !self.host.services.display_apply_requested) {
            self.files.persistence.saveSettings(
                self.host.services.display,
                self.host.services.audio,
                &self.host.services.bindings,
            ) catch |err|
                app_log.err("save_failed target=config/settings.txt err={s}", .{@errorName(err)});
            self.host.services.settings_dirty = false;
        }
    }
};

test "GameAudio with RaylibAudioBackend streams shipped OGG music files and falls back to synth when missing" {
    const testing = std.testing;
    const log_raylib = @import("platform/log_raylib.zig");
    const Quiet = struct {
        fn sink(_: []const u8, _: []const u8) void {}
    };
    log_raylib.setTraceLogSink(Quiet.sink);
    defer log_raylib.setTraceLogSink(null);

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

        const snap: gravity_sniper.RenderSnapshot = .{ .phase = .idle };
        audio.update(.{
            .snapshot = &snap,
            .directive = .{ .music_mood = .title },
            .audio_config = .{ .master_volume = 0 },
            .dt = 0.016,
        });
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
