//! Virtual keys are relative to a mount. The empty key denotes its root.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const dirname = std.fs.path.dirnamePosix;
pub const basename = std.fs.path.basenamePosix;
pub const extension = std.fs.path.extension;

pub fn normalizeKey(a: Allocator, raw: []const u8) ![]u8 {
    return joinKey(a, "", raw);
}

pub fn joinKey(a: Allocator, base: []const u8, child: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    try out.ensureTotalCapacity(a, base.len + child.len + 1);
    for ([_][]const u8{ base, child }) |part| {
        var it = std.mem.tokenizeAny(u8, part, "/\\");
        while (it.next()) |seg| {
            if (std.mem.eql(u8, seg, ".")) continue;
            if (std.mem.eql(u8, seg, "..")) {
                if (out.items.len == 0) return error.InvalidPath;
                out.shrinkRetainingCapacity(if (dirname(out.items)) |dir| dir.len else 0);
                continue;
            }
            // Reject drive designators and embedded terminators on every host.
            if (std.mem.indexOfAny(u8, seg, ":\x00") != null) return error.InvalidPath;
            if (out.items.len != 0) out.appendAssumeCapacity('/');
            out.appendSliceAssumeCapacity(seg);
        }
    }
    return out.toOwnedSlice(a);
}

pub fn isCanonical(key: []const u8) bool {
    if (key.len == 0) return true;
    if (std.mem.indexOfAny(u8, key, "\\:\x00") != null) return false;
    var parts = std.mem.splitScalar(u8, key, '/');
    while (parts.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return false;
    }
    return true;
}

test "virtual keys normalize separators, root and internal parents" {
    const t = std.testing;
    for ([_][]const u8{ "", ".", "/", "././", "///", "a/.." }) |raw| {
        const key = try normalizeKey(t.allocator, raw);
        defer t.allocator.free(key);
        try t.expectEqualStrings("", key);
    }
    const name = try normalizeKey(t.allocator, ".\\01_black_hole//./bh_01.level.json/");
    defer t.allocator.free(name);
    try t.expectEqualStrings("01_black_hole/bh_01.level.json", name);
    try t.expect(isCanonical(name));
    try t.expectEqualStrings("01_black_hole", dirname(name).?);
    try t.expectEqualStrings("bh_01.level.json", basename(name));
    try t.expectEqualStrings(".json", extension(name));
    const joined = try joinKey(t.allocator, "a/b/", "../c");
    defer t.allocator.free(joined);
    try t.expectEqualStrings("a/c", joined);
    for ([_][]const u8{ "../outside", "sub/../../outside", "a\\..\\..", "C:\\dir", "a\x00b" }) |raw| {
        try t.expect(!isCanonical(raw));
        try t.expectError(error.InvalidPath, normalizeKey(t.allocator, raw));
    }
}
