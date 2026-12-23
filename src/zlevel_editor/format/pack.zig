//! Ordered multi-level pack manifest (`.pack.json`).
const std = @import("std");
const doc = @import("document.zig");

pub const PackManifest = struct {
    schema_version: u32 = doc.CURRENT_SCHEMA_VERSION,
    game: []const u8,
    name: []const u8,
    meta: std.ArrayList(doc.PropEntry) = .empty,
    levels: std.ArrayList([]const u8) = .empty,

    pub fn init(
        allocator: std.mem.Allocator,
        game: []const u8,
        name: []const u8,
    ) std.mem.Allocator.Error!PackManifest {
        const game_copy = try allocator.dupe(u8, game);
        errdefer allocator.free(game_copy);
        const name_copy = try allocator.dupe(u8, name);
        errdefer allocator.free(name_copy);
        return .{
            .schema_version = doc.CURRENT_SCHEMA_VERSION,
            .game = game_copy,
            .name = name_copy,
            .meta = .empty,
            .levels = .empty,
        };
    }

    pub fn deinit(self: *PackManifest, allocator: std.mem.Allocator) void {
        allocator.free(self.game);
        allocator.free(self.name);
        for (self.meta.items) |m| m.deinit(allocator);
        self.meta.deinit(allocator);
        for (self.levels.items) |path| allocator.free(path);
        self.levels.deinit(allocator);
        self.* = undefined;
    }

    pub fn addLevelPath(self: *PackManifest, allocator: std.mem.Allocator, rel_path: []const u8) std.mem.Allocator.Error!void {
        const copy = try allocator.dupe(u8, rel_path);
        errdefer allocator.free(copy);
        try self.levels.append(allocator, copy);
    }

    pub fn setMeta(self: *PackManifest, allocator: std.mem.Allocator, key: []const u8, value: doc.PropValue) std.mem.Allocator.Error!void {
        const cloned = try value.clone(allocator);
        errdefer cloned.deinit(allocator);
        for (self.meta.items) |*m| {
            if (std.mem.eql(u8, m.key, key)) {
                m.value.deinit(allocator);
                m.value = cloned;
                return;
            }
        }
        const key_copy = try allocator.dupe(u8, key);
        errdefer allocator.free(key_copy);
        try self.meta.append(allocator, .{ .key = key_copy, .value = cloned });
    }

    pub fn eql(a: *const PackManifest, b: *const PackManifest) bool {
        if (a.schema_version != b.schema_version) return false;
        if (!std.mem.eql(u8, a.game, b.game)) return false;
        if (!std.mem.eql(u8, a.name, b.name)) return false;
        if (a.meta.items.len != b.meta.items.len) return false;
        for (a.meta.items, b.meta.items) |ma, mb| {
            if (!std.mem.eql(u8, ma.key, mb.key)) return false;
            if (!ma.value.eql(mb.value)) return false;
        }
        if (a.levels.items.len != b.levels.items.len) return false;
        for (a.levels.items, b.levels.items) |la, lb| {
            if (!std.mem.eql(u8, la, lb)) return false;
        }
        return true;
    }
};

const testing = std.testing;

test "PackManifest stores ordered level paths and metadata" {
    const alloc = testing.allocator;
    var pack = try PackManifest.init(alloc, "gravity_sniper", "Cosmic Tour");
    defer pack.deinit(alloc);

    try pack.setMeta(alloc, "author", .{ .string = "stayler" });
    try pack.addLevelPath(alloc, "hole_01.level.json");
    try pack.addLevelPath(alloc, "hole_02.level.json");

    try testing.expectEqual(@as(usize, 2), pack.levels.items.len);
    try testing.expectEqualStrings("hole_01.level.json", pack.levels.items[0]);
    try testing.expectEqualStrings("hole_02.level.json", pack.levels.items[1]);
}
