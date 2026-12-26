//! Shared application shell state (`AppState`) and unified `UiEvent` / gameplay
//! input dispatch shared across interactive desktop play and `--debug-io`.
const std = @import("std");
const app_build_options = @import("app_build_options");
const gravity_sniper = @import("gravity_sniper");
const controls = @import("platform/controls.zig");
const ui_audio = @import("ui/audio.zig");
const ui_contract = @import("ui/contract.zig");
const ui_display = @import("ui/display.zig");
const ui_perf = @import("ui/perf.zig");

pub const AppMode = enum {
    game,
    editor,
};

const Game = gravity_sniper.Game;
const leaderboard_mod = gravity_sniper.leaderboard;
pub const KeyBindings = controls.KeyBindings;
pub const GameAction = controls.GameAction;
pub const AudioConfig = ui_audio.AudioConfig;
pub const DisplayConfig = ui_display.DisplayConfig;
pub const SettingsTab = ui_contract.SettingsTab;

/// Per-frame external context combined with `AppState` to construct a `ui_contract.UiView`.
/// Shared by interactive play (`desktop_app.zig`) and `--debug-io` so UI state cannot drift.
pub const UiViewContext = struct {
    snapshot: *const gravity_sniper.RenderSnapshot,
    bindings: *const ui_contract.ActionKeyNames,
    display_metrics: ui_display.DisplayMetrics,
    fullscreen_native: bool = false,
    monitor_resolution: ui_display.Resolution,
    available_resolutions: []const ui_display.Resolution,
    fps: i32 = 60,
    ui_time: f32 = 0.0,
    allow_gravity_window: bool = false,
    editor: ?ui_contract.EditorView = null,
};

pub const DisplayConfirmState = struct {
    previous_mode: ui_display.WindowMode,
    previous_resolution: ui_display.Resolution,
    remaining_sec: f32 = ui_display.CONFIRM_REVERT_SECONDS,

    pub fn toView(self: DisplayConfirmState) ui_contract.DisplayConfirmView {
        return .{
            .remaining_sec = self.remaining_sec,
            .previous_mode = self.previous_mode,
            .previous_resolution = self.previous_resolution,
        };
    }
};

