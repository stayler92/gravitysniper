//! Shared platform-agnostic scene host (`AppHost`) and persistent cross-scene
//! services (`AppServices`) driving both `DesktopApp` and `DebugSession` (`--debug-io`).
const std = @import("std");
const app_build_options = @import("app_build_options");
const gravity_sniper = @import("gravity_sniper");
const zscene = @import("zscene");
const content_storage = @import("platform/content_storage.zig");
const controls = @import("platform/controls.zig");
const game_audio = @import("game_audio/root.zig");
const game_render = @import("game_render/root.zig");
const scenes = @import("scenes/root.zig");
const ui_audio = @import("ui/audio.zig");
const ui_contract = @import("ui/contract.zig");
const ui_display = @import("ui/display.zig");
const ui_input = @import("ui/input.zig");
const ui_shell = @import("ui/shell.zig");

pub const AppServices = scenes.AppServices;
pub const AppContext = scenes.AppContext;
pub const FrameInput = scenes.FrameInput;
pub const NavInputMode = scenes.NavInputMode;
pub const UiViewContext = scenes.UiViewContext;
pub const DisplayConfirmState = scenes.DisplayConfirmState;
pub const AppScene = scenes.AppScene;
pub const AppStack = scenes.AppStack;
pub const AppCommandQueue = scenes.AppCommandQueue;
pub const SceneId = scenes.SceneId;

pub const KeyBindings = controls.KeyBindings;
pub const GameAction = controls.GameAction;
pub const AudioConfig = ui_audio.AudioConfig;
pub const DisplayConfig = ui_display.DisplayConfig;
pub const SettingsTab = ui_contract.SettingsTab;

const types = gravity_sniper.types;
const Game = gravity_sniper.Game;

