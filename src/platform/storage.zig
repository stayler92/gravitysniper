//! Local persistent leaderboard file I/O at the platform boundary.
//!
//! Bridges `gravity_sniper.LeaderboardStore`'s pure headless serializer/deserializer
//! to local disk storage with graceful fallback when the file is missing or malformed.
const std = @import("std");
const gravity_sniper = @import("gravity_sniper");

pub const LeaderboardStore = gravity_sniper.LeaderboardStore;
pub const DEFAULT_LEADERBOARD_FILENAME = "gravity_sniper_leaderboard.txt";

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
    const payload = alloc_writer.written();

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
