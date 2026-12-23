//! Data-driven course pack model (`CoursePack`, `CourseCatalog`) and deterministic
//! hole solvability search (`findWinningShot`).
//!
//! Strictly headless and I/O-free: platform storage loads `.pack.json` + `.level.json`
//! files into `CourseCatalog`, and `Game` plays any loaded pack with variable hole count
//! up to `types.MAX_COURSE_HOLES`.
const std = @import("std");
const types = @import("types.zig");
const physics = @import("physics.zig");

const HoleSpec = types.HoleSpec;

/// Returns `true` when pack `(a_chapter, a_id)` sorts before `(b_chapter, b_id)`:
/// non-zero `chapter` before `0`, then ascending `chapter`, then lexicographic `id`.
pub fn comparePackOrder(a_chapter: u32, a_id: []const u8, b_chapter: u32, b_id: []const u8) bool {
    const a_has = a_chapter > 0;
    const b_has = b_chapter > 0;
    if (a_has != b_has) return a_has;
    if (a_chapter != b_chapter) return a_chapter < b_chapter;
    return std.mem.order(u8, a_id, b_id) == .lt;
}

/// Immutable gameplay course pack holding an ordered sequence of holes (`0..MAX_COURSE_HOLES`).
pub const CoursePack = struct {
    id: types.PackId = types.PackId.empty,
    name: types.PackName = types.PackName.fromSlice("No Pack Loaded"),
    chapter: u32 = 0,
    holes: []HoleSpec = &.{},

    pub const empty: CoursePack = .{};

    /// Creates a value-owning `CoursePack` by copying up to `MAX_COURSE_HOLES` specs
    /// and normalizing 1-based `hole_index` to match pack order.
    pub fn init(
        allocator: std.mem.Allocator,
        id: []const u8,
        name: []const u8,
        chapter: u32,
        holes_in: []const HoleSpec,
    ) std.mem.Allocator.Error!CoursePack {
        const count = @min(holes_in.len, types.MAX_COURSE_HOLES);
        const owned: []HoleSpec = if (count > 0) blk: {
            const buf = try allocator.alloc(HoleSpec, count);
            for (holes_in[0..count], 0..) |h, idx| {
                buf[idx] = h;
                buf[idx].hole_index = @intCast(idx + 1);
            }
            break :blk buf;
        } else &.{};

        return .{
            .id = types.sanitizePackId(id),
            .name = types.PackName.fromSlice(name),
            .chapter = chapter,
            .holes = owned,
        };
    }

    pub fn clone(self: *const CoursePack, allocator: std.mem.Allocator) std.mem.Allocator.Error!CoursePack {
        if (self.isEmpty() and self.id.isEmpty()) return .empty;
        return CoursePack.init(allocator, self.id.slice(), self.name.slice(), self.chapter, self.holes);
    }

    pub fn deinit(self: *CoursePack, allocator: std.mem.Allocator) void {
        if (self.holes.len > 0) {
            allocator.free(self.holes);
        }
        self.* = .empty;
    }

    /// Replaces this pack's metadata and holes from `id`/`name`/`chapter`/`holes_in`,
    /// reusing the existing slice allocation whenever the hole count matches.
    pub fn copyFrom(
        self: *CoursePack,
        allocator: std.mem.Allocator,
        id: types.PackId,
        name: types.PackName,
        chapter: u32,
        holes_in: []const HoleSpec,
    ) std.mem.Allocator.Error!void {
        if (self.holes.len == holes_in.len) {
            self.id = id;
            self.name = name;
            self.chapter = chapter;
            if (holes_in.len > 0) @memcpy(self.holes, holes_in);
            return;
        }
        if (holes_in.len == 0) {
            self.deinit(allocator);
            self.id = id;
            self.name = name;
            self.chapter = chapter;
            return;
        }
        var next = try CoursePack.init(allocator, id.slice(), name.slice(), chapter, holes_in);
        next.id = id;
        self.deinit(allocator);
        self.* = next;
    }

    pub fn idSlice(self: *const CoursePack) []const u8 {
        return self.id.slice();
    }

    pub fn nameSlice(self: *const CoursePack) []const u8 {
        return self.name.slice();
    }

    pub fn holeSlice(self: *const CoursePack) []const HoleSpec {
        return self.holes;
    }

    pub fn holeCount(self: *const CoursePack) u32 {
        return @intCast(self.holes.len);
    }

    pub fn isEmpty(self: *const CoursePack) bool {
        return self.holes.len == 0;
    }

    /// Returns the 1-based hole specification clamped to `[1, holeCount()]`, or `null` if empty.
    pub fn holeByIndex(self: *const CoursePack, hole_index: u32) ?HoleSpec {
        if (self.holes.len == 0) return null;
        const clamped = std.math.clamp(hole_index, 1, self.holeCount());
        return self.holes[clamped - 1];
    }

    /// Returns total Par across all holes in this pack.
    pub fn totalPar(self: *const CoursePack) u32 {
        var sum: u32 = 0;
        for (self.holes) |h| sum += h.par;
        return sum;
    }
};

