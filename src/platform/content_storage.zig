//! Campaign publication and independent level discovery over the levels mount.
//! Desktop, headless sessions and verification share the same campaign reader.
const std = @import("std");
const gravity_sniper = @import("gravity_sniper");
const zlevel = @import("zlevel_editor");
const z = @import("zstorage");
const adapter = gravity_sniper.level_adapter;
const types = gravity_sniper.types;

pub const CoursePack = gravity_sniper.CoursePack;
pub const CourseCatalog = gravity_sniper.CourseCatalog;
pub const DEFAULT_LEVELS_DIR = "levels";
pub const CAMPAIGN = "campaign.json";
pub const LevelLoadError = zlevel.format.json.ParseError || error{IoError};

/// Records are aligned with catalog.slice()[chapter].holeSlice()[hole].
/// The catalog can be transferred to gameplay independently of the records.
pub const Campaign = struct {
    catalog: CourseCatalog = .empty,
    records: [][]Record = &.{},
    arena: std.heap.ArenaAllocator,

    pub const Record = struct { id: []const u8, path: []const u8 };

    pub fn deinit(self: *Campaign, allocator: std.mem.Allocator) void {
        self.catalog.deinit(allocator);
        self.arena.deinit();
        self.* = undefined;
    }
};

pub const DiscoveredLevel = struct {
    path: []const u8,
    id: []const u8 = "",
    name: []const u8,
    par: u32 = 3,
    error_msg: []const u8 = "",
    duplicate_warning: ?[]const u8 = null,

    fn lessThan(_: void, a: DiscoveredLevel, b: DiscoveredLevel) bool {
        return std.mem.order(u8, a.path, b.path) == .lt;
    }
};

pub const DiscoveryResult = struct {
    arena: std.heap.ArenaAllocator,
    inventory: []const z.ListEntry = &.{},
    complete: bool = true,

    levels: std.ArrayList(DiscoveredLevel) = .empty,
    warnings: std.ArrayList([]const u8) = .empty,

    pub fn containsId(self: *const DiscoveryResult, id: []const u8, except: ?[]const u8) bool {
        for (self.levels.items) |file| {
            if (except) |key| if (std.mem.eql(u8, key, file.path)) continue;
            if (std.mem.eql(u8, id, file.id)) return true;
        }
        return false;
    }

    pub fn deinit(self: *DiscoveryResult) void {
        self.arena.deinit();
        self.* = undefined;
    }

    fn warn(self: *DiscoveryResult, comptime fmt: []const u8, args: anytype) !void {
        const a = self.arena.allocator();
        try self.warnings.append(a, try std.fmt.allocPrint(a, fmt, args));
    }
};