pub const AppState = struct {
    mode: AppMode = .game,
    bindings: KeyBindings = KeyBindings.defaults(),
    capturing_action: ?GameAction = null,
    settings_tab: SettingsTab = .display,
    perf_metrics: ui_perf.PerfMetrics = ui_perf.PerfMetrics.init(),
    show_perf: bool = false,
    show_gravity: bool = false,

    /// Committed audio mix configuration (live immediate apply, persisted to disk).
    audio: AudioConfig = .{},
    /// Committed display configuration (persisted to disk).
    display: DisplayConfig = .{},
    /// Working draft edited in the Settings -> Display tab before clicking `Apply`.
    display_draft: DisplayConfig = .{},
    /// Non-null during the 10-second Keep/Revert confirmation after applying window mode/resolution.
    display_confirm: ?DisplayConfirmState = null,
    /// Signals the platform shell to apply `display` window mode & resolution on the next frame.
    display_apply_requested: bool = false,
    /// Signals the platform shell to persist `display` + `bindings` to `gravity_sniper_settings.txt`.
    settings_dirty: bool = false,

    catalog: gravity_sniper.CourseCatalog = .empty,
    selected_pack_index: usize = 0,
    leaderboard: leaderboard_mod.LeaderboardStore = leaderboard_mod.LeaderboardStore.init(),
    leaderboard_tab: u32 = 0,
    leaderboard_dirty: bool = false,
    player_name_buf: [leaderboard_mod.MAX_NAME_LEN]u8 = initDefaultName(),
    player_name_len: usize = 3,

    pub fn deinit(self: *AppState, allocator: std.mem.Allocator) void {
        self.catalog.deinit(allocator);
        self.leaderboard.deinit(allocator);
    }

    pub fn activePack(self: *const AppState) ?*const gravity_sniper.CoursePack {
        if (self.catalog.isEmpty()) return null;
        const idx = @min(self.selected_pack_index, self.catalog.len() - 1);
        return self.catalog.get(idx);
    }

    /// Selects pack `index` (clamped) and synchronizes it into `game`.
    pub fn selectPack(self: *AppState, index: usize, game: *Game) !void {
        if (self.catalog.isEmpty()) {
            self.selected_pack_index = 0;
            self.leaderboard_tab = 0;
            try game.clearCoursePack();
            return;
        }
        const clamped = @min(index, self.catalog.len() - 1);
        self.selected_pack_index = clamped;
        self.leaderboard_tab = 0;
        if (self.catalog.get(clamped)) |pack| {
            try game.setCoursePack(pack);
        }
    }

    /// Steps across loaded packs cyclically by `delta` and synchronizes into `game`.
    pub fn stepPack(self: *AppState, delta: i32, game: *Game) !void {
        if (self.catalog.len() <= 1 or delta == 0) return;
        const n: i64 = @intCast(self.catalog.len());
        const cur: i64 = @intCast(@min(self.selected_pack_index, self.catalog.len() - 1));
        const next: usize = @intCast(@mod(cur + delta, n));
        try self.selectPack(next, game);
    }

    /// Replaces the loaded `CourseCatalog` (taking ownership), preserving the previously
    /// selected pack by `pack_id` when still present, and syncs `game`.
    pub fn replaceCatalog(
        self: *AppState,
        allocator: std.mem.Allocator,
        new_catalog: gravity_sniper.CourseCatalog,
        game: *Game,
    ) !void {
        const prev_id: gravity_sniper.types.PackId = if (self.activePack()) |p| p.id else .empty;
        self.catalog.deinit(allocator);
        self.catalog = new_catalog;

        const target_idx: usize = if (!prev_id.isEmpty())
            self.catalog.findById(prev_id.slice()) orelse 0
        else
            0;
        try self.selectPack(target_idx, game);
    }

    pub fn syncDisplayDraft(self: *AppState) void {
        self.display_draft = self.display;
    }

    pub fn confirmView(self: *const AppState) ?ui_contract.DisplayConfirmView {
        const c = self.display_confirm orelse return null;
        return c.toView();
    }

    /// Assembles a read-only `ui_contract.UiView` from `AppState` and per-frame shell context.
    pub fn buildUiView(self: *const AppState, ctx: UiViewContext) ui_contract.UiView {
        return .{
            .snapshot = ctx.snapshot,
            .bindings = ctx.bindings,
            .packs = self.catalog.slice(),
            .selected_pack_index = self.selected_pack_index,
            .leaderboard = &self.leaderboard,
            .leaderboard_tab = self.leaderboard_tab,
            .player_name = self.playerName(),
            .capturing_action = self.capturing_action,
            .settings_tab = self.settings_tab,
            .audio_config = self.audio,
            .display_config = self.display,
            .display_draft = self.display_draft,
            .display_metrics = ctx.display_metrics,
            .fullscreen_native = ctx.fullscreen_native,
            .monitor_resolution = ctx.monitor_resolution,
            .available_resolutions = ctx.available_resolutions,
            .display_confirm = self.confirmView(),
            .fps = ctx.fps,
            .ui_time = ctx.ui_time,
            .perf_metrics = if (self.show_perf) &self.perf_metrics else null,
            .show_gravity_window = ctx.allow_gravity_window and self.show_gravity,
            .editor = ctx.editor,
        };
    }

    /// Advances the 10-second Keep/Revert timer. Automatically reverts window mode and
    /// display resolution when the countdown reaches zero.
    pub fn tickDisplayConfirm(self: *AppState, dt: f32) bool {
        if (self.display_confirm) |*confirm| {
            confirm.remaining_sec -= @max(0.0, dt);
            if (confirm.remaining_sec <= 0.0) {
                self.revertPendingDisplay();
                return true;
            }
        }
        return false;
    }

    pub fn revertPendingDisplay(self: *AppState) void {
        if (self.display_confirm) |confirm| {
            self.display.window_mode = confirm.previous_mode;
            self.display.window_resolution = confirm.previous_resolution;
            self.display_draft.window_mode = confirm.previous_mode;
            self.display_draft.window_resolution = confirm.previous_resolution;
            self.display_confirm = null;
            self.display_apply_requested = true;
        }
    }

    fn initDefaultName() [leaderboard_mod.MAX_NAME_LEN]u8 {
        var b: [leaderboard_mod.MAX_NAME_LEN]u8 = @splat(0);
        b[0] = 'A';
        b[1] = 'C';
        b[2] = 'E';
        return b;
    }

    pub fn playerName(self: *const AppState) []const u8 {
        return self.player_name_buf[0..self.player_name_len];
    }

    pub fn pushNameChar(self: *AppState, ch: u8) void {
        if (self.player_name_len >= leaderboard_mod.MAX_NAME_LEN) return;
        if (!leaderboard_mod.PlayerName.isAllowedChar(ch)) return;
        self.player_name_buf[self.player_name_len] = std.ascii.toUpper(ch);
        self.player_name_len += 1;
    }

    pub fn popNameChar(self: *AppState) void {
        if (self.player_name_len > 0) {
            self.player_name_len -= 1;
        }
    }
};

