//! Shared application shell state (`AppState`), unified `UiEvent` dispatch, and
//! thread-safe log routing (`stdout` default for interactive play vs. per-command
//! capture + `stderr` fallback for `--debug-io`).
const std = @import("std");
const ecs = @import("ecs");
const gravity_sniper = @import("gravity_sniper");
const controls = @import("platform/controls.zig");
const ui_perf = @import("ui/perf.zig");
const ui_shell = @import("ui/shell.zig");

const Game = gravity_sniper.Game;
const sim_log = gravity_sniper.log;
const leaderboard_mod = gravity_sniper.leaderboard;
pub const KeyBindings = controls.KeyBindings;
pub const GameAction = controls.GameAction;

pub const AppState = struct {
    bindings: KeyBindings = KeyBindings.defaults(),
    capturing_action: ?GameAction = null,
    perf_metrics: ui_perf.PerfMetrics = ui_perf.PerfMetrics.init(),
    show_perf: bool = false,
    show_gravity: bool = false,

    leaderboard: leaderboard_mod.LeaderboardStore = leaderboard_mod.LeaderboardStore.init(),
    leaderboard_tab: u32 = 0,
    leaderboard_dirty: bool = false,
    player_name_buf: [leaderboard_mod.MAX_NAME_LEN]u8 = initDefaultName(),
    player_name_len: usize = 3,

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
pub fn handleUiEvents(app: *AppState, game: *Game, events: []const ui_shell.UiEvent) !void {
    for (events) |ev| {
        try handleUiEvent(app, game, ev);
    }
}

/// Dispatches a single typed `UiEvent` against `AppState` and `Game`.
pub fn handleUiEvent(app: *AppState, game: *Game, ev: ui_shell.UiEvent) !void {
    switch (ev) {
        .start_course => try game.startCourse(),
        .open_practice_select => game.openPracticeSelect(),
        .start_practice => |hole_idx| try game.startPractice(hole_idx),
        .open_leaderboard => game.openLeaderboard(),
        .select_leaderboard_tab => |tab| {
            app.leaderboard_tab = @min(tab, @as(u32, gravity_sniper.types.COURSE_HOLE_COUNT));
        },
        .restart_course => try game.restartCourse(),
        .replay_hole => _ = try game.replayHole(),
        .toggle_pause => game.togglePause(),
        .open_controls => {
            app.capturing_action = null;
            game.openControls();
        },
        .close_controls => {
            app.capturing_action = null;
            game.closeControls();
        },
        .begin_rebind => |action| {
            app.capturing_action = action;
        },
        .reset_bindings => {
            app.capturing_action = null;
            app.bindings.resetDefaults();
        },
        .continue_summary => try game.continueFromSummary(),
        .submit_course_score => {
            const rs = game.runState();
            if (rs.phase == .course_complete and rs.play_mode == .course and !rs.score_submitted) {
                _ = app.leaderboard.recordCourseRun(.course, app.playerName(), rs.hole_strokes);
                game.markScoreSubmitted();
                app.leaderboard_dirty = true;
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

test "handleUiEvents shares unified dispatch across Cosmic Golf modes and toggles" {
    var app: AppState = .{};
    var game = try Game.init(testing.allocator, .{});
    defer game.deinit();

    try handleUiEvents(&app, &game, &.{
        .toggle_perf,
        .{ .start_practice = 5 },
    });

    try testing.expect(app.show_perf);
    try testing.expectEqual(gravity_sniper.types.PlayMode.practice, game.runState().play_mode);
    try testing.expectEqual(@as(u32, 5), game.runState().hole_index);
    try testing.expectEqual(gravity_sniper.types.RunPhase.playing, game.runState().phase);

    try handleUiEvents(&app, &game, &.{.start_course});
    try testing.expectEqual(gravity_sniper.types.PlayMode.course, game.runState().play_mode);
    try testing.expectEqual(@as(u32, 1), game.runState().hole_index);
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
