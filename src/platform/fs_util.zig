//! Raylib-free, pure-`std` filesystem and path normalization utilities for local persistence.
const std = @import("std");

/// Maximum file size read into memory by `readBytes` (1 MiB).
pub const MAX_READ_BYTES: usize = 1024 * 1024;

/// Ensures the parent directory of `path` exists (best-effort).
pub fn ensureParentDir(io: std.Io, path: []const u8) void {
    if (std.fs.path.dirname(path)) |dir_name| {
        if (dir_name.len > 0) {
            std.Io.Dir.cwd().createDirPath(io, dir_name) catch {};
        }
    }
}

/// Writes `payload` to a sibling `.tmp` file first and renames it into `path` atomically
/// when possible so partial writes never corrupt existing data.
pub fn saveBytesAtomic(io: std.Io, path: []const u8, payload: []const u8) !void {
    var tmp_buf: [512]u8 = undefined;
    const tmp_path = std.fmt.bufPrint(&tmp_buf, "{s}.tmp", .{path}) catch {
        try writeBytesDirect(io, path, payload);
        return;
    };

    try writeBytesDirect(io, tmp_path, payload);
    if (std.fs.path.isAbsolute(path)) {
        std.Io.Dir.renameAbsolute(tmp_path, path, io) catch {
            std.Io.Dir.deleteFileAbsolute(io, tmp_path) catch {};
            try writeBytesDirect(io, path, payload);
        };
    } else {
        std.Io.Dir.cwd().rename(tmp_path, std.Io.Dir.cwd(), path, io) catch {
            std.Io.Dir.cwd().deleteFile(io, tmp_path) catch {};
            try writeBytesDirect(io, path, payload);
        };
    }
}

/// Reads an entire file at `path` (relative to cwd or absolute) into an owned buffer.
pub fn readBytes(io: std.Io, allocator: std.mem.Allocator, path: []const u8) ![]u8 {
    if (std.fs.path.isAbsolute(path)) {
        var file = try std.Io.Dir.openFileAbsolute(io, path, .{});
        defer file.close(io);
        var buf: [4096]u8 = undefined;
        var reader = file.reader(io, &buf);
        return try reader.interface.allocRemaining(allocator, .limited(MAX_READ_BYTES));
    }
    return try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(MAX_READ_BYTES));
}

/// Reads an entire file at `path` into an owned NUL-terminated buffer (e.g. GLSL shader source).
pub fn readFileZ(io: std.Io, allocator: std.mem.Allocator, path: []const u8) ![:0]u8 {
    const bytes = try readBytes(io, allocator, path);
    defer allocator.free(bytes);
    const out = try allocator.allocSentinel(u8, bytes.len, 0);
    @memcpy(out, bytes);
    return out;
}

/// Writes `bytes` directly to `path` (truncating any existing file).
pub fn writeBytesDirect(io: std.Io, path: []const u8, bytes: []const u8) !void {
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

/// Returns true if a readable file exists at `path` (relative to cwd or absolute).
pub fn fileExists(io: std.Io, path: []const u8) bool {
    if (std.fs.path.isAbsolute(path)) {
        var f = std.Io.Dir.openFileAbsolute(io, path, .{}) catch return false;
        f.close(io);
        return true;
    }
    var f = std.Io.Dir.cwd().openFile(io, path, .{}) catch return false;
    f.close(io);
    return true;
}

/// Joins `base` and `child` with a forward slash `'/'`, avoiding duplicate separators and
/// redundant `"."` prefixes.
pub fn joinSlashPath(
    allocator: std.mem.Allocator,
    base: []const u8,
    child: []const u8,
) std.mem.Allocator.Error![]u8 {
    const clean_child = std.mem.trimStart(u8, child, "/\\");
    if (base.len == 0 or std.mem.eql(u8, base, ".")) {
        return allocator.dupe(u8, clean_child);
    }
    const trimmed = std.mem.trimEnd(u8, base, "/\\");
    if (trimmed.len == 0) {
        return std.fmt.allocPrint(allocator, "/{s}", .{clean_child});
    }
    if (std.mem.eql(u8, trimmed, ".")) {
        return allocator.dupe(u8, clean_child);
    }
    return std.fmt.allocPrint(allocator, "{s}/{s}", .{ trimmed, clean_child });
}

/// Normalizes a relative or absolute path into canonical forward-slash form:
/// - converts `\` to `/`
/// - collapses redundant `//`
/// - strips leading `./` (and redundant `.`) segments
/// - trims trailing `/` unless root `"/"`
pub fn normalizeRelPath(
    allocator: std.mem.Allocator,
    raw: []const u8,
) std.mem.Allocator.Error![]u8 {
    if (raw.len == 0) return allocator.dupe(u8, "");

    const is_abs = raw[0] == '/' or raw[0] == '\\';
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, raw.len);

    var it = std.mem.tokenizeAny(u8, raw, "/\\");
    while (it.next()) |seg| {
        if (std.mem.eql(u8, seg, ".")) continue;
        if (is_abs or out.items.len > 0) {
            try out.append(allocator, '/');
        }
        try out.appendSlice(allocator, seg);
    }

    if (out.items.len == 0) {
        try out.append(allocator, if (is_abs) '/' else '.');
    }

    return out.toOwnedSlice(allocator);
}

