//! Editor-only level and pack authoring mutations (`createLooseLevel`,
//! `createLevelInPack`, `reorderPackLevel`, `syncPackCoursePar`).
//!
//! Separated from runtime read/discovery storage (`platform/content_storage.zig`)
//! so editor naming conventions and pack-mutation workflows stay strictly inside
//! `src/editor/` and are excluded when `-Denable_editor=false`.
const std = @import("std");
const app_build_options = @import("app_build_options");
const gravity_sniper = @import("gravity_sniper");
const zlevel = @import("zlevel_editor");
const content_storage = @import("../platform/content_storage.zig");
const fs_util = @import("../platform/fs_util.zig");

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

    try content_storage.saveLevelJson(io, allocator, target.path, &starter);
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
    var manifest = try content_storage.loadPackJson(io, allocator, pack_path);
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

    try content_storage.saveLevelJson(io, allocator, new_full_path, &starter);
    try manifest.addLevelPath(allocator, rel_filename);
    try updateManifestCoursePar(io, allocator, &manifest, norm_dir);
    try content_storage.savePackJson(io, allocator, pack_path, &manifest);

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
    var manifest = try content_storage.loadPackJson(io, allocator, pack_path);
    defer manifest.deinit(allocator);

    const len = manifest.levels.items.len;
    if (index >= len) return false;
    const target_i64 = @as(i64, @intCast(index)) + delta;
    if (target_i64 < 0 or target_i64 >= @as(i64, @intCast(len))) return false;
    const target: usize = @intCast(target_i64);

    const tmp = manifest.levels.items[index];
    manifest.levels.items[index] = manifest.levels.items[target];
    manifest.levels.items[target] = tmp;

    const dir_slice = std.fs.path.dirname(pack_path) orelse content_storage.DEFAULT_LEVELS_DIR;
    for ([_]usize{ index, target }) |pos| {
        const resolved = try content_storage.resolvePackLevelPath(io, allocator, dir_slice, manifest.levels.items[pos]);
        defer allocator.free(resolved);
        if (content_storage.loadLevelJson(io, allocator, resolved)) |loaded| {
            var lvl = loaded;
            defer lvl.deinit(allocator);
            try lvl.setMeta(allocator, "hole_index", .{ .int = @intCast(pos + 1) });
            content_storage.saveLevelJson(io, allocator, resolved, &lvl) catch {};
        } else |_| {}
    }

    try updateManifestCoursePar(io, allocator, &manifest, dir_slice);
    try content_storage.savePackJson(io, allocator, pack_path, &manifest);
    return true;
}

/// Recomputes `meta.course_par` on `pack_path` after a member level is edited/saved.
pub fn syncPackCoursePar(io: std.Io, allocator: std.mem.Allocator, pack_path: []const u8) !void {
    var manifest = try content_storage.loadPackJson(io, allocator, pack_path);
    defer manifest.deinit(allocator);
    const dir_slice = std.fs.path.dirname(pack_path) orelse content_storage.DEFAULT_LEVELS_DIR;
    try updateManifestCoursePar(io, allocator, &manifest, dir_slice);
    try content_storage.savePackJson(io, allocator, pack_path, &manifest);
}

fn deriveLevelFilePrefix(buf: []u8, manifest: *const zlevel.format.PackManifest) []const u8 {
    if (content_storage.getPackStringMeta(manifest, gravity_sniper.level_adapter.PACK_META_GROUP)) |group| {
        var n: usize = 0;
        for (group) |ch| {
            if (n >= buf.len) break;
            if (std.ascii.isAlphanumeric(ch) or ch == '_') {
                buf[n] = std.ascii.toLower(ch);
                n += 1;
            }
        }
        if (n > 0) return buf[0..n];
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
        const resolved = try content_storage.resolvePackLevelPath(io, allocator, dir_path, raw_path);
        defer allocator.free(resolved);
        if (content_storage.loadLevelJson(io, allocator, resolved)) |loaded| {
            var lvl = loaded;
            defer lvl.deinit(allocator);
            total_par += @intCast(gravity_sniper.level_adapter.clampPar(lvl.getIntMeta("par", 3)));
        } else |_| {}
    }
    if (total_par > 0) {
        try manifest.setMeta(allocator, gravity_sniper.level_adapter.PACK_META_COURSE_PAR, .{ .int = total_par });
    }
}

