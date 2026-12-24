//! Raylib-free data-driven level and pack discovery, JSON load/save, and catalog
//! loading at the platform boundary.
//!
//! Strictly decoupled from Raylib, windowing, audio, editor workflows, and UI modules
//! so headless tools (`--debug-io --headless`), unit tests, and desktop builds share
//! one canonical content discovery and persistence pipeline.
const std = @import("std");
const gravity_sniper = @import("gravity_sniper");
const zlevel = @import("zlevel_editor");
const z = @import("zstorage");

pub const CoursePack = gravity_sniper.CoursePack;
pub const CourseCatalog = gravity_sniper.CourseCatalog;
pub const DEFAULT_LEVELS_DIR = "levels";

pub const LevelLoadError = zlevel.format.json.ParseError || error{IoError};

/// Options controlling `discoverContent`.
pub const DiscoverOptions = struct {
    /// When false, skips constructing playable `CoursePack` / `CourseCatalog` entries
    /// (useful for editor library refreshes that only need discovered file metadata).
    build_catalog: bool = true,
};

/// Metadata for a single discovered `.level.json` file (inside a pack or loose).
pub const DiscoveredLevel = struct {
    path: []u8,
    id: []u8,
    name: []u8,
    par: u32 = 3,
    valid: bool = true,
    error_msg: []u8,

    pub fn init(
        allocator: std.mem.Allocator,
        path: []const u8,
        id: []const u8,
        name: []const u8,
        par: u32,
        valid: bool,
        error_msg: []const u8,
    ) std.mem.Allocator.Error!DiscoveredLevel {
        const path_copy = try allocator.dupe(u8, path);
        errdefer allocator.free(path_copy);
        const id_copy = try allocator.dupe(u8, id);
        errdefer allocator.free(id_copy);
        const name_copy = try allocator.dupe(u8, name);
        errdefer allocator.free(name_copy);
        const err_copy = try allocator.dupe(u8, error_msg);
        return .{
            .path = path_copy,
            .id = id_copy,
            .name = name_copy,
            .par = par,
            .valid = valid,
            .error_msg = err_copy,
        };
    }

    pub fn deinit(self: *DiscoveredLevel, allocator: std.mem.Allocator) void {
        allocator.free(self.path);
        allocator.free(self.id);
        allocator.free(self.name);
        allocator.free(self.error_msg);
        self.* = undefined;
    }
};

/// Metadata for a discovered `.pack.json` / `pack.json` chapter manifest.
pub const DiscoveredPack = struct {
    pack_path: []u8,
    dir_path: []u8,
    pack_id: []u8,
    name: []u8,
    chapter: u32 = 0,
    levels: std.ArrayListUnmanaged(DiscoveredLevel) = .empty,
    playable: bool = false,

    pub fn init(
        allocator: std.mem.Allocator,
        pack_path: []const u8,
        dir_path: []const u8,
        pack_id: []const u8,
        name: []const u8,
        chapter: u32,
    ) std.mem.Allocator.Error!DiscoveredPack {
        const pack_path_copy = try allocator.dupe(u8, pack_path);
        errdefer allocator.free(pack_path_copy);
        const dir_path_copy = try allocator.dupe(u8, dir_path);
        errdefer allocator.free(dir_path_copy);
        const pack_id_copy = try allocator.dupe(u8, pack_id);
        errdefer allocator.free(pack_id_copy);
        const name_copy = try allocator.dupe(u8, name);
        return .{
            .pack_path = pack_path_copy,
            .dir_path = dir_path_copy,
            .pack_id = pack_id_copy,
            .name = name_copy,
            .chapter = chapter,
        };
    }

    pub fn deinit(self: *DiscoveredPack, allocator: std.mem.Allocator) void {
        allocator.free(self.pack_path);
        allocator.free(self.dir_path);
        allocator.free(self.pack_id);
        allocator.free(self.name);
        for (self.levels.items) |*l| l.deinit(allocator);
        self.levels.deinit(allocator);
        self.* = undefined;
    }
};