/// Ordered catalog of playable `CoursePack`s owned by the application shell.
pub const CourseCatalog = struct {
    packs: std.ArrayListUnmanaged(CoursePack) = .empty,

    pub const empty: CourseCatalog = .{};

    pub fn deinit(self: *CourseCatalog, allocator: std.mem.Allocator) void {
        self.clear(allocator);
        self.packs.deinit(allocator);
        self.* = .empty;
    }

    pub fn clear(self: *CourseCatalog, allocator: std.mem.Allocator) void {
        for (self.packs.items) |*p| p.deinit(allocator);
        self.packs.clearRetainingCapacity();
    }

    /// Transfers ownership of `pack` into the catalog.
    pub fn addPack(self: *CourseCatalog, allocator: std.mem.Allocator, pack: CoursePack) std.mem.Allocator.Error!void {
        try self.packs.append(allocator, pack);
    }

    pub fn slice(self: *const CourseCatalog) []const CoursePack {
        return self.packs.items;
    }

    pub fn len(self: *const CourseCatalog) usize {
        return self.packs.items.len;
    }

    pub fn isEmpty(self: *const CourseCatalog) bool {
        return self.packs.items.len == 0;
    }

    pub fn get(self: *const CourseCatalog, index: usize) ?*const CoursePack {
        if (index >= self.packs.items.len) return null;
        return &self.packs.items[index];
    }

    pub fn findById(self: *const CourseCatalog, id: []const u8) ?usize {
        for (self.packs.items, 0..) |*p, idx| {
            if (p.id.eqlSlice(id)) return idx;
        }
        return null;
    }

    /// Deterministically orders packs by ascending non-zero `chapter`, then unnumbered packs,
    /// breaking ties lexicographically by `id`.
    pub fn sortByChapter(self: *CourseCatalog) void {
        const Less = struct {
            fn lessThan(_: void, a: CoursePack, b: CoursePack) bool {
                return comparePackOrder(a.chapter, a.idSlice(), b.chapter, b.idSlice());
            }
        };
        std.mem.sort(CoursePack, self.packs.items, {}, Less.lessThan);
    }
};

/// Result of a deterministic solvability search on a hole.
pub const WinningShot = struct {
    angle: f32,
    power: f32,
    start_t: f32,
    bounces: u32,
    warps: u32,
};

/// Total candidate shots evaluated by `findWinningShot` in the worst case.
pub const SHOT_SEARCH_TOTAL_CANDIDATES: u32 = 4 * 11 * 73;

/// Optional cooperative cancellation and progress hooks for running `findWinningShot`
/// asynchronously on a background worker thread without coupling `src/sim/` to threading.
pub const ShotSearchControl = struct {
    cancel: ?*const std.atomic.Value(bool) = null,
    evaluated: ?*std.atomic.Value(u32) = null,
};

/// Options controlling deterministic solvability search on a hole.
pub const ShotSearchOpts = struct {
    gravity: types.GravityParams = types.GravityParams.defaults,
    control: ShotSearchControl = .{},
};

