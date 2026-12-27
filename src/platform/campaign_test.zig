//! Reference clears for the shipped chapters, using only fixed-tick player inputs.
const std = @import("std");
const sim = @import("gravity_sniper");
const storage = @import("content_storage.zig");
const expect = std.testing.expect;

// Signed ticks of continuous aim hold (with an optional fine tap after a
// 1-tick release to reset the ramp) and power adjustment relative to the
// current pose. Positive means clockwise and power up. Each tick specifies the
// desired release time since the hole loaded.
const Shot = struct { aim: i32, fine: i32 = 0, power: i32, tick: usize };

fn shot(aim: i32, power: i32, tick: usize) Shot {
    return .{ .aim = aim, .power = power, .tick = tick };
}

fn shotFine(aim: i32, fine: i32, power: i32, tick: usize) Shot {
    return .{ .aim = aim, .fine = fine, .power = power, .tick = tick };
}

const Chapter = struct { id: []const u8, holes: []const []const Shot };

const chapters = [_]Chapter{
    .{
        .id = "01_black_hole",
        .holes = &.{
            &.{shot(-26, 8, 60)}, // First Pull
            &.{shot(15, 8, 60)}, // Power & Curve
            &.{shot(12, -28, 60)}, // Event Horizon Hook
            &.{shotFine(-28, -4, 0, 60)}, // Binary S-Curve
            &.{shot(15, -35, 60)}, // Lagrange Needle
        },
    },
    .{
        .id = "02_white_hole",
        .holes = &.{
            &.{shot(12, 0, 60)}, // First Push
            &.{shot(7, 24, 60)}, // Wide Berth
            &.{shot(0, 24, 60)}, // Punch Through
            &.{shot(12, 0, 60)}, // Crosswind
            &.{shot(-7, 8, 60)}, // Off Centre
        },
    },
    .{
        .id = "03_reflector",
        .holes = &.{
            &.{shot(-35, 0, 60)}, // Backboard
            &.{shot(-34, 0, 60)}, // Bevel
            &.{shot(-41, 0, 60)}, // Blind Corner
        },
    },
    .{
        .id = "04_wormhole",
        .holes = &.{
            &.{shot(0, 0, 60)}, // Fold Space
            &.{shot(-25, 0, 60)}, // Exit Vector
            &.{shot(25, 0, 60)}, // Double Exposure
        },
    },
    .{
        .id = "05_accelerator",
        .holes = &.{
            &.{shot(0, 0, 60)}, // Green Light
            &.{shot(0, 0, 60)}, // Long Burn
        },
    },
    .{
        .id = "06_decelerator",
        .holes = &.{
            &.{shot(0, 0, 60)}, // Soft Landing
            &.{shot(0, 0, 60)}, // Dead Calm
            &.{shot(-29, 24, 60)}, // Last Second
        },
    },
    .{
        .id = "07_breakable_block",
        .holes = &.{
            &.{ shot(0, 0, 60), shot(0, 0, 180) }, // First Crack
            &.{ shot(-26, 0, 60), shot(0, 0, 180), shot(0, 0, 300), shot(0, 0, 420) }, // Thin Ice
            &.{ shot(7, 0, 60), shot(0, 0, 180) }, // Fault Line
        },
    },
    .{
        .id = "08_reinforced_target",
        .holes = &.{
            &.{ shot(0, 0, 60), shot(0, 0, 180) }, // Second Strike
            &.{ shot(28, 0, 60), shot(0, 0, 180), shot(0, 0, 300) }, // Three of a Kind
        },
    },
    .{
        .id = "09_multiple_targets",
        .holes = &.{
            &.{ shot(-24, 0, 60), shot(32, 0, 180) }, // Fork in the Road
            &.{ shot(-26, 0, 60), shot(0, 0, 180) }, // In Tandem
            &.{ shot(-26, 0, 60), shot(26, 0, 180), shot(26, 0, 300) }, // Trident
        },
    },
    .{
        .id = "10_patrol",
        .holes = &.{
            &.{shot(21, 0, 60)}, // Pendulum
            &.{shot(-21, 0, 144)}, // On the Turn
            &.{shot(-24, 0, 156)}, // Sliding Doors
        },
    },
    .{
        .id = "11_orbit",
        .holes = &.{
            &.{shot(0, 0, 120)}, // Daybreak
            &.{shot(7, 0, 180)}, // Retrograde
            &.{shot(27, -8, 108)}, // Crescent
        },
    },
    .{
        .id = "12_push_and_pull",
        .holes = &.{
            &.{shot(-12, 0, 60)}, // Relay
            &.{shot(-15, 0, 60)}, // Countersteer
            &.{shot(-7, 8, 60)}, // Return Lane
        },
    },
    .{
        .id = "13_mirror_gate",
        .holes = &.{
            &.{shot(0, 0, 60)}, // Right Angle
            &.{shot(-27, 0, 60)}, // Far Side
            &.{shot(-27, 0, 60)}, // Periscope
        },
    },
    .{
        .id = "14_bent_light",
        .holes = &.{
            &.{shot(-27, 16, 60)}, // Glancing Blow
            &.{shot(42, 24, 68)}, // Rebound
            &.{shot(-33, 39, 72)}, // Twin Crowns
        },
    },
    .{
        .id = "15_escape_velocity",
        .holes = &.{
            &.{shot(0, 0, 60)}, // Side Pocket
            &.{shot(25, 0, 60)}, // Kickback
            &.{shot(-19, 0, 60)}, // Thread the Eye
        },
    },
    .{
        .id = "16_slingshot",
        .holes = &.{
            &.{shot(0, 0, 60)}, // Flyby
            &.{shot(21, 16, 60)}, // Short Chord
            &.{shot(-7, 24, 60)}, // Between Stars
        },
    },
    .{
        .id = "17_capture",
        .holes = &.{
            &.{shot(15, 8, 60)}, // Deep Dive
            &.{shot(21, 32, 60)}, // Long Chord
            &.{shot(0, 8, 60)}, // Falling Star
        },
    },
    .{
        .id = "18_breach",
        .holes = &.{
            &.{ shot(-23, 0, 60), shot(0, 0, 180), shot(30, 0, 300) }, // One Door
            &.{ shot(-28, 0, 60), shot(0, 0, 180), shot(29, 0, 300), shot(0, 0, 420), shot(0, 0, 540) }, // Split Decision
            &.{ shot(0, 0, 60), shot(0, 0, 180), shot(-19, 0, 300), shot(26, 0, 420) }, // Economy of Fire
        },
    },
    .{
        .id = "19_encore",
        .holes = &.{
            &.{ shot(19, 0, 60), shot(-28, 0, 240) }, // There and Back
            &.{ shot(23, 0, 60), shot(7, 0, 240) }, // Second Window
            &.{ shot(-24, 0, 120), shot(31, 0, 270), shot(-31, 0, 390) }, // Hat Trick
        },
    },
    .{
        .id = "20_fast_forward",
        .holes = &.{
            &.{shot(-21, 0, 180)}, // Head Start
            &.{shot(-30, 0, 156)}, // Late Surge
            &.{shot(28, 0, 228)}, // Photo Finish
        },
    },
    .{
        .id = "21_slow_motion",
        .holes = &.{
            &.{shot(-23, 0, 84)}, // Long Lead
            &.{shot(-24, 0, 228)}, // Late Brake
            &.{shot(28, 0, 264)}, // By a Whisker
        },
    },
    .{
        .id = "22_wandering_stars",
        .holes = &.{
            &.{shot(-17, 0, 216)}, // High Tide
            &.{shot(19, 0, 324)}, // Undertow
            &.{shot(12, -8, 288)}, // Conjunction
        },
    },
    .{
        .id = "23_lunar_banks",
        .holes = &.{
            &.{shot(-40, 0, 108)}, // Moonshot
            &.{shot(39, 0, 72)}, // Eclipse
            &.{shot(-37, 0, 60)}, // Wax and Wane
        },
    },
    .{
        .id = "24_gravity_sniper",
        .holes = &.{
            &.{shot(17, 0, 276)}, // Rendezvous
            &.{shot(7, 0, 204)}, // Moving Mass
            &.{shot(-23, 0, 96)}, // Launch Window
        },
    },
};

