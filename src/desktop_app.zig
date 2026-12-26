//! Interactive desktop application shell (`DesktopApp`) bridging the Raylib platform
//! backends, `game_render` pipeline, `game_audio`, Clay `UiShell`, headless `Game`
//! simulation, and optional Level Editor host.
const std = @import("std");
const app_build_options = @import("app_build_options");
const gravity_sniper = @import("gravity_sniper");

const app_shell = @import("app_shell.zig");
const audio_raylib = @import("platform/audio_raylib.zig");
const content_storage = @import("platform/content_storage.zig");
const controls = @import("platform/controls.zig");
const display_raylib = @import("platform/display_raylib.zig");
const font_raylib = @import("platform/font_raylib.zig");
const render_raylib = @import("platform/render_raylib.zig");
const storage = @import("platform/storage.zig");
const game_audio = @import("game_audio/root.zig");
const game_render = @import("game_render/root.zig");
const ui_fonts = @import("ui/fonts.zig");
const ui_shell = @import("ui/shell.zig");

const Game = gravity_sniper.Game;
const AppState = app_shell.AppState;
const UiShell = ui_shell.UiShell;
const RaylibBackend = render_raylib.RaylibBackend;
const DesktopPipeline = game_render.GamePipeline(RaylibBackend);
const DesktopAudio = game_audio.GameAudio(audio_raylib.RaylibAudioBackend);

pub const InitOptions = struct {
    storage_options: storage.Options = .{},
    start_in_editor: bool = false,
};

