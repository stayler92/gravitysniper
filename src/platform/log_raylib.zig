//! Process-global Raylib C `TraceLog` callback bridge.
//!
//! Isolates Raylib's global diagnostic hook (shared across windowing, audio,
//! shaders, and texture loading) outside `render_raylib.zig`.
const std = @import("std");
const rl = @import("c.zig").rl;

pub const TraceLogSink = *const fn (level: []const u8, message: []const u8) void;

const TraceLogFn = @typeInfo(@typeInfo(rl.TraceLogCallback).optional.child).pointer.child;
const VaListArg = @typeInfo(TraceLogFn).@"fn".param_types[2].?;
extern "c" fn vsnprintf(buf: [*]u8, size: usize, fmt: [*:0]const u8, ap: VaListArg) c_int;

var active_trace_sink: ?TraceLogSink = null;

/// Installs or clears a Zig callback receiving Raylib C `TraceLog` messages so
/// headless/JSONL debug sessions never leak Raylib diagnostics onto `stdout`.
pub fn setTraceLogSink(sink: ?TraceLogSink) void {
    active_trace_sink = sink;
    if (sink != null) {
        rl.SetTraceLogCallback(raylibTraceCallback);
    } else {
        rl.SetTraceLogCallback(null);
    }
}

fn raylibTraceCallback(log_level: c_int, text: [*c]const u8, args: VaListArg) callconv(.c) void {
    const sink = active_trace_sink orelse return;
    if (text == null) return;
    const level: []const u8 = switch (log_level) {
        rl.LOG_TRACE => "trace",
        rl.LOG_DEBUG => "debug",
        rl.LOG_INFO => "info",
        rl.LOG_WARNING => "warn",
        rl.LOG_ERROR => "err",
        rl.LOG_FATAL => "fatal",
        else => "info",
    };
    var buf: [1024]u8 = undefined;
    const n = vsnprintf(&buf, buf.len, text, args);
    if (n <= 0) return;
    const len: usize = @min(@as(usize, @intCast(n)), buf.len - 1);
    const trimmed = std.mem.trimEnd(u8, buf[0..len], "\r\n");
    if (trimmed.len > 0) sink(level, trimmed);
}

test "setTraceLogSink intercepts formatted Raylib TraceLog calls without touching stdout" {
    const Capture = struct {
        var last_level: [16]u8 = undefined;
        var last_level_len: usize = 0;
        var last_msg: [256]u8 = undefined;
        var last_msg_len: usize = 0;

        fn onLog(level: []const u8, msg: []const u8) void {
            last_level_len = @min(level.len, last_level.len);
            @memcpy(last_level[0..last_level_len], level[0..last_level_len]);
            last_msg_len = @min(msg.len, last_msg.len);
            @memcpy(last_msg[0..last_msg_len], msg[0..last_msg_len]);
        }
    };

    setTraceLogSink(Capture.onLog);
    defer setTraceLogSink(null);

    rl.TraceLog(rl.LOG_WARNING, "shader err line=%d", @as(c_int, 17));
    try std.testing.expectEqualStrings("warn", Capture.last_level[0..Capture.last_level_len]);
    try std.testing.expectEqualStrings("shader err line=17", Capture.last_msg[0..Capture.last_msg_len]);
}
