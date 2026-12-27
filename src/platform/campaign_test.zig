//! Fixed-tick verification uses the same ordered campaign as gameplay.
const std = @import("std");
const sim = @import("gravity_sniper");
const z = @import("zstorage");
const storage = @import("content_storage.zig");
const rc_storage = @import("reference_clear_storage.zig");
const testing = std.testing;
const expect = testing.expect;

/// A work in progress can declare an ID before its geometry is playable.
/// Finish the scan before diagnosing orphans so unreadable inputs are distinct.
fn checkMembership(store: storage.Store, clears: *const rc_storage.ReferenceClears, diagnostics: *std.Io.Writer) !void {
    const a = store.allocator;
    const entries = try store.backend.list(store.io, a, "", .{ .recursive = true });
    defer z.freeList(a, entries);
    var owned = std.heap.ArenaAllocator.init(a);
    defer owned.deinit();
    var ids: std.StringHashMapUnmanaged(void) = .empty;
    defer ids.deinit(a);
    for (entries) |entry| {
        if (!storage.isLevelFile(entry)) continue;
        errdefer diagnostics.print("Cannot read level ID from '{s}'\n", .{entry.key}) catch {};
        const bytes = try store.backend.readAll(store.io, a, entry.key, .{});
        defer a.free(bytes);
        var parsed = try std.json.parseFromSlice(std.json.Value, a, bytes, .{});
        defer parsed.deinit();
        if (parsed.value != .object) return error.InvalidDocument;
        const id = parsed.value.object.get("id") orelse continue;
        if (id != .string) return error.InvalidDocument;
        try ids.put(a, try owned.allocator().dupe(u8, id.string), {});
    }
    for (clears.holes.keys()) |id| {
        if (!ids.contains(id)) {
            diagnostics.print("Orphan reference clear '{s}'\n", .{id}) catch {};
            return error.OrphanReferenceClear;
        }
    }
}

fn verifyCampaign(store: storage.Store, aim_params: sim.types.AimParams, diagnostics: *std.Io.Writer) !void {
    const a = store.allocator;
    var campaign = try store.loadCampaign();
    defer campaign.deinit(a);
    var clears = try rc_storage.load(store);
    defer clears.deinit(a);
    try checkMembership(store, &clears, diagnostics);

    var game = try sim.Game.init(a, .{});
    defer game.deinit();
    game.setAimParams(aim_params);
    for (campaign.catalog.slice(), campaign.records) |*pack, records| {
        errdefer diagnostics.print("Campaign replay failed in chapter '{s}'\n", .{pack.idSlice()}) catch {};
        try game.setCoursePack(pack);
        try game.startCourse();
        for (pack.holeSlice(), records, 1..) |hole, record, i| {
            errdefer diagnostics.print("Hole {d} id='{s}' ({s}), last outcome {t}\n", .{
                i, record.id, record.path, game.runState().last_outcome,
            }) catch {};
            const clear = clears.get(record.id) orelse return error.MissingReferenceClear;
            try expect(game.runState().hole_index == i);
            if (clear.count >= hole.par) return error.NotUnderPar;
            const report = try sim.reference_clear.playReferenceClear(&game, &clear);
            try expect(report.strokes == clear.count);
            if (i < pack.holeCount()) {
                try expect(report.phase == .hole_clear);
                try game.continueFromSummary();
            } else try expect(report.phase == .course_complete);
        }
    }
}

fn verifyAllShippedChapters(aim_params: sim.types.AimParams) !void {
    var disk: z.FsBackend = .{ .root = storage.DEFAULT_LEVELS_DIR };
    var diagnostics: std.Io.Writer.Allocating = .init(testing.allocator);
    defer diagnostics.deinit();
    errdefer std.debug.print("{s}", .{diagnostics.written()});
    try verifyCampaign(.{ .io = testing.io, .allocator = testing.allocator, .backend = z.backend(&disk) }, aim_params, &diagnostics.writer);
}