/// All document paths are keys relative to the levels mount.
pub const Store = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    backend: z.Backend,

    /// Serializes `level` as `.level.json` and writes it atomically to `path`.
    pub fn saveLevelJson(
        self: Store,
        path: []const u8,
        level: *const zlevel.format.Level,
        options: z.WriteOptions,
    ) !void {
        if (!isLevelPath(path)) return error.InvalidLevelPath;
        const allocator = self.allocator;
        const payload = try zlevel.format.json.serializeLevel(allocator, level);
        defer allocator.free(payload);
        var stream = try self.backend.openWrite(self.io, allocator, path, options);
        defer stream.deinit(self.io);
        try stream.writeChunk(self.io, payload);
        try stream.commit(self.io);
    }

    /// Reads and parses a `.level.json` file from `path`.
    /// Returns a typed error if the file is missing, unreadable, or malformed.
    pub fn loadLevelJson(
        self: Store,
        path: []const u8,
    ) LevelLoadError!zlevel.format.Level {
        const allocator = self.allocator;
        const bytes = self.backend.readAll(self.io, allocator, path, .{}) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.IoError,
        };
        defer allocator.free(bytes);
        return try zlevel.format.json.parseLevel(allocator, bytes);
    }

    pub fn loadCampaign(self: Store) !Campaign {
        const a = self.allocator;
        const bytes = try self.backend.readAll(self.io, a, CAMPAIGN, .{});
        defer a.free(bytes);
        var parsed = try std.json.parseFromSlice(std.json.Value, a, bytes, .{});
        defer parsed.deinit();
        const root = parsed.value;
        if (root != .object) return error.InvalidCampaign;
        const version = root.object.get("schema_version") orelse return error.MissingSchemaVersion;
        if (version != .integer or version.integer != 1) return error.UnsupportedSchemaVersion;
        const chapters = root.object.get("chapters") orelse return error.MissingChapters;
        if (chapters != .array or chapters.array.items.len == 0) return error.InvalidChapters;

        var result: Campaign = .{ .arena = .init(a) };
        errdefer result.deinit(a);
        const records = result.arena.allocator();
        result.records = try records.alloc([]Campaign.Record, chapters.array.items.len);
        for (chapters.array.items, 0..) |chapter, index| {
            errdefer gravity_sniper.log.warn(.stage, "Failed to load campaign.json chapter {d}", .{index + 1});
            if (chapter != .object) return error.InvalidChapter;
            const id = chapter.object.get("id") orelse return error.InvalidChapterId;
            if (id != .string or !types.sanitizePackId(id.string).eqlSlice(id.string)) return error.InvalidChapterId;
            if (result.catalog.findById(id.string) != null) return error.DuplicateChapterId;
            const name = chapter.object.get("name") orelse return error.InvalidChapterName;
            if (name != .string or name.string.len == 0 or name.string.len > types.MAX_PACK_NAME_LEN) return error.InvalidChapterName;
            const levels = chapter.object.get("levels") orelse return error.InvalidLevels;
            if (levels != .array) return error.InvalidLevels;
            const paths = levels.array.items;
            if (paths.len == 0) return error.EmptyChapter;
            if (paths.len > types.MAX_COURSE_HOLES) return error.TooManyHoles;

            const holes = try a.alloc(types.HoleSpec, paths.len);
            defer a.free(holes);
            result.records[index] = try records.alloc(Campaign.Record, paths.len);
            for (paths, holes, result.records[index]) |key, *hole, *record| {
                if (key != .string) return error.InvalidLevelPath;
                const path = key.string;
                errdefer gravity_sniper.log.warn(.stage, "Cannot resolve chapter '{s}' level '{s}'", .{ id.string, path });
                if (!isLevelPath(path)) return error.InvalidLevelPath;
                var level = try self.loadLevelJson(path);
                defer level.deinit(a);
                if (!std.mem.eql(u8, level.game, adapter.GAME_ID)) return error.InvalidLevelGame;
                if (level.id.len == 0) return error.InvalidLevelId;
                var converted = try adapter.levelToHoleSpec(a, &level);
                defer converted.deinit(a);
                hole.* = converted.hole orelse {
                    gravity_sniper.log.warn(.stage, "{s}: {s}", .{ path, converted.report.diagnostics.items[0].message });
                    return error.InvalidLevel;
                };
                record.* = .{ .id = try records.dupe(u8, level.id), .path = try records.dupe(u8, path) };
            }
            var pack = try CoursePack.init(a, id.string, name.string, @intCast(index + 1), holes);
            errdefer pack.deinit(a);
            try result.catalog.addPack(a, pack);
        }
        return result;
    }

    pub fn loadCatalog(self: Store) std.mem.Allocator.Error!CourseCatalog {
        var campaign = self.loadCampaign() catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                gravity_sniper.log.warn(.stage, "{s}: {s}", .{ CAMPAIGN, @errorName(err) });
                return .empty;
            },
        };
        defer campaign.deinit(self.allocator);
        const catalog = campaign.catalog;
        campaign.catalog = .empty;
        return catalog;
    }

    pub fn requireDir(self: Store, key: []const u8) !void {
        if (!z.path.isCanonical(key)) return error.InvalidPath;
        if ((try self.backend.stat(self.io, key) orelse return error.FileNotFound).kind != .dir) return error.NotDir;
    }
    pub fn createDir(self: Store, key: []const u8) !void {
        try self.backend.createDir(self.io, key);
    }
    pub fn move(self: Store, key: []const u8, dest: []const u8) !void {
        try self.backend.rename(self.io, key, dest);
    }
    pub fn remove(self: Store, key: []const u8, folder: bool) !void {
        if (folder) try self.backend.deleteDir(self.io, key, .recursive) else try self.backend.delete(self.io, key);
    }
    pub fn inventory(self: Store, a: std.mem.Allocator, key: []const u8) ![]z.ListEntry {
        return self.backend.list(self.io, a, key, .{ .recursive = true });
    }

    /// Keep malformed files visible with diagnostics, without inventing an ID.
    pub fn discoverLevels(self: Store) !DiscoveryResult {
        const a = self.allocator;
        var result: DiscoveryResult = .{ .arena = .init(a) };
        errdefer result.deinit();
        const owned = result.arena.allocator();
        result.inventory = try self.inventory(owned, "");
        for (result.inventory) |entry| {
            if (!isLevelFile(entry)) continue;
            const path = entry.key;
            var level = self.loadLevelJson(path) catch |err| {
                if (err == error.OutOfMemory) return error.OutOfMemory;
                if (err == error.IoError) result.complete = false;
                try result.levels.append(owned, .{ .path = path, .name = z.path.basename(path), .error_msg = @errorName(err) });
                continue;
            };
            defer level.deinit(a);
            var converted = try adapter.levelToHoleSpec(a, &level);
            defer converted.deinit(a);
            try result.levels.append(owned, .{
                .path = path,
                .id = try owned.dupe(u8, level.id),
                .name = try owned.dupe(u8, level.name),
                .par = converted.preview_hole.par,
                .error_msg = if (converted.isValid()) "" else try owned.dupe(u8, converted.report.diagnostics.items[0].message),
            });
        }
        std.mem.sort(DiscoveredLevel, result.levels.items, {}, DiscoveredLevel.lessThan);
        var seen: std.StringHashMapUnmanaged(*DiscoveredLevel) = .empty;
        defer seen.deinit(a);
        for (result.levels.items) |*file| {
            if (file.error_msg.len != 0) try result.warn("Level '{s}': {s}", .{ file.path, file.error_msg });
            if (file.id.len == 0) continue;
            const first = try seen.getOrPut(a, file.id);
            if (first.found_existing) {
                const other = first.value_ptr.*;
                const warning = try std.fmt.allocPrint(owned, "Duplicate ID '{s}' in {s} and {s}. SAVE CLEAR replaces their shared solution.", .{ file.id, other.path, file.path });
                try result.warnings.append(owned, warning);
                other.duplicate_warning = warning;
                file.duplicate_warning = warning;
            } else first.value_ptr.* = file;
        }
        return result;
    }
};