pub const AppHost = struct {
    pub const InitOptions = struct {
        content_store: ?content_storage.Store = null,
        start_in_editor: bool = false,
        bindings: KeyBindings = KeyBindings.defaults(),
        audio: AudioConfig = .{},
        display: DisplayConfig = .{},
    };

    services: AppServices,
    stack: AppStack = .{},
    cmds: AppCommandQueue = .{},
    fallback_snapshot: gravity_sniper.RenderSnapshot = .{},
    last_sim_alpha: f32 = 0.0,

    pub fn init(allocator: std.mem.Allocator, opts: InitOptions) !AppHost {
        var host: AppHost = .{
            .services = AppServices.init(allocator, opts.content_store),
        };
        host.services.bindings = opts.bindings;
        host.services.audio = opts.audio;
        host.services.display = opts.display;
        host.services.display_draft = opts.display;
        errdefer host.deinit();

        var ctx: AppContext = .{ .services = &host.services };
        if (comptime app_build_options.enable_editor) {
            if (opts.start_in_editor) {
                try host.cmds.push(.editor);
            } else {
                try host.cmds.push(.title);
            }
        } else {
            try host.cmds.push(.title);
        }
        try host.stack.applyCommands(&ctx, &host.cmds);
        return host;
    }

    pub fn deinit(self: *AppHost) void {
        var ctx: AppContext = .{ .services = &self.services };
        self.stack.deinit(&ctx);
        self.services.deinit();
    }

    pub fn shouldQuit(self: *const AppHost) bool {
        return self.stack.shouldQuit();
    }

    pub fn topSceneId(self: *const AppHost) ?SceneId {
        return self.stack.topId();
    }

    pub fn isEditorTop(self: *const AppHost) bool {
        return self.stack.topId() == .editor;
    }

    pub fn isEditorEditActive(self: *const AppHost) bool {
        if (comptime !app_build_options.enable_editor) return false;
        const top = self.stack.top() orelse return false;
        return switch (top.*) {
            .editor => |*ed| ed.host.submode == .edit,
            else => false,
        };
    }

    pub fn isEditorPlaytestActive(self: *const AppHost) bool {
        if (comptime !app_build_options.enable_editor) return false;
        const top = self.stack.top() orelse return false;
        return switch (top.*) {
            .editor => |*ed| ed.host.submode == .playtest,
            else => false,
        };
    }

    /// Builds the editor's frame input from one raw poll. Open menus and widget drags claim
    /// their share first, using the last completed layout. Desktop and debug replay both
    /// enter here so neither can bypass that policy.
    pub fn editorFrameInput(
        self: *const AppHost,
        ui: *ui_shell.UiShell,
        raw: ui_input.EditorInput,
        surface: ui_shell.LayoutSurface,
    ) FrameInput {
        if (comptime !app_build_options.enable_editor) return .{};
        const editor_host = switch (self.stack.top().?.*) {
            .editor => |*ed| ed.host,
            else => return .{},
        };
        const routed = ui_shell.screens.editor.routeInput(ui, raw, .{
            .surface = surface,
            .modal_open = editor_host.overlay != .none,
            .canvas_capturing = editor_host.editor.isCapturing(),
            .naming_save = editor_host.files.naming_save,
            .field_error = editor_host.files.field_error,
        });
        return .{
            .editor_input = routed.input,
            .editor_playfield_phys = game_render.resolvePlayfieldSlot(
                ui.playfieldBoxPhysical(),
                @intFromFloat(surface.width),
                @intFromFloat(surface.height),
                surface.scale,
            ),
            .editor_ui_blocked = routed.ui_blocked,
        };
    }

    pub fn isTypingPlayerName(self: *const AppHost) bool {
        const top = self.stack.top() orelse return false;
        return top.isTypingPlayerName();
    }

    pub fn navInputMode(self: *const AppHost) NavInputMode {
        const top = self.stack.top() orelse return .none;
        return top.navInputMode(&self.services);
    }

    /// Replaces the course catalog and immediately syncs the root scene if it is `TitleScene`.
    pub fn replaceCatalog(self: *AppHost, new_catalog: gravity_sniper.CourseCatalog) !void {
        self.services.replaceCatalog(new_catalog);
        try self.syncTitlePreviewIfPresent();
    }

    /// Selects pack `index` and immediately syncs the root `TitleScene` preview if present.
    pub fn selectPack(self: *AppHost, index: usize) !void {
        self.services.selectPack(index);
        try self.syncTitlePreviewIfPresent();
    }

    fn syncTitlePreviewIfPresent(self: *AppHost) !void {
        if (self.activeRootScene()) |root| {
            switch (root.*) {
                .title => |*t| try t.syncPreviewPack(&self.services),
                else => {},
            }
        }
    }

    /// Returns the lowest visible opaque root scene (the world-bearing scene).
    pub fn activeRootScene(self: *AppHost) ?*AppScene {
        if (self.stack.isEmpty()) return null;
        return self.stack.atMut(self.stack.visibleStartIndex());
    }

    pub fn activeRootSceneConst(self: *const AppHost) ?*const AppScene {
        if (self.stack.isEmpty()) return null;
        return self.stack.at(self.stack.visibleStartIndex());
    }

    /// Returns the active headless `Game` if the root scene owns one (`TitleScene` or `GameplayScene`).
    pub fn activeGame(self: *AppHost) ?*Game {
        const root = self.activeRootScene() orelse return null;
        return root.activeGame();
    }

    pub fn activeGameConst(self: *const AppHost) ?*const Game {
        const root = self.activeRootSceneConst() orelse return null;
        return root.activeGameConst();
    }

    pub fn activeSnapshot(self: *const AppHost) *const gravity_sniper.RenderSnapshot {
        const root = self.activeRootSceneConst() orelse return &self.fallback_snapshot;
        return root.activeSnapshot() orelse &self.fallback_snapshot;
    }

    pub fn activeEditorView(self: *const AppHost) ?ui_contract.EditorView {
        const root = self.activeRootSceneConst() orelse return null;
        return root.buildEditorView();
    }

    pub fn activeEditorOverlay(self: *const AppHost) ?game_render.EditorRenderOverlay {
        const root = self.activeRootSceneConst() orelse return null;
        return root.buildRenderOverlay();
    }

    pub fn resolveAudioDirective(self: *const AppHost) game_audio.AudioSceneDirective {
        return scenes.resolveAudioDirective(&self.stack);
    }

    /// Advances display confirmation countdown, steps the active scene stack (including
    /// `backgroundUpdate` for suspended scenes), and applies any queued transitions.
    pub fn stepFrame(self: *AppHost, input: FrameInput, dt: f32) !void {
        _ = self.services.tickDisplayConfirm(dt);
        var ctx: AppContext = .{
            .services = &self.services,
            .input = input,
            .last_sim_alpha = self.last_sim_alpha,
        };
        try self.stack.update(&ctx, &self.cmds, dt);
        self.last_sim_alpha = ctx.last_sim_alpha;
        try self.stack.applyCommands(&ctx, &self.cmds);
    }

    /// Steps exactly one deterministic simulation tick when `GameplayScene` is the active
    /// top scene (used by `--debug-io`'s `step` and `step_until`).
    pub fn stepGameplayTick(self: *AppHost, sim_input: gravity_sniper.components.SimInput) !bool {
        const top = self.stack.topMut() orelse return false;
        switch (top.*) {
            .gameplay => |*gp| {
                gp.game.setInput(sim_input);
                _ = try gp.game.stepTick();
                self.last_sim_alpha = 0.0;
                return true;
            },
            else => return false,
        }
    }

    /// Jumps directly into a `GameplayScene` on the requested hole/mode (used by `--debug-io` `load_stage`).
    pub fn jumpToStage(
        self: *AppHost,
        hole_index: u32,
        mode: types.PlayMode,
        gravity: ?types.GravityParams,
        phase: ?types.RunPhase,
    ) !void {
        var ctx: AppContext = .{ .services = &self.services };
        if (mode == .course and hole_index == 1) {
            try self.cmds.reset(.{ .gameplay = .course });
        } else {
            try self.cmds.reset(.{ .gameplay = .{ .practice = hole_index } });
        }
        try self.stack.applyCommands(&ctx, &self.cmds);

        const game = self.activeGame() orelse return error.NoActiveGame;
        if (mode == .course and hole_index != 1) {
            game.world.stores.run.getMut().play_mode = .course;
        }
        if (gravity) |g| game.setGravityParams(g);
        if (phase) |p| game.world.stores.run.getMut().phase = p;
        try game.refreshSnapshot(0.0);
    }

    /// Builds a layered Clay UI frame across all visible scenes bottom-to-top,
    /// suppressing pointer/focus interaction for underlying layers (`!is_top`) and
    /// finishing with optional global floating tool windows.
    pub fn buildUi(
        self: *const AppHost,
        ui: *ui_shell.UiShell,
        surface: ui_shell.LayoutSurface,
        input: ui_shell.UiInput,
        view_ctx_in: UiViewContext,
    ) void {
        var view_ctx = view_ctx_in;
        view_ctx.snapshot = self.activeSnapshot();
        view_ctx.editor = self.activeEditorView();
        if (self.stack.top()) |top| {
            view_ctx.hint_mode = top.hintMode();
        }
        const focus_key: u32 = if (self.stack.top()) |top| top.focusKey() else 0;
        const view = self.services.buildUiView(view_ctx);

        const LayerCtx = struct {
            stack: *const AppStack,
            view: ui_contract.UiView,
        };
        ui.runFrame(
            surface,
            input,
            focus_key,
            view.floatingView(),
            LayerCtx{ .stack = &self.stack, .view = view },
            struct {
                fn buildLayers(u: *ui_shell.UiShell, c: LayerCtx) void {
                    const visible = c.stack.visibleSlice();
                    for (visible, 0..) |*scene, i| {
                        const is_top = (i + 1 == visible.len);
                        u.setPointerSuppressed(!is_top);
                        scene.buildUi(u, c.view, is_top);
                    }
                    u.setPointerSuppressed(false);
                }
            }.buildLayers,
        );
    }

    /// Dispatches typed `UiEvent`s and `EditorEvent`s against the active scene stack
    /// and shared `AppServices`, applying queued scene transitions cleanly.
    pub fn dispatchEvents(
        self: *AppHost,
        ui_events: []const ui_contract.UiEvent,
        editor_events: []const ui_contract.EditorEvent,
    ) !void {
        var ctx: AppContext = .{ .services = &self.services };

        for (ui_events) |ev| {
            if (ev == .quit_game) {
                if (comptime app_build_options.enable_editor) {
                    if (self.isEditorTop()) {
                        try self.stack.topMut().?.editor.host.handleEvent(.quit_editor);
                        continue;
                    }
                }
                try self.cmds.quit();
            } else {
                var handled = false;
                if (self.stack.topMut()) |top| {
                    handled = try top.handleUiEvent(&ctx, &self.cmds, ev);
                }
                if (!handled) {
                    if (self.services.handleGlobalUiEvent(ev)) {
                        if (ev == .step_pack or ev == .select_pack) {
                            try self.syncTitlePreviewIfPresent();
                        }
                    } else if (ev == .set_gravity_params) {
                        if (self.activeGame()) |g| {
                            g.setGravityParams(ev.set_gravity_params);
                            try g.refreshSnapshot(0.0);
                        }
                    }
                }
            }
            try self.stack.applyCommands(&ctx, &self.cmds);
        }

        if (comptime app_build_options.enable_editor) {
            if (self.activeRootScene()) |root| {
                switch (root.*) {
                    .editor => |*ed| {
                        if (editor_events.len > 0 or ed.host.exit_requested) {
                            try ed.handleEditorEvents(&ctx, &self.cmds, editor_events);
                            try self.stack.applyCommands(&ctx, &self.cmds);
                        }
                    },
                    else => {},
                }
            }
        }
    }
};

