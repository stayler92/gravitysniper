//! Process-global thread-safe log routing (`std_options.logFn`), bounded
//! per-command `--debug-io` capture (`LogCapture`), and ECS log-level parsing.
//!
//! Kept independent of `AppState`, UI, and platform input so CLI parsing and
//! debug-IO JSON helpers never pull in application or Raylib state.
const std = @import("std");
const ecs = @import("ecs");
const gravity_sniper = @import("gravity_sniper");

const sim_log = gravity_sniper.log;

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

fn emitFormatted(comptime fmt: []const u8, args: anytype, fallback_line: ?[]const u8) void {
    const io = std.Options.debug_io;
    const prev = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(prev);

    acquireLogLock();
    defer releaseLogLock();

    if (active_capture) |cap| {
        var line_buf: [1024]u8 = undefined;
        const line = std.fmt.bufPrint(&line_buf, fmt, args) catch (fallback_line orelse return);
        cap.push(line);
        return;
    }

    var buf: [1024]u8 = undefined;
    const file = if (debug_io_mode) std.Io.File.stderr() else std.Io.File.stdout();
    var writer = file.writer(io, &buf);
    writer.interface.print(fmt ++ "\n", args) catch return;
    writer.interface.flush() catch return;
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
    const level_txt = comptime message_level.asText();
    const fallback = comptime "[" ++ @tagName(scope) ++ "][" ++ level_txt ++ "] <log line truncated>";
    emitFormatted(
        "[{s}][{s}] " ++ format,
        .{ @tagName(scope), level_txt } ++ args,
        fallback,
    );
}

/// Routes a pre-formatted log line from an external source (e.g. Raylib C TraceLog)
/// through the active per-command `LogCapture`, or to `stderr` in `--debug-io` mode
/// (and `stdout` in normal interactive play).
pub fn emitExternalLog(scope: []const u8, level: []const u8, message: []const u8) void {
    var fallback_buf: [1024]u8 = undefined;
    const fallback: ?[]const u8 = blk: {
        const prefix = std.fmt.bufPrint(&fallback_buf, "[{s}][{s}] ", .{ scope, level }) catch break :blk null;
        const avail = fallback_buf.len - prefix.len;
        const copy_len = @min(message.len, avail);
        @memcpy(fallback_buf[prefix.len .. prefix.len + copy_len], message[0..copy_len]);
        break :blk fallback_buf[0 .. prefix.len + copy_len];
    };
    emitFormatted("[{s}][{s}] {s}", .{ scope, level, message }, fallback);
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

    var i: usize = 2;
    while (i < LogCapture.max_lines + 5) : (i += 1) {
        cap.push("x");
    }
    try testing.expectEqual(LogCapture.max_lines, cap.line_count);
    try testing.expectEqual(@as(u32, 5), cap.truncated_count);

    cap.reset();
    try testing.expectEqual(@as(usize, 0), cap.line_count);
    try testing.expectEqual(@as(u32, 0), cap.truncated_count);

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

test "emitExternalLog and parseEcsLevel route external logs and parse level aliases" {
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
    try testing.expectEqual(ecs.LogLevel.warn, parseEcsLevel("warning").?);
    try testing.expect(parseEcsLevel("bogus") == null);
}
