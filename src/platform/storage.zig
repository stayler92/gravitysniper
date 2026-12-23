//! Local persistent leaderboard and user settings file I/O at the platform boundary.
//!
//! Bridges `gravity_sniper.LeaderboardStore`, `ui/display.DisplayConfig`,
//! `ui/audio.AudioConfig`, and `KeyBindings` to atomic local disk storage with
//! graceful fallback when files are missing or malformed.
const std = @import("std");
const gravity_sniper = @import("gravity_sniper");
const zlevel = @import("zlevel_editor");
const controls = @import("controls.zig");
const ui_audio = @import("../ui/audio.zig");
const ui_display = @import("../ui/display.zig");

pub const LeaderboardStore = gravity_sniper.LeaderboardStore;
pub const DisplayConfig = ui_display.DisplayConfig;
pub const AudioConfig = ui_audio.AudioConfig;
pub const KeyBindings = controls.KeyBindings;
pub const DEFAULT_LEADERBOARD_FILENAME = "gravity_sniper_leaderboard.txt";
pub const DEFAULT_SETTINGS_FILENAME = "gravity_sniper_settings.txt";
pub const DEFAULT_LEVELS_DIR = "levels";

pub const LevelLoadError = zlevel.format.json.ParseError || error{IoError};

pub const LoadedSettings = struct {
    display: DisplayConfig = .{},
    audio: AudioConfig = .{},
    bindings: KeyBindings = KeyBindings.defaults(),
};

/// Loads a `LeaderboardStore` from `path` (relative to cwd or absolute).
/// Returns an empty `LeaderboardStore` safely if the file does not exist or cannot be read.
pub fn loadLeaderboard(io: std.Io, allocator: std.mem.Allocator, path: []const u8) LeaderboardStore {
    const bytes = readBytes(io, allocator, path) catch return LeaderboardStore.init();
    defer allocator.free(bytes);
    return LeaderboardStore.deserialize(bytes);
}

/// Persists `store` to `path` (writing to a sibling `.tmp` file first and renaming into place
/// when possible so partial writes never corrupt existing scores).
pub fn saveLeaderboard(io: std.Io, allocator: std.mem.Allocator, path: []const u8, store: *const LeaderboardStore) !void {
    var alloc_writer: std.Io.Writer.Allocating = .init(allocator);
    defer alloc_writer.deinit();
    try store.serialize(&alloc_writer.writer);
    try saveBytesAtomic(io, path, alloc_writer.written());
}

/// Loads display settings and keybindings from `path`, falling back cleanly to defaults
/// when the file does not exist or contains corrupt/unrecognized lines.
pub fn loadSettings(io: std.Io, allocator: std.mem.Allocator, path: []const u8) LoadedSettings {
    const bytes = readBytes(io, allocator, path) catch return .{};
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
    try saveBytesAtomic(io, path, alloc_writer.written());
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

/// Formats the structured save slot path (e.g. `levels/custom_01.level.json`).
pub fn formatLevelSlotPath(buf: []u8, slot: u32) []const u8 {
    const clamped = std.math.clamp(slot, 1, 99);
    return std.fmt.bufPrint(buf, "{s}/custom_{d:0>2}.level.json", .{ DEFAULT_LEVELS_DIR, clamped }) catch "custom_01.level.json";
}

/// Serializes `level` as `.level.json` and writes it atomically to `path`.
pub fn saveLevelJson(
    io: std.Io,
    allocator: std.mem.Allocator,
    path: []const u8,
    level: *const zlevel.format.Level,
) !void {
    if (!std.fs.path.isAbsolute(path)) {
        if (std.fs.path.dirname(path)) |dir_name| {
            if (dir_name.len > 0) {
                std.Io.Dir.cwd().createDirPath(io, dir_name) catch {};
            }
        }
    }
    const payload = try zlevel.format.json.serializeLevel(allocator, level);
    defer allocator.free(payload);
    try saveBytesAtomic(io, path, payload);
}

/// Reads and parses a `.level.json` file from `path`.
/// Returns a typed error if the file is missing, unreadable, or malformed.
pub fn loadLevelJson(
    io: std.Io,
    allocator: std.mem.Allocator,
    path: []const u8,
) LevelLoadError!zlevel.format.Level {
    const bytes = readBytes(io, allocator, path) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.IoError,
    };
    defer allocator.free(bytes);
    return try zlevel.format.json.parseLevel(allocator, bytes);
}

fn saveBytesAtomic(io: std.Io, path: []const u8, payload: []const u8) !void {
    var tmp_buf: [512]u8 = undefined;
    const tmp_path = std.fmt.bufPrint(&tmp_buf, "{s}.tmp", .{path}) catch {
        try writeBytesDirect(io, path, payload);
        return;
    };

    try writeBytesDirect(io, tmp_path, payload);
    if (std.fs.path.isAbsolute(path)) {
        std.Io.Dir.renameAbsolute(tmp_path, path, io) catch {
            try writeBytesDirect(io, path, payload);
        };
    } else {
        std.Io.Dir.cwd().rename(tmp_path, std.Io.Dir.cwd(), path, io) catch {
            try writeBytesDirect(io, path, payload);
        };
    }
}