/// Encapsulates lazy `EditorHost` lifecycle and comptime `-Denable_editor` gating so
/// `DesktopApp` has a single linear frame loop without scattered comptime branches.
const EditorSlot = if (!app_build_options.enable_editor) struct {
    pub fn deinit(_: *@This()) void {}

    pub fn isActive(_: *const @This(), _: *const AppState) bool {
        return false;
    }

    pub fn step(
        _: *@This(),
        _: content_storage.Store,
        _: *const UiShell,
        _: *const display_raylib.FrameSurface,
        _: *const controls.KeyBindings,
        _: f32,
    ) !*const gravity_sniper.RenderSnapshot {
        unreachable;
    }

    pub fn buildUiView(_: *const @This()) ?ui_shell.EditorView {
        return null;
    }

    pub fn handleEvents(_: *@This(), _: []const ui_shell.EditorEvent) !void {}

    pub fn consumeExit(_: *@This()) !?bool {
        return null;
    }

    pub fn activeSnapshot(_: *const @This()) *const gravity_sniper.RenderSnapshot {
        unreachable;
    }

    pub fn buildRenderOverlay(_: *const @This()) ?game_render.EditorRenderOverlay {
        return null;
    }
} else struct {
    const editor_host_mod = @import("editor/host.zig");

    host: ?editor_host_mod.EditorHost = null,

    pub fn deinit(self: *@This()) void {
        if (self.host) |*eh| {
            eh.deinit();
            self.host = null;
        }
    }

    pub fn isActive(_: *const @This(), app: *const AppState) bool {
        return app.mode == .editor;
    }

    pub fn step(
        self: *@This(),
        store: content_storage.Store,
        ui: *const UiShell,
        surface: *const display_raylib.FrameSurface,
        bindings: *const controls.KeyBindings,
        frame_dt: f32,
    ) !*const gravity_sniper.RenderSnapshot {
        if (self.host == null) {
            self.host = try editor_host_mod.EditorHost.init(store);
        }
        const eh = &self.host.?;
        if (eh.submode == .edit) {
            const ed_in = controls.pollEditorInput(surface.pointer);
            const pf_phys = game_render.resolvePlayfieldSlot(
                ui.playfieldBoxPhysical(),
                surface.width,
                surface.height,
                surface.metrics.effective_ui_scale,
            );
            const ui_blocked = ui.wantsPointer(ed_in.mouse_pos);
            try eh.updateEditRect(ed_in, pf_phys, ui_blocked, frame_dt);
        } else {
            const sim_in = bindings.pollSimInput();
            try eh.updatePlaytest(sim_in, controls.isPlaytestTogglePressed(), frame_dt);
        }
        return eh.activeSnapshot();
    }

    pub fn buildUiView(self: *const @This()) ?ui_shell.EditorView {
        return if (self.host) |*eh| eh.buildUiView() else null;
    }

    pub fn handleEvents(self: *@This(), events: []const ui_shell.EditorEvent) !void {
        if (self.host) |*eh| try eh.handleEvents(events);
    }

    pub fn consumeExit(self: *@This()) !?bool {
        return if (self.host) |*eh| try eh.consumeExit() else null;
    }

    pub fn activeSnapshot(self: *const @This()) *const gravity_sniper.RenderSnapshot {
        return self.host.?.activeSnapshot();
    }

    pub fn buildRenderOverlay(self: *const @This()) ?game_render.EditorRenderOverlay {
        return if (self.host) |*eh| eh.buildRenderOverlay() else null;
    }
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
    app: AppState,
    game: Game,
    editor: EditorSlot = .{},
    vfx_state: game_render.VfxState,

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

        self.app = .{
            .mode = if (comptime app_build_options.enable_editor)
                (if (opts.start_in_editor) .editor else .game)
            else
                .game,
            .bindings = loaded_settings.bindings,
            .audio = loaded_settings.audio,
            .display = loaded_settings.display,
            .display_draft = loaded_settings.display,
        };
        errdefer self.app.deinit(gpa);
        self.app.leaderboard = self.files.persistence.loadLeaderboard();

        self.game = try Game.init(gpa, .{});
        errdefer self.game.deinit();

        try self.app.replaceCatalog(
            gpa,
            try self.files.content().loadCatalog(),
            &self.game,
        );

        self.editor = .{};
        self.vfx_state = game_render.VfxState.init();
        return self;
    }

    pub fn destroy(self: *DesktopApp) void {
        const gpa = self.gpa;
        self.editor.deinit();
        self.files.destroy();
        self.game.deinit();
        self.app.deinit(gpa);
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
        while (!display_raylib.shouldClose() and !self.game.shouldQuit()) {
            try self.stepFrame();
        }
    }

    fn stepFrame(self: *DesktopApp) !void {
        const raw_frame_dt = display_raylib.frameTime();
        const frame_dt: f32 = @min(raw_frame_dt, 0.25);

        // 0. Tick 10-second display revert countdown and handle global/gameplay input.
        _ = self.app.tickDisplayConfirm(frame_dt);
        self.handleShortcutsAndInput();

        // 1. Apply pending display config, query surface/monitor metrics, and re-rasterize fonts on DPI/scale change.
        const surface = self.syncDisplayAndFonts();

        // 2. Step active simulation (Game or Level Editor) and VFX.
        const t_sim_start = display_raylib.wallTime();
        const sim_step = try self.stepSimulation(&surface, frame_dt);
        var active_snapshot = sim_step.snapshot;

        const t_vfx_start = display_raylib.wallTime();
        self.vfx_state.update(active_snapshot, frame_dt);
        const t_vfx_end = display_raylib.wallTime();

        // 3. Build Clay UI, dispatch intents across both modes, persist dirty state, and update audio.
        const t_ui_start = display_raylib.wallTime();
        self.buildUiFrame(&surface, active_snapshot, sim_step.in_editor);
        const dispatch = try self.dispatchUiAndAudio(active_snapshot, sim_step.in_editor, sim_step.alpha, frame_dt);
        active_snapshot = dispatch.snapshot;
        const t_ui_end = display_raylib.wallTime();

        // 4. Resize offscreen render targets and execute the zrend pipeline.
        try game_render.renderGameFrame(&self.pipeline, &self.backend, .{
            .surface_width = surface.width,
            .surface_height = surface.height,
            .ui_scale = surface.metrics.effective_ui_scale,
            .render_scale = self.app.display.render_scale,
            .playfield_box_physical = self.ui.playfieldBoxPhysical(),
            .snapshot = active_snapshot,
            .clay_commands = self.ui.renderCommands(),
            .fonts = &self.fonts,
            .vfx = &self.vfx_state,
            .editor_overlay = if (dispatch.overlay) |*ov| ov else null,
        });

        // 5. Record per-frame timing & CPU phase breakdown for the F3 performance window.
        if (raw_frame_dt > 0.0) {
            self.app.perf_metrics.record(.{
                .frame_ms = raw_frame_dt * 1000.0,
                .sim_ms = @floatCast(@max(0.0, (t_vfx_start - t_sim_start) * 1000.0)),
                .vfx_ms = @floatCast(@max(0.0, (t_vfx_end - t_vfx_start) * 1000.0)),
                .ui_ms = @floatCast(@max(0.0, (t_ui_end - t_ui_start) * 1000.0)),
                .render_ms = self.backend.last_render_ms,
            });
        }
    }

    fn handleShortcutsAndInput(self: *DesktopApp) void {
        if (self.app.capturing_action == null) {
            const shortcuts = controls.pollGlobalShortcuts();
            if (self.app.display_confirm == null and shortcuts.toggle_fullscreen) {
                self.app.display_apply_requested = true;
                self.display_mgr.toggleFullscreenShortcut(&self.app.display, &self.app.display_draft);
                self.app.settings_dirty = true;
            }
            if (shortcuts.toggle_perf) {
                self.app.show_perf = !self.app.show_perf;
            }
            if (comptime app_build_options.enable_debug_io) {
                if (shortcuts.reload_shaders) {
                    self.reloadShaders();
                }
            }
        }
        if (self.app.mode == .game) {
            const input = self.app.bindings.pollGameInput(
                self.app.capturing_action != null,
                app_shell.isTypingPlayerName(&self.game),
            );
            app_shell.handleGameInput(&self.app, &self.game, input);
        }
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
        const applying = self.display_mgr.updateWindow(self.app.display, self.app.display_apply_requested);
        self.app.display_apply_requested = false;
        const surface = self.display_mgr.queryFrameSurface(self.app.display);
        if (!applying and self.display_mgr.syncFromWindow(
            &surface,
            &self.app.display,
            &self.app.display_draft,
            self.app.display_confirm != null,
        )) self.app.settings_dirty = true;

        // Re-rasterize crisp native-pixel font atlases only when effective UI scale changes.
        if (font_raylib.syncFontSetForScale(self.gpa, &self.backend, self.files.assets(), &self.fonts, surface.metrics.effective_ui_scale) catch false) {
            self.ui.invalidateTextCache();
        }
        return surface;
    }

    const SimStepResult = struct {
        snapshot: *const gravity_sniper.RenderSnapshot,
        alpha: f32 = 0.0,
        in_editor: bool = false,
    };

    fn stepSimulation(
        self: *DesktopApp,
        surface: *const display_raylib.FrameSurface,
        frame_dt: f32,
    ) !SimStepResult {
        if (self.editor.isActive(&self.app)) {
            const snap = try self.editor.step(self.files.content(), &self.ui, surface, &self.app.bindings, frame_dt);
            return .{ .snapshot = snap, .in_editor = true };
        }
        const frame_report = try self.game.stepFrame(frame_dt);
        return .{
            .snapshot = self.game.renderSnapshot(),
            .alpha = frame_report.alpha,
            .in_editor = false,
        };
    }

    fn buildUiFrame(
        self: *DesktopApp,
        surface: *const display_raylib.FrameSurface,
        snapshot: *const gravity_sniper.RenderSnapshot,
        in_editor: bool,
    ) void {
        const nav_input: ui_shell.NavInput = switch (app_shell.navInputMode(&self.app, &self.game)) {
            .none => .{},
            .menu => self.app.bindings.pollNavInput(),
            .text_submit => .{ .activate = controls.isEnterPressed() },
        };
        const key_names = self.app.bindings.keyNames();
        const editor_view = if (in_editor) self.editor.buildUiView() else null;

        self.ui.buildFrame(
            .{
                .width = surface.screenWidthF32(),
                .height = surface.screenHeightF32(),
                .scale = surface.metrics.effective_ui_scale,
            },
            controls.pollUiInput(nav_input, surface.pointer),
            self.app.buildUiView(.{
                .snapshot = snapshot,
                .bindings = &key_names,
                .display_metrics = surface.metrics,
                .fullscreen_native = self.display_mgr.fullscreen_native,
                .monitor_resolution = surface.monitorResolution(),
                .available_resolutions = surface.availableResolutions(),
                .fps = display_raylib.currentFps(),
                .ui_time = self.vfx_state.elapsed_time,
                .editor = editor_view,
            }),
        );
    }

    const DispatchResult = struct {
        snapshot: *const gravity_sniper.RenderSnapshot,
        overlay: ?game_render.EditorRenderOverlay = null,
    };

    fn dispatchUiAndAudio(
        self: *DesktopApp,
        initial_snapshot: *const gravity_sniper.RenderSnapshot,
        in_editor: bool,
        frame_alpha: f32,
        frame_dt: f32,
    ) !DispatchResult {
        // `ui.eventsSlice()` runs unconditionally so global floating tool windows
        // (e.g. F3 Performance close button) remain interactive in Editor mode as well.
        try app_shell.handleUiEvents(self.gpa, &self.app, &self.game, self.ui.eventsSlice());

        var active_snapshot = initial_snapshot;
        var overlay: ?game_render.EditorRenderOverlay = null;

        if (in_editor) {
            try self.editor.handleEvents(self.ui.editorEventsSlice());
            if (try self.editor.consumeExit()) |reload_catalog| {
                if (reload_catalog) {
                    try self.app.replaceCatalog(
                        self.gpa,
                        try self.files.content().loadCatalog(),
                        &self.game,
                    );
                }
                self.app.mode = .game;
                self.game.returnToTitle();
                active_snapshot = self.game.renderSnapshot();
            } else {
                active_snapshot = self.editor.activeSnapshot();
                overlay = self.editor.buildRenderOverlay();
            }
        } else if (self.ui.eventsSlice().len > 0) {
            try self.game.refreshSnapshot(frame_alpha);
            active_snapshot = self.game.renderSnapshot();
            self.vfx_state.update(active_snapshot, 0.0);
        }

        self.flushPersistence();

        self.audio.update(.{
            .snapshot = active_snapshot,
            .audio_config = self.app.audio,
            .ui_events = self.ui.eventsSlice(),
            .ui_feedback = self.ui.feedback(),
            .dt = frame_dt,
        });

        return .{ .snapshot = active_snapshot, .overlay = overlay };
    }

    fn flushPersistence(self: *DesktopApp) void {
        const app_log = std.log.scoped(.app);
        if (self.app.leaderboard_dirty) {
            self.files.persistence.saveLeaderboard(&self.app.leaderboard) catch |err|
                app_log.err("save_failed target=save/leaderboard.txt err={s}", .{@errorName(err)});
            self.app.leaderboard_dirty = false;
        }
        if (self.app.settings_dirty and self.app.display_confirm == null and !self.app.display_apply_requested) {
            self.files.persistence.saveSettings(self.app.display, self.app.audio, &self.app.bindings) catch |err|
                app_log.err("save_failed target=config/settings.txt err={s}", .{@errorName(err)});
            self.app.settings_dirty = false;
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
