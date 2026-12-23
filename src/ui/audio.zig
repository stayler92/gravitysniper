//! Pure-Zig audio configuration (`AudioConfig`) and tolerant human-readable
//! key-value serialization (zero `zaudio`, Raylib, or platform imports).

const std = @import("std");

pub const VOLUME_STEP: u8 = 5;

pub const AudioChannel = enum {
    master,
    music,
    sfx,

    pub const all = [_]AudioChannel{ .master, .music, .sfx };

    pub fn label(self: AudioChannel) []const u8 {
        return switch (self) {
            .master => "Master Volume",
            .music => "Music Volume",
            .sfx => "SFX Volume",
        };
    }

    pub fn parse(text: []const u8) ?AudioChannel {
        if (std.ascii.eqlIgnoreCase(text, "master")) return .master;
        if (std.ascii.eqlIgnoreCase(text, "music")) return .music;
        if (std.ascii.eqlIgnoreCase(text, "sfx")) return .sfx;
        return null;
    }
};

pub const AudioConfig = struct {
    master_volume: u8 = 80,
    music_volume: u8 = 70,
    sfx_volume: u8 = 85,
    master_muted: bool = false,
    music_muted: bool = false,
    sfx_muted: bool = false,

    pub fn eql(a: AudioConfig, b: AudioConfig) bool {
        return a.master_volume == b.master_volume and
            a.music_volume == b.music_volume and
            a.sfx_volume == b.sfx_volume and
            a.master_muted == b.master_muted and
            a.music_muted == b.music_muted and
            a.sfx_muted == b.sfx_muted;
    }

    pub fn volume(self: AudioConfig, channel: AudioChannel) u8 {
        return switch (channel) {
            .master => self.master_volume,
            .music => self.music_volume,
            .sfx => self.sfx_volume,
        };
    }

    pub fn setVolume(self: *AudioConfig, channel: AudioChannel, percent: u8) void {
        const clamped: u8 = @min(percent, 100);
        switch (channel) {
            .master => self.master_volume = clamped,
            .music => self.music_volume = clamped,
            .sfx => self.sfx_volume = clamped,
        }
    }

    pub fn steppedVolume(self: AudioConfig, channel: AudioChannel, delta: i32) u8 {
        const cur: i32 = @intCast(self.volume(channel));
        const next = std.math.clamp(cur + delta * @as(i32, VOLUME_STEP), 0, 100);
        return @intCast(next);
    }

    pub fn isMuted(self: AudioConfig, channel: AudioChannel) bool {
        return switch (channel) {
            .master => self.master_muted,
            .music => self.music_muted,
            .sfx => self.sfx_muted,
        };
    }

    pub fn setMuted(self: *AudioConfig, channel: AudioChannel, muted: bool) void {
        switch (channel) {
            .master => self.master_muted = muted,
            .music => self.music_muted = muted,
            .sfx => self.sfx_muted = muted,
        }
    }

    pub fn toggleMuted(self: *AudioConfig, channel: AudioChannel) void {
        self.setMuted(channel, !self.isMuted(channel));
    }

    /// Returns the normalized linear gain in `[0.0, 1.0]` for `channel` (independent of mute flag).
    pub fn gain(self: AudioConfig, channel: AudioChannel) f32 {
        return @as(f32, @floatFromInt(@min(self.volume(channel), 100))) / 100.0;
    }
};

fn parsePercent(val: []const u8) ?u8 {
    const parsed = std.fmt.parseInt(u16, val, 10) catch return null;
    if (parsed > 100) return null;
    return @intCast(parsed);
}

fn parseBool(val: []const u8) ?bool {
    if (std.ascii.eqlIgnoreCase(val, "true") or std.mem.eql(u8, val, "1")) return true;
    if (std.ascii.eqlIgnoreCase(val, "false") or std.mem.eql(u8, val, "0")) return false;
    return null;
}

/// Writes `AudioConfig` key=value lines into `writer`.
pub fn serializeAudioConfig(config: AudioConfig, writer: anytype) !void {
    try writer.print("audio.master_volume={d}\n", .{@min(config.master_volume, 100)});
    try writer.print("audio.music_volume={d}\n", .{@min(config.music_volume, 100)});
    try writer.print("audio.sfx_volume={d}\n", .{@min(config.sfx_volume, 100)});
    try writer.print("audio.master_muted={s}\n", .{if (config.master_muted) "true" else "false"});
    try writer.print("audio.music_muted={s}\n", .{if (config.music_muted) "true" else "false"});
    try writer.print("audio.sfx_muted={s}\n", .{if (config.sfx_muted) "true" else "false"});
}

/// Parses a single `key=value` settings line into `config`. Returns `true` if recognized.
pub fn parseAudioLine(config: *AudioConfig, key: []const u8, val: []const u8) bool {
    if (std.mem.eql(u8, key, "audio.master_volume")) {
        if (parsePercent(val)) |v| config.master_volume = v;
        return true;
    }
    if (std.mem.eql(u8, key, "audio.music_volume")) {
        if (parsePercent(val)) |v| config.music_volume = v;
        return true;
    }
    if (std.mem.eql(u8, key, "audio.sfx_volume")) {
        if (parsePercent(val)) |v| config.sfx_volume = v;
        return true;
    }
    if (std.mem.eql(u8, key, "audio.master_muted")) {
        if (parseBool(val)) |m| config.master_muted = m;
        return true;
    }
    if (std.mem.eql(u8, key, "audio.music_muted")) {
        if (parseBool(val)) |m| config.music_muted = m;
        return true;
    }
    if (std.mem.eql(u8, key, "audio.sfx_muted")) {
        if (parseBool(val)) |m| config.sfx_muted = m;
        return true;
    }
    return false;
}

/// Deserializes a multi-line text buffer into an `AudioConfig`, ignoring unknown
/// or malformed entries and falling back to safe defaults for missing fields.
pub fn deserializeAudioConfig(bytes: []const u8) AudioConfig {
    var cfg: AudioConfig = .{};
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..eq], " \t");
        const val = std.mem.trim(u8, line[eq + 1 ..], " \t");
        _ = parseAudioLine(&cfg, key, val);
    }
    return cfg;
}

// ====================================================================
// TESTS
// ====================================================================

const testing = std.testing;

test "AudioConfig clamps volumes, steps cleanly, and round-trips serialization" {
    var cfg: AudioConfig = .{};
    cfg.setVolume(.master, 150);
    try testing.expectEqual(@as(u8, 100), cfg.master_volume);
    cfg.setVolume(.music, 45);
    cfg.setVolume(.sfx, 0);
    cfg.toggleMuted(.music);
    try testing.expect(cfg.music_muted);
    try testing.expectApproxEqAbs(@as(f32, 0.45), cfg.gain(.music), 1e-5);
    try testing.expectEqual(@as(u8, 50), cfg.steppedVolume(.music, 1));
    try testing.expectEqual(@as(u8, 0), cfg.steppedVolume(.sfx, -1));

    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try serializeAudioConfig(cfg, &out.writer);

    const parsed = deserializeAudioConfig(out.written());
    try testing.expect(cfg.eql(parsed));
}

test "AudioConfig deserialization falls back safely on corrupt or out-of-range values" {
    const garbage =
        \\# corrupt audio settings
        \\audio.master_volume=250
        \\audio.music_volume=-10
        \\audio.sfx_volume=loud
        \\audio.master_muted=maybe
        \\audio.music_muted=notabool
        \\audio.sfx_muted=42
        \\audio.unknown_channel=50
    ;
    const parsed = deserializeAudioConfig(garbage);
    try testing.expect(parsed.eql(.{}));
}