// ====================================================================
// TESTS
// ====================================================================

const testing = std.testing;

test "AppHost manages full scene stack transitions, pack switching, and quit handling" {
    const fixtures = gravity_sniper.test_fixtures;
    var host = try AppHost.init(testing.allocator, .{});
    defer host.deinit();

    var cat: gravity_sniper.CourseCatalog = .empty;
    try cat.addPack(testing.allocator, try fixtures.createTestPack(testing.allocator));
    try cat.addPack(testing.allocator, try fixtures.createMiniPack(testing.allocator, "mini_3", "Mini 3", 2));
    try host.replaceCatalog(cat);

    try testing.expectEqual(@as(?SceneId, .title), host.topSceneId());
    try testing.expectEqual(NavInputMode.menu, host.navInputMode());

    // Toggle perf + jump directly into Practice Hole 5
    try host.dispatchEvents(&.{ .toggle_perf, .{ .start_practice = 5 } }, &.{});
    try testing.expect(host.services.show_perf);
    try testing.expectEqual(@as(?SceneId, .gameplay), host.topSceneId());
    try testing.expectEqual(types.PlayMode.practice, host.activeGameConst().?.runState().play_mode);
    try testing.expectEqual(@as(u32, 5), host.activeGameConst().?.runState().hole_index);
    try testing.expectEqual(types.RunPhase.playing, host.activeSnapshot().phase);
    try testing.expectEqual(NavInputMode.none, host.navInputMode());

    // Pause -> Choose Hole -> Escape returns to Pause -> Settings -> Escape returns to Pause -> Resume
    try host.stepFrame(.{ .game_input = .{ .pause_pressed = true } }, types.FIXED_DT);
    try testing.expectEqual(@as(?SceneId, .pause), host.topSceneId());
    try testing.expectEqual(NavInputMode.menu, host.navInputMode());

    try host.dispatchEvents(&.{.open_practice_select}, &.{});
    try testing.expectEqual(@as(?SceneId, .practice_select), host.topSceneId());
    try host.stepFrame(.{ .game_input = .{ .pause_pressed = true } }, types.FIXED_DT);
    try testing.expectEqual(@as(?SceneId, .pause), host.topSceneId());

    try host.dispatchEvents(&.{.open_settings}, &.{});
    try testing.expectEqual(@as(?SceneId, .settings), host.topSceneId());
    try testing.expectEqual(@as(usize, 3), host.stack.depth());
    try host.stepFrame(.{ .game_input = .{ .pause_pressed = true } }, types.FIXED_DT);
    try testing.expectEqual(@as(?SceneId, .pause), host.topSceneId());
    try host.stepFrame(.{ .game_input = .{ .pause_pressed = true } }, types.FIXED_DT);
    try testing.expectEqual(@as(?SceneId, .gameplay), host.topSceneId());

    // Return to Title, step pack to mini_3, start Course -> 3-hole course launched.
    try host.dispatchEvents(&.{ .return_to_title, .{ .step_pack = 1 }, .start_course }, &.{});
    try testing.expectEqual(@as(usize, 1), host.services.selected_pack_index);
    try testing.expectEqual(@as(?SceneId, .gameplay), host.topSceneId());
    try testing.expectEqual(types.PlayMode.course, host.activeSnapshot().play_mode);
    try testing.expectEqual(@as(u32, 3), host.activeSnapshot().hole_count);

    // Quit sets stack.shouldQuit() cleanly.
    try testing.expect(!host.shouldQuit());
    try host.dispatchEvents(&.{.quit_game}, &.{});
    try testing.expect(host.shouldQuit());
}

