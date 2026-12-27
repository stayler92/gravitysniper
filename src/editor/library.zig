//! A generation borrows canonical paths and diagnostics from one complete enumeration.
const std = @import("std");
const storage = @import("../platform/content_storage.zig");
const Item = @import("../ui/editor_contract.zig").ExplorerItem;
const z = @import("zstorage");

fn visible(path: []const u8) bool {
    return path[0] != '.' and std.mem.indexOf(u8, path, "/.") == null;
}

// Preorder by path components. Descendants inherit the folder's sort position.
fn less(_: void, a: Item, b: Item) bool {
    var left = std.mem.splitScalar(u8, a.path, '/');
    var right = std.mem.splitScalar(u8, b.path, '/');
    while (left.next()) |x| {
        const y = right.next() orelse return false;
        const xd = a.folder or left.peek() != null;
        const yd = b.folder or right.peek() != null;
        if (xd != yd) return xd;
        if (!std.mem.eql(u8, x, y)) {
            const order = std.ascii.orderIgnoreCase(x, y);
            return if (order == .eq) std.mem.lessThan(u8, x, y) else order == .lt;
        }
    }
    return right.peek() != null;
}

pub const EditorLibrary = struct {
    discovery: ?storage.DiscoveryResult = null,
    entries: []const Item = &.{},
    generation: u64 = 0,

    pub fn deinit(self: *EditorLibrary) void {
        if (self.discovery) |*d| d.deinit();
        self.* = .{};
    }
    pub fn refresh(self: *EditorLibrary, store: storage.Store) !void {
        var disc = try store.discoverLevels();
        errdefer disc.deinit();
        const a = disc.arena.allocator();
        var views: std.ArrayList(Item) = .empty;
        for (disc.inventory) |e| {
            if (e.meta.kind == .dir and visible(e.key)) try views.append(a, .{ .path = e.key, .name = z.path.basename(e.key), .folder = true });
        }
        for (disc.levels.items) |file| {
            if (!visible(file.path)) continue;
            try views.append(a, .{ .path = file.path, .id = file.id, .name = file.name, .par = file.par, .valid = file.error_msg.len == 0, .diagnostic = file.duplicate_warning orelse file.error_msg });
        }
        std.mem.sort(Item, views.items, {}, less);
        for (disc.warnings.items) |warning| @import("gravity_sniper").log.warn(.stage, "{s}", .{warning});
        const next = self.generation +% 1;
        self.deinit();
        self.* = .{ .discovery = disc, .entries = views.items, .generation = next };
    }

    pub fn resolve(self: *const EditorLibrary, generation: u64, path: []const u8) !Item {
        if (self.generation != generation) return error.StaleListing;
        if (path.len == 0) return .{ .path = "", .name = "levels", .folder = true };
        for (self.entries) |item| if (std.mem.eql(u8, path, item.path)) return item;
        return error.FileNotFound;
    }
    pub fn duplicateWarning(self: *const EditorLibrary, path: []const u8) ?[]const u8 {
        const disc = self.discovery orelse return null;
        for (disc.levels.items) |file| if (std.mem.eql(u8, file.path, path)) return file.duplicate_warning;
        return null;
    }
};

test "tree projection retains hidden IDs, empty folders and last good generation" {
    const t = std.testing;
    const a = t.allocator;
    var mem = z.MemoryBackend.init(a);
    defer mem.deinit();
    var store: storage.Store = .{ .io = t.io, .allocator = a, .backend = z.backend(&mem) };
    var library: EditorLibrary = .{};
    defer library.deinit();
    var level = try @import("gravity_sniper").level_adapter.createStarterLevel(a);
    defer level.deinit(a);
    try store.saveLevelJson("a.level.json", &level, .{});
    try library.refresh(store);
    const first = library.generation;
    try store.saveLevelJson("z/.private/sub.level.json", &level, .{});
    try store.createDir("empty");
    try store.backend.writeAtomic(t.io, a, "z/bad.level.json", "{");
    try store.backend.writeAtomic(t.io, a, "z/other.json", "{}");
    try library.refresh(store);
    try t.expectEqual(4, library.entries.len);
    for (library.entries, [_][]const u8{ "empty", "z", "z/bad.level.json", "a.level.json" }) |e, k| try t.expectEqualStrings(k, e.path);
    try t.expect(!library.entries[2].valid and library.entries[2].diagnostic.len > 0);
    try t.expect(library.duplicateWarning("a.level.json") != null);
    try t.expect(library.discovery.?.containsId(level.id, "a.level.json"));
    try t.expectError(error.StaleListing, library.resolve(first, "z"));
    store.allocator = t.failing_allocator;
    try t.expectError(error.OutOfMemory, library.refresh(store));
    try t.expect((try library.resolve(first + 1, "empty")).folder);
}