pub fn isLevelFile(entry: z.ListEntry) bool {
    return entry.meta.kind == .file and isLevelPath(entry.key);
}

fn isLevelPath(key: []const u8) bool {
    return z.path.isCanonical(key) and std.mem.endsWith(u8, key, ".level.json");
}

pub fn loadCatalogFromDisk(io: std.Io, allocator: std.mem.Allocator, root_dir: []const u8) !CourseCatalog {
    var disk: z.FsBackend = .{ .root = root_dir };
    const store: Store = .{ .io = io, .allocator = allocator, .backend = z.backend(&disk) };
    return store.loadCatalog();
}

const testing = std.testing;

test "content_storage - level JSON atomic save, reload, missing and malformed fallbacks" {
    const io = testing.io;
    const alloc = testing.allocator;

    var mem = z.MemoryBackend.init(alloc);
    defer mem.deinit();
    const store: Store = .{ .backend = z.backend(&mem), .io = io, .allocator = alloc };
    try testing.expectError(
        error.IoError,
        store.loadLevelJson("gravity_sniper_nonexistent_level.level.json"),
    );

    const hole = gravity_sniper.test_fixtures.holeByIndex(9);
    var lvl = try gravity_sniper.level_adapter.holeSpecToLevel(alloc, &hole);
    defer lvl.deinit(alloc);

    const test_path = "gravity_sniper_level_roundtrip_test.level.json";

    try store.saveLevelJson(test_path, &lvl, .{});

    var reloaded = try store.loadLevelJson(test_path);
    defer reloaded.deinit(alloc);
    try testing.expect(lvl.eql(&reloaded));

    const bad_path = "gravity_sniper_level_bad_test.level.json";
    try store.backend.writeAtomic(io, alloc, bad_path, "{ not valid json !!!");
    try testing.expectError(error.InvalidJson, store.loadLevelJson(bad_path));
}