/// Result of recursively scanning `levels/` for chapter packs and standalone levels.
pub const DiscoveryResult = struct {
    catalog: CourseCatalog = .empty,
    packs: std.ArrayListUnmanaged(DiscoveredPack) = .empty,
    loose_levels: std.ArrayListUnmanaged(DiscoveredLevel) = .empty,
    warnings: std.ArrayListUnmanaged([]u8) = .empty,

    pub const empty: DiscoveryResult = .{};

    pub fn deinit(self: *DiscoveryResult, allocator: std.mem.Allocator) void {
        self.catalog.deinit(allocator);
        for (self.packs.items) |*p| p.deinit(allocator);
        self.packs.deinit(allocator);
        for (self.loose_levels.items) |*l| l.deinit(allocator);
        self.loose_levels.deinit(allocator);
        for (self.warnings.items) |w| allocator.free(w);
        self.warnings.deinit(allocator);
        self.* = .empty;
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
    ) !void {
        const allocator = self.allocator;
        const payload = try zlevel.format.json.serializeLevel(allocator, level);
        defer allocator.free(payload);
        try self.backend.writeAtomic(self.io, allocator, path, payload);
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

    /// Serializes `pack` as `.pack.json` / `pack.json` and writes it atomically to `path`.
    pub fn savePackJson(
        self: Store,
        path: []const u8,
        pack: *const zlevel.format.PackManifest,
    ) !void {
        const allocator = self.allocator;
        const payload = try zlevel.format.json.serializePack(allocator, pack);
        defer allocator.free(payload);
        try self.backend.writeAtomic(self.io, allocator, path, payload);
    }

    /// Reads and parses a `.pack.json` / `pack.json` manifest from `path`.
    /// Returns a typed error if the file is missing, unreadable, or malformed.
    pub fn loadPackJson(
        self: Store,
        path: []const u8,
    ) LevelLoadError!zlevel.format.PackManifest {
        const allocator = self.allocator;
        const bytes = self.backend.readAll(self.io, allocator, path, .{}) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.IoError,
        };
        defer allocator.free(bytes);
        return try zlevel.format.json.parsePack(allocator, bytes);
    }

    /// Recursively scans the mount (up to depth 3) for `pack.json` / `*.pack.json` chapter
    /// manifests and `*.level.json` files, optionally populating a playable `CourseCatalog`
    /// (`opts.build_catalog`) alongside full file metadata for the Level Editor.
    /// Missing directories or malformed files never crash discovery; issues are captured in
    /// `result.warnings`.
    pub fn discoverContent(
        self: Store,
        opts: DiscoverOptions,
    ) std.mem.Allocator.Error!DiscoveryResult {
        const allocator = self.allocator;
        var result: DiscoveryResult = .empty;
        errdefer result.deinit(allocator);

        const entries = self.backend.list(self.io, allocator, "", .{ .recursive = true, .max_depth = 4 }) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            try appendWarning(&result.warnings, allocator, "Cannot list levels: {s}", .{@errorName(err)});
            return result;
        };
        defer z.freeList(allocator, entries);

        var claimed_paths: std.StringHashMapUnmanaged(void) = .empty;
        defer {
            var it = claimed_paths.keyIterator();
            while (it.next()) |k| allocator.free(k.*);
            claimed_paths.deinit(allocator);
        }

        for (entries) |entry| {
            const pack_path = entry.key;
            if (!visibleFile(entry) or !isPackFilename(z.path.basename(pack_path))) continue;
            var manifest = self.loadPackJson(pack_path) catch |err| {
                try appendWarning(&result.warnings, allocator, "Skipping pack '{s}': {s}", .{ pack_path, @errorName(err) });
                continue;
            };
            defer manifest.deinit(allocator);

            if (!std.mem.eql(u8, manifest.game, gravity_sniper.level_adapter.GAME_ID)) {
                try appendWarning(&result.warnings, allocator, "Skipping pack '{s}': game '{s}' does not match '{s}'", .{
                    pack_path,
                    manifest.game,
                    gravity_sniper.level_adapter.GAME_ID,
                });
                continue;
            }

            const dir_slice = z.path.dirname(pack_path) orelse "";
            const pack_id_owned = try derivePackId(allocator, &manifest, pack_path, dir_slice);
            defer allocator.free(pack_id_owned);

            const chapter = readPackChapter(&manifest);

            var dp = try DiscoveredPack.init(
                allocator,
                pack_path,
                dir_slice,
                pack_id_owned,
                manifest.name,
                chapter,
            );
            errdefer dp.deinit(allocator);

            var valid_holes: std.ArrayListUnmanaged(gravity_sniper.types.HoleSpec) = .empty;
            defer valid_holes.deinit(allocator);
            var valid_count: usize = 0;

            for (manifest.levels.items) |raw_lvl_path| {
                const resolved = self.resolvePackLevelPath(dir_slice, raw_lvl_path) catch |err| {
                    if (err == error.OutOfMemory) return error.OutOfMemory;
                    try appendWarning(&result.warnings, allocator, "Pack '{s}' level '{s}': {s}", .{ pack_path, raw_lvl_path, @errorName(err) });
                    continue;
                };
                defer allocator.free(resolved);

                if (!claimed_paths.contains(resolved)) {
                    const key_copy = try allocator.dupe(u8, resolved);
                    errdefer allocator.free(key_copy);
                    try claimed_paths.put(allocator, key_copy, {});
                }

                var inspected = try self.inspectLevelFile(resolved);
                errdefer inspected.entry.deinit(allocator);

                if (inspected.hole) |hole| {
                    if (valid_count < gravity_sniper.types.MAX_COURSE_HOLES) {
                        valid_count += 1;
                        if (opts.build_catalog) {
                            try valid_holes.append(allocator, hole);
                        }
                    } else {
                        try appendWarning(&result.warnings, allocator, "Pack '{s}' exceeds MAX_COURSE_HOLES; ignoring '{s}'", .{
                            pack_path,
                            resolved,
                        });
                    }
                } else {
                    try appendWarning(&result.warnings, allocator, "Pack '{s}' level '{s}': {s}", .{
                        pack_path,
                        resolved,
                        inspected.entry.error_msg,
                    });
                }

                try dp.levels.append(allocator, inspected.entry);
            }

            if (valid_count > 0) {
                dp.playable = true;
                if (opts.build_catalog) {
                    var cpack = try CoursePack.init(
                        allocator,
                        dp.pack_id,
                        dp.name,
                        dp.chapter,
                        valid_holes.items,
                    );
                    errdefer cpack.deinit(allocator);
                    try result.catalog.addPack(allocator, cpack);
                }
            } else {
                try appendWarning(&result.warnings, allocator, "Pack '{s}' has no valid playable levels", .{pack_path});
            }

            try result.packs.append(allocator, dp);
        }

        // Collect standalone/loose `.level.json` files not referenced by any pack.
        for (entries) |entry| {
            const lvl_path = entry.key;
            if (!visibleFile(entry) or !std.mem.endsWith(u8, lvl_path, ".level.json")) continue;
            if (claimed_paths.contains(lvl_path)) continue;
            var inspected = try self.inspectLevelFile(lvl_path);
            errdefer inspected.entry.deinit(allocator);
            if (!inspected.entry.valid) {
                try appendWarning(&result.warnings, allocator, "Loose level '{s}': {s}", .{
                    lvl_path,
                    inspected.entry.error_msg,
                });
            }
            try result.loose_levels.append(allocator, inspected.entry);
        }

        if (opts.build_catalog) {
            result.catalog.sortByChapter();
        }
        sortDiscoveredPacks(result.packs.items);

        return result;
    }

    /// Single-source catalog loader for desktop runtime and headless `--debug-io` sessions.
    /// Discovers playable packs in this mount, logs any discovery warnings via
    /// `gravity_sniper.log`, transfers ownership of `catalog`, and cleans up all other
    /// discovery allocations.
    pub fn loadCatalog(
        self: Store,
    ) std.mem.Allocator.Error!CourseCatalog {
        const allocator = self.allocator;
        var disc = try self.discoverContent(.{ .build_catalog = true });
        defer disc.deinit(allocator);
        for (disc.warnings.items) |w| {
            gravity_sniper.log.warn(.stage, "content_discovery: {s}", .{w});
        }
        const catalog = disc.catalog;
        disc.catalog = .empty;
        return catalog;
    }

    // ============================================================================
    // Discovery, metadata & path helpers
    // ============================================================================

    const InspectedLevel = struct {
        entry: DiscoveredLevel,
        hole: ?gravity_sniper.types.HoleSpec,
    };

    fn inspectLevelFile(
        self: Store,
        path: []const u8,
    ) std.mem.Allocator.Error!InspectedLevel {
        const allocator = self.allocator;
        var lvl = self.loadLevelJson(path) catch |err| {
            const stem = levelStemFromPath(path);
            return .{
                .entry = try DiscoveredLevel.init(allocator, path, stem, stem, 3, false, @errorName(err)),
                .hole = null,
            };
        };
        defer lvl.deinit(allocator);

        var conv = try gravity_sniper.level_adapter.levelToHoleSpec(allocator, &lvl);
        defer conv.deinit(allocator);

        const par: u32 = gravity_sniper.level_adapter.clampPar(lvl.getIntMeta("par", 3));

        if (conv.hole) |hole| {
            return .{
                .entry = try DiscoveredLevel.init(allocator, path, lvl.id, lvl.name, par, true, ""),
                .hole = hole,
            };
        }

        const first_err = if (conv.report.diagnostics.items.len > 0)
            conv.report.diagnostics.items[0].message
        else
            "validation failed";
        return .{
            .entry = try DiscoveredLevel.init(allocator, path, lvl.id, lvl.name, par, false, first_err),
            .hole = null,
        };
    }

    fn visibleFile(entry: z.ListEntry) bool {
        return entry.meta.kind == .file and entry.key[0] != '.' and std.mem.find(u8, entry.key, "/.") == null;
    }

    fn isPackFilename(name: []const u8) bool {
        return std.mem.eql(u8, name, "pack.json") or std.mem.endsWith(u8, name, ".pack.json");
    }

    /// Prefer pack-relative paths, then try older levels-root references.
    pub fn resolvePackLevelPath(self: Store, pack_dir: []const u8, raw: []const u8) ![]u8 {
        const local = try z.path.joinKey(self.allocator, pack_dir, raw);
        errdefer self.allocator.free(local);
        if (try self.backend.exists(self.io, local)) return local;
        const key = z.path.normalizeKey(self.allocator, raw) catch |err| switch (err) {
            error.InvalidPath => return local, // A valid relative parent may require pack_dir.
            else => return err,
        };
        defer self.allocator.free(key);
        const fallback = if (std.mem.startsWith(u8, key, DEFAULT_LEVELS_DIR ++ "/")) key[DEFAULT_LEVELS_DIR.len + 1 ..] else key;
        if (!try self.backend.exists(self.io, fallback)) return local;
        const result = try self.allocator.dupe(u8, fallback);
        self.allocator.free(local);
        return result;
    }
};

