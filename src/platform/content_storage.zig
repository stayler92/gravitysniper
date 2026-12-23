//! Raylib-free data-driven level and pack discovery, catalog loading, and editor authoring
//! persistence at the platform boundary.
//!
//! Strictly decoupled from Raylib, windowing, audio, and UI modules so headless tools
//! (`--debug-io --headless`), unit tests, and desktop builds share one canonical content
//! discovery and persistence pipeline.
const std = @import("std");
const app_build_options = @import("app_build_options");
const gravity_sniper = @import("gravity_sniper");
const zlevel = @import("zlevel_editor");
const fs_util = @import("fs_util.zig");

pub const CoursePack = gravity_sniper.CoursePack;
pub const CourseCatalog = gravity_sniper.CourseCatalog;
pub const DEFAULT_LEVELS_DIR = "levels";
pub const EDITOR_AUTHORING_ENABLED: bool = app_build_options.enable_editor;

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

/// Target path and level id returned by `nextLooseLevelPath`.
pub const LooseLevelTarget = struct {
    path: []u8,
    id: []u8,

    pub fn deinit(self: *LooseLevelTarget, allocator: std.mem.Allocator) void {
        allocator.free(self.path);
        allocator.free(self.id);
        self.* = undefined;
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
// Editor authoring mutations (used when `app_build_options.enable_editor` is true)
// ============================================================================

/// Finds the next unused `{root_dir}/custom_{n:0>2}.level.json` path without writing
/// anything to disk, allowing unsaved editor documents to save directly in a single write.
pub fn nextLooseLevelPath(
    io: std.Io,
    allocator: std.mem.Allocator,
    root_dir: []const u8,
) std.mem.Allocator.Error!LooseLevelTarget {
    const norm_root = try fs_util.normalizeRelPath(allocator, root_dir);
    defer allocator.free(norm_root);

    var num: usize = 1;
    while (true) : (num += 1) {
        const id_owned = try std.fmt.allocPrint(allocator, "custom_{d:0>2}", .{num});
        errdefer allocator.free(id_owned);

        const filename = try std.fmt.allocPrint(allocator, "{s}.level.json", .{id_owned});
        defer allocator.free(filename);

        const joined = try fs_util.joinSlashPath(allocator, norm_root, filename);
        defer allocator.free(joined);

        const path_try = try fs_util.normalizeRelPath(allocator, joined);
        if (!fs_util.fileExists(io, path_try)) {
            return .{ .path = path_try, .id = id_owned };
        }
        allocator.free(path_try);
        allocator.free(id_owned);
    }
}

/// Creates a new standalone starter `.level.json` directly under `root_dir` using
/// `nextLooseLevelPath` and writes it once atomically, returning the owned normalized path.
pub fn createLooseLevel(
    io: std.Io,
    allocator: std.mem.Allocator,
    root_dir: []const u8,
) ![]u8 {
    const target = try nextLooseLevelPath(io, allocator, root_dir);
    defer allocator.free(target.id);
    errdefer allocator.free(target.path);

    var starter = try gravity_sniper.level_adapter.createStarterLevel(allocator);
    defer starter.deinit(allocator);

    const id_copy = try allocator.dupe(u8, target.id);
    allocator.free(starter.id);
    starter.id = id_copy;

    const display_num = if (std.mem.startsWith(u8, target.id, "custom_"))
        std.fmt.parseInt(usize, target.id["custom_".len..], 10) catch 1
    else
        1;
    const name_copy = try std.fmt.allocPrint(allocator, "Custom Hole {d}", .{display_num});
    allocator.free(starter.name);
    starter.name = name_copy;
    try starter.setMeta(allocator, "hole_index", .{ .int = 1 });

    try saveLevelJson(io, allocator, target.path, &starter);
    return target.path;
}

/// Creates a new starter `.level.json` inside `dir_path`, appends its portable
/// pack-directory-relative filename (e.g. `"bh_06_new_hole.level.json"`) to `pack_path`,
/// updates `course_par`, persists both atomically, and returns the owned normalized full path.
pub fn createLevelInPack(
    io: std.Io,
    allocator: std.mem.Allocator,
    pack_path: []const u8,
    dir_path: []const u8,
) ![]u8 {
    var manifest = try loadPackJson(io, allocator, pack_path);
    defer manifest.deinit(allocator);

    const norm_dir = try fs_util.normalizeRelPath(allocator, dir_path);
    defer allocator.free(norm_dir);

    const next_index: usize = manifest.levels.items.len + 1;
    var prefix_buf: [32]u8 = undefined;
    const prefix = deriveLevelFilePrefix(&prefix_buf, &manifest);

    var candidate_num: usize = next_index;
    var new_full_path: []u8 = undefined;
    var rel_filename: []u8 = undefined;
    var id_buf: [64]u8 = undefined;
    var id_slice: []const u8 = undefined;

    while (true) : (candidate_num += 1) {
        id_slice = std.fmt.bufPrint(&id_buf, "{s}_{d:0>2}_new_hole", .{ prefix, candidate_num }) catch "hole_new";
        const fname_try = try std.fmt.allocPrint(allocator, "{s}.level.json", .{id_slice});
        errdefer allocator.free(fname_try);

        const joined = try fs_util.joinSlashPath(allocator, norm_dir, fname_try);
        defer allocator.free(joined);
        const full_try = try fs_util.normalizeRelPath(allocator, joined);
        if (!fs_util.fileExists(io, full_try)) {
            rel_filename = fname_try;
            new_full_path = full_try;
            break;
        }
        allocator.free(full_try);
        allocator.free(fname_try);
    }
    defer allocator.free(rel_filename);
    errdefer allocator.free(new_full_path);

    var starter = try gravity_sniper.level_adapter.createStarterLevel(allocator);
    defer starter.deinit(allocator);

    const id_copy = try allocator.dupe(u8, id_slice);
    allocator.free(starter.id);
    starter.id = id_copy;
    const name_copy = try std.fmt.allocPrint(allocator, "Hole {d}", .{next_index});
    allocator.free(starter.name);
    starter.name = name_copy;
    try starter.setMeta(allocator, "hole_index", .{ .int = @intCast(next_index) });

    try saveLevelJson(io, allocator, new_full_path, &starter);
    try manifest.addLevelPath(allocator, rel_filename);
    try updateManifestCoursePar(io, allocator, &manifest, norm_dir);
    try savePackJson(io, allocator, pack_path, &manifest);

    return new_full_path;
}

/// Swaps `pack.levels[index]` with `pack.levels[index + delta]`, synchronizes `hole_index`
/// metadata inside the moved level files, updates `course_par`, and saves `pack_path` atomically.
pub fn reorderPackLevel(
    io: std.Io,
    allocator: std.mem.Allocator,
    pack_path: []const u8,
    index: usize,
    delta: i32,
) !bool {
    if (delta == 0) return false;
    var manifest = try loadPackJson(io, allocator, pack_path);
    defer manifest.deinit(allocator);

    const len = manifest.levels.items.len;
    if (index >= len) return false;
    const target_i64 = @as(i64, @intCast(index)) + delta;
    if (target_i64 < 0 or target_i64 >= @as(i64, @intCast(len))) return false;
    const target: usize = @intCast(target_i64);

    const tmp = manifest.levels.items[index];
    manifest.levels.items[index] = manifest.levels.items[target];
    manifest.levels.items[target] = tmp;

    const dir_slice = std.fs.path.dirname(pack_path) orelse DEFAULT_LEVELS_DIR;
    for ([_]usize{ index, target }) |pos| {
        const resolved = try resolvePackLevelPath(io, allocator, dir_slice, manifest.levels.items[pos]);
        defer allocator.free(resolved);
        if (loadLevelJson(io, allocator, resolved)) |loaded| {
            var lvl = loaded;
            defer lvl.deinit(allocator);
            try lvl.setMeta(allocator, "hole_index", .{ .int = @intCast(pos + 1) });
            saveLevelJson(io, allocator, resolved, &lvl) catch {};
        } else |_| {}
    }

    try updateManifestCoursePar(io, allocator, &manifest, dir_slice);
    try savePackJson(io, allocator, pack_path, &manifest);
    return true;
}

/// Recomputes `meta.course_par` on `pack_path` after a member level is edited/saved.
pub fn syncPackCoursePar(io: std.Io, allocator: std.mem.Allocator, pack_path: []const u8) !void {
    var manifest = try loadPackJson(io, allocator, pack_path);
    defer manifest.deinit(allocator);
    const dir_slice = std.fs.path.dirname(pack_path) orelse DEFAULT_LEVELS_DIR;
    try updateManifestCoursePar(io, allocator, &manifest, dir_slice);
    try savePackJson(io, allocator, pack_path, &manifest);
}

// ============================================================================
// Internal discovery & path helpers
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
fn resolvePackLevelPath(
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

fn derivePackId(
    allocator: std.mem.Allocator,
    manifest: *const zlevel.format.PackManifest,
    pack_path: []const u8,
    dir_path: []const u8,
) std.mem.Allocator.Error![]u8 {
    var raw_id: []const u8 = "pack";
    var found_meta = false;
    for (manifest.meta.items) |m| {
        if (std.mem.eql(u8, m.key, gravity_sniper.level_adapter.PACK_META_ID)) {
            if (m.value == .string and m.value.string.len > 0) {
                raw_id = m.value.string;
                found_meta = true;
                break;
            }
        }
    }
    if (!found_meta) {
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
    for (manifest.meta.items) |m| {
        if (std.mem.eql(u8, m.key, gravity_sniper.level_adapter.PACK_META_CHAPTER)) {
            if (m.value == .int and m.value.int > 0) {
                return @intCast(std.math.clamp(m.value.int, 1, 9999));
            }
        }
    }
    return 0;
}

fn deriveLevelFilePrefix(buf: []u8, manifest: *const zlevel.format.PackManifest) []const u8 {
    for (manifest.meta.items) |m| {
        if (std.mem.eql(u8, m.key, gravity_sniper.level_adapter.PACK_META_GROUP) and
            m.value == .string and m.value.string.len > 0)
        {
            var n: usize = 0;
            for (m.value.string) |ch| {
                if (n >= buf.len) break;
                if (std.ascii.isAlphanumeric(ch) or ch == '_') {
                    buf[n] = std.ascii.toLower(ch);
                    n += 1;
                }
            }
            if (n > 0) return buf[0..n];
        }
    }
    return "hole";
}

fn updateManifestCoursePar(
    io: std.Io,
    allocator: std.mem.Allocator,
    manifest: *zlevel.format.PackManifest,
    dir_path: []const u8,
) !void {
    var total_par: i64 = 0;
    for (manifest.levels.items) |raw_path| {
        const resolved = try resolvePackLevelPath(io, allocator, dir_path, raw_path);
        defer allocator.free(resolved);
        if (loadLevelJson(io, allocator, resolved)) |loaded| {
            var lvl = loaded;
            defer lvl.deinit(allocator);
            total_par += @intCast(gravity_sniper.level_adapter.clampPar(lvl.getIntMeta("par", 3)));
        } else |_| {}
    }
    if (total_par > 0) {
        try manifest.setMeta(allocator, gravity_sniper.level_adapter.PACK_META_COURSE_PAR, .{ .int = total_par });
    }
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

test "content_storage - portable relative pack paths, nextLooseLevelPath, reorderPackLevel, malformed warning, and PackId sanitization" {
    if (comptime !app_build_options.enable_editor) return;

    const io = testing.io;
    const alloc = testing.allocator;

    const tmp_root = "/tmp/gravity_sniper_content_storage_test";
    const tmp_pack_dir = "/tmp/gravity_sniper_content_storage_test/02_test_pack";
    const tmp_pack_path = "/tmp/gravity_sniper_content_storage_test/02_test_pack/pack.json";
    const tmp_bad_pack = "/tmp/gravity_sniper_content_storage_test/broken.pack.json";
    const tmp_pipe_dir = "/tmp/gravity_sniper_content_storage_test/03_pipe_pack";
    const tmp_pipe_pack = "/tmp/gravity_sniper_content_storage_test/03_pipe_pack/pack.json";
    defer std.Io.Dir.cwd().deleteTree(io, tmp_root) catch {};
    std.Io.Dir.cwd().deleteTree(io, tmp_root) catch {};
    try std.Io.Dir.cwd().createDirPath(io, tmp_pack_dir);
    try std.Io.Dir.cwd().createDirPath(io, tmp_pipe_dir);

    var starter = try gravity_sniper.level_adapter.createStarterLevel(alloc);
    defer starter.deinit(alloc);
    const l1_path = "/tmp/gravity_sniper_content_storage_test/02_test_pack/h01.level.json";
    try saveLevelJson(io, alloc, l1_path, &starter);

    var manifest = try zlevel.format.PackManifest.init(alloc, gravity_sniper.level_adapter.GAME_ID, "Temp Chapter");
    defer manifest.deinit(alloc);
    try manifest.setMeta(alloc, gravity_sniper.level_adapter.PACK_META_CHAPTER, .{ .int = 2 });
    try manifest.setMeta(alloc, gravity_sniper.level_adapter.PACK_META_GROUP, .{ .string = "WH" });
    try manifest.addLevelPath(alloc, "h01.level.json");
    try savePackJson(io, alloc, tmp_pack_path, &manifest);

    // Pack with '|' in meta.id tests sanitization cleanly.
    const pipe_l1 = "/tmp/gravity_sniper_content_storage_test/03_pipe_pack/p01.level.json";
    try saveLevelJson(io, alloc, pipe_l1, &starter);
    var pipe_manifest = try zlevel.format.PackManifest.init(alloc, gravity_sniper.level_adapter.GAME_ID, "Pipe Pack");
    defer pipe_manifest.deinit(alloc);
    try pipe_manifest.setMeta(alloc, gravity_sniper.level_adapter.PACK_META_ID, .{ .string = "bad|pack|id" });
    try pipe_manifest.setMeta(alloc, gravity_sniper.level_adapter.PACK_META_CHAPTER, .{ .int = 3 });
    try pipe_manifest.addLevelPath(alloc, "p01.level.json");
    try savePackJson(io, alloc, tmp_pipe_pack, &pipe_manifest);

    // Malformed pack warns gracefully without aborting discovery.
    try fs_util.writeBytesDirect(io, tmp_bad_pack, "{ broken json");

    // 1. createLevelInPack stores a portable relative filename in pack.json (no directory prefix!).
    const created_in_pack = try createLevelInPack(io, alloc, tmp_pack_path, tmp_pack_dir);
    defer alloc.free(created_in_pack);

    var saved_pack = try loadPackJson(io, alloc, tmp_pack_path);
    defer saved_pack.deinit(alloc);
    try testing.expectEqual(@as(usize, 2), saved_pack.levels.items.len);
    const stored_entry = saved_pack.levels.items[1];
    try testing.expect(std.mem.indexOfScalar(u8, stored_entry, '/') == null);
    try testing.expect(std.mem.endsWith(u8, created_in_pack, stored_entry));

    // 2. nextLooseLevelPath returns unused target without writing anything to disk.
    var next_target = try nextLooseLevelPath(io, alloc, tmp_root);
    defer next_target.deinit(alloc);
    try testing.expectEqualStrings("custom_01", next_target.id);
    try testing.expect(!fs_util.fileExists(io, next_target.path));

    // createLooseLevel uses nextLooseLevelPath and writes once.
    const created_loose = try createLooseLevel(io, alloc, tmp_root);
    defer alloc.free(created_loose);
    try testing.expectEqualStrings(next_target.path, created_loose);
    try testing.expect(fs_util.fileExists(io, created_loose));

    var next_target_2 = try nextLooseLevelPath(io, alloc, tmp_root);
    defer next_target_2.deinit(alloc);
    try testing.expectEqualStrings("custom_02", next_target_2.id);

    // 3. reorderPackLevel swaps index 1 -> 0 and updates hole_index inside both moved level files.
    try testing.expect(try reorderPackLevel(io, alloc, tmp_pack_path, 1, -1));

    var moved_first = try loadLevelJson(io, alloc, created_in_pack);
    defer moved_first.deinit(alloc);
    try testing.expectEqual(@as(i64, 1), moved_first.getIntMeta("hole_index", 0));

    var moved_second = try loadLevelJson(io, alloc, l1_path);
    defer moved_second.deinit(alloc);
    try testing.expectEqual(@as(i64, 2), moved_second.getIntMeta("hole_index", 0));

    // 4. Full discovery verifies chapter order, sanitized PackId, loose level count, and warning.
    var disc = try discoverContent(io, alloc, tmp_root, .{ .build_catalog = true });
    defer disc.deinit(alloc);

    try testing.expectEqual(@as(usize, 2), disc.catalog.len());
    try testing.expectEqual(@as(u32, 2), disc.catalog.get(0).?.holeCount());
    try testing.expectEqual(@as(usize, 1), disc.loose_levels.items.len);
    try testing.expect(disc.warnings.items.len >= 1); // broken.pack.json warned
    try testing.expectEqualStrings(created_in_pack, disc.packs.items[0].levels.items[0].path);

    const pipe_pack_id = disc.packs.items[1].pack_id;
    try testing.expect(std.mem.indexOfScalar(u8, pipe_pack_id, '|') == null);
    try testing.expectEqualStrings(pipe_pack_id, disc.catalog.get(1).?.idSlice());
}