test "campaign follows arrays across folders and derives par on reload" {
    const a = testing.allocator;
    var mem = z.MemoryBackend.init(a);
    defer mem.deinit();
    const store: Store = .{ .backend = z.backend(&mem), .io = testing.io, .allocator = a };
    var level = try adapter.createStarterLevel(a);
    defer level.deinit(a);
    try level.setMeta(a, "hole_index", .{ .int = 8 });
    try level.setMeta(a, "par", .{ .int = 2 });
    try level.setId(a, "alpha");
    try store.saveLevelJson("a/x.level.json", &level, .{});
    try level.setId(a, "beta");
    try store.saveLevelJson("z/y.level.json", &level, .{});
    try store.backend.writeAtomic(testing.io, a, CAMPAIGN,
        \\{"schema_version":1,"chapters":[
        \\ {"id":"z","name":"First","levels":["a/x.level.json"]},
        \\ {"id":"a","name":"Second","levels":["z/y.level.json","a/x.level.json"]}]}
    );
    var campaign = try store.loadCampaign();
    defer campaign.deinit(a);
    try testing.expectEqual(2, campaign.catalog.len());
    const second = campaign.catalog.get(1).?;
    try testing.expectEqualStrings("a", second.idSlice());
    try testing.expectEqualStrings("Second", second.nameSlice());
    try testing.expectEqual(2, second.chapter);
    try testing.expectEqual(1, second.holes[0].hole_index);
    try testing.expectEqual(2, second.holes[1].hole_index);
    try testing.expectEqualStrings("beta", campaign.records[1][0].id);
    try testing.expectEqualStrings("a/x.level.json", campaign.records[1][1].path);
    try testing.expectEqual(4, second.totalPar());

    try level.setMeta(a, "par", .{ .int = 6 });
    try store.saveLevelJson("z/y.level.json", &level, .{});
    try store.saveLevelJson("outside.level.json", &level, .{});
    var catalog = try store.loadCatalog();
    defer catalog.deinit(a);
    try testing.expectEqual(2, catalog.len());
    try testing.expectEqual(2, catalog.get(1).?.holeCount());
    try testing.expectEqual(8, catalog.get(1).?.totalPar());
    try testing.expectEqual(6, catalog.get(1).?.holes[0].par);
}