pub fn discoverDirectory(io: std.Io, allocator: std.mem.Allocator, root_dir: []const u8, opts: DiscoverOptions) !DiscoveryResult {
    var disk: z.FsBackend = .{ .root = root_dir };
    const store: Store = .{ .io = io, .allocator = allocator, .backend = z.backend(&disk) };
    return store.discoverContent(opts);
}

pub fn loadCatalogFromDisk(io: std.Io, allocator: std.mem.Allocator, root_dir: []const u8) !CourseCatalog {
    var disk: z.FsBackend = .{ .root = root_dir };
    const store: Store = .{ .io = io, .allocator = allocator, .backend = z.backend(&disk) };
    return store.loadCatalog();
}

pub fn getPackStringMeta(manifest: *const zlevel.format.PackManifest, key: []const u8) ?[]const u8 {
    for (manifest.meta.items) |m| {
        if (std.mem.eql(u8, m.key, key) and m.value == .string and m.value.string.len > 0) {
            return m.value.string;
        }
    }
    return null;
}

pub fn getPackIntMeta(manifest: *const zlevel.format.PackManifest, key: []const u8) ?i64 {
    for (manifest.meta.items) |m| {
        if (std.mem.eql(u8, m.key, key) and m.value == .int) {
            return m.value.int;
        }
    }
    return null;
}

