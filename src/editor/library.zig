//! Heap-owned disk library cache (`EditorLibrary`) projecting discovered packs
//! and loose levels (`content_storage.DiscoveryResult`) into stable UI browser views.
const std = @import("std");
const content_storage = @import("../platform/content_storage.zig");
const editor_contract = @import("../ui/editor_contract.zig");

pub const BrowserLevelItem = editor_contract.BrowserLevelItem;
pub const BrowserPackItem = editor_contract.BrowserPackItem;

pub const OwnedLevelRecord = struct {
    path: []u8,
    id: []u8,
    name: []u8,
    par: u32,
    valid: bool,
    error_msg: []u8,

    pub fn initFromDiscovered(
        allocator: std.mem.Allocator,
        src: *const content_storage.DiscoveredLevel,
    ) !OwnedLevelRecord {
        const path = try allocator.dupe(u8, src.path);
        errdefer allocator.free(path);
        const id = try allocator.dupe(u8, src.id);
        errdefer allocator.free(id);
        const name = try allocator.dupe(u8, src.name);
        errdefer allocator.free(name);
        const error_msg = try allocator.dupe(u8, src.error_msg);
        return .{
            .path = path,
            .id = id,
            .name = name,
            .par = src.par,
            .valid = src.valid,
            .error_msg = error_msg,
        };
    }

    pub fn deinit(self: *OwnedLevelRecord, allocator: std.mem.Allocator) void {
        allocator.free(self.path);
        allocator.free(self.id);
        allocator.free(self.name);
        allocator.free(self.error_msg);
        self.* = undefined;
    }

    pub fn asView(self: *const OwnedLevelRecord) BrowserLevelItem {
        return .{
            .path = self.path,
            .id = self.id,
            .name = self.name,
            .par = self.par,
            .valid = self.valid,
        };
    }
};

pub const OwnedPackRecord = struct {
    pack_path: []u8,
    dir_path: []u8,
    pack_id: []u8,
    name: []u8,
    chapter: u32,
    levels_owned: []OwnedLevelRecord,
    level_views: []BrowserLevelItem,

    pub fn initFromDiscovered(
        allocator: std.mem.Allocator,
        src: *const content_storage.DiscoveredPack,
    ) !OwnedPackRecord {
        const pack_path = try allocator.dupe(u8, src.pack_path);
        errdefer allocator.free(pack_path);
        const dir_path = try allocator.dupe(u8, src.dir_path);
        errdefer allocator.free(dir_path);
        const pack_id = try allocator.dupe(u8, src.pack_id);
        errdefer allocator.free(pack_id);
        const name = try allocator.dupe(u8, src.name);
        errdefer allocator.free(name);

        const count = src.levels.items.len;
        const levels_owned: []OwnedLevelRecord = if (count > 0) try allocator.alloc(OwnedLevelRecord, count) else &.{};
        var built: usize = 0;
        errdefer {
            for (levels_owned[0..built]) |*l| l.deinit(allocator);
            if (levels_owned.len > 0) allocator.free(levels_owned);
        }
        const level_views: []BrowserLevelItem = if (count > 0) try allocator.alloc(BrowserLevelItem, count) else &.{};
        errdefer if (level_views.len > 0) allocator.free(level_views);

        for (src.levels.items, 0..) |*lvl, idx| {
            levels_owned[idx] = try OwnedLevelRecord.initFromDiscovered(allocator, lvl);
            built += 1;
            level_views[idx] = levels_owned[idx].asView();
        }

        return .{
            .pack_path = pack_path,
            .dir_path = dir_path,
            .pack_id = pack_id,
            .name = name,
            .chapter = src.chapter,
            .levels_owned = levels_owned,
            .level_views = level_views,
        };
    }

    pub fn deinit(self: *OwnedPackRecord, allocator: std.mem.Allocator) void {
        allocator.free(self.pack_path);
        allocator.free(self.dir_path);
        allocator.free(self.pack_id);
        allocator.free(self.name);
        for (self.levels_owned) |*l| l.deinit(allocator);
        if (self.levels_owned.len > 0) allocator.free(self.levels_owned);
        if (self.level_views.len > 0) allocator.free(self.level_views);
        self.* = undefined;
    }

    pub fn asView(self: *const OwnedPackRecord) BrowserPackItem {
        return .{
            .pack_path = self.pack_path,
            .dir_path = self.dir_path,
            .pack_id = self.pack_id,
            .name = self.name,
            .chapter = self.chapter,
            .levels = self.level_views,
        };
    }
};

pub const EditorLibrary = struct {
    packs_owned: []OwnedPackRecord = &.{},
    pack_views: []BrowserPackItem = &.{},
    loose_owned: []OwnedLevelRecord = &.{},
    loose_views: []BrowserLevelItem = &.{},

    pub fn deinit(self: *EditorLibrary, allocator: std.mem.Allocator) void {
        for (self.packs_owned) |*p| p.deinit(allocator);
        if (self.packs_owned.len > 0) allocator.free(self.packs_owned);
        if (self.pack_views.len > 0) allocator.free(self.pack_views);
        for (self.loose_owned) |*l| l.deinit(allocator);
        if (self.loose_owned.len > 0) allocator.free(self.loose_owned);
        if (self.loose_views.len > 0) allocator.free(self.loose_views);
        self.* = .{};
    }

    pub fn replaceFromDiscovery(
        self: *EditorLibrary,
        allocator: std.mem.Allocator,
        disc: *const content_storage.DiscoveryResult,
    ) !void {
        var next: EditorLibrary = .{};
        errdefer next.deinit(allocator);

        if (disc.packs.items.len > 0) {
            next.packs_owned = try allocator.alloc(OwnedPackRecord, disc.packs.items.len);
            var built_p: usize = 0;
            errdefer {
                for (next.packs_owned[0..built_p]) |*p| p.deinit(allocator);
                allocator.free(next.packs_owned);
                next.packs_owned = &.{};
            }
            next.pack_views = try allocator.alloc(BrowserPackItem, disc.packs.items.len);
            for (disc.packs.items, 0..) |*src, idx| {
                next.packs_owned[idx] = try OwnedPackRecord.initFromDiscovered(allocator, src);
                built_p += 1;
                next.pack_views[idx] = next.packs_owned[idx].asView();
            }
        }

        if (disc.loose_levels.items.len > 0) {
            next.loose_owned = try allocator.alloc(OwnedLevelRecord, disc.loose_levels.items.len);
            var built_l: usize = 0;
            errdefer {
                for (next.loose_owned[0..built_l]) |*l| l.deinit(allocator);
                allocator.free(next.loose_owned);
                next.loose_owned = &.{};
            }
            next.loose_views = try allocator.alloc(BrowserLevelItem, disc.loose_levels.items.len);
            for (disc.loose_levels.items, 0..) |*src, idx| {
                next.loose_owned[idx] = try OwnedLevelRecord.initFromDiscovered(allocator, src);
                built_l += 1;
                next.loose_views[idx] = next.loose_owned[idx].asView();
            }
        }

        self.deinit(allocator);
        self.* = next;
    }
};