test "strict campaign rejects bad content and gameplay never publishes a partial catalog" {
    const a = testing.allocator;
    var mem = z.MemoryBackend.init(a);
    defer mem.deinit();
    const store: Store = .{ .backend = z.backend(&mem), .io = testing.io, .allocator = a };
    var level = try adapter.createStarterLevel(a);
    defer level.deinit(a);
    try store.saveLevelJson("a.level.json", &level, .{});
    var invalid = try zlevel.format.Level.init(a, adapter.GAME_ID, "bad", "Bad", adapter.SCHEMA.default_bounds);
    defer invalid.deinit(a);
    try store.saveLevelJson("bad.level.json", &invalid, .{});
    try testing.expectError(error.InvalidLevelPath, store.saveLevelJson(CAMPAIGN, &level, .{}));
    try testing.expectError(error.FileNotFound, store.loadCampaign());
    var missing = try store.loadCatalog();
    defer missing.deinit(a);
    try testing.expect(missing.isEmpty());
    var foreign = try zlevel.format.Level.init(a, "other", "foreign", "Other", adapter.SCHEMA.default_bounds);
    defer foreign.deinit(a);
    try store.saveLevelJson("foreign.level.json", &foreign, .{});
    try store.backend.writeAtomic(testing.io, a, "broken.level.json", "{");
    try level.setId(a, "");
    try store.saveLevelJson("empty.level.json", &level, .{});
    const prefix = "{\"schema_version\":1,\"chapters\":[{\"id\":\"a\",\"name\":\"A\",\"levels\":[\"a.level.json\"]},";
    const chapter = prefix ++ "{\"id\":\"b\",\"name\":\"B\",\"levels\":[";
    const suffix = "]}]}";
    const long_id: [types.MAX_PACK_ID_LEN + 1]u8 = @splat('x');
    const too_many: [types.MAX_COURSE_HOLES + 1][]const u8 = @splat("\"a.level.json\"");
    const paths = try std.mem.join(a, ",", &too_many);
    defer a.free(paths);
    const oversized = try std.mem.concat(a, u8, &.{ chapter, paths, suffix });
    defer a.free(oversized);
    const cases = [_]struct { []const u8, anyerror }{
        .{ "{", error.UnexpectedEndOfInput },
        .{ "{\"schema_version\":2,\"chapters\":[]}", error.UnsupportedSchemaVersion },
        .{ prefix ++ "{\"id\":\"a\"}]}", error.DuplicateChapterId },
        .{ prefix ++ "{\"id\":\"\"}]}", error.InvalidChapterId },
        .{ prefix ++ "{\"id\":\"a|b\"}]}", error.InvalidChapterId },
        .{ prefix ++ "{\"id\":\"" ++ long_id ++ "\"}]}", error.InvalidChapterId },
        .{ chapter ++ suffix, error.EmptyChapter },
        .{ oversized, error.TooManyHoles },
        .{ chapter ++ "\"missing.level.json\"" ++ suffix, error.IoError },
        .{ chapter ++ "\"bad.level.json\"" ++ suffix, error.InvalidLevel },
        .{ chapter ++ "\"foreign.level.json\"" ++ suffix, error.InvalidLevelGame },
        .{ chapter ++ "\"broken.level.json\"" ++ suffix, error.InvalidJson },
        .{ chapter ++ "\"empty.level.json\"" ++ suffix, error.InvalidLevelId },
        .{ chapter ++ "\"../a.level.json\"" ++ suffix, error.InvalidLevelPath },
        .{ chapter ++ "\"/a.level.json\"" ++ suffix, error.InvalidLevelPath },
        .{ chapter ++ "\"dir/../a.level.json\"" ++ suffix, error.InvalidLevelPath },
        .{ chapter ++ "\"a.json\"" ++ suffix, error.InvalidLevelPath },
    };
    for (cases) |case| {
        try store.backend.writeAtomic(testing.io, a, CAMPAIGN, case[0]);
        try testing.expectError(case[1], store.loadCampaign());
        var catalog = try store.loadCatalog();
        defer catalog.deinit(a);
        try testing.expectEqual(0, catalog.len());
    }
}

test "level discovery ignores a broken campaign and keeps malformed file diagnostics separate from IDs" {
    const a = testing.allocator;
    var mem = z.MemoryBackend.init(a);
    defer mem.deinit();
    const store: Store = .{ .backend = z.backend(&mem), .io = testing.io, .allocator = a };
    var level = try adapter.createStarterLevel(a);
    defer level.deinit(a);
    try level.setId(a, "declared");
    try store.saveLevelJson("z.level.json", &level, .{});
    try level.setId(a, "nested");
    try store.saveLevelJson("a/b/c/d/e/f.level.json", &level, .{});
    try store.backend.writeAtomic(testing.io, a, CAMPAIGN, "{");
    try store.backend.writeAtomic(testing.io, a, "other.json", "{");
    try store.backend.writeAtomic(testing.io, a, "broken.level.json", "{");
    var disc = try store.discoverLevels();
    defer disc.deinit();
    try testing.expectEqual(3, disc.levels.items.len);
    try testing.expectEqualStrings("a/b/c/d/e/f.level.json", disc.levels.items[0].path);
    try testing.expectEqualStrings("", disc.levels.items[1].id);
    try testing.expectEqualStrings("declared", disc.levels.items[2].id);
    try testing.expectEqual(1, disc.warnings.items.len);
    try testing.expect(std.mem.indexOf(u8, disc.warnings.items[0], "broken.level.json") != null);
}