const testing = std.testing;

test "content_authoring - portable relative pack paths, nextLooseLevelPath, reorderPackLevel, malformed warning, and PackId sanitization" {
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
    try content_storage.saveLevelJson(io, alloc, l1_path, &starter);

    var manifest = try zlevel.format.PackManifest.init(alloc, gravity_sniper.level_adapter.GAME_ID, "Temp Chapter");
    defer manifest.deinit(alloc);
    try manifest.setMeta(alloc, gravity_sniper.level_adapter.PACK_META_CHAPTER, .{ .int = 2 });
    try manifest.setMeta(alloc, gravity_sniper.level_adapter.PACK_META_GROUP, .{ .string = "WH" });
    try manifest.addLevelPath(alloc, "h01.level.json");
    try content_storage.savePackJson(io, alloc, tmp_pack_path, &manifest);

    // Pack with '|' in meta.id tests sanitization cleanly.
    const pipe_l1 = "/tmp/gravity_sniper_content_storage_test/03_pipe_pack/p01.level.json";
    try content_storage.saveLevelJson(io, alloc, pipe_l1, &starter);
    var pipe_manifest = try zlevel.format.PackManifest.init(alloc, gravity_sniper.level_adapter.GAME_ID, "Pipe Pack");
    defer pipe_manifest.deinit(alloc);
    try pipe_manifest.setMeta(alloc, gravity_sniper.level_adapter.PACK_META_ID, .{ .string = "bad|pack|id" });
    try pipe_manifest.setMeta(alloc, gravity_sniper.level_adapter.PACK_META_CHAPTER, .{ .int = 3 });
    try pipe_manifest.addLevelPath(alloc, "p01.level.json");
    try content_storage.savePackJson(io, alloc, tmp_pipe_pack, &pipe_manifest);

    // Malformed pack warns gracefully without aborting discovery.
    try fs_util.writeBytesDirect(io, tmp_bad_pack, "{ broken json");

    // 1. createLevelInPack stores a portable relative filename in pack.json (no directory prefix!).
    const created_in_pack = try createLevelInPack(io, alloc, tmp_pack_path, tmp_pack_dir);
    defer alloc.free(created_in_pack);

    var saved_pack = try content_storage.loadPackJson(io, alloc, tmp_pack_path);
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

    var moved_first = try content_storage.loadLevelJson(io, alloc, created_in_pack);
    defer moved_first.deinit(alloc);
    try testing.expectEqual(@as(i64, 1), moved_first.getIntMeta("hole_index", 0));

    var moved_second = try content_storage.loadLevelJson(io, alloc, l1_path);
    defer moved_second.deinit(alloc);
    try testing.expectEqual(@as(i64, 2), moved_second.getIntMeta("hole_index", 0));

    // 4. Full discovery verifies chapter order, sanitized PackId, loose level count, and warning.
    var disc = try content_storage.discoverContent(io, alloc, tmp_root, .{ .build_catalog = true });
    defer disc.deinit(alloc);

    try testing.expectEqual(@as(usize, 2), disc.catalog.len());
    try testing.expectEqual(@as(u32, 2), disc.catalog.get(0).?.holeCount());
    try testing.expectEqual(@as(usize, 1), disc.loose_levels.items.len);
    try testing.expect(disc.warnings.items.len >= 1);
    try testing.expectEqualStrings(created_in_pack, disc.packs.items[0].levels.items[0].path);

    const pipe_pack_id = disc.packs.items[1].pack_id;
    try testing.expect(std.mem.indexOfScalar(u8, pipe_pack_id, '|') == null);
    try testing.expectEqualStrings(pipe_pack_id, disc.catalog.get(1).?.idSlice());
}
