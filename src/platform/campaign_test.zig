//! Data-driven reference clears for all shipped campaign chapters, loaded from each
//! pack's companion `reference_clears.json` sidecar and replayed strictly through
//! fixed-tick `SimInput` controls via `gravity_sniper.reference_clear.playReferenceClear`.
const std = @import("std");
const sim = @import("gravity_sniper");
const z = @import("zstorage");
const storage = @import("content_storage.zig");
const rc_storage = @import("reference_clear_storage.zig");
const expect = std.testing.expect;

fn verifyAllShippedChapters(aim_params: sim.types.AimParams) !void {
    const allocator = std.testing.allocator;
    var disk: z.FsBackend = .{ .root = storage.DEFAULT_LEVELS_DIR };
    const store: storage.Store = .{
        .io = std.testing.io,
        .allocator = allocator,
        .backend = z.backend(&disk),
    };

    var disc = try store.discoverContent(.{ .build_catalog = true });
    defer disc.deinit(allocator);
    try expect(disc.warnings.items.len == 0);
    try expect(disc.packs.items.len > 0);
    try expect(disc.packs.items.len == disc.catalog.len());

    var game = try sim.Game.init(allocator, .{});
    defer game.deinit();
    game.setAimParams(aim_params);

    var total_holes: usize = 0;

    for (disc.packs.items) |*dpack| {
        if (dpack.chapter == 0) continue;
        errdefer std.debug.print("Campaign replay failed in chapter '{s}' ({s})\n", .{
            dpack.pack_id,
            dpack.pack_path,
        });

        const catalog_idx = disc.catalog.findById(dpack.pack_id) orelse return error.MissingChapter;
        const pack = disc.catalog.get(catalog_idx).?;
        try expect(pack.holeCount() == dpack.levels.items.len);

        var pack_clears = rc_storage.load(store, dpack.pack_path) catch |err| {
            std.debug.print("Missing or invalid reference_clears.json for chapter '{s}' ({s}): {s}\n", .{
                dpack.pack_id,
                dpack.pack_path,
                @errorName(err),
            });
            return err;
        };
        defer pack_clears.deinit(allocator);

        // Reject orphaned entries in reference_clears.json that no longer exist in pack.json.
        for (pack_clears.holes.keys()) |clear_level_id| {
            var found_in_pack = false;
            for (dpack.levels.items) |dlevel| {
                if (std.mem.eql(u8, dlevel.id, clear_level_id)) {
                    found_in_pack = true;
                    break;
                }
            }
            if (!found_in_pack) {
                std.debug.print("Orphan reference clear entry '{s}' in chapter '{s}'\n", .{
                    clear_level_id,
                    dpack.pack_id,
                });
                return error.OrphanReferenceClear;
            }
        }

        try game.setCoursePack(pack);
        try game.startCourse();

        for (pack.holeSlice(), dpack.levels.items, 1..) |hole, dlevel, i| {
            errdefer std.debug.print("Hole {d} id='{s}' ({s}), last outcome {t}\n", .{
                i,
                dlevel.id,
                hole.nameSlice(),
                game.runState().last_outcome,
            });

            const clear = pack_clears.get(dlevel.id) orelse {
                std.debug.print("Missing reference clear in chapter '{s}' for level id '{s}'\n", .{
                    dpack.pack_id,
                    dlevel.id,
                });
                return error.MissingReferenceClear;
            };

            try expect(game.runState().hole_index == i);
            try expect(clear.count < hole.par);

            const report = try sim.reference_clear.playReferenceClear(&game, &clear);
            try expect(report.strokes == clear.count);
            total_holes += 1;

            if (i < pack.holeCount()) {
                try expect(report.phase == .hole_clear);
                try game.continueFromSummary();
            }
        }
        try expect(game.runState().phase == .course_complete);
    }

    try expect(total_holes >= 74);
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