fn derivePackId(
    allocator: std.mem.Allocator,
    manifest: *const zlevel.format.PackManifest,
    pack_path: []const u8,
    dir_path: []const u8,
) std.mem.Allocator.Error![]u8 {
    var raw_id: []const u8 = "pack";
    if (getPackStringMeta(manifest, gravity_sniper.level_adapter.PACK_META_ID)) |meta_id| {
        raw_id = meta_id;
    } else {
        const base = z.path.basename(pack_path);
        if (std.mem.eql(u8, base, "pack.json")) {
            const dir_base = z.path.basename(dir_path);
            if (dir_base.len > 0 and !std.mem.eql(u8, dir_base, ".")) {
                raw_id = dir_base;
            }
        } else if (std.mem.endsWith(u8, base, ".pack.json")) {
            const stem = base[0 .. base.len - ".pack.json".len];
            if (stem.len > 0) raw_id = stem;
        }
    }

    const sanitized = gravity_sniper.types.sanitizePackId(raw_id);
    const final_id = if (!sanitized.isEmpty()) sanitized.slice() else "pack";
    return allocator.dupe(u8, final_id);
}

fn readPackChapter(manifest: *const zlevel.format.PackManifest) u32 {
    if (getPackIntMeta(manifest, gravity_sniper.level_adapter.PACK_META_CHAPTER)) |val| {
        if (val > 0) return @intCast(std.math.clamp(val, 1, 9999));
    }
    return 0;
}

