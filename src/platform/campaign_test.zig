//! Reference clears for the shipped chapters, using only fixed-tick player inputs.
const std = @import("std");
const sim = @import("gravity_sniper");
const storage = @import("content_storage.zig");
const expect = std.testing.expect;

// Signed ticks of aim and power from the initial pose. Positive means clockwise
// and power up. Each tick specifies the desired release time since the hole loaded.
const Shot = struct { aim: i32, power: i32, tick: usize };

fn shot(aim: i32, power: i32, tick: usize) Shot {
    return .{ .aim = aim, .power = power, .tick = tick };
}

const Chapter = struct { id: []const u8, holes: []const []const Shot };

const chapters = [_]Chapter{
    .{
        .id = "01_black_hole",
        .holes = &.{
            &.{shot(-10, 8, 60)}, // First Pull
            &.{shot(3, 8, 60)}, // Power & Curve
            &.{shot(2, -28, 60)}, // Event Horizon Hook
            &.{shot(-12, 0, 60)}, // Binary S-Curve
            &.{shot(3, -35, 60)}, // Lagrange Needle
        },
    },
    .{
        .id = "02_white_hole",
        .holes = &.{
            &.{shot(2, 0, 60)}, // First Push
            &.{shot(1, 24, 60)}, // Wide Berth
            &.{shot(0, 24, 60)}, // Punch Through
            &.{shot(2, 0, 60)}, // Crosswind
            &.{shot(-1, 8, 60)}, // Off Centre
        },
    },
    .{
        .id = "03_reflector",
        .holes = &.{
            &.{shot(-20, 0, 60)}, // Backboard
            &.{shot(-19, 0, 60)}, // Bevel
            &.{shot(-28, 0, 60)}, // Blind Corner
        },
    },
    .{
        .id = "04_wormhole",
        .holes = &.{
            &.{shot(0, 0, 60)}, // Fold Space
            &.{shot(-9, 0, 60)}, // Exit Vector
            &.{shot(9, 0, 60)}, // Double Exposure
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
            &.{shot(-13, 24, 60)}, // Last Second
        },
    },
    .{
        .id = "07_breakable_block",
        .holes = &.{
            &.{ shot(0, 0, 60), shot(0, 0, 180) }, // First Crack
            &.{ shot(-10, 0, 60), shot(-10, 0, 180), shot(-10, 0, 300), shot(-10, 0, 420) }, // Thin Ice
            &.{ shot(1, 0, 60), shot(1, 0, 180) }, // Fault Line
        },
    },
    .{
        .id = "08_reinforced_target",
        .holes = &.{
            &.{ shot(0, 0, 60), shot(0, 0, 180) }, // Second Strike
            &.{ shot(12, 0, 60), shot(12, 0, 180), shot(12, 0, 300) }, // Three of a Kind
        },
    },
    .{
        .id = "09_multiple_targets",
        .holes = &.{
            &.{ shot(-8, 0, 60), shot(8, 0, 180) }, // Fork in the Road
            &.{ shot(-10, 0, 60), shot(-10, 0, 180) }, // In Tandem
            &.{ shot(-10, 0, 60), shot(0, 0, 180), shot(10, 0, 300) }, // Trident
        },
    },
    .{
        .id = "10_patrol",
        .holes = &.{
            &.{shot(6, 0, 60)}, // Pendulum
            &.{shot(-6, 0, 144)}, // On the Turn
            &.{shot(-8, 0, 156)}, // Sliding Doors
        },
    },
    .{
        .id = "11_orbit",
        .holes = &.{
            &.{shot(0, 0, 120)}, // Daybreak
            &.{shot(1, 0, 180)}, // Retrograde
            &.{shot(11, -8, 108)}, // Crescent
        },
    },
    .{
        .id = "12_push_and_pull",
        .holes = &.{
            &.{shot(-2, 0, 60)}, // Relay
            &.{shot(-3, 0, 60)}, // Countersteer
            &.{shot(-1, 8, 60)}, // Return Lane
        },
    },
    .{
        .id = "13_mirror_gate",
        .holes = &.{
            &.{shot(0, 0, 60)}, // Right Angle
            &.{shot(-11, 0, 60)}, // Far Side
            &.{shot(-11, 0, 60)}, // Periscope
        },
    },
    .{
        .id = "14_bent_light",
        .holes = &.{
            &.{shot(-11, 16, 60)}, // Glancing Blow
            &.{shot(29, 24, 60)}, // Rebound
            &.{shot(-17, 39, 72)}, // Twin Crowns
        },
    },
    .{
        .id = "15_escape_velocity",
        .holes = &.{
            &.{shot(0, 0, 60)}, // Side Pocket
            &.{shot(9, 0, 60)}, // Kickback
            &.{shot(-5, 0, 60)}, // Thread the Eye
        },
    },
    .{
        .id = "16_slingshot",
        .holes = &.{
            &.{shot(0, 0, 60)}, // Flyby
            &.{shot(6, 16, 60)}, // Short Chord
            &.{shot(-1, 24, 60)}, // Between Stars
        },
    },
    .{
        .id = "17_capture",
        .holes = &.{
            &.{shot(3, 8, 60)}, // Deep Dive
            &.{shot(6, 32, 60)}, // Long Chord
            &.{shot(0, 8, 60)}, // Falling Star
        },
    },
    .{
        .id = "18_breach",
        .holes = &.{
            &.{ shot(-7, 0, 60), shot(-7, 0, 180), shot(7, 0, 300) }, // One Door
            &.{ shot(-12, 0, 60), shot(-12, 0, 180), shot(1, 0, 300), shot(1, 0, 420), shot(1, 0, 540) }, // Split Decision
            &.{ shot(0, 0, 60), shot(0, 0, 180), shot(-5, 0, 300), shot(5, 0, 420) }, // Economy of Fire
        },
    },
    .{
        .id = "19_encore",
        .holes = &.{
            &.{ shot(5, 0, 60), shot(-7, 0, 240) }, // There and Back
            &.{ shot(7, 0, 60), shot(8, 0, 240) }, // Second Window
            &.{ shot(-8, 0, 120), shot(7, 0, 270), shot(-8, 0, 390) }, // Hat Trick
        },
    },
    .{
        .id = "20_fast_forward",
        .holes = &.{
            &.{shot(-6, 0, 180)}, // Head Start
            &.{shot(-14, 0, 156)}, // Late Surge
            &.{shot(12, 0, 228)}, // Photo Finish
        },
    },
    .{
        .id = "21_slow_motion",
        .holes = &.{
            &.{shot(-7, 0, 84)}, // Long Lead
            &.{shot(-8, 0, 228)}, // Late Brake
            &.{shot(12, 0, 264)}, // By a Whisker
        },
    },
    .{
        .id = "22_wandering_stars",
        .holes = &.{
            &.{shot(-4, 0, 216)}, // High Tide
            &.{shot(5, 0, 324)}, // Undertow
            &.{shot(2, -8, 288)}, // Conjunction
        },
    },
    .{
        .id = "23_lunar_banks",
        .holes = &.{
            &.{shot(-27, 0, 108)}, // Moonshot
            &.{shot(25, 0, 72)}, // Eclipse
            &.{shot(-22, 0, 60)}, // Wax and Wane
        },
    },
    .{
        .id = "24_gravity_sniper",
        .holes = &.{
            &.{shot(4, 0, 276)}, // Rendezvous
            &.{shot(1, 0, 204)}, // Moving Mass
            &.{shot(-7, 0, 96)}, // Launch Window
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
    var aim: i32 = 0;
    var power: i32 = 0;
    for (shots) |s| {
        while (aim != s.aim or power != s.power) {
            game.setInput(.{
                .aim_ccw = aim > s.aim,
                .aim_cw = aim < s.aim,
                .power_down = power > s.power,
                .power_up = power < s.power,
            });
            _ = try game.stepTick();
            aim += std.math.sign(s.aim - aim);
            power += std.math.sign(s.power - power);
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