test "only published levels need replay and only the last matching declared ID prevents an orphan" {
    const a = testing.allocator;
    var diagnostics: std.Io.Writer.Allocating = .init(a);
    defer diagnostics.deinit();
    var mem = z.MemoryBackend.init(a);
    defer mem.deinit();
    const store: storage.Store = .{ .io = testing.io, .allocator = a, .backend = z.backend(&mem) };
    const hole = sim.types.HoleSpec{
        .name = sim.types.HoleName.fromSlice("Straight"),
        .par = 2,
        .tee_y = 360,
        .target_count = 1,
        .targets = @splat(.{ .radius = 28, .motion = .{ .static = .{ .x = 800, .y = 360 } } }),
    };
    var level = try sim.level_adapter.holeSpecToLevel(a, &hole);
    defer level.deinit(a);
    try level.setId(a, "published");
    try store.saveLevelJson("draft.level.json", &level, .{});
    try store.backend.writeAtomic(testing.io, a, storage.CAMPAIGN,
        \\{"schema_version":1,"chapters":[{"id":"one","name":"One","levels":["draft.level.json"]}]}
    );
    const one = try rc_storage.ReferenceClear.fromSlice(&.{.{ .angle_deg = 0, .power = sim.types.DEFAULT_POWER }});
    try rc_storage.upsertHole(store, "draft", one);
    const nested = "deep/a/b/c/d/e/unfinished.level.json";
    try store.backend.writeAtomic(testing.io, a, nested, "{\"id\":\"draft\"}");
    try store.backend.writeAtomic(testing.io, a, "copy.level.json", "{\"id\":\"draft\"}");
    try testing.expectError(error.MissingReferenceClear, verifyCampaign(store, .{}, &diagnostics.writer));
    try expect(std.mem.indexOf(u8, diagnostics.written(), "chapter 'one'") != null);
    try expect(std.mem.indexOf(u8, diagnostics.written(), "id='published'") != null);
    try rc_storage.upsertHole(store, "published", one);
    try verifyCampaign(store, .{}, &diagnostics.writer);
    try store.backend.delete(testing.io, "copy.level.json");
    try verifyCampaign(store, .{}, &diagnostics.writer);
    try store.backend.writeAtomic(testing.io, a, nested, "{");
    try testing.expectError(error.UnexpectedEndOfInput, verifyCampaign(store, .{}, &diagnostics.writer));
    try expect(std.mem.indexOf(u8, diagnostics.written(), nested) != null);
    try expect(std.mem.indexOf(u8, diagnostics.written(), "Orphan") == null);
    try store.backend.delete(testing.io, nested);
    try testing.expectError(error.OrphanReferenceClear, verifyCampaign(store, .{}, &diagnostics.writer));
    try expect(std.mem.indexOf(u8, diagnostics.written(), "Orphan reference clear 'draft'") != null);
}

test "every shipped chapter clears under par from reference_clears.json using default controls" {
    try verifyAllShippedChapters(sim.types.AimParams.defaults);
}

test "every shipped chapter clears under par from reference_clears.json under varied AimParams" {
    try verifyAllShippedChapters(.{
        .min_speed = 0.22,
        .max_speed = 2.80,
        .ramp_duration = 0.35,
    });
}

// Clearing the straight demonstrations alone cannot detect a missing speed zone.
test "longer strips shorten the boost flight and make a soft drag shot expire" {
    const allocator = std.testing.allocator;
    var catalog = try storage.loadCatalogFromDisk(std.testing.io, allocator, storage.DEFAULT_LEVELS_DIR);
    defer catalog.deinit(allocator);

    const boost = catalog.get(catalog.findById("05_accelerator") orelse return error.MissingChapter).?;
    const drag = catalog.get(catalog.findById("06_decelerator") orelse return error.MissingChapter).?;
    try expect(boost.holeCount() >= 2 and drag.holeCount() >= 2);

    const short = straightShot(&boost.holes[0], sim.types.DEFAULT_POWER);
    const long = straightShot(&boost.holes[1], sim.types.DEFAULT_POWER);
    try expect(short.outcome == .hit_target and long.outcome == .hit_target);
    try expect(long.flight_time < short.flight_time);
    try expect(straightShot(&drag.holes[0], 0.15).outcome == .hit_target);
    try expect(straightShot(&drag.holes[1], 0.15).outcome == .expired);
    try expect(straightShot(&drag.holes[1], 1.0).outcome == .hit_target);
}

fn straightShot(hole: *const sim.types.HoleSpec, power: f32) sim.physics.ShotSimResult {
    var buffers: sim.physics.FieldBuffers = .{};
    const field = sim.physics.packHoleBodies(hole, sim.types.GravityParams.defaults, &buffers);
    return sim.physics.simulateFromTee(.{ .tee_y = hole.tee_y, .angle = 0, .power = power, .fire_time = 0 }, field, .{});
}