test "shipped chapter identities and pars survive migration" {
    const a = testing.allocator;
    var catalog = try loadCatalogFromDisk(testing.io, a, "./levels");
    defer catalog.deinit(a);
    const expected = [_]struct { []const u8, []const u8, u32, u32 }{
        .{ "01_black_hole", "Chapter 1: Black Hole Solo", 5, 13 },
        .{ "02_white_hole", "Chapter 2: White Hole Solo", 5, 13 },
        .{ "03_reflector", "Chapter 3: Reflector Solo", 3, 7 },
        .{ "04_wormhole", "Chapter 4: Wormhole Solo", 3, 7 },
        .{ "05_accelerator", "Chapter 5: Accelerator Solo", 2, 4 },
        .{ "06_decelerator", "Chapter 6: Decelerator Solo", 3, 7 },
        .{ "07_breakable_block", "Chapter 7: Breakable Block", 3, 11 },
        .{ "08_reinforced_target", "Chapter 8: Reinforced Target", 2, 7 },
        .{ "09_multiple_targets", "Chapter 9: Multiple Targets", 3, 10 },
        .{ "10_patrol", "Chapter 10: Patrol", 3, 8 },
        .{ "11_orbit", "Chapter 11: Orbit", 3, 7 },
        .{ "12_push_and_pull", "Chapter 12: Push and Pull", 3, 8 },
        .{ "13_mirror_gate", "Chapter 13: Mirror Gate", 3, 8 },
        .{ "14_bent_light", "Chapter 14: Bent Light", 3, 8 },
        .{ "15_escape_velocity", "Chapter 15: Escape Velocity", 3, 8 },
        .{ "16_slingshot", "Chapter 16: Slingshot", 3, 8 },
        .{ "17_capture", "Chapter 17: Capture", 3, 8 },
        .{ "18_breach", "Chapter 18: Breach", 3, 15 },
        .{ "19_encore", "Chapter 19: Encore", 3, 12 },
        .{ "20_fast_forward", "Chapter 20: Fast Forward", 3, 8 },
        .{ "21_slow_motion", "Chapter 21: Slow Motion", 3, 8 },
        .{ "22_wandering_stars", "Chapter 22: Wandering Stars", 3, 8 },
        .{ "23_lunar_banks", "Chapter 23: Lunar Banks", 3, 8 },
        .{ "24_gravity_sniper", "Chapter 24: Gravity Sniper", 3, 10 },
    };
    try testing.expectEqual(expected.len, catalog.len());
    for (catalog.slice(), expected, 1..) |pack, row, i| {
        try testing.expectEqual(i, pack.chapter);
        try testing.expectEqualStrings(row[0], pack.idSlice());
        try testing.expectEqualStrings(row[1], pack.nameSlice());
        try testing.expectEqual(row[2], pack.holeCount());
        try testing.expectEqual(row[3], pack.totalPar());
    }
    for (catalog.get(0).?.holeSlice(), 1..) |hole, i| {
        try testing.expectEqual(i, hole.hole_index);
        try testing.expect(hole.well_count >= 1);
        for (hole.wellSlice()) |w| {
            try testing.expect(w.mass > 0.0);
            try testing.expect(!w.motion.isMoving());
        }
        try testing.expectEqual(0, hole.reflector_count);
        try testing.expectEqual(0, hole.speed_zone_count);
        try testing.expectEqual(0, hole.wormhole_count);
        try testing.expect(gravity_sniper.course.findWinningShot(&hole, .{}) != null);
    }
}