test "AppHost handles display_confirm countdown, revert, keep, audio config, and key capture" {
    var host = try AppHost.init(testing.allocator, .{});
    defer host.deinit();

    // Open Settings -> immediate UI/render/audio updates mark settings_dirty without confirm modal.
    try host.dispatchEvents(&.{
        .open_settings,
        .{ .set_ui_scale = .p150 },
        .{ .set_render_scale = .p150 },
        .{ .select_settings_tab = .audio },
        .{ .set_audio_volume = .{ .channel = .master, .percent = 60 } },
        .{ .toggle_audio_mute = .sfx },
    }, &.{});
    try testing.expectEqual(@as(?SceneId, .settings), host.topSceneId());
    try testing.expectEqual(ui_display.UiScalePreset.p150, host.services.display.ui_scale);
    try testing.expectEqual(ui_display.RenderScale.p150, host.services.display.render_scale);
    try testing.expectEqual(@as(u8, 60), host.services.audio.master_volume);
    try testing.expect(host.services.audio.sfx_muted);
    try testing.expect(host.services.display_confirm == null);
    try testing.expect(host.services.settings_dirty);
    host.services.settings_dirty = false;

    // Stage Fullscreen + 1920x1080 -> Apply -> Escape reverts display first, second Escape closes Settings.
    try host.dispatchEvents(&.{
        .{ .set_draft_window_mode = .fullscreen },
        .{ .set_draft_resolution = .{ .width = 1920, .height = 1080 } },
        .apply_display_mode,
    }, &.{});
    try testing.expect(host.services.display_confirm != null);
    try testing.expect(host.services.display_apply_requested);
    host.services.display_apply_requested = false;

    try host.stepFrame(.{ .game_input = .{ .pause_pressed = true } }, types.FIXED_DT);
    try testing.expect(host.services.display_confirm == null);
    try testing.expectEqual(@as(?SceneId, .settings), host.topSceneId());
    try testing.expectEqual(ui_display.WindowMode.windowed, host.services.display.window_mode);

    // Stage Borderless -> Apply -> 10s timeout auto-reverts inside stepFrame.
    try host.dispatchEvents(&.{
        .{ .set_draft_window_mode = .borderless },
        .apply_display_mode,
    }, &.{});
    try host.stepFrame(.{}, 5.0);
    try testing.expect(host.services.display_confirm != null);
    try host.stepFrame(.{}, 5.5);
    try testing.expect(host.services.display_confirm == null);
    try testing.expectEqual(ui_display.WindowMode.windowed, host.services.display.window_mode);

    // Key capture suppresses menu nav and cancels on `.cancel` without closing Settings.
    try host.dispatchEvents(&.{.{ .begin_rebind = .fire }}, &.{});
    try testing.expectEqual(NavInputMode.none, host.navInputMode());
    try host.stepFrame(.{ .game_input = .{ .capture = .cancel, .pause_pressed = true } }, types.FIXED_DT);
    try testing.expect(host.services.capturing_action == null);
    try testing.expectEqual(@as(?SceneId, .settings), host.topSceneId());

    // Stage 1600x900 -> Apply -> Keep commits & marks settings_dirty, then Close pops to Title.
    try host.dispatchEvents(&.{
        .{ .set_draft_resolution = .{ .width = 1600, .height = 900 } },
        .apply_display_mode,
        .confirm_display_mode,
        .close_settings,
    }, &.{});
    try testing.expectEqual(@as(?SceneId, .title), host.topSceneId());
    try testing.expect(host.services.settings_dirty);
    try testing.expectEqual(@as(u32, 1600), host.services.display.window_resolution.width);
    try testing.expectEqual(@as(u32, 900), host.services.display.window_resolution.height);
}