fn levelStemFromPath(path: []const u8) []const u8 {
    const base = z.path.basename(path);
    if (std.mem.endsWith(u8, base, ".level.json")) {
        return base[0 .. base.len - ".level.json".len];
    }
    return base;
}

fn appendWarning(
    list: *std.ArrayListUnmanaged([]u8),
    allocator: std.mem.Allocator,
    comptime fmt_str: []const u8,
    args: anytype,
) std.mem.Allocator.Error!void {
    const msg = try std.fmt.allocPrint(allocator, fmt_str, args);
    errdefer allocator.free(msg);
    try list.append(allocator, msg);
}

fn sortDiscoveredPacks(items: []DiscoveredPack) void {
    const Less = struct {
        fn lessThan(_: void, a: DiscoveredPack, b: DiscoveredPack) bool {
            return gravity_sniper.course.comparePackOrder(a.chapter, a.pack_id, b.chapter, b.pack_id);
        }
    };
    std.mem.sort(DiscoveredPack, items, {}, Less.lessThan);
}

// ====================================================================
// TESTS
// ====================================================================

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

    try store.saveLevelJson(test_path, &lvl);

    var reloaded = try store.loadLevelJson(test_path);
    defer reloaded.deinit(alloc);
    try testing.expect(lvl.eql(&reloaded));

    const bad_path = "gravity_sniper_level_bad_test.level.json";
    try store.backend.writeAtomic(io, alloc, bad_path, "{ not valid json !!!");
    try testing.expectError(error.InvalidJson, store.loadLevelJson(bad_path));
}

