//! Predetermined 10-level shipped Cosmic Golf course catalog.
//!
//! Each hole specifies a fixed left-boundary tee (`tee_y`), Par benchmark, static or
//! moving goal, and curated combinations of all six obstacle types (Black Holes,
//! Reflectors, White Holes, Accelerators, Decelerators, and Wormholes).
const std = @import("std");
const types = @import("types.zig");
const physics = @import("physics.zig");

const HoleSpec = types.HoleSpec;
const WellSpec = types.WellSpec;
const ReflectorSpec = types.ReflectorSpec;
const SpeedZoneSpec = types.SpeedZoneSpec;
const WormholePairSpec = types.WormholePairSpec;
const BlockSpec = types.BlockSpec;
const TargetSpec = types.TargetSpec;

fn makeHole(cfg: struct {
    hole_index: u32,
    name: []const u8,
    par: u32,
    tee_y: f32,
    wells: []const WellSpec = &.{},
    reflectors: []const ReflectorSpec = &.{},
    speed_zones: []const SpeedZoneSpec = &.{},
    wormholes: []const WormholePairSpec = &.{},
    blocks: []const BlockSpec = &.{},
    targets: []const TargetSpec = &.{},
}) HoleSpec {
    var spec: HoleSpec = .{
        .hole_index = cfg.hole_index,
        .name = types.HoleName.fromSlice(cfg.name),
        .par = cfg.par,
        .tee_y = std.math.clamp(cfg.tee_y, types.SNIPER_MIN_Y, types.SNIPER_MAX_Y),
    };
    for (cfg.wells) |w| {
        spec.wells[spec.well_count] = w;
        spec.well_count += 1;
    }
    for (cfg.reflectors) |r| {
        spec.reflectors[spec.reflector_count] = r;
        spec.reflector_count += 1;
    }
    for (cfg.speed_zones) |z| {
        spec.speed_zones[spec.speed_zone_count] = z;
        spec.speed_zone_count += 1;
    }
    for (cfg.wormholes) |wh| {
        spec.wormholes[spec.wormhole_count] = wh;
        spec.wormhole_count += 1;
    }
    for (cfg.blocks) |b| {
        spec.blocks[spec.block_count] = b;
        spec.block_count += 1;
    }
    for (cfg.targets) |t| {
        spec.targets[spec.target_count] = t;
        spec.target_count += 1;
    }
    return spec;
}

