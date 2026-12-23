//! Shared application shell state (`AppState`), unified `UiEvent` dispatch, and
//! thread-safe log routing (`stdout` default for interactive play vs. per-command
//! capture + `stderr` fallback for `--debug-io`).
const std = @import("std");
const app_build_options = @import("app_build_options");
const ecs = @import("ecs");
const gravity_sniper = @import("gravity_sniper");
const controls = @import("platform/controls.zig");
const ui_audio = @import("ui/audio.zig");
const ui_display = @import("ui/display.zig");
const ui_perf = @import("ui/perf.zig");
const ui_shell = @import("ui/shell.zig");

pub const AppMode = enum {
    game,
    editor,
};

const Game = gravity_sniper.Game;
const sim_log = gravity_sniper.log;
const leaderboard_mod = gravity_sniper.leaderboard;
pub const KeyBindings = controls.KeyBindings;
pub const GameAction = controls.GameAction;
pub const AudioConfig = ui_audio.AudioConfig;
pub const DisplayConfig = ui_display.DisplayConfig;
pub const SettingsTab = ui_shell.SettingsTab;

/// Parses a simulation/CLI log level string into `ecs.LogLevel`.
pub fn parseEcsLevel(text: []const u8) ?ecs.LogLevel {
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

/// Per-frame external context combined with `AppState` to construct a `ui_shell.UiView`.
/// Shared by interactive play (`main.zig`) and `--debug-io` so UI state cannot drift.
pub const UiViewContext = struct {
    snapshot: *const gravity_sniper.RenderSnapshot,
    bindings: *const ui_shell.ActionKeyNames,
    display_metrics: ui_display.DisplayMetrics,
    monitor_resolution: ui_display.Resolution,
    available_resolutions: []const ui_display.Resolution,
    fps: i32 = 60,
    ui_time: f32 = 0.0,
    allow_gravity_window: bool = false,
    editor: ?ui_shell.EditorView = null,
};

pub const DisplayConfirmState = struct {
    previous_mode: ui_display.WindowMode,
    previous_resolution: ui_display.Resolution,
    remaining_sec: f32 = ui_display.CONFIRM_REVERT_SECONDS,

    pub fn toView(self: DisplayConfirmState) ui_shell.DisplayConfirmView {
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

    pub fn confirmView(self: *const AppState) ?ui_shell.DisplayConfirmView {
        const c = self.display_confirm orelse return null;
        return c.toView();
    }

    /// Assembles a read-only `ui_shell.UiView` from `AppState` and per-frame shell context.
    pub fn buildUiView(self: *const AppState, ctx: UiViewContext) ui_shell.UiView {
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

/// Dispatches a slice of typed `UiEvent`s against `AppState` and `Game`.
/// Shared by both interactive play (`main.zig`) and `--debug-io` (`debug_io.zig`).
pub fn handleUiEvents(allocator: std.mem.Allocator, app: *AppState, game: *Game, events: []const ui_shell.UiEvent) !void {
    for (events) |ev| {
        try handleUiEvent(allocator, app, game, ev);
    }
}

/// Dispatches a single typed `UiEvent` against `AppState` and `Game`.
pub fn handleUiEvent(allocator: std.mem.Allocator, app: *AppState, game: *Game, ev: ui_shell.UiEvent) !void {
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

/// Bounded fixed-capacity log capture buffer used during `--debug-io` command execution.
/// Never allocates and tracks overflow via `truncated_count`.
pub const LogCapture = struct {
    pub const max_lines: usize = 256;
    pub const max_bytes: usize = 32 * 1024;

    storage: [max_bytes]u8 = undefined,
    used_bytes: usize = 0,
    line_starts: [max_lines]u32 = undefined,
    line_lens: [max_lines]u32 = undefined,
    line_count: usize = 0,
    truncated_count: u32 = 0,

    pub fn reset(self: *LogCapture) void {
        self.used_bytes = 0;
        self.line_count = 0;
        self.truncated_count = 0;
    }

    pub fn push(self: *LogCapture, line: []const u8) void {
        if (self.line_count >= max_lines or self.used_bytes + line.len > max_bytes) {
            self.truncated_count += 1;
            return;
        }
        const start = self.used_bytes;
        @memcpy(self.storage[start .. start + line.len], line);
        self.line_starts[self.line_count] = @intCast(start);
        self.line_lens[self.line_count] = @intCast(line.len);
        self.line_count += 1;
        self.used_bytes += line.len;
    }

    pub fn lineAt(self: *const LogCapture, index: usize) []const u8 {
        const start: usize = self.line_starts[index];
        const len: usize = self.line_lens[index];
        return self.storage[start .. start + len];
    }
};

var log_lock: std.atomic.Value(bool) = .init(false);
var debug_io_mode: bool = false;
var active_capture: ?*LogCapture = null;

fn acquireLogLock() void {
    while (log_lock.swap(true, .acquire)) {
        std.atomic.spinLoopHint();
    }
}

fn releaseLogLock() void {
    log_lock.store(false, .release);
}

fn simCaptureSink(level: sim_log.Level, category: sim_log.Category, message: []const u8) void {
    acquireLogLock();
    defer releaseLogLock();
    if (active_capture) |cap| {
        var line_buf: [1024]u8 = undefined;
        const line = std.fmt.bufPrint(&line_buf, "[sim][{s}] [{s}] {s}", .{
            level.asText(),
            @tagName(category),
            message,
        }) catch return;
        cap.push(line);
    }
}

fn ecsCaptureSink(level: ecs.LogLevel, category: ecs.log.Category, message: []const u8) void {
    acquireLogLock();
    defer releaseLogLock();
    if (active_capture) |cap| {
        var line_buf: [1024]u8 = undefined;
        const line = std.fmt.bufPrint(&line_buf, "[zecs][{s}] [{s}] {s}", .{
            @tagName(level),
            @tagName(category),
            message,
        }) catch return;
        cap.push(line);
    }
}

/// Switches out-of-band log routing between `stdout` (default interactive play)
/// and `stderr` (`--debug-io` mode so `stdout` stays strictly valid JSONL).
pub fn setDebugIoLogMode(enabled: bool) void {
    acquireLogLock();
    defer releaseLogLock();
    debug_io_mode = enabled;
    if (!enabled) {
        active_capture = null;
        sim_log.setSink(null);
        ecs.log.setSink(null);
    }
}

pub fn isDebugIoLogMode() bool {
    acquireLogLock();
    defer releaseLogLock();
    return debug_io_mode;
}

/// Begins capturing subsequent `.sim` / `.zecs` / application logs into `capture`.
pub fn beginLogCapture(capture: *LogCapture) void {
    acquireLogLock();
    defer releaseLogLock();
    capture.reset();
    active_capture = capture;
    sim_log.setSink(simCaptureSink);
    ecs.log.setSink(ecsCaptureSink);
}

/// Stops capturing logs into the active `LogCapture` buffer.
pub fn endLogCapture() void {
    acquireLogLock();
    defer releaseLogLock();
    active_capture = null;
    sim_log.setSink(null);
    ecs.log.setSink(null);
}

/// Routes `std.log` (including `.sim` and `.zecs` scoped logs) to:
/// 1. `active_capture` when a debug-IO command is capturing logs,
/// 2. `stderr` when in `--debug-io` mode outside an active capture,
/// 3. `stdout` during normal interactive play.
pub fn logFn(
    comptime message_level: std.log.Level,
    comptime scope: @EnumLiteral(),
    comptime format: []const u8,
    args: anytype,
) void {
    const io = std.Options.debug_io;
    const prev = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(prev);

    acquireLogLock();
    defer releaseLogLock();

    if (active_capture) |cap| {
        var line_buf: [1024]u8 = undefined;
        const line = std.fmt.bufPrint(&line_buf, "[{s}][{s}] " ++ format, .{
            @tagName(scope),
            message_level.asText(),
        } ++ args) catch blk: {
            // Fall back to truncated prefix when a single formatted log line exceeds 1024 bytes.
            break :blk std.fmt.bufPrint(&line_buf, "[{s}][{s}] <log line truncated>", .{
                @tagName(scope),
                message_level.asText(),
            }) catch return;
        };
        cap.push(line);
        return;
    }

    var buf: [1024]u8 = undefined;
    const file = if (debug_io_mode) std.Io.File.stderr() else std.Io.File.stdout();
    var writer = file.writer(io, &buf);
    writer.interface.print("[{s}][{s}] " ++ format ++ "\n", .{
        @tagName(scope),
        message_level.asText(),
    } ++ args) catch return;
    writer.interface.flush() catch return;
}

/// Routes a pre-formatted log line from an external source (e.g. Raylib C TraceLog)
/// through the active per-command `LogCapture`, or to `stderr` in `--debug-io` mode
/// (and `stdout` in normal interactive play).
pub fn emitExternalLog(scope: []const u8, level: []const u8, message: []const u8) void {
    const io = std.Options.debug_io;
    const prev = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(prev);

    acquireLogLock();
    defer releaseLogLock();

    if (active_capture) |cap| {
        var line_buf: [1024]u8 = undefined;
        const line = std.fmt.bufPrint(&line_buf, "[{s}][{s}] {s}", .{
            scope,
            level,
            message,
        }) catch blk: {
            const prefix = std.fmt.bufPrint(&line_buf, "[{s}][{s}] ", .{ scope, level }) catch return;
            const avail = line_buf.len - prefix.len;
            const copy_len = @min(message.len, avail);
            @memcpy(line_buf[prefix.len .. prefix.len + copy_len], message[0..copy_len]);
            break :blk line_buf[0 .. prefix.len + copy_len];
        };
        cap.push(line);
        return;
    }

    var buf: [1024]u8 = undefined;
    const file = if (debug_io_mode) std.Io.File.stderr() else std.Io.File.stdout();
    var writer = file.writer(io, &buf);
    writer.interface.print("[{s}][{s}] {s}\n", .{ scope, level, message }) catch return;
    writer.interface.flush() catch return;
}

// ====================================================================
// TESTS
// ====================================================================

const testing = std.testing;

test "LogCapture enforces line and byte bounds and tracks truncation count" {
    var cap: LogCapture = .{};
    cap.push("first line");
    cap.push("second line");
    try testing.expectEqual(@as(usize, 2), cap.line_count);
    try testing.expectEqual(@as(u32, 0), cap.truncated_count);
    try testing.expectEqualStrings("first line", cap.lineAt(0));
    try testing.expectEqualStrings("second line", cap.lineAt(1));

    // Fill past max_lines and verify overflow increments truncated_count safely.
    var i: usize = 2;
    while (i < LogCapture.max_lines + 5) : (i += 1) {
        cap.push("x");
    }
    try testing.expectEqual(LogCapture.max_lines, cap.line_count);
    try testing.expectEqual(@as(u32, 5), cap.truncated_count);

    // Reset clears both stored lines and truncation counter.
    cap.reset();
    try testing.expectEqual(@as(usize, 0), cap.line_count);
    try testing.expectEqual(@as(u32, 0), cap.truncated_count);

    // Byte bound check.
    var big_chunk: [1024]u8 = @splat('a');
    var j: usize = 0;
    while (j < 40) : (j += 1) {
        cap.push(&big_chunk);
    }
    try testing.expectEqual(@as(usize, 32), cap.line_count);
    try testing.expectEqual(@as(u32, 8), cap.truncated_count);
}

test "logFn captures scoped .sim logs during capture window and restores default mode" {
    if (comptime !sim_log.compiled_in) return;

    const prev_level = sim_log.getLevel();
    const prev_cats = sim_log.getCategories();
    const prev_debug_mode = isDebugIoLogMode();
    defer {
        sim_log.setLevel(prev_level);
        sim_log.setCategories(prev_cats);
        endLogCapture();
        setDebugIoLogMode(prev_debug_mode);
    }

    sim_log.setLevel(.debug);
    sim_log.setCategories(.{ .physics = true });

    var cap: LogCapture = .{};
    setDebugIoLogMode(true);
    try testing.expect(isDebugIoLogMode());

    beginLogCapture(&cap);
    sim_log.debug(.physics, "test_capture_msg val={d}", .{42});
    logFn(.info, .app, "direct_log_fn val={d}", .{7});
    endLogCapture();

    try testing.expectEqual(@as(usize, 2), cap.line_count);
    try testing.expectEqual(@as(u32, 0), cap.truncated_count);
    try testing.expect(std.mem.indexOf(u8, cap.lineAt(0), "[sim][debug]") != null);
    try testing.expect(std.mem.indexOf(u8, cap.lineAt(0), "test_capture_msg val=42") != null);
    try testing.expect(std.mem.indexOf(u8, cap.lineAt(1), "[app][info] direct_log_fn val=7") != null);

    setDebugIoLogMode(false);
    try testing.expect(!isDebugIoLogMode());
}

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

test "emitExternalLog captures external platform messages inside active capture window" {
    const prev_debug_mode = isDebugIoLogMode();
    defer {
        endLogCapture();
        setDebugIoLogMode(prev_debug_mode);
    }

    var cap: LogCapture = .{};
    setDebugIoLogMode(true);
    beginLogCapture(&cap);
    emitExternalLog("raylib", "warn", "SHADER: failed to compile fragment shader");
    endLogCapture();

    try testing.expectEqual(@as(usize, 1), cap.line_count);
    try testing.expectEqualStrings(
        "[raylib][warn] SHADER: failed to compile fragment shader",
        cap.lineAt(0),
    );
}

test "AppState.buildUiView shares display/monitor view and respects allow_gravity_window policy" {
    var app: AppState = .{ .show_perf = true, .show_gravity = true };
    const snap: gravity_sniper.RenderSnapshot = .{};
    const kb = ui_shell.ActionKeyNames.defaults();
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
    try testing.expectEqual(ecs.LogLevel.warn, parseEcsLevel("warning").?);
    try testing.expect(parseEcsLevel("bogus") == null);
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