test "every shipped chapter clears under par using the default controls" {
    const allocator = std.testing.allocator;
    var catalog = try storage.loadCatalogFromDisk(std.testing.io, allocator, storage.DEFAULT_LEVELS_DIR);
    defer catalog.deinit(allocator);
    var game = try sim.Game.init(allocator, .{});
    defer game.deinit();

    for (chapters, 1..) |chapter, number| {
        errdefer std.debug.print("Campaign replay failed in {s}\n", .{chapter.id});
        const index = catalog.findById(chapter.id) orelse return error.MissingChapter;
        const pack = catalog.get(index).?;
        try expect(pack.chapter == number);
        try expect(pack.holeCount() == chapter.holes.len);
        try game.setCoursePack(pack);
        try game.startCourse();

        for (chapter.holes, pack.holeSlice(), 1..) |shots, hole, i| {
            errdefer std.debug.print("Hole {d} ({s}), last outcome {t}\n", .{ i, hole.nameSlice(), game.runState().last_outcome });
            try expect(game.runState().hole_index == i);
            try expect(shots.len < hole.par);
            try playHole(&game, shots);
            try expect(game.runState().strokes_this_hole == shots.len);
            if (i < chapter.holes.len) {
                try expect(game.runState().phase == .hole_clear);
                try game.continueFromSummary();
            }
        }
        try expect(game.runState().phase == .course_complete);
    }
}

fn playHole(game: *sim.Game, shots: []const Shot) !void {
    const start_tick = game.stageClock().tick;
    for (shots) |s| {
        var aim_rem = s.aim;
        var power_rem = s.power;
        while (aim_rem != 0 or power_rem != 0) {
            game.setInput(.{
                .aim_ccw = aim_rem < 0,
                .aim_cw = aim_rem > 0,
                .power_down = power_rem < 0,
                .power_up = power_rem > 0,
            });
            _ = try game.stepTick();
            aim_rem -= std.math.sign(aim_rem);
            power_rem -= std.math.sign(power_rem);
        }
        if (s.fine != 0) {
            // Brief release resets the aim ramp for fine micro-adjustment.
            game.setInput(.{});
            _ = try game.stepTick();
            var fine_rem = s.fine;
            while (fine_rem != 0) {
                game.setInput(.{
                    .aim_ccw = fine_rem < 0,
                    .aim_cw = fine_rem > 0,
                });
                _ = try game.stepTick();
                fine_rem -= std.math.sign(fine_rem);
            }
        }
        const windup = sim.types.windupTicks(game.renderSnapshot().sniper.power, sim.types.FIXED_DT);
        const earliest_release = game.stageClock().tick - start_tick + windup;
        try expect(earliest_release <= s.tick);
        game.setInput(.{});
        for (earliest_release..s.tick) |_| _ = try game.stepTick();
        game.setInput(.{ .fire = true });
        _ = try game.stepTick();
        game.setInput(.{});
        for (0..windup) |_| _ = try game.stepTick();
    }
    const flight_ticks: usize = @intFromFloat(@ceil(sim.types.MAX_FLIGHT_SECONDS / sim.types.FIXED_DT));
    for (0..flight_ticks) |_| {
        if (game.runState().phase != .playing) break;
        _ = try game.stepTick();
    }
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