/// The 10 predetermined Cosmic Golf levels shipped with the game (Course Par = 30).
pub const COURSE_HOLES: [types.COURSE_HOLE_COUNT]HoleSpec = .{
    // Hole 1 (Par 2): Single Black Hole — learn gravity curve & power-scaled straight ray.
    makeHole(.{
        .hole_index = 1,
        .name = "First Pull",
        .par = 2,
        .tee_y = 440.0,
        .wells = &.{
            .{ .core_radius = 24.0, .mass = 2400.0, .motion = .{ .static = .{ .x = 580.0, .y = 290.0 } } },
        },
        .targets = &.{
            .{ .radius = 28.0, .motion = .{ .static = .{ .x = 1020.0, .y = 400.0 } } },
        },
    }),

    // Hole 2 (Par 2): Black Hole + Moving Goal — release timing meets gravity bend.
    makeHole(.{
        .hole_index = 2,
        .name = "Orbital Cadence",
        .par = 2,
        .tee_y = 360.0,
        .wells = &.{
            .{ .core_radius = 22.0, .mass = 2200.0, .motion = .{ .static = .{ .x = 560.0, .y = 230.0 } } },
        },
        .targets = &.{
            .{
                .radius = 28.0,
                .motion = .{ .patrol = .{
                    .origin = .{ .x = 1020.0, .y = 360.0 },
                    .delta = .{ .x = 0.0, .y = 120.0 },
                    .freq_hz = 0.22,
                    .phase = 0.0,
                } },
            },
        },
    }),

    // Hole 3 (Par 3): Reflector Bank Shot — flat angled mirror over a central barrier.
    makeHole(.{
        .hole_index = 3,
        .name = "Mirror Bank",
        .par = 3,
        .tee_y = 500.0,
        .wells = &.{
            .{ .core_radius = 20.0, .mass = 1500.0, .motion = .{ .static = .{ .x = 800.0, .y = 340.0 } } },
        },
        .reflectors = &.{
            .{
                .half_length = 110.0,
                .angle = 0.20,
                .thickness = 6.0,
                .motion = .{ .static = .{ .x = 540.0, .y = 150.0 } },
            },
        },
        .blocks = &.{
            .{ .half_extents = .{ .x = 16.0, .y = 165.0 }, .max_hp = 0, .motion = .{ .static = .{ .x = 580.0, .y = 505.0 } } },
        },
        .targets = &.{
            .{ .radius = 28.0, .motion = .{ .static = .{ .x = 1020.0, .y = 480.0 } } },
        },
    }),

    // Hole 4 (Par 3): White Hole Slalom — ride downward repulsive push from an upper White Hole.
    makeHole(.{
        .hole_index = 4,
        .name = "White Crest",
        .par = 3,
        .tee_y = 310.0,
        .wells = &.{
            .{ .core_radius = 24.0, .mass = -2200.0, .motion = .{ .static = .{ .x = 540.0, .y = 210.0 } } },
        },
        .blocks = &.{
            .{ .half_extents = .{ .x = 16.0, .y = 90.0 }, .max_hp = 0, .motion = .{ .static = .{ .x = 610.0, .y = 580.0 } } },
        },
        .targets = &.{
            .{ .radius = 28.0, .motion = .{ .static = .{ .x = 1020.0, .y = 490.0 } } },
        },
    }),

    // Hole 5 (Par 3): Black + White S-Curve — thread between pull and push.
    makeHole(.{
        .hole_index = 5,
        .name = "Binary Slalom",
        .par = 3,
        .tee_y = 360.0,
        .wells = &.{
            .{ .core_radius = 22.0, .mass = 2400.0, .motion = .{ .static = .{ .x = 470.0, .y = 215.0 } } },
            .{ .core_radius = 22.0, .mass = -2400.0, .motion = .{ .static = .{ .x = 760.0, .y = 475.0 } } },
        },
        .targets = &.{
            .{ .radius = 28.0, .motion = .{ .static = .{ .x = 1045.0, .y = 250.0 } } },
        },
    }),

    // Hole 6 (Par 3): Accelerator Slingshot — boost zone flattens curve past a deep black hole.
    makeHole(.{
        .hole_index = 6,
        .name = "Afterburner",
        .par = 3,
        .tee_y = 520.0,
        .wells = &.{
            .{ .core_radius = 26.0, .mass = 3400.0, .motion = .{ .static = .{ .x = 620.0, .y = 290.0 } } },
        },
        .speed_zones = &.{
            .{
                .kind = .accelerator,
                .shape = .{ .circle = 95.0 },
                .rate = 2.2,
                .motion = .{ .static = .{ .x = 330.0, .y = 440.0 } },
            },
        },
        .targets = &.{
            .{ .radius = 28.0, .motion = .{ .static = .{ .x = 1055.0, .y = 270.0 } } },
        },
    }),

    // Hole 7 (Par 3): Decelerator Hook — drag nebula slows shot so black hole hooks it tightly.
    makeHole(.{
        .hole_index = 7,
        .name = "Nebula Hook",
        .par = 3,
        .tee_y = 185.0,
        .wells = &.{
            .{ .core_radius = 24.0, .mass = 2600.0, .motion = .{ .static = .{ .x = 660.0, .y = 390.0 } } },
        },
        .speed_zones = &.{
            .{
                .kind = .decelerator,
                .shape = .{ .circle = 95.0 },
                .rate = 2.4,
                .motion = .{ .static = .{ .x = 420.0, .y = 215.0 } },
            },
        },
        .blocks = &.{
            .{ .half_extents = .{ .x = 16.0, .y = 95.0 }, .max_hp = 0, .motion = .{ .static = .{ .x = 660.0, .y = 130.0 } } },
        },
        .targets = &.{
            .{ .radius = 30.0, .motion = .{ .static = .{ .x = 975.0, .y = 540.0 } } },
        },
    }),

    // Hole 8 (Par 3): Wormhole Shortcut — warp across a full-height dividing wall.
    makeHole(.{
        .hole_index = 8,
        .name = "Event Warp",
        .par = 3,
        .tee_y = 480.0,
        .wells = &.{
            .{ .core_radius = 20.0, .mass = 1800.0, .motion = .{ .static = .{ .x = 410.0, .y = 440.0 } } },
            .{ .core_radius = 20.0, .mass = -1700.0, .motion = .{ .static = .{ .x = 890.0, .y = 220.0 } } },
        },
        .wormholes = &.{
            .{
                .pair_id = 0,
                .radius = 30.0,
                .motion_a = .{ .static = .{ .x = 400.0, .y = 215.0 } },
                .motion_b = .{ .static = .{ .x = 760.0, .y = 515.0 } },
            },
        },
        .blocks = &.{
            .{ .half_extents = .{ .x = 16.0, .y = 355.0 }, .max_hp = 0, .motion = .{ .static = .{ .x = 610.0, .y = 360.0 } } },
        },
        .targets = &.{
            .{ .radius = 30.0, .motion = .{ .static = .{ .x = 1045.0, .y = 360.0 } } },
        },
    }),

    // Hole 9 (Par 4): Combo puzzle — Reflector + Wormhole + Wells + Orbiting Goal.
    makeHole(.{
        .hole_index = 9,
        .name = "Ricochet Rift",
        .par = 4,
        .tee_y = 220.0,
        .wells = &.{
            .{ .core_radius = 20.0, .mass = 1900.0, .motion = .{ .static = .{ .x = 520.0, .y = 250.0 } } },
            .{ .core_radius = 20.0, .mass = -1800.0, .motion = .{ .static = .{ .x = 810.0, .y = 500.0 } } },
        },
        .reflectors = &.{
            .{
                .half_length = 100.0,
                .angle = -0.32,
                .thickness = 6.0,
                .motion = .{ .static = .{ .x = 430.0, .y = 560.0 } },
            },
        },
        .wormholes = &.{
            .{
                .pair_id = 0,
                .radius = 26.0,
                .motion_a = .{ .static = .{ .x = 635.0, .y = 435.0 } },
                .motion_b = .{ .static = .{ .x = 745.0, .y = 185.0 } },
            },
        },
        .targets = &.{
            .{
                .radius = 28.0,
                .motion = .{ .orbit = .{
                    .center = .{ .x = 1005.0, .y = 345.0 },
                    .radius = 65.0,
                    .angular_vel = 0.80,
                    .phase = 0.0,
                } },
            },
        },
    }),

    // Hole 10 (Par 4): Grand Finale — all 6 obstacle types + patrolling moving goal.
    makeHole(.{
        .hole_index = 10,
        .name = "Cosmic Finale",
        .par = 4,
        .tee_y = 380.0,
        .wells = &.{
            .{ .core_radius = 22.0, .mass = 2400.0, .motion = .{ .static = .{ .x = 520.0, .y = 235.0 } } },
            .{ .core_radius = 22.0, .mass = -2100.0, .motion = .{ .static = .{ .x = 520.0, .y = 515.0 } } },
        },
        .reflectors = &.{
            .{
                .half_length = 90.0,
                .angle = 0.24,
                .thickness = 6.0,
                .motion = .{ .static = .{ .x = 755.0, .y = 140.0 } },
            },
        },
        .speed_zones = &.{
            .{
                .kind = .accelerator,
                .shape = .{ .circle = 72.0 },
                .rate = 1.8,
                .motion = .{ .static = .{ .x = 290.0, .y = 290.0 } },
            },
            .{
                .kind = .decelerator,
                .shape = .{ .circle = 80.0 },
                .rate = 1.9,
                .motion = .{ .static = .{ .x = 795.0, .y = 485.0 } },
            },
        },
        .wormholes = &.{
            .{
                .pair_id = 0,
                .radius = 26.0,
                .motion_a = .{ .static = .{ .x = 670.0, .y = 355.0 } },
                .motion_b = .{ .static = .{ .x = 895.0, .y = 225.0 } },
            },
        },
        .targets = &.{
            .{
                .radius = 28.0,
                .motion = .{ .patrol = .{
                    .origin = .{ .x = 1070.0, .y = 360.0 },
                    .delta = .{ .x = 0.0, .y = 110.0 },
                    .freq_hz = 0.20,
                    .phase = 0.0,
                } },
            },
        },
    }),
};

