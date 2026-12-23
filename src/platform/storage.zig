//! Local persistent leaderboard and user settings I/O at the platform boundary.
//!
//! Bridges `gravity_sniper.LeaderboardStore`, `ui/display.DisplayConfig`,
//! `ui/audio.AudioConfig`, and `KeyBindings` to atomic local disk storage via `fs_util`
//! with graceful fallback when files are missing or malformed.
//! Level and pack content discovery/authoring lives in `content_storage.zig`.
const std = @import("std");
const gravity_sniper = @import("gravity_sniper");
const controls = @import("controls.zig");
const fs_util = @import("fs_util.zig");
const ui_audio = @import("../ui/audio.zig");
const ui_display = @import("../ui/display.zig");

pub const LeaderboardStore = gravity_sniper.LeaderboardStore;
pub const DisplayConfig = ui_display.DisplayConfig;
pub const AudioConfig = ui_audio.AudioConfig;
pub const KeyBindings = controls.KeyBindings;
pub const DEFAULT_LEADERBOARD_FILENAME = "gravity_sniper_leaderboard.txt";
pub const DEFAULT_SETTINGS_FILENAME = "gravity_sniper_settings.txt";

pub const LoadedSettings = struct {
    display: DisplayConfig = .{},
    audio: AudioConfig = .{},
    bindings: KeyBindings = KeyBindings.defaults(),
};

/// Loads a per-pack `LeaderboardStore` from `path` (relative to cwd or absolute).
/// Returns an empty `LeaderboardStore` safely if the file does not exist or cannot be read.
pub fn loadLeaderboard(io: std.Io, allocator: std.mem.Allocator, path: []const u8) LeaderboardStore {
    const bytes = fs_util.readBytes(io, allocator, path) catch return LeaderboardStore.init();
    defer allocator.free(bytes);
    return LeaderboardStore.deserialize(allocator, bytes) catch LeaderboardStore.init();
}

/// Persists `store` to `path` (writing to a sibling `.tmp` file first and renaming into place
/// when possible so partial writes never corrupt existing scores).
pub fn saveLeaderboard(io: std.Io, allocator: std.mem.Allocator, path: []const u8, store: *const LeaderboardStore) !void {
    var alloc_writer: std.Io.Writer.Allocating = .init(allocator);
    defer alloc_writer.deinit();
    try store.serialize(&alloc_writer.writer);
    try fs_util.saveBytesAtomic(io, path, alloc_writer.written());
}

/// Loads display settings and keybindings from `path`, falling back cleanly to defaults
/// when the file does not exist or contains corrupt/unrecognized lines.
pub fn loadSettings(io: std.Io, allocator: std.mem.Allocator, path: []const u8) LoadedSettings {
    const bytes = fs_util.readBytes(io, allocator, path) catch return .{};
    defer allocator.free(bytes);
    return deserializeSettings(bytes);
}

/// Persists display settings, audio settings, and keybindings atomically to `path`.
pub fn saveSettings(
    io: std.Io,
    allocator: std.mem.Allocator,
    path: []const u8,
    display_cfg: DisplayConfig,
    audio_cfg: AudioConfig,
    bindings: *const KeyBindings,
) !void {
    var alloc_writer: std.Io.Writer.Allocating = .init(allocator);
    defer alloc_writer.deinit();
    try serializeSettings(display_cfg, audio_cfg, bindings, &alloc_writer.writer);
    try fs_util.saveBytesAtomic(io, path, alloc_writer.written());
}

pub fn serializeSettings(
    display_cfg: DisplayConfig,
    audio_cfg: AudioConfig,
    bindings: *const KeyBindings,
    writer: anytype,
) !void {
    try writer.writeAll("# Gravity Sniper settings\n");
    try ui_display.serializeDisplayConfig(display_cfg, writer);
    try ui_audio.serializeAudioConfig(audio_cfg, writer);
    for (controls.GameAction.all) |action| {
        try writer.print("bind.{s}={d}\n", .{ @tagName(action), bindings.get(action) });
    }
}

pub fn deserializeSettings(bytes: []const u8) LoadedSettings {
    var out: LoadedSettings = .{};
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..eq], " \t");
        const val = std.mem.trim(u8, line[eq + 1 ..], " \t");

        if (ui_display.parseDisplayLine(&out.display, key, val)) continue;
        if (ui_audio.parseAudioLine(&out.audio, key, val)) continue;

        if (std.mem.startsWith(u8, key, "bind.")) {
            const action_name = key["bind.".len..];
            if (std.meta.stringToEnum(controls.GameAction, action_name)) |action| {
                if (std.fmt.parseInt(c_int, val, 10)) |keycode| {
                    _ = out.bindings.rebind(action, keycode);
                } else |_| {}
            }
        }
    }
    return out;
}

// ====================================================================
// TESTS
// ====================================================================

const testing = std.testing;

test "storage - referenced fs_util and content_storage test suites" {
    _ = fs_util;
    _ = @import("content_storage.zig");
}

