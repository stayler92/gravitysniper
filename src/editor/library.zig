//! The browser borrows strings from the latest successful level scan.
const std = @import("std");
const storage = @import("../platform/content_storage.zig");
const BrowserLevelItem = @import("../ui/editor_contract.zig").BrowserLevelItem;

pub const EditorLibrary = struct {
    discovery: ?storage.DiscoveryResult = null,
    levels: []const BrowserLevelItem = &.{},

    pub fn deinit(self: *EditorLibrary) void {
        if (self.discovery) |*disc| disc.deinit();
        self.* = .{};
    }

    pub fn refresh(self: *EditorLibrary, store: storage.Store) !void {
        var disc = try store.discoverLevels();
        errdefer disc.deinit();
        const views = try disc.arena.allocator().alloc(BrowserLevelItem, disc.levels.items.len);
        for (views, disc.levels.items) |*view, file| {
            view.* = .{
                .path = file.path,
                .id = file.id,
                .name = file.name,
                .par = file.par,
                .valid = file.error_msg.len == 0,
            };
        }
        for (disc.warnings.items) |warning| @import("gravity_sniper").log.warn(.stage, "{s}", .{warning});
        self.deinit();
        self.* = .{ .discovery = disc, .levels = views };
    }

    pub fn duplicateWarning(self: *const EditorLibrary, path: []const u8) ?[]const u8 {
        const disc = self.discovery orelse return null;
        for (disc.levels.items) |file| {
            if (std.mem.eql(u8, file.path, path)) return file.duplicate_warning;
        }
        return null;
    }
};

test "refresh projects the current path-ordered documents" {
    const t = std.testing;
    const a = t.allocator;
    const z = @import("zstorage");
    var mem = z.MemoryBackend.init(a);
    defer mem.deinit();
    const store: storage.Store = .{ .io = t.io, .allocator = a, .backend = z.backend(&mem) };
    var library: EditorLibrary = .{};
    defer library.deinit();
    var level = try @import("gravity_sniper").level_adapter.createStarterLevel(a);
    defer level.deinit(a);
    try store.saveLevelJson("z.level.json", &level, .{});
    try library.refresh(store);
    try t.expectEqual(1, library.levels.len);
    try store.saveLevelJson("a/sub.level.json", &level, .{});
    try library.refresh(store);
    try t.expectEqual(2, library.levels.len);
    try t.expectEqualStrings("a/sub.level.json", library.levels[0].path);
    try t.expectEqualStrings("z.level.json", library.levels[1].path);
    try t.expect(library.duplicateWarning("z.level.json") != null);
}