pub const NavInputMode = enum {
    none,
    menu,
    text_submit,
};

/// Returns whether the user is currently typing a leaderboard name on `.course_complete`.
pub fn isTypingPlayerName(game: *const Game) bool {
    const rs = game.runState();
    return rs.phase == .course_complete and !rs.score_submitted;
}

/// Determines which UI keyboard navigation mode is active for the current frame.
pub fn navInputMode(app: *const AppState, game: *const Game) NavInputMode {
    if (app.mode == .editor) return .none;
    if (isTypingPlayerName(game)) return .text_submit;
    if (game.runState().phase != .playing and app.capturing_action == null) return .menu;
    return .none;
}

/// Routes a platform-agnostic `GameInputSnapshot` into `AppState` and `Game`
/// (key rebind capture, Escape/Pause handling per `RunPhase`, gameplay controls,
/// and player-name entry on `.course_complete`).
pub fn handleGameInput(app: *AppState, game: *Game, input: controls.GameInputSnapshot) void {
    if (app.capturing_action) |target_action| {
        switch (input.capture) {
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

    switch (game.runState().phase) {
        .playing => {
            if (input.pause_pressed) {
                game.togglePause();
                game.setInput(.{});
            } else {
                game.setInput(input.sim_input);
            }
        },
        .paused => {
            game.setInput(.{});
            if (input.pause_pressed) {
                game.togglePause();
            }
        },
        .settings => {
            game.setInput(.{});
            if (input.pause_pressed) {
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
            if (input.pause_pressed) {
                game.returnToTitle();
            }
        },
        .course_complete => {
            game.setInput(.{});
            if (!game.runState().score_submitted) {
                if (input.text_input.backspace) {
                    app.popNameChar();
                }
                for (input.text_input.chars()) |ch| {
                    app.pushNameChar(ch);
                }
            }
        },
        .title, .hole_clear => {
            game.setInput(.{});
        },
    }
}

/// Dispatches a slice of typed `UiEvent`s against `AppState` and `Game`.
/// Shared by both interactive play (`desktop_app.zig`) and `--debug-io` (`debug_io.zig`).
pub fn handleUiEvents(allocator: std.mem.Allocator, app: *AppState, game: *Game, events: []const ui_contract.UiEvent) !void {
    for (events) |ev| {
        try handleUiEvent(allocator, app, game, ev);
    }
}

/// Dispatches a single typed `UiEvent` against `AppState` and `Game`.
pub fn handleUiEvent(allocator: std.mem.Allocator, app: *AppState, game: *Game, ev: ui_contract.UiEvent) !void {
    switch (ev) {
        .step_pack => |delta| try app.stepPack(delta, game),
        .select_pack => |idx| try app.selectPack(idx, game),
        .start_course => try game.startCourse(),
        .open_practice_select => game.openPracticeSelect(),
        .start_practice => |hole_idx| try game.startPractice(hole_idx),
        .open_leaderboard => game.openLeaderboard(),
        .select_leaderboard_tab => |tab| {
            const max_tab: u32 = if (app.activePack()) |p| p.holeCount() else 0;
            app.leaderboard_tab = @min(tab, max_tab);
        },
        .restart_course => try game.restartCourse(),
        .replay_hole => _ = try game.replayHole(),
        .toggle_pause => game.togglePause(),
        .open_settings => {
            app.capturing_action = null;
            app.syncDisplayDraft();
            game.openSettings();
        },
        .close_settings => {
            app.capturing_action = null;
            if (app.display_confirm != null) {
                app.revertPendingDisplay();
            } else {
                app.syncDisplayDraft();
                game.closeSettings();
            }
        },
        .select_settings_tab => |tab| {
            app.capturing_action = null;
            app.settings_tab = tab;
        },
        .set_draft_window_mode => |mode| {
            app.display_draft.window_mode = mode;
        },
        .set_draft_resolution => |res| {
            app.display_draft.window_resolution = res;
        },
        .apply_display_mode => {
            if (!app.display_draft.modeOrResolutionEql(app.display)) {
                app.display_confirm = .{
                    .previous_mode = app.display.window_mode,
                    .previous_resolution = app.display.window_resolution,
                    .remaining_sec = ui_display.CONFIRM_REVERT_SECONDS,
                };
                app.display.window_mode = app.display_draft.window_mode;
                app.display.window_resolution = app.display_draft.window_resolution;
                app.display_apply_requested = true;
            }
        },
        .confirm_display_mode => {
            if (app.display_confirm != null) {
                app.display_confirm = null;
                app.syncDisplayDraft();
                app.settings_dirty = true;
            }
        },
        .revert_display_mode => {
            app.revertPendingDisplay();
        },
        .set_render_scale => |rs| {
            app.display.render_scale = rs;
            app.display_draft.render_scale = rs;
            app.settings_dirty = true;
        },
        .set_ui_scale => |sc| {
            app.display.ui_scale = sc;
            app.display_draft.ui_scale = sc;
            app.settings_dirty = true;
        },
        .set_audio_volume => |change| {
            app.audio.setVolume(change.channel, change.percent);
            app.settings_dirty = true;
        },
        .toggle_audio_mute => |channel| {
            app.audio.toggleMuted(channel);
            app.settings_dirty = true;
        },
        .begin_rebind => |action| {
            app.capturing_action = action;
        },
        .reset_bindings => {
            app.capturing_action = null;
            app.bindings.resetDefaults();
            app.settings_dirty = true;
        },
        .continue_summary => try game.continueFromSummary(),
        .submit_course_score => {
            const rs = game.runState();
            if (rs.phase == .course_complete and rs.play_mode == .course and !rs.score_submitted) {
                const pack = game.activePack();
                if (!pack.isEmpty()) {
                    _ = try app.leaderboard.recordCourseRun(
                        allocator,
                        pack,
                        .course,
                        app.playerName(),
                        rs.hole_strokes[0..pack.holeCount()],
                    );
                    game.markScoreSubmitted();
                    app.leaderboard_dirty = true;
                }
            }
        },
        .return_to_title => {
            app.capturing_action = null;
            game.returnToTitle();
        },
        .toggle_perf => {
            app.show_perf = !app.show_perf;
        },
        .toggle_gravity => {
            app.show_gravity = !app.show_gravity;
        },
        .set_gravity_params => |params| {
            game.setGravityParams(params);
        },
        .open_editor => {
            if (comptime app_build_options.enable_editor) {
                app.capturing_action = null;
                app.mode = .editor;
            }
        },
        .quit_game => game.requestQuit(),
    }
}

// ====================================================================
// TESTS
// ====================================================================

const testing = std.testing;

test "handleUiEvents shares unified dispatch across Cosmic Golf modes, pack switching, and toggles" {
    const fixtures = gravity_sniper.test_fixtures;
    var app: AppState = .{};
    defer app.deinit(testing.allocator);
    var game = try Game.init(testing.allocator, .{});
    defer game.deinit();

    try app.catalog.addPack(testing.allocator, try fixtures.createTestPack(testing.allocator));
    try app.catalog.addPack(testing.allocator, try fixtures.createMiniPack(testing.allocator, "mini_3", "Mini 3", 2));
    try app.selectPack(0, &game);

    try handleUiEvents(testing.allocator, &app, &game, &.{
        .toggle_perf,
        .{ .start_practice = 5 },
    });

    try testing.expect(app.show_perf);
    try testing.expectEqual(gravity_sniper.types.PlayMode.practice, game.runState().play_mode);
    try testing.expectEqual(@as(u32, 5), game.runState().hole_index);
    try testing.expectEqual(gravity_sniper.types.RunPhase.playing, game.runState().phase);

    try handleUiEvents(testing.allocator, &app, &game, &.{ .{ .step_pack = 1 }, .start_course });
    try testing.expectEqual(@as(usize, 1), app.selected_pack_index);
    try testing.expectEqual(gravity_sniper.types.PlayMode.course, game.runState().play_mode);
    try testing.expectEqual(@as(u32, 3), game.runState().hole_count);
    try testing.expectEqual(@as(u32, 1), game.runState().hole_index);
}

test "handleUiEvents handles immediate UI scale / render res and Apply -> Keep / Revert / 10s auto-revert" {
    var app: AppState = .{};
    var game = try Game.init(testing.allocator, .{});
    defer game.deinit();

    // 1. Open Settings -> immediate UI scale & render scale update + persist flag, no confirm modal.
    try handleUiEvents(testing.allocator, &app, &game, &.{
        .open_settings,
        .{ .set_ui_scale = .p150 },
        .{ .set_render_scale = .p150 },
    });
    try testing.expectEqual(gravity_sniper.types.RunPhase.settings, game.runState().phase);
    try testing.expectEqual(ui_display.UiScalePreset.p150, app.display.ui_scale);
    try testing.expectEqual(ui_display.RenderScale.p150, app.display.render_scale);
    try testing.expect(app.display_confirm == null);
    try testing.expect(app.settings_dirty);
    app.settings_dirty = false;

    // 2. Stage Window Mode + Resolution -> Apply -> Revert restores prior mode & resolution.
    try handleUiEvents(testing.allocator, &app, &game, &.{
        .{ .set_draft_window_mode = .fullscreen },
        .{ .set_draft_resolution = .{ .width = 1920, .height = 1080 } },
        .apply_display_mode,
    });
    try testing.expect(app.display_confirm != null);
    try testing.expect(app.display_apply_requested);
    try testing.expect(!app.settings_dirty);
    try testing.expectEqual(ui_display.WindowMode.fullscreen, app.display.window_mode);
    app.display_apply_requested = false;

    try handleUiEvent(testing.allocator, &app, &game, .revert_display_mode);
    try testing.expect(app.display_confirm == null);
    try testing.expect(app.display_apply_requested);
    try testing.expectEqual(ui_display.WindowMode.windowed, app.display.window_mode);
    try testing.expect(app.display.window_resolution.eql(ui_display.Resolution.default));
    app.display_apply_requested = false;

    // 3. Stage Borderless -> Apply -> 10s timeout auto-reverts cleanly.
    try handleUiEvents(testing.allocator, &app, &game, &.{
        .{ .set_draft_window_mode = .borderless },
        .apply_display_mode,
    });
    try testing.expect(!app.tickDisplayConfirm(5.0));
    try testing.expect(app.display_confirm != null);
    try testing.expect(app.tickDisplayConfirm(5.5));
    try testing.expect(app.display_confirm == null);
    try testing.expectEqual(ui_display.WindowMode.windowed, app.display.window_mode);

    // 4. Stage 1600x900 Windowed -> Apply -> Keep commits & marks settings_dirty.
    app.display_apply_requested = false;
    try handleUiEvents(testing.allocator, &app, &game, &.{
        .{ .set_draft_resolution = .{ .width = 1600, .height = 900 } },
        .apply_display_mode,
        .confirm_display_mode,
    });
    try testing.expect(app.display_confirm == null);
    try testing.expect(app.settings_dirty);
    try testing.expectEqual(@as(u32, 1600), app.display.window_resolution.width);
    try testing.expectEqual(@as(u32, 900), app.display.window_resolution.height);
}

test "AppState.buildUiView shares display/monitor view and respects allow_gravity_window policy" {
    var app: AppState = .{ .show_perf = true, .show_gravity = true };
    const snap: gravity_sniper.RenderSnapshot = .{};
    const kb = ui_contract.ActionKeyNames.defaults();
    var res_buf: [ui_display.STANDARD_RESOLUTIONS.len]ui_display.Resolution = undefined;
    const avail = ui_display.filterResolutionsForMonitor(2560, 1440, &res_buf);
    const metrics = ui_display.resolveDisplayMetrics(2560, 1440, 1.0, app.display);

    const desktop_view = app.buildUiView(.{
        .snapshot = &snap,
        .bindings = &kb,
        .display_metrics = metrics,
        .monitor_resolution = .{ .width = 2560, .height = 1440 },
        .available_resolutions = avail,
        .allow_gravity_window = false,
    });
    try testing.expect(desktop_view.perf_metrics != null);
    try testing.expect(!desktop_view.show_gravity_window);
    try testing.expectEqual(@as(u32, 2560), desktop_view.monitor_resolution.width);
    try testing.expectEqual(avail.len, desktop_view.available_resolutions.len);

    const debug_view = app.buildUiView(.{
        .snapshot = &snap,
        .bindings = &kb,
        .display_metrics = metrics,
        .monitor_resolution = .{ .width = 2560, .height = 1440 },
        .available_resolutions = avail,
        .allow_gravity_window = true,
    });
    try testing.expect(debug_view.show_gravity_window);
}

test "handleUiEvents applies audio volume and mute changes immediately with settings_dirty" {
    var app: AppState = .{};
    var game = try Game.init(testing.allocator, .{});
    defer game.deinit();

    try handleUiEvents(testing.allocator, &app, &game, &.{
        .open_settings,
        .{ .select_settings_tab = .audio },
        .{ .set_audio_volume = .{ .channel = .master, .percent = 60 } },
        .{ .set_audio_volume = .{ .channel = .music, .percent = 35 } },
        .{ .toggle_audio_mute = .sfx },
    });

    try testing.expectEqual(SettingsTab.audio, app.settings_tab);
    try testing.expectEqual(@as(u8, 60), app.audio.master_volume);
    try testing.expectEqual(@as(u8, 35), app.audio.music_volume);
    try testing.expect(app.audio.sfx_muted);
    try testing.expect(app.display_confirm == null);
    try testing.expect(app.settings_dirty);
}

test "handleGameInput and navInputMode route capture, pause, settings revert, and menus without Raylib" {
    const fixtures = gravity_sniper.test_fixtures;
    var app: AppState = .{};
    defer app.deinit(testing.allocator);
    var game = try Game.init(testing.allocator, .{});
    defer game.deinit();

    try app.catalog.addPack(testing.allocator, try fixtures.createTestPack(testing.allocator));
    try app.selectPack(0, &game);

    // On title screen: menu nav active.
    try testing.expectEqual(NavInputMode.menu, navInputMode(&app, &game));

    // In playing phase: nav is none; pause_pressed toggles pause; pause_pressed again resumes.
    try game.startCourse();
    try testing.expectEqual(NavInputMode.none, navInputMode(&app, &game));
    handleGameInput(&app, &game, .{ .pause_pressed = true });
    try testing.expectEqual(gravity_sniper.types.RunPhase.paused, game.runState().phase);
    try testing.expectEqual(NavInputMode.menu, navInputMode(&app, &game));
    handleGameInput(&app, &game, .{ .pause_pressed = true });
    try testing.expectEqual(gravity_sniper.types.RunPhase.playing, game.runState().phase);

    // Key capture mode disables menu nav and cancels cleanly on .cancel.
    app.capturing_action = .fire;
    try testing.expectEqual(NavInputMode.none, navInputMode(&app, &game));
    handleGameInput(&app, &game, .{ .capture = .cancel });
    try testing.expect(app.capturing_action == null);

    // Settings with pending display confirm: pause_pressed reverts display first, then closes settings.
    try handleUiEvents(testing.allocator, &app, &game, &.{
        .open_settings,
        .{ .set_draft_window_mode = .fullscreen },
        .apply_display_mode,
    });
    try testing.expect(app.display_confirm != null);
    handleGameInput(&app, &game, .{ .pause_pressed = true });
    try testing.expect(app.display_confirm == null);
    try testing.expectEqual(gravity_sniper.types.RunPhase.settings, game.runState().phase);
    handleGameInput(&app, &game, .{ .pause_pressed = true });
    try testing.expectEqual(gravity_sniper.types.RunPhase.paused, game.runState().phase);

    // Editor mode suppresses game nav input.
    app.mode = .editor;
    try testing.expectEqual(NavInputMode.none, navInputMode(&app, &game));
}

test "End-to-end Cosmic Golf: 10-hole Course submission, Practice exclusion, and full-phase pipeline rendering" {
    const zrend = @import("zrend");
    const game_render = @import("game_render/root.zig");
    const ui_fonts = @import("ui/fonts.zig");
    const ui_shell = @import("ui/shell.zig");
    const types = gravity_sniper.types;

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

    var app: AppState = .{};
    defer app.deinit(allocator);
    var game = try Game.init(allocator, .{});
    defer game.deinit();
    const test_pack = try gravity_sniper.test_fixtures.createTestPack(allocator);
    try app.catalog.addPack(allocator, test_pack);
    try app.selectPack(0, &game);
    const active_pack = app.activePack().?;
    const total_holes = active_pack.holeCount();
    var vfx_state = game_render.VfxState.init();
    const kb = ui_contract.ActionKeyNames.defaults();

    // 1. Complete a full Course Mode run (verifying each hole advances and locks strokes).
    try handleUiEvent(allocator, &app, &game, .start_course);
    var h: u32 = 1;
    while (h <= total_holes) : (h += 1) {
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

        game.setInput(.{ .fire = true });
        _ = try game.stepFrame(types.FIXED_DT);
        game.setInput(.{});
        for (0..180) |_| {
            _ = try game.stepFrame(types.FIXED_DT);
            if (game.runState().phase != .playing) break;
        }
        if (h < total_holes) {
            try testing.expectEqual(types.RunPhase.hole_clear, game.runState().phase);
            try handleUiEvent(allocator, &app, &game, .continue_summary);
        } else {
            try testing.expectEqual(types.RunPhase.course_complete, game.runState().phase);
        }
    }

    // Submit score -> populates both Course Leaderboard and all Per-Stage Leaderboards for this pack.
    try handleUiEvent(allocator, &app, &game, .submit_course_score);
    try testing.expect(game.runState().score_submitted);
    const pboard = app.leaderboard.findPack(active_pack.idSlice()).?;
    try testing.expectEqual(@as(usize, 1), pboard.course_board.count);
    try testing.expectEqual(total_holes, pboard.course_board.slice()[0].strokes);
    for (0..total_holes) |idx| {
        try testing.expectEqual(@as(usize, 1), pboard.stage_boards[idx].count);
        try testing.expectEqual(@as(u32, 1), pboard.stage_boards[idx].slice()[0].strokes);
    }

    // 2. Practice Mode hole selection, replay, and sink NEVER mutates leaderboards.
    try handleUiEvent(allocator, &app, &game, .{ .start_practice = 5 });
    try testing.expectEqual(types.PlayMode.practice, game.runState().play_mode);
    try testing.expect(try game.replayHole());
    try handleUiEvent(allocator, &app, &game, .submit_course_score);
    try testing.expectEqual(@as(usize, 1), pboard.course_board.count);

    // 3. Render every single Golf UI phase through the full headless pipeline with zero errors/leaks.
    const all_phases = [_]types.RunPhase{
        .title,
        .practice_select,
        .leaderboard,
        .playing,
        .hole_clear,
        .course_complete,
        .paused,
        .settings,
    };
    try game.startPractice(10);
    for (all_phases) |p| {
        game.world.stores.run.getMut().phase = p;
        try game.refreshSnapshot(0.0);
        vfx_state.update(game.renderSnapshot(), types.FIXED_DT);
        ui.buildFrame(.{ .width = 1280, .height = 800 }, .{}, .{
            .snapshot = game.renderSnapshot(),
            .bindings = &kb,
            .packs = app.catalog.slice(),
            .selected_pack_index = app.selected_pack_index,
            .leaderboard = &app.leaderboard,
            .leaderboard_tab = 0,
            .player_name = app.playerName(),
            .ui_time = vfx_state.elapsed_time,
        });
        const ctx: game_render.FrameCtx = .{
            .snapshot = game.renderSnapshot(),
            .playfield_slot = game_render.toZrendRect(ui.playfieldBoxPhysical()),
            .shake_offset = vfx_state.shakeOffset(),
            .display_time = vfx_state.elapsed_time,
            .clay_commands = ui.renderCommands(),
            .fonts = &font_set,
            .vfx = &vfx_state,
        };
        try pipe.renderFrame(&nb, 1280, 800, &ctx);
        try testing.expectEqual(@as(usize, 0), ui.errorCount());
        try testing.expectEqual(@as(u32, 0), nb.unbalanced_scissor_passes);
        try testing.expectEqual(@as(u32, 0), nb.invalid_handle_uses);
    }
}