test "End-to-end Cosmic Golf via AppHost: 10-hole Course submission, Practice exclusion, and layered pipeline rendering" {
    const zrend = @import("zrend");
    const ui_fonts = @import("ui/fonts.zig");

    const allocator = testing.allocator;

    var nb = zrend.NullBackend.init(allocator);
    defer nb.deinit();

    var proc_atlas = try game_render.ProceduralAtlas.init(allocator);
    defer proc_atlas.deinit(allocator);

    const font_tex = try nb.createTexture(.{ .width = 64, .height = 64, .pixels = &.{} });
    defer nb.destroyTexture(font_tex);

    var font_set = try ui_fonts.FontSet.initMonospace(allocator, font_tex, 1.0);
    defer font_set.deinit(allocator, null);
    ui_fonts.setActiveFonts(&font_set);
    defer ui_fonts.setActiveFonts(null);

    var pipe = try game_render.initGamePipeline(zrend.NullBackend, allocator, &nb, &proc_atlas, 1280, 800, game_render.headlessShaders());
    defer pipe.deinit(&nb);

    var ui = try ui_shell.UiShell.init(allocator, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    var host = try AppHost.init(allocator, .{});
    defer host.deinit();
    var cat: gravity_sniper.CourseCatalog = .empty;
    try cat.addPack(allocator, try gravity_sniper.test_fixtures.createTestPack(allocator));
    try host.replaceCatalog(cat);

    const active_pack = host.services.activePack().?;
    const total_holes = active_pack.holeCount();
    var vfx_state = game_render.VfxState.init();
    const kb = ui_contract.ActionKeyNames.defaults();
    var res_buf: [ui_display.STANDARD_RESOLUTIONS.len]ui_display.Resolution = undefined;
    const avail = ui_display.filterResolutionsForMonitor(1280, 800, &res_buf);

    // 1. Complete a full 10-hole Course run and submit to leaderboards.
    try host.dispatchEvents(&.{.start_course}, &.{});
    var h: u32 = 1;
    while (h <= total_holes) : (h += 1) {
        const game = host.activeGame().?;
        try testing.expectEqual(h, game.runState().hole_index);
        const orig_hole = active_pack.holeByIndex(h).?;
        var simple_hole: types.HoleSpec = .{
            .hole_index = h,
            .name = orig_hole.name,
            .par = orig_hole.par,
            .tee_y = 360.0,
            .target_count = 1,
        };
        simple_hole.targets[0] = .{ .radius = 30.0, .motion = .{ .static = .{ .x = 800.0, .y = 360.0 } } };
        try game.loadHoleSpec(simple_hole);

        try host.stepFrame(.{ .game_input = .{ .sim_input = .{ .fire = true } } }, types.FIXED_DT);
        for (0..180) |_| {
            try host.stepFrame(.{}, types.FIXED_DT);
            if (host.activeSnapshot().phase != .playing) break;
        }
        if (h < total_holes) {
            try testing.expectEqual(types.RunPhase.hole_clear, host.activeSnapshot().phase);
            try host.dispatchEvents(&.{.continue_summary}, &.{});
        } else {
            try testing.expectEqual(types.RunPhase.course_complete, host.activeSnapshot().phase);
        }
    }

    try host.dispatchEvents(&.{.submit_course_score}, &.{});
    try testing.expect(host.activeSnapshot().score_submitted);
    const pboard = host.services.leaderboard.findPack(active_pack.idSlice()).?;
    try testing.expectEqual(@as(usize, 1), pboard.course_board.count);
    try testing.expectEqual(total_holes, pboard.course_board.slice()[0].strokes);
    for (0..total_holes) |idx| {
        try testing.expectEqual(@as(usize, 1), pboard.stage_boards[idx].count);
        try testing.expectEqual(@as(u32, 1), pboard.stage_boards[idx].slice()[0].strokes);
    }

    // 2. Practice Mode NEVER mutates leaderboards.
    try host.dispatchEvents(&.{.{ .start_practice = 5 }}, &.{});
    try testing.expectEqual(types.PlayMode.practice, host.activeSnapshot().play_mode);
    try host.dispatchEvents(&.{ .replay_hole, .submit_course_score }, &.{});
    try testing.expectEqual(@as(usize, 1), pboard.course_board.count);

    // 3. Render Title, PracticeSelect, Leaderboard, Gameplay, Pause, and Settings stacks through full pipeline.
    const setups = [_][]const ui_contract.UiEvent{
        &.{.return_to_title},
        &.{.open_practice_select},
        &.{ .return_to_title, .open_leaderboard },
        &.{ .return_to_title, .start_course },
        &.{.toggle_pause},
        &.{.open_settings},
    };
    for (setups) |evs| {
        try host.dispatchEvents(evs, &.{});
        vfx_state.update(host.activeSnapshot(), types.FIXED_DT);
        host.buildUi(&ui, .{ .width = 1280, .height = 800 }, .{}, .{
            .snapshot = host.activeSnapshot(),
            .bindings = &kb,
            .display_metrics = ui_display.resolveDisplayMetrics(1280, 800, 1.0, host.services.display),
            .monitor_resolution = .{ .width = 1280, .height = 800 },
            .available_resolutions = avail,
            .ui_time = vfx_state.elapsed_time,
        });
        try testing.expectEqual(@as(usize, 0), ui.errorCount());

        try game_render.renderGameFrame(&pipe, &nb, .{
            .surface_width = 1280,
            .surface_height = 800,
            .ui_scale = 1.0,
            .render_scale = host.services.display.render_scale,
            .playfield_box_physical = ui.playfieldBoxPhysical(),
            .snapshot = host.activeSnapshot(),
            .clay_commands = ui.renderCommands(),
            .fonts = &font_set,
            .vfx = &vfx_state,
        });
        try testing.expectEqual(@as(u32, 0), nb.unbalanced_scissor_passes);
        try testing.expectEqual(@as(u32, 0), nb.invalid_handle_uses);
    }
}

test {
    _ = scenes;
}

test "editor scene forwards file events and reloads only published levels on exit" {
    if (comptime !app_build_options.enable_editor) return;
    const z = @import("zstorage");
    const a = testing.allocator;
    var mem = z.MemoryBackend.init(a);
    defer mem.deinit();
    const store: content_storage.Store = .{ .allocator = a, .io = testing.io, .backend = z.backend(&mem) };
    var level = try gravity_sniper.level_adapter.createStarterLevel(a);
    defer level.deinit(a);
    try level.setId(a, "listed");
    try store.saveLevelJson("nested/a.level.json", &level, .{});
    try store.backend.writeAtomic(testing.io, a, content_storage.CAMPAIGN,
        \\{"schema_version":1,"chapters":[{"id":"one","name":"One","levels":["nested/a.level.json"]}]}
    );
    var host = try AppHost.init(a, .{ .content_store = store });
    defer host.deinit();
    try host.replaceCatalog(try store.loadCatalog());
    try testing.expectEqual(3, host.services.activePack().?.totalPar());
    try host.dispatchEvents(&.{.open_editor}, &.{});
    try host.dispatchEvents(&.{}, &.{ .{ .file = .{ .action = .open, .generation = host.activeEditorView().?.generation, .path = "nested/a.level.json" } }, .{ .set_par = 6 }, .save_level });
    try testing.expectEqual(3, host.services.activePack().?.totalPar());
    try host.dispatchEvents(&.{}, &.{ .{ .file = .{ .action = .new_level, .generation = host.activeEditorView().?.generation, .value = "new" } }, .exit_editor });
    try testing.expectEqual(SceneId.title, host.topSceneId().?);
    try testing.expectEqual(1, host.services.activePack().?.holeCount());
    try testing.expectEqual(6, host.services.activePack().?.totalPar());
    try testing.expectEqual(6, host.activeSnapshot().hole_par);
}