// ====================================================================
// TESTS
// ====================================================================

const testing = std.testing;

test "fs_util - normalizeRelPath strips leading ./, converts backslashes, collapses //, preserves root" {
    const alloc = testing.allocator;

    const cases = [_]struct { in: []const u8, expected: []const u8 }{
        .{ .in = "", .expected = "" },
        .{ .in = "/", .expected = "/" },
        .{ .in = "///", .expected = "/" },
        .{ .in = ".", .expected = "." },
        .{ .in = "./", .expected = "." },
        .{ .in = "././", .expected = "." },
        .{ .in = "./levels", .expected = "levels" },
        .{ .in = "././levels/", .expected = "levels" },
        .{ .in = "levels//01_black_hole\\bh_01.level.json", .expected = "levels/01_black_hole/bh_01.level.json" },
        .{ .in = ".\\levels\\01_black_hole\\./bh_01.level.json/", .expected = "levels/01_black_hole/bh_01.level.json" },
        .{ .in = "/tmp//foo/bar/", .expected = "/tmp/foo/bar" },
        .{ .in = "../levels/a.level.json", .expected = "../levels/a.level.json" },
    };

    for (cases) |c| {
        const actual = try normalizeRelPath(alloc, c.in);
        defer alloc.free(actual);
        try testing.expectEqualStrings(c.expected, actual);
    }
}

test "fs_util - joinSlashPath handles relative, dot, trailing slash, and root bases" {
    const alloc = testing.allocator;

    const cases = [_]struct { base: []const u8, child: []const u8, expected: []const u8 }{
        .{ .base = "", .child = "a.json", .expected = "a.json" },
        .{ .base = ".", .child = "levels", .expected = "levels" },
        .{ .base = "./", .child = "levels", .expected = "levels" },
        .{ .base = "levels/", .child = "01_black_hole", .expected = "levels/01_black_hole" },
        .{ .base = "/", .child = "tmp", .expected = "/tmp" },
        .{ .base = "/tmp/pack", .child = "/h01.level.json", .expected = "/tmp/pack/h01.level.json" },
    };

    for (cases) |c| {
        const actual = try joinSlashPath(alloc, c.base, c.child);
        defer alloc.free(actual);
        try testing.expectEqualStrings(c.expected, actual);
    }
}

test "fs_util - saveBytesAtomic, readBytes, and fileExists round-trip cleanly" {
    const io = testing.io;
    const alloc = testing.allocator;
    const path = "/tmp/gravity_sniper_fs_util_atomic_test.txt";
    defer std.Io.Dir.deleteFileAbsolute(io, path) catch {};
    std.Io.Dir.deleteFileAbsolute(io, path) catch {};

    try testing.expect(!fileExists(io, path));
    try saveBytesAtomic(io, path, "hello atomic world\n");
    try testing.expect(fileExists(io, path));

    const content = try readBytes(io, alloc, path);
    defer alloc.free(content);
    try testing.expectEqualStrings("hello atomic world\n", content);
}