test "storage - per-pack leaderboard save and load round-trip cleanly and missing file falls back empty" {
    const io = testing.io;
    const alloc = testing.allocator;
    const fixtures = gravity_sniper.test_fixtures;

    var missing = loadLeaderboard(io, alloc, "/tmp/gravity_sniper_nonexistent_lb_test.txt");
    defer missing.deinit(alloc);
    try testing.expectEqual(@as(usize, 0), missing.packs.items.len);

    var pack10 = try fixtures.createTestPack(alloc);
    defer pack10.deinit(alloc);
    var pack3 = try fixtures.createMiniPack(alloc, "01_black_hole", "Chapter 1", 1);
    defer pack3.deinit(alloc);

    var store = LeaderboardStore.init();
    defer store.deinit(alloc);
    _ = try store.recordCourseRun(alloc, &pack10, .course, "ZIG", &.{ 2, 2, 3, 2, 3, 3, 3, 3, 4, 3 });
    _ = try store.recordCourseRun(alloc, &pack10, .course, "ACE", &.{ 1, 2, 2, 3, 3, 3, 2, 3, 3, 4 });
    _ = try store.recordCourseRun(alloc, &pack3, .course, "SOLO", &.{ 2, 2, 2 });

    const test_path = "/tmp/gravity_sniper_lb_roundtrip_test.txt";
    defer std.Io.Dir.deleteFileAbsolute(io, test_path) catch {};

    try saveLeaderboard(io, alloc, test_path, &store);
    var loaded = loadLeaderboard(io, alloc, test_path);
    defer loaded.deinit(alloc);

    const b10 = loaded.findPack(pack10.idSlice()).?;
    try testing.expectEqual(@as(usize, 2), b10.course_board.count);
    try testing.expectEqualStrings("ACE", b10.course_board.slice()[0].name.slice());
    try testing.expectEqual(@as(u32, 26), b10.course_board.slice()[0].strokes);
    try testing.expectEqual(@as(u32, 1), b10.stage_boards[0].slice()[0].strokes);

    const b3 = loaded.findPack("01_black_hole").?;
    try testing.expectEqual(@as(usize, 1), b3.course_board.count);
    try testing.expectEqual(@as(u32, 6), b3.course_board.slice()[0].strokes);
}

test "storage - settings save and load round-trip display, audio, and keybindings, and fall back safely" {
    const io = testing.io;
    const missing = loadSettings(io, testing.allocator, "/tmp/gravity_sniper_nonexistent_settings_test.txt");
    try testing.expect(missing.display.eql(.{}));
    try testing.expect(missing.audio.eql(.{}));
    try testing.expectEqual(controls.defaultKey(.fire), missing.bindings.get(.fire));

    var kb = KeyBindings.defaults();
    try testing.expect(kb.rebind(.fire, @import("c.zig").rl.KEY_F));
    try testing.expect(kb.rebind(.aim_ccw, @import("c.zig").rl.KEY_LEFT));

    const cfg: DisplayConfig = .{
        .window_mode = .borderless,
        .window_resolution = .{ .width = 2560, .height = 1440 },
        .render_scale = .p150,
        .ui_scale = .p175,
    };
    const audio_cfg: AudioConfig = .{
        .master_volume = 65,
        .music_volume = 40,
        .sfx_volume = 95,
        .master_muted = false,
        .music_muted = true,
        .sfx_muted = false,
    };

    const test_path = "/tmp/gravity_sniper_settings_roundtrip_test.txt";
    defer std.Io.Dir.deleteFileAbsolute(io, test_path) catch {};

    try saveSettings(io, testing.allocator, test_path, cfg, audio_cfg, &kb);
    const loaded = loadSettings(io, testing.allocator, test_path);

    try testing.expect(loaded.display.eql(cfg));
    try testing.expect(loaded.audio.eql(audio_cfg));
    try testing.expectEqual(@as(c_int, @import("c.zig").rl.KEY_F), loaded.bindings.get(.fire));
    try testing.expectEqual(@as(c_int, @import("c.zig").rl.KEY_LEFT), loaded.bindings.get(.aim_ccw));

    const legacy = deserializeSettings("window_mode=windowed\nui_scale=125\n");
    try testing.expect(legacy.audio.eql(.{}));
    try testing.expectEqual(ui_display.UiScalePreset.p125, legacy.display.ui_scale);

    const corrupt_path = "/tmp/gravity_sniper_settings_corrupt_test.txt";
    defer std.Io.Dir.deleteFileAbsolute(io, corrupt_path) catch {};
    try fs_util.writeBytesDirect(
        io,
        corrupt_path,
        "not valid\nwindow_mode=bogus\naudio.master_volume=999\naudio.music_muted=wat\nbind.fire=xyz\n",
    );
    const corrupt = loadSettings(io, testing.allocator, corrupt_path);
    try testing.expect(corrupt.display.eql(.{}));
    try testing.expect(corrupt.audio.eql(.{}));
    try testing.expectEqual(controls.defaultKey(.fire), corrupt.bindings.get(.fire));
}