fn readBytes(io: std.Io, allocator: std.mem.Allocator, path: []const u8) ![]u8 {
    if (std.fs.path.isAbsolute(path)) {
        var file = try std.Io.Dir.openFileAbsolute(io, path, .{});
        defer file.close(io);
        var buf: [4096]u8 = undefined;
        var reader = file.reader(io, &buf);
        return try reader.interface.allocRemaining(allocator, .limited(256 * 1024));
    }
    return try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(256 * 1024));
}

fn writeBytesDirect(io: std.Io, path: []const u8, bytes: []const u8) !void {
    if (std.fs.path.isAbsolute(path)) {
        var file = try std.Io.Dir.createFileAbsolute(io, path, .{ .truncate = true });
        defer file.close(io);
        var buf: [4096]u8 = undefined;
        var writer = file.writer(io, &buf);
        try writer.interface.writeAll(bytes);
        try writer.interface.flush();
        return;
    }
    var file = try std.Io.Dir.cwd().createFile(io, path, .{ .truncate = true });
    defer file.close(io);
    var buf: [4096]u8 = undefined;
    var writer = file.writer(io, &buf);
    try writer.interface.writeAll(bytes);
    try writer.interface.flush();
}

// ====================================================================
// TESTS
// ====================================================================

const testing = std.testing;

test "storage - leaderboard save and load round-trip cleanly and missing file falls back empty" {
    const io = testing.io;
    const missing = loadLeaderboard(io, testing.allocator, "/tmp/gravity_sniper_nonexistent_lb_test.txt");
    try testing.expectEqual(@as(usize, 0), missing.course_board.count);

    var store = LeaderboardStore.init();
    _ = store.recordCourseRun(.course, "ZIG", .{ 2, 2, 3, 2, 3, 3, 3, 3, 4, 3 });
    _ = store.recordCourseRun(.course, "ACE", .{ 1, 2, 2, 3, 3, 3, 2, 3, 3, 4 });

    const test_path = "/tmp/gravity_sniper_lb_roundtrip_test.txt";
    defer std.Io.Dir.deleteFileAbsolute(io, test_path) catch {};

    try saveLeaderboard(io, testing.allocator, test_path, &store);
    const loaded = loadLeaderboard(io, testing.allocator, test_path);

    try testing.expectEqual(@as(usize, 2), loaded.course_board.count);
    try testing.expectEqualStrings("ACE", loaded.course_board.slice()[0].name.slice());
    try testing.expectEqual(@as(u32, 26), loaded.course_board.slice()[0].strokes);
    try testing.expectEqual(@as(u32, 1), loaded.stage_boards[0].slice()[0].strokes);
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

    // Legacy file without audio.* keys loads cleanly with default AudioConfig.
    const legacy = deserializeSettings("window_mode=windowed\nui_scale=125\n");
    try testing.expect(legacy.audio.eql(.{}));
    try testing.expectEqual(ui_display.UiScalePreset.p125, legacy.display.ui_scale);

    // Corrupt file falls back cleanly without crashing.
    const corrupt_path = "/tmp/gravity_sniper_settings_corrupt_test.txt";
    defer std.Io.Dir.deleteFileAbsolute(io, corrupt_path) catch {};
    try writeBytesDirect(
        io,
        corrupt_path,
        "not valid\nwindow_mode=bogus\naudio.master_volume=999\naudio.music_muted=wat\nbind.fire=xyz\n",
    );
    const corrupt = loadSettings(io, testing.allocator, corrupt_path);
    try testing.expect(corrupt.display.eql(.{}));
    try testing.expect(corrupt.audio.eql(.{}));
    try testing.expectEqual(controls.defaultKey(.fire), corrupt.bindings.get(.fire));
}

test "storage - level JSON atomic save, reload, missing and malformed fallbacks" {
    const io = testing.io;
    const alloc = testing.allocator;

    // Missing file returns IoError cleanly
    try testing.expectError(
        error.IoError,
        loadLevelJson(io, alloc, "/tmp/gravity_sniper_nonexistent_level.level.json"),
    );

    // Save & reload a converted shipped hole atomically
    const hole = gravity_sniper.course.holeByIndex(9);
    var lvl = try gravity_sniper.level_adapter.holeSpecToLevel(alloc, &hole);
    defer lvl.deinit(alloc);

    const test_path = "/tmp/gravity_sniper_level_roundtrip_test.level.json";
    defer std.Io.Dir.deleteFileAbsolute(io, test_path) catch {};

    try saveLevelJson(io, alloc, test_path, &lvl);

    var reloaded = try loadLevelJson(io, alloc, test_path);
    defer reloaded.deinit(alloc);
    try testing.expect(lvl.eql(&reloaded));

    // Malformed JSON returns parse error without leaking
    const bad_path = "/tmp/gravity_sniper_level_bad_test.level.json";
    defer std.Io.Dir.deleteFileAbsolute(io, bad_path) catch {};
    try writeBytesDirect(io, bad_path, "{ not valid json !!!");
    try testing.expectError(error.InvalidJson, loadLevelJson(io, alloc, bad_path));
}
