//! Raylib-free data-driven level and pack discovery, JSON load/save, and catalog
//! loading at the platform boundary.
//!
//! Strictly decoupled from Raylib, windowing, audio, editor workflows, and UI modules
//! so headless tools (`--debug-io --headless`), unit tests, and desktop builds share
//! one canonical content discovery and persistence pipeline.
const std = @import("std");
const gravity_sniper = @import("gravity_sniper");
const zlevel = @import("zlevel_editor");
const fs_util = @import("fs_util.zig");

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

/// Serializes `level` as `.level.json` and writes it atomically to `path`.
pub fn saveLevelJson(
    io: std.Io,
    allocator: std.mem.Allocator,
    path: []const u8,
    level: *const zlevel.format.Level,
) !void {
    fs_util.ensureParentDir(io, path);
    const payload = try zlevel.format.json.serializeLevel(allocator, level);
    defer allocator.free(payload);
    try fs_util.saveBytesAtomic(io, path, payload);
}

/// Reads and parses a `.level.json` file from `path`.
/// Returns a typed error if the file is missing, unreadable, or malformed.
pub fn loadLevelJson(
    io: std.Io,
    allocator: std.mem.Allocator,
    path: []const u8,
) LevelLoadError!zlevel.format.Level {
    const bytes = fs_util.readBytes(io, allocator, path) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.IoError,
    };
    defer allocator.free(bytes);
    return try zlevel.format.json.parseLevel(allocator, bytes);
}

/// Serializes `pack` as `.pack.json` / `pack.json` and writes it atomically to `path`.
pub fn savePackJson(
    io: std.Io,
    allocator: std.mem.Allocator,
    path: []const u8,
    pack: *const zlevel.format.PackManifest,
) !void {
    fs_util.ensureParentDir(io, path);
    const payload = try zlevel.format.json.serializePack(allocator, pack);
    defer allocator.free(payload);
    try fs_util.saveBytesAtomic(io, path, payload);
}

/// Reads and parses a `.pack.json` / `pack.json` manifest from `path`.
/// Returns a typed error if the file is missing, unreadable, or malformed.
pub fn loadPackJson(
    io: std.Io,
    allocator: std.mem.Allocator,
    path: []const u8,
) LevelLoadError!zlevel.format.PackManifest {
    const bytes = fs_util.readBytes(io, allocator, path) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.IoError,
    };
    defer allocator.free(bytes);
    return try zlevel.format.json.parsePack(allocator, bytes);
}