/// Returns the 1-based hole specification clamped to `[1, COURSE_HOLE_COUNT]`.
pub fn holeByIndex(hole_index: u32) HoleSpec {
    const clamped = std.math.clamp(hole_index, 1, @as(u32, types.COURSE_HOLE_COUNT));
    return COURSE_HOLES[clamped - 1];
}

/// Returns total Par across all 10 shipped holes.
pub fn totalCoursePar() u32 {
    var sum: u32 = 0;
    for (COURSE_HOLES) |h| sum += h.par;
    return sum;
}

/// Result of a deterministic solvability search on a hole.
pub const WinningShot = struct {
    angle: f32,
    power: f32,
    start_t: f32,
    bounces: u32,
    warps: u32,
};

/// Options controlling deterministic solvability search on a hole.
pub const ShotSearchOpts = struct {
    gravity: types.GravityParams = types.GravityParams.defaults,
};

/// Searches for a deterministic winning shot on `hole` using the shared physics kernel.
pub fn findWinningShot(hole: *const HoleSpec, opts: ShotSearchOpts) ?WinningShot {
    var bufs: physics.FieldBuffers = .{};
    const field = physics.packHoleBodies(hole, opts.gravity, &bufs);
    const sniper_pos: types.Vec2 = .{ .x = types.SNIPER_RAIL_X, .y = hole.tee_y };

    const angle_steps: usize = 73;
    const power_steps: usize = 11;
    const time_samples = [_]f32{ 0.0, 0.8, 1.6, 2.4 };

    for (time_samples) |st| {
        for (0..power_steps) |pi| {
            const power = 0.15 + (@as(f32, @floatFromInt(pi)) / @as(f32, @floatFromInt(power_steps - 1))) * 0.85;
            const speed = types.launchSpeedFromPower(power);
            for (0..angle_steps) |ai| {
                const frac = @as(f32, @floatFromInt(ai)) / @as(f32, @floatFromInt(angle_steps - 1));
                const angle = types.AIM_MIN_ANGLE + frac * (types.AIM_MAX_ANGLE - types.AIM_MIN_ANGLE);
                const start_pos = physics.muzzlePosition(sniper_pos, angle);
                const start_vel = types.Vec2.fromAngle(angle, speed);
                const res = physics.simulateShot(start_pos, start_vel, st, field, .{});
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

test "COURSE_HOLES - all 10 shipped levels satisfy bounds, obstacle coverage, and deterministic solvability" {
    try testing.expectEqual(@as(usize, 10), COURSE_HOLES.len);
    try testing.expectEqual(@as(u32, 30), totalCoursePar());

    var saw_black_hole = false;
    var saw_white_hole = false;
    var saw_reflector = false;
    var saw_accelerator = false;
    var saw_decelerator = false;
    var saw_wormhole = false;
    var saw_moving_goal = false;

    for (COURSE_HOLES, 0..) |hole, idx| {
        try testing.expectEqual(@as(u32, @intCast(idx + 1)), hole.hole_index);
        try testing.expect(hole.par >= 1);
        try testing.expect(hole.tee_y >= types.SNIPER_MIN_Y and hole.tee_y <= types.SNIPER_MAX_Y);
        try testing.expect(hole.target_count >= 1);

        for (hole.wellSlice()) |w| {
            const p = w.motion.anchorCenter();
            try testing.expect(p.x > types.SNIPER_RAIL_X + 60.0 and p.x < types.WORLD_WIDTH - 20.0);
            try testing.expect(p.y > 20.0 and p.y < types.WORLD_HEIGHT - 20.0);
            if (w.mass > 0.0) saw_black_hole = true;
            if (w.mass < 0.0) saw_white_hole = true;
        }
        if (hole.reflector_count > 0) saw_reflector = true;
        for (hole.speedZoneSlice()) |z| {
            if (z.kind == .accelerator) saw_accelerator = true;
            if (z.kind == .decelerator) saw_decelerator = true;
        }
        if (hole.wormhole_count > 0) saw_wormhole = true;
        for (hole.targetSlice()) |t| {
            const p = t.motion.anchorCenter();
            try testing.expect(p.x > types.SNIPER_RAIL_X + 100.0 and p.x < types.WORLD_WIDTH - 20.0);
            try testing.expect(p.y > 20.0 and p.y < types.WORLD_HEIGHT - 20.0);
            if (t.motion.isMoving()) saw_moving_goal = true;
        }

        // Every single shipped hole must have a verified deterministic winning shot!
        const win = findWinningShot(&hole, .{});
        try testing.expect(win != null);
    }

    try testing.expect(saw_black_hole);
    try testing.expect(saw_white_hole);
    try testing.expect(saw_reflector);
    try testing.expect(saw_accelerator);
    try testing.expect(saw_decelerator);
    try testing.expect(saw_wormhole);
    try testing.expect(saw_moving_goal);

    // Hole 8 specifically separates the arena with a full wall — winning shot must use the wormhole.
    const hole8 = holeByIndex(8);
    const win8 = findWinningShot(&hole8, .{}).?;
    try testing.expect(win8.warps >= 1);

    // Varied gravity config uses the exact same search path and produces a valid winning shot on Hole 1.
    const hole1 = holeByIndex(1);
    const win_hyper = findWinningShot(&hole1, .{ .gravity = types.GravityParams.hyper });
    try testing.expect(win_hyper != null);
}