test "content_storage - real levels/ and ./levels discovery normalize paths without duplicating packed levels" {
    const io = testing.io;
    const alloc = testing.allocator;

    // 1. Canonical `levels/` discovery finds Chapter 1 cleanly.
    var live = try discoverDirectory(io, alloc, DEFAULT_LEVELS_DIR, .{ .build_catalog = true });
    defer live.deinit(alloc);

    try testing.expect(live.catalog.len() >= 1);
    const ch1_idx = live.catalog.findById("01_black_hole").?;
    const ch1 = live.catalog.get(ch1_idx).?;
    try testing.expectEqual(@as(u32, 5), ch1.holeCount());
    try testing.expectEqual(@as(u32, 13), ch1.totalPar());
    try testing.expectEqual(@as(u32, 1), ch1.chapter);

    // Every hole in Chapter 1 is strictly BH-solo and deterministically solvable.
    for (ch1.holeSlice(), 0..) |hole, idx| {
        try testing.expectEqual(@as(u32, @intCast(idx + 1)), hole.hole_index);
        try testing.expect(hole.well_count >= 1);
        for (hole.wellSlice()) |w| {
            try testing.expect(w.mass > 0.0);
            try testing.expect(!w.motion.isMoving());
        }
        try testing.expectEqual(@as(usize, 0), hole.reflector_count);
        try testing.expectEqual(@as(usize, 0), hole.speed_zone_count);
        try testing.expectEqual(@as(usize, 0), hole.wormhole_count);
        try testing.expect(gravity_sniper.course.findWinningShot(&hole, .{}) != null);
    }

    // 2. "./levels" normalized discovery matches identically and NEVER duplicates Chapter 1 levels into loose_levels.
    var dotted = try discoverDirectory(io, alloc, "./levels", .{ .build_catalog = true });
    defer dotted.deinit(alloc);

    try testing.expectEqual(live.catalog.len(), dotted.catalog.len());
    try testing.expectEqual(live.packs.items.len, dotted.packs.items.len);
    try testing.expectEqual(live.loose_levels.items.len, dotted.loose_levels.items.len);
    for (dotted.loose_levels.items) |loose| {
        try testing.expect(std.mem.indexOf(u8, loose.path, "01_black_hole") == null);
    }

    // 3. `build_catalog = false` skips CourseCatalog construction while preserving pack/level metadata.
    var meta_only = try discoverDirectory(io, alloc, DEFAULT_LEVELS_DIR, .{ .build_catalog = false });
    defer meta_only.deinit(alloc);
    try testing.expectEqual(@as(usize, 0), meta_only.catalog.len());
    try testing.expectEqual(live.packs.items.len, meta_only.packs.items.len);
    try testing.expect(meta_only.packs.items[0].playable);

    // 4. Single-source `loadCatalogFromDisk` returns the playable CourseCatalog directly.
    var catalog = try loadCatalogFromDisk(io, alloc, DEFAULT_LEVELS_DIR);
    defer catalog.deinit(alloc);
    try testing.expectEqual(live.catalog.len(), catalog.len());
    try testing.expect(catalog.findById("01_black_hole") != null);

    // 5. Missing directory degrades gracefully to empty result.
    var missing = try discoverDirectory(io, alloc, "/tmp/gravity_sniper_missing_levels_dir_xyz", .{});
    defer missing.deinit(alloc);
    try testing.expectEqual(@as(usize, 0), missing.catalog.len());
    try testing.expectEqual(@as(usize, 0), missing.packs.items.len);
    try testing.expectEqual(@as(usize, 0), missing.loose_levels.items.len);
}

test "memory discovery normalizes manifest references, rejects escapes and excludes packed files" {
    const a = testing.allocator;
    var mem = z.MemoryBackend.init(a);
    defer mem.deinit();
    const store: Store = .{ .backend = z.backend(&mem), .io = testing.io, .allocator = a };
    var lvl = try gravity_sniper.level_adapter.createStarterLevel(a);
    defer lvl.deinit(a);
    try store.saveLevelJson("chapter/sub/a.level.json", &lvl);
    try store.saveLevelJson("loose.level.json", &lvl);
    try store.saveLevelJson(".hidden/a.level.json", &lvl);
    var pack = try zlevel.format.PackManifest.init(a, gravity_sniper.level_adapter.GAME_ID, "Memory");
    defer pack.deinit(a);
    try pack.addLevelPath(a, ".\\sub//a.level.json");
    try pack.addLevelPath(a, "../../outside.level.json");
    try store.savePackJson("chapter/pack.json", &pack);
    var disc = try store.discoverContent(.{});
    defer disc.deinit(a);
    try testing.expectEqual(1, disc.catalog.len());
    try testing.expectEqual(1, disc.catalog.get(0).?.holeCount());
    try testing.expectEqual(1, disc.loose_levels.items.len);
    try testing.expectEqualStrings("loose.level.json", disc.loose_levels.items[0].path);
    try testing.expectEqual(1, disc.warnings.items.len);
}