/// Searches for a deterministic winning shot on `hole` using the shared physics kernel.
/// Returns `null` if no winning shot is found or if `opts.control.cancel` is set.
pub fn findWinningShot(hole: *const HoleSpec, opts: ShotSearchOpts) ?WinningShot {
    var bufs: physics.FieldBuffers = .{};
    const field = physics.packHoleBodies(hole, opts.gravity, &bufs);
    const sniper_pos: types.Vec2 = .{ .x = types.SNIPER_RAIL_X, .y = hole.tee_y };

    const angle_steps: usize = 73;
    const power_steps: usize = 11;
    const time_samples = [_]f32{ 0.0, 0.8, 1.6, 2.4 };
    var evaluated_count: u32 = 0;

    for (time_samples) |st| {
        for (0..power_steps) |pi| {
            const power = 0.15 + (@as(f32, @floatFromInt(pi)) / @as(f32, @floatFromInt(power_steps - 1))) * 0.85;
            const speed = types.launchSpeedFromPower(power);
            for (0..angle_steps) |ai| {
                if (opts.control.cancel) |cancel_flag| {
                    if (cancel_flag.load(.acquire)) return null;
                }
                const frac = @as(f32, @floatFromInt(ai)) / @as(f32, @floatFromInt(angle_steps - 1));
                const angle = types.AIM_MIN_ANGLE + frac * (types.AIM_MAX_ANGLE - types.AIM_MIN_ANGLE);
                const start_pos = physics.muzzlePosition(sniper_pos, angle);
                const start_vel = types.Vec2.fromAngle(angle, speed);
                const res = physics.simulateShot(start_pos, start_vel, st, field, .{});
                evaluated_count += 1;
                if (opts.control.evaluated) |progress_counter| {
                    progress_counter.store(evaluated_count, .monotonic);
                }
                if (res.outcome == .hit_target) {
                    return .{
                        .angle = angle,
                        .power = power,
                        .start_t = st,
                        .bounces = res.bounces_total,
                        .warps = res.warps_total,
                    };
                }
            }
        }
    }
    return null;
}

// ====================================================================
// TESTS
// ====================================================================

const testing = std.testing;

test "CoursePack & CourseCatalog handle variable hole counts and chapter ordering" {
    const fixtures = @import("test_fixtures.zig");
    const alloc = testing.allocator;

    var catalog: CourseCatalog = .empty;
    defer catalog.deinit(alloc);

    try catalog.addPack(alloc, try fixtures.createMiniPack(alloc, "02_white_hole", "Chapter 2: White Hole", 2));
    try catalog.addPack(alloc, try fixtures.createMiniPack(alloc, "bonus_pack", "Bonus Pack", 0));
    try catalog.addPack(alloc, try fixtures.createTestPack(alloc)); // chapter 1

    catalog.sortByChapter();
    try testing.expectEqual(@as(usize, 3), catalog.len());
    try testing.expectEqualStrings(fixtures.TEST_PACK_ID, catalog.get(0).?.idSlice());
    try testing.expectEqual(@as(u32, 10), catalog.get(0).?.holeCount());
    try testing.expectEqual(@as(u32, 30), catalog.get(0).?.totalPar());

    try testing.expectEqualStrings("02_white_hole", catalog.get(1).?.idSlice());
    try testing.expectEqual(@as(u32, 3), catalog.get(1).?.holeCount());
    try testing.expectEqual(@as(u32, 7), catalog.get(1).?.totalPar());

    try testing.expectEqualStrings("bonus_pack", catalog.get(2).?.idSlice());
    try testing.expectEqual(@as(?usize, 1), catalog.findById("02_white_hole"));
    try testing.expectEqual(@as(?usize, null), catalog.findById("missing"));

    // Empty pack returns null safely
    const empty_pack: CoursePack = .empty;
    try testing.expect(empty_pack.isEmpty());
    try testing.expect(empty_pack.holeByIndex(1) == null);
    try testing.expectEqual(@as(u32, 0), empty_pack.totalPar());
}

test "findWinningShot honors cooperative cancel flag and reports monotonic evaluation progress" {
    const fixtures = @import("test_fixtures.zig");
    const hole1 = fixtures.holeByIndex(1);

    // 1. Pre-canceled search aborts before evaluating any candidate.
    var cancel = std.atomic.Value(bool).init(true);
    var evaluated = std.atomic.Value(u32).init(0);
    const canceled_res = findWinningShot(&hole1, .{
        .control = .{ .cancel = &cancel, .evaluated = &evaluated },
    });
    try testing.expect(canceled_res == null);
    try testing.expectEqual(@as(u32, 0), evaluated.load(.monotonic));

    // 2. Active search reports positive evaluation count and matches default winning shot.
    cancel.store(false, .release);
    const win = findWinningShot(&hole1, .{
        .control = .{ .cancel = &cancel, .evaluated = &evaluated },
    });
    try testing.expect(win != null);
    const count = evaluated.load(.monotonic);
    try testing.expect(count > 0 and count <= SHOT_SEARCH_TOTAL_CANDIDATES);
}