/// Recursively scans `root_dir` (up to depth 3) for `pack.json` / `*.pack.json` chapter
/// manifests and `*.level.json` files, optionally populating a playable `CourseCatalog`
/// (`opts.build_catalog`) alongside full file metadata for the Level Editor.
/// Missing directories or malformed files never crash discovery; issues are captured in
/// `result.warnings`.
pub fn discoverContent(
    io: std.Io,
    allocator: std.mem.Allocator,
    root_dir: []const u8,
    opts: DiscoverOptions,
) std.mem.Allocator.Error!DiscoveryResult {
    var result: DiscoveryResult = .empty;
    errdefer result.deinit(allocator);

    const norm_root = try fs_util.normalizeRelPath(allocator, root_dir);
    defer allocator.free(norm_root);

    var pack_paths: std.ArrayListUnmanaged([]u8) = .empty;
    defer {
        for (pack_paths.items) |p| allocator.free(p);
        pack_paths.deinit(allocator);
    }

    var level_paths: std.ArrayListUnmanaged([]u8) = .empty;
    defer {
        for (level_paths.items) |p| allocator.free(p);
        level_paths.deinit(allocator);
    }

    try scanDirectoryRecursive(io, allocator, norm_root, 0, &pack_paths, &level_paths);

    sortStringList(pack_paths.items);
    sortStringList(level_paths.items);

    var claimed_paths: std.StringHashMapUnmanaged(void) = .empty;
    defer {
        var it = claimed_paths.keyIterator();
        while (it.next()) |k| allocator.free(k.*);
        claimed_paths.deinit(allocator);
    }

    for (pack_paths.items) |pack_path| {
        var manifest = loadPackJson(io, allocator, pack_path) catch |err| {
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

        const dir_slice = std.fs.path.dirname(pack_path) orelse norm_root;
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
            const resolved = try resolvePackLevelPath(io, allocator, dir_slice, raw_lvl_path);
            defer allocator.free(resolved);

            if (!claimed_paths.contains(resolved)) {
                const key_copy = try allocator.dupe(u8, resolved);
                errdefer allocator.free(key_copy);
                try claimed_paths.put(allocator, key_copy, {});
            }

            var inspected = try inspectLevelFile(io, allocator, resolved);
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
    for (level_paths.items) |lvl_path| {
        if (claimed_paths.contains(lvl_path)) continue;
        var inspected = try inspectLevelFile(io, allocator, lvl_path);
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
/// Discovers playable packs under `root_dir`, logs any discovery warnings via
/// `gravity_sniper.log`, transfers ownership of `catalog`, and cleans up all other
/// discovery allocations.
pub fn loadCatalogFromDisk(
    io: std.Io,
    allocator: std.mem.Allocator,
    root_dir: []const u8,
) std.mem.Allocator.Error!CourseCatalog {
    var disc = try discoverContent(io, allocator, root_dir, .{ .build_catalog = true });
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
    io: std.Io,
    allocator: std.mem.Allocator,
    path: []const u8,
) std.mem.Allocator.Error!InspectedLevel {
    var lvl = loadLevelJson(io, allocator, path) catch |err| {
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

fn scanDirectoryRecursive(
    io: std.Io,
    allocator: std.mem.Allocator,
    dir_path: []const u8,
    depth: u32,
    pack_paths: *std.ArrayListUnmanaged([]u8),
    level_paths: *std.ArrayListUnmanaged([]u8),
) std.mem.Allocator.Error!void {
    if (depth > 3) return;

    var dir = std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch return;
    defer dir.close(io);

    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        if (entry.name.len == 0 or entry.name[0] == '.') continue;
        const joined = try fs_util.joinSlashPath(allocator, dir_path, entry.name);
        defer allocator.free(joined);
        const child_path = try fs_util.normalizeRelPath(allocator, joined);

        switch (entry.kind) {
            .directory => {
                defer allocator.free(child_path);
                try scanDirectoryRecursive(io, allocator, child_path, depth + 1, pack_paths, level_paths);
            },
            .file => {
                if (isPackFilename(entry.name)) {
                    errdefer allocator.free(child_path);
                    try pack_paths.append(allocator, child_path);
                } else if (std.mem.endsWith(u8, entry.name, ".level.json")) {
                    errdefer allocator.free(child_path);
                    try level_paths.append(allocator, child_path);
                } else {
                    allocator.free(child_path);
                }
            },
            else => allocator.free(child_path),
        }
    }
}

fn isPackFilename(name: []const u8) bool {
    return std.mem.eql(u8, name, "pack.json") or std.mem.endsWith(u8, name, ".pack.json");
}

/// Resolves a level path listed inside a pack manifest:
/// 1. Checks pack-directory-relative (`joinSlashPath(pack_dir, raw_path)`) FIRST for relative paths.
/// 2. Falls back to `raw_path` (if absolute or exists relative to cwd).
/// Always returns a canonical normalized path via `fs_util.normalizeRelPath`.
pub fn resolvePackLevelPath(
    io: std.Io,
    allocator: std.mem.Allocator,
    pack_dir: []const u8,
    raw_path: []const u8,
) std.mem.Allocator.Error![]u8 {
    if (!std.fs.path.isAbsolute(raw_path)) {
        const joined = try fs_util.joinSlashPath(allocator, pack_dir, raw_path);
        defer allocator.free(joined);
        const norm_joined = try fs_util.normalizeRelPath(allocator, joined);
        if (fs_util.fileExists(io, norm_joined)) {
            return norm_joined;
        }
        allocator.free(norm_joined);
    }

    const norm_raw = try fs_util.normalizeRelPath(allocator, raw_path);
    if (std.fs.path.isAbsolute(raw_path) or fs_util.fileExists(io, norm_raw)) {
        return norm_raw;
    }
    allocator.free(norm_raw);

    // Neither pack-relative nor cwd-relative exists; report canonical pack-relative path.
    const joined = try fs_util.joinSlashPath(allocator, pack_dir, raw_path);
    defer allocator.free(joined);
    return fs_util.normalizeRelPath(allocator, joined);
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
        const base = std.fs.path.basename(pack_path);
        if (std.mem.eql(u8, base, "pack.json")) {
            const dir_base = std.fs.path.basename(dir_path);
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
    const base = std.fs.path.basename(path);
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

fn sortStringList(items: [][]u8) void {
    const Less = struct {
        fn lessThan(_: void, a: []u8, b: []u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    };
    std.mem.sort([]u8, items, {}, Less.lessThan);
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

    try testing.expectError(
        error.IoError,
        loadLevelJson(io, alloc, "/tmp/gravity_sniper_nonexistent_level.level.json"),
    );

    const hole = gravity_sniper.test_fixtures.holeByIndex(9);
    var lvl = try gravity_sniper.level_adapter.holeSpecToLevel(alloc, &hole);
    defer lvl.deinit(alloc);

    const test_path = "/tmp/gravity_sniper_level_roundtrip_test.level.json";
    defer std.Io.Dir.deleteFileAbsolute(io, test_path) catch {};

    try saveLevelJson(io, alloc, test_path, &lvl);

    var reloaded = try loadLevelJson(io, alloc, test_path);
    defer reloaded.deinit(alloc);
    try testing.expect(lvl.eql(&reloaded));

    const bad_path = "/tmp/gravity_sniper_level_bad_test.level.json";
    defer std.Io.Dir.deleteFileAbsolute(io, bad_path) catch {};
    try fs_util.writeBytesDirect(io, bad_path, "{ not valid json !!!");
    try testing.expectError(error.InvalidJson, loadLevelJson(io, alloc, bad_path));
}

test "content_storage - real levels/ and ./levels discovery normalize paths without duplicating packed levels" {
    const io = testing.io;
    const alloc = testing.allocator;

    // 1. Canonical `levels/` discovery finds Chapter 1 cleanly.
    var live = try discoverContent(io, alloc, DEFAULT_LEVELS_DIR, .{ .build_catalog = true });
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
    var dotted = try discoverContent(io, alloc, "./levels", .{ .build_catalog = true });
    defer dotted.deinit(alloc);

    try testing.expectEqual(live.catalog.len(), dotted.catalog.len());
    try testing.expectEqual(live.packs.items.len, dotted.packs.items.len);
    try testing.expectEqual(live.loose_levels.items.len, dotted.loose_levels.items.len);
    for (dotted.loose_levels.items) |loose| {
        try testing.expect(std.mem.indexOf(u8, loose.path, "01_black_hole") == null);
    }

    // 3. `build_catalog = false` skips CourseCatalog construction while preserving pack/level metadata.
    var meta_only = try discoverContent(io, alloc, DEFAULT_LEVELS_DIR, .{ .build_catalog = false });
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
    var missing = try discoverContent(io, alloc, "/tmp/gravity_sniper_missing_levels_dir_xyz", .{});
    defer missing.deinit(alloc);
    try testing.expectEqual(@as(usize, 0), missing.catalog.len());
    try testing.expectEqual(@as(usize, 0), missing.packs.items.len);
    try testing.expectEqual(@as(usize, 0), missing.loose_levels.items.len);
}
