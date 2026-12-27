//! Control-invariant reference clear schema and headless virtual-player replay driver.
//!
//! Stores verified hole clears in physical simulation units (`angle_deg`, `power`, and
//! optional `release_tick` for holes with moving entities) and replays them strictly
//! through real fixed-tick `SimInput` button controls (`aim_ccw`, `aim_cw`, `power_down`,
//! `power_up`, `fire`) so campaign tests and Level Editor pre-save verification share one
//! source of truth without depending on hardcoded button-hold tick counts.
const std = @import("std");
const types = @import("types.zig");
const components = @import("components.zig");
const game_mod = @import("game.zig");

const Game = game_mod.Game;
const HoleSpec = types.HoleSpec;

pub const MAX_REFERENCE_SHOTS: usize = 16;
pub const MAX_STEER_TICKS: u32 = 240;

pub const ANGLE_PRECISION_SCALE: f32 = 100.0; // 0.01 deg
pub const POWER_PRECISION_SCALE: f32 = 1000.0; // 0.001 normalized power

pub const ValidationError = error{
    EmptyClear,
    NonFiniteShot,
    AngleOutOfRange,
    PowerOutOfRange,
};

pub const CapacityError = error{
    TooManyShots,
};

pub const ReplayError = ValidationError || error{
    NotPlaying,
    SteerTimeout,
    MissedReleaseWindow,
    FlightTimeout,
};

fn normalizeZero(v: f32) f32 {
    return if (v == 0.0) 0.0 else v;
}

/// Target pose and optional release timing for one committed shot in a reference clear.
pub const ReferenceShot = struct {
    angle_deg: f32,
    power: f32,
    /// Desired projectile release tick relative to hole load (`stage_time = 0.0`),
    /// required for moving holes and omitted (`null`) for static holes.
    release_tick: ?u32 = null,

    pub fn fromRadians(angle_rad: f32, power: f32, release_tick: ?u32) ReferenceShot {
        return .{
            .angle_deg = std.math.radiansToDegrees(angle_rad),
            .power = power,
            .release_tick = release_tick,
        };
    }

    pub fn angleRad(self: ReferenceShot) f32 {
        return std.math.degreesToRadians(self.angle_deg);
    }

    pub fn validate(self: ReferenceShot) ValidationError!void {
        if (!std.math.isFinite(self.angle_deg) or !std.math.isFinite(self.power)) {
            return error.NonFiniteShot;
        }
        const rad = self.angleRad();
        if (rad < types.AIM_MIN_ANGLE or rad > types.AIM_MAX_ANGLE) {
            return error.AngleOutOfRange;
        }
        if (self.power < 0.0 or self.power > 1.0) {
            return error.PowerOutOfRange;
        }
    }

    /// Rounds `angle_deg` to `0.01°` and `power` to `0.001` while clamping inside
    /// valid simulation bounds so serialized values always pass `validate()`.
    pub fn quantize(self: ReferenceShot) ReferenceShot {
        const min_deg = @ceil(std.math.radiansToDegrees(types.AIM_MIN_ANGLE) * ANGLE_PRECISION_SCALE) / ANGLE_PRECISION_SCALE;
        const max_deg = @floor(std.math.radiansToDegrees(types.AIM_MAX_ANGLE) * ANGLE_PRECISION_SCALE) / ANGLE_PRECISION_SCALE;
        const raw_angle = @round(self.angle_deg * ANGLE_PRECISION_SCALE) / ANGLE_PRECISION_SCALE;
        const raw_power = @round(self.power * POWER_PRECISION_SCALE) / POWER_PRECISION_SCALE;
        return .{
            .angle_deg = normalizeZero(std.math.clamp(raw_angle, min_deg, max_deg)),
            .power = normalizeZero(std.math.clamp(raw_power, 0.0, 1.0)),
            .release_tick = self.release_tick,
        };
    }
};

/// Bounded fixed-capacity sequence of reference shots that clear a hole.
pub const ReferenceClear = struct {
    shots: [MAX_REFERENCE_SHOTS]ReferenceShot = undefined,
    count: usize = 0,

    pub const empty: ReferenceClear = .{};

    pub fn fromSlice(shots_in: []const ReferenceShot) CapacityError!ReferenceClear {
        if (shots_in.len > MAX_REFERENCE_SHOTS) return error.TooManyShots;
        var out: ReferenceClear = .empty;
        @memcpy(out.shots[0..shots_in.len], shots_in);
        out.count = shots_in.len;
        return out;
    }

    pub fn slice(self: *const ReferenceClear) []const ReferenceShot {
        return self.shots[0..self.count];
    }

    pub fn push(self: *ReferenceClear, shot: ReferenceShot) CapacityError!void {
        if (self.count >= MAX_REFERENCE_SHOTS) return error.TooManyShots;
        self.shots[self.count] = shot;
        self.count += 1;
    }

    pub fn clear(self: *ReferenceClear) void {
        self.count = 0;
    }

    pub fn validate(self: *const ReferenceClear) ValidationError!void {
        if (self.count == 0) return error.EmptyClear;
        for (self.slice()) |shot| {
            try shot.validate();
        }
    }

    /// Returns a copy with all shots rounded to canonical serialization precision
    /// (`0.01°` angle, `0.001` power). When `strip_release_ticks` is true (static holes),
    /// every shot's `release_tick` is normalized to `null`.
    pub fn quantize(self: *const ReferenceClear, strip_release_ticks: bool) ReferenceClear {
        var out: ReferenceClear = .empty;
        out.count = self.count;
        for (self.slice(), 0..) |shot, idx| {
            var q = shot.quantize();
            if (strip_release_ticks) q.release_tick = null;
            out.shots[idx] = q;
        }
        return out;
    }
};

/// Returns `true` if any entity in `spec` uses a non-static moving path (`patrol` or `orbit`).
pub fn holeHasMotion(spec: *const HoleSpec) bool {
    for (spec.wellSlice()) |w| {
        if (w.motion.isMoving()) return true;
    }
    for (spec.reflectorSlice()) |r| {
        if (r.motion.isMoving()) return true;
    }
    for (spec.speedZoneSlice()) |z| {
        if (z.motion.isMoving()) return true;
    }
    for (spec.wormholeSlice()) |wh| {
        if (wh.motion_a.isMoving() or wh.motion_b.isMoving()) return true;
    }
    for (spec.blockSlice()) |b| {
        if (b.motion.isMoving()) return true;
    }
    for (spec.targetSlice()) |t| {
        if (t.motion.isMoving()) return true;
    }
    return false;
}

pub const ReplayReport = struct {
    phase: types.RunPhase,
    strokes: u32,
    elapsed_ticks: u64,
};

/// Replays `clear` against a headless `Game` currently in `.playing` phase, steering aim
/// and launch power strictly via fixed-tick `SimInput` button inputs (`aim_ccw`, `aim_cw`,
/// `power_down`, `power_up`, `fire`)—never calling pose-teleport helpers.
pub fn playReferenceClear(game: *Game, ref_clear: *const ReferenceClear) !ReplayReport {
    try ref_clear.validate();
    if (game.runState().phase != .playing) return error.NotPlaying;

    const dt = game.clock.step_dt;
    const start_tick = game.stageClock().tick;
    const aim_params = game.aimParams().clamped();
    const step_fine = aim_params.stepDistance(0.0, dt);
    const aim_tol = step_fine * 0.5 + 1e-6;
    const power_step = types.POWER_ADJUST_RATE * dt;
    const power_tol = power_step * 0.5 + 1e-6;
    const max_flight_ticks: u32 = @intFromFloat(@ceil(types.MAX_FLIGHT_SECONDS / dt) + 30.0);

    var virtual_ramp: types.AxisRamp = .{};

    for (ref_clear.slice()) |shot| {
        if (game.runState().phase != .playing) break;

        const target_angle = shot.angleRad();
        const target_power = shot.power;

        // 1. Steer launcher aim and launch power using real digital inputs.
        var steer_ticks: u32 = 0;
        while (true) : (steer_ticks += 1) {
            try game.refreshSnapshot(1.0);
            if (game.runState().phase != .playing) break;

            const sniper = game.renderSnapshot().sniper;
            const angle_err = target_angle - sniper.aim_angle;
            const power_err = target_power - sniper.power;

            const aim_done = @abs(angle_err) <= aim_tol;
            const power_done = @abs(power_err) <= power_tol;
            if (aim_done and power_done) break;

            if (steer_ticks >= MAX_STEER_TICKS) return error.SteerTimeout;

            var inp: components.SimInput = .{};
            var aim_dir: i8 = 0;
            if (!aim_done) {
                const desired_dir: i8 = if (angle_err > 0.0) 1 else -1;
                const continuing_ramp = (virtual_ramp.dir == desired_dir) and (virtual_ramp.hold_time > 0.0);
                if (continuing_ramp) {
                    const step_hold = aim_params.stepDistance(virtual_ramp.hold_time, dt);
                    if (step_hold > @abs(angle_err) + aim_tol) {
                        // Release for one tick to reset the ramp and settle with fine steps.
                        aim_dir = 0;
                    } else {
                        aim_dir = desired_dir;
                    }
                } else {
                    aim_dir = desired_dir;
                }
            }

            if (aim_dir < 0) inp.aim_ccw = true;
            if (aim_dir > 0) inp.aim_cw = true;

            if (!power_done) {
                if (power_err > 0.0) {
                    inp.power_up = true;
                } else {
                    inp.power_down = true;
                }
            }

            game.setInput(inp);
            _ = try game.stepTick();
            _ = virtual_ramp.step(aim_dir, dt, aim_params);
        }

        if (game.runState().phase != .playing) break;

        // 2. Wait for any previous projectile in flight to resolve before committing fire.
        var wait_flight: u32 = 0;
        while (true) : (wait_flight += 1) {
            try game.refreshSnapshot(1.0);
            if (game.runState().phase != .playing) break;
            if (!game.renderSnapshot().projectile.active) break;
            if (wait_flight >= max_flight_ticks) return error.FlightTimeout;

            game.setInput(.{});
            _ = try game.stepTick();
            virtual_ramp.reset();
        }

        if (game.runState().phase != .playing) break;

        // 3. Synchronize with target release_tick (accounting for shot windup) when timed.
        try game.refreshSnapshot(1.0);
        const cur_power = game.renderSnapshot().sniper.power;
        const windup: u64 = types.windupTicks(cur_power, dt);

        if (shot.release_tick) |target_release| {
            const elapsed_ticks = game.stageClock().tick - start_tick;
            const target_u64: u64 = target_release;
            if (elapsed_ticks + windup > target_u64) {
                return error.MissedReleaseWindow;
            }
            const target_commit = target_u64 - windup;
            while ((game.stageClock().tick - start_tick) < target_commit) {
                if (game.runState().phase != .playing) break;
                game.setInput(.{});
                _ = try game.stepTick();
                virtual_ramp.reset();
            }
        }

        if (game.runState().phase != .playing) break;

        // 4. Commit fire for 1 tick, then advance through windup to release.
        game.setInput(.{ .fire = true });
        _ = try game.stepTick();
        virtual_ramp.reset();

        game.setInput(.{});
        for (0..windup) |_| {
            if (game.runState().phase != .playing) break;
            _ = try game.stepTick();
        }
    }

    // 5. Wait for the final projectile to resolve (bounded by MAX_FLIGHT_SECONDS).
    var tail_ticks: u32 = 0;
    while (game.runState().phase == .playing) : (tail_ticks += 1) {
        try game.refreshSnapshot(1.0);
        if (!game.renderSnapshot().projectile.active) break;
        if (tail_ticks >= max_flight_ticks) return error.FlightTimeout;
        game.setInput(.{});
        _ = try game.stepTick();
    }

    try game.refreshSnapshot(1.0);
    return .{
        .phase = game.runState().phase,
        .strokes = game.runState().strokes_this_hole,
        .elapsed_ticks = game.stageClock().tick - start_tick,
    };
}

// ====================================================================
// TESTS
// ====================================================================

const testing = std.testing;

fn makeStaticGoalHole(tee_y: f32, target_pos: types.Vec2, par: u32) HoleSpec {
    var spec: HoleSpec = .{
        .hole_index = 1,
        .name = types.HoleName.fromSlice("Ref Clear Test"),
        .par = par,
        .tee_y = tee_y,
        .target_count = 1,
    };
    spec.targets[0] = .{
        .radius = 22.0,
        .motion = .{ .static = target_pos },
    };
    return spec;
}

test "ReferenceClear - validation rejects empty, non-finite, and out-of-range shots and quantize stays in bounds" {
    const empty_clear: ReferenceClear = .empty;
    try testing.expectError(error.EmptyClear, empty_clear.validate());

    try testing.expectError(error.NonFiniteShot, (ReferenceShot{ .angle_deg = std.math.nan(f32), .power = 0.5 }).validate());
    try testing.expectError(error.NonFiniteShot, (ReferenceShot{ .angle_deg = 0.0, .power = std.math.inf(f32) }).validate());
    try testing.expectError(error.AngleOutOfRange, (ReferenceShot{ .angle_deg = 85.0, .power = 0.5 }).validate());
    try testing.expectError(error.AngleOutOfRange, (ReferenceShot{ .angle_deg = -85.0, .power = 0.5 }).validate());
    try testing.expectError(error.PowerOutOfRange, (ReferenceShot{ .angle_deg = 0.0, .power = -0.01 }).validate());
    try testing.expectError(error.PowerOutOfRange, (ReferenceShot{ .angle_deg = 0.0, .power = 1.01 }).validate());

    // Quantizing extreme valid radians keeps angle_deg strictly within [AIM_MIN_ANGLE, AIM_MAX_ANGLE].
    const min_q = ReferenceShot.fromRadians(types.AIM_MIN_ANGLE, 0.0, 42).quantize();
    const max_q = ReferenceShot.fromRadians(types.AIM_MAX_ANGLE, 1.0, 99).quantize();
    try min_q.validate();
    try max_q.validate();

    // quantize(strip_release_ticks = true) removes release_tick and rounds to 0.01 deg / 0.001 power.
    const raw = try ReferenceClear.fromSlice(&.{
        .{ .angle_deg = -15.764, .power = 0.6426, .release_tick = 144 },
    });
    const stripped = raw.quantize(true);
    try testing.expectEqual(@as(usize, 1), stripped.count);
    try testing.expectApproxEqAbs(@as(f32, -15.76), stripped.slice()[0].angle_deg, 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 0.643), stripped.slice()[0].power, 1e-5);
    try testing.expectEqual(@as(?u32, null), stripped.slice()[0].release_tick);

    const kept = raw.quantize(false);
    try testing.expectEqual(@as(?u32, 144), kept.slice()[0].release_tick);
}

test "holeHasMotion detects moving entities across every obstacle type" {
    var spec = makeStaticGoalHole(360.0, .{ .x = 800.0, .y = 360.0 }, 2);
    try testing.expect(!holeHasMotion(&spec));

    // Zero-frequency patrol is stationary.
    spec.blocks[0] = .{
        .half_extents = .{ .x = 20.0, .y = 20.0 },
        .motion = .{ .patrol = .{
            .origin = .{ .x = 400.0, .y = 200.0 },
            .delta = .{ .x = 0.0, .y = 50.0 },
            .freq_hz = 0.0,
            .phase = 0.0,
        } },
    };
    spec.block_count = 1;
    try testing.expect(!holeHasMotion(&spec));

    // Active patrol triggers holeHasMotion.
    spec.blocks[0].motion.patrol.freq_hz = 0.25;
    try testing.expect(holeHasMotion(&spec));

    // Wormhole endpoint B orbiting triggers holeHasMotion.
    spec.block_count = 0;
    spec.wormhole_count = 1;
    spec.wormholes[0] = .{
        .pair_id = 0,
        .radius = 22.0,
        .motion_a = .{ .static = .{ .x = 300.0, .y = 300.0 } },
        .motion_b = .{ .orbit = .{
            .center = .{ .x = 600.0, .y = 300.0 },
            .radius = 40.0,
            .angular_vel = 1.0,
            .phase = 0.0,
        } },
    };
    try testing.expect(holeHasMotion(&spec));
}

test "playReferenceClear adapts across default, slow/fast ramp, and linear AimParams without changing clear data" {
    // Angled shot requiring significant rotation + power change.
    const hole = makeStaticGoalHole(520.0, .{ .x = 820.0, .y = 180.0 }, 2);
    const dy: f32 = 180.0 - 520.0;
    const dx: f32 = 820.0 - types.SNIPER_RAIL_X;
    const target_rad = std.math.atan2(dy, dx);
    const clear = try ReferenceClear.fromSlice(&.{
        ReferenceShot.fromRadians(target_rad, 0.82, null).quantize(),
    });

    const aim_configs = [_]types.AimParams{
        types.AimParams.defaults,
        .{ .min_speed = 0.15, .max_speed = 1.60, .ramp_duration = 0.85 }, // slower ramp
        .{ .min_speed = 0.25, .max_speed = 3.20, .ramp_duration = 0.25 }, // faster ramp
        .{ .min_speed = 0.20, .max_speed = 1.65, .ramp_duration = 0.0 }, // linear aiming
    };

    for (aim_configs) |cfg| {
        var game = try Game.init(testing.allocator, .{});
        defer game.deinit();
        game.setAimParams(cfg);
        try game.startPracticeSpec(hole);

        const report = try playReferenceClear(&game, &clear);
        try testing.expectEqual(types.RunPhase.hole_clear, report.phase);
        try testing.expectEqual(@as(u32, 1), report.strokes);

        // Verify the actual released shot landed within half a fine step and half a power step.
        const step_fine = cfg.clamped().stepDistance(0.0, types.FIXED_DT);
        const power_step = types.POWER_ADJUST_RATE * types.FIXED_DT;
        var found_shot = false;
        for (game.renderSnapshot().eventSlice()) |ev| {
            if (ev.payload == .shot_fired) {
                const sf = ev.payload.shot_fired;
                try testing.expect(@abs(sf.aim_angle - clear.slice()[0].angleRad()) <= step_fine * 0.5 + 1e-4);
                try testing.expect(@abs(sf.power - clear.slice()[0].power) <= power_step * 0.5 + 1e-4);
                found_shot = true;
            }
        }
        try testing.expect(found_shot);
    }
}

test "playReferenceClear handles multi-shot static holes waiting for prior projectile termination" {
    var hole = makeStaticGoalHole(360.0, .{ .x = 800.0, .y = 220.0 }, 3);
    hole.target_count = 2;
    hole.targets[1] = .{
        .radius = 24.0,
        .motion = .{ .static = .{ .x = 800.0, .y = 500.0 } },
    };

    const dx: f32 = 800.0 - types.SNIPER_RAIL_X;
    const clear = try ReferenceClear.fromSlice(&.{
        ReferenceShot.fromRadians(std.math.atan2(@as(f32, 220.0 - 360.0), dx), 0.72, null).quantize(),
        ReferenceShot.fromRadians(std.math.atan2(@as(f32, 500.0 - 360.0), dx), 0.72, null).quantize(),
    });

    var game = try Game.init(testing.allocator, .{});
    defer game.deinit();
    try game.startPracticeSpec(hole);

    const report = try playReferenceClear(&game, &clear);
    try testing.expectEqual(types.RunPhase.hole_clear, report.phase);
    try testing.expectEqual(@as(u32, 2), report.strokes);
}

test "playReferenceClear honors exact release_tick on moving holes and fails loudly on MissedReleaseWindow" {
    var hole = makeStaticGoalHole(360.0, .{ .x = 300.0, .y = 360.0 }, 2);
    // Moving target crosses y = 360 at t = 0.75s (tick 45).
    // At power = 0.55 (speed = 590 px/s), flight from muzzle x = 100 to x = 300 takes ~0.339s (~20 ticks),
    // so releasing at tick 25 hits the target cleanly!
    hole.targets[0].radius = 28.0;
    hole.targets[0].motion = .{ .patrol = .{
        .origin = .{ .x = 300.0, .y = 360.0 },
        .delta = .{ .x = 0.0, .y = 120.0 },
        .freq_hz = 0.5,
        .phase = -0.75 * std.math.pi,
    } };
    try testing.expect(holeHasMotion(&hole));

    // 1. Valid timed release hits the moving target at exact release_tick = 25.
    const timed_clear = try ReferenceClear.fromSlice(&.{
        .{ .angle_deg = 0.0, .power = types.DEFAULT_POWER, .release_tick = 25 },
    });
    var game = try Game.init(testing.allocator, .{});
    defer game.deinit();
    try game.startPracticeSpec(hole);
    const start_tick = game.stageClock().tick;

    const report = try playReferenceClear(&game, &timed_clear);
    try testing.expectEqual(types.RunPhase.hole_clear, report.phase);
    try testing.expectEqual(@as(u32, 1), report.strokes);

    var release_tick_seen: ?u64 = null;
    for (game.renderSnapshot().eventSlice()) |ev| {
        if (ev.payload == .shot_fired) release_tick_seen = ev.payload.shot_fired.tick - start_tick;
    }
    try testing.expectEqual(@as(?u64, 25), release_tick_seen);

    // 2. Unreachable release_tick (smaller than windup + steering) fails with error.MissedReleaseWindow.
    const impossible_clear = try ReferenceClear.fromSlice(&.{
        .{ .angle_deg = -35.0, .power = 0.9, .release_tick = 20 },
    });
    try game.startPracticeSpec(hole);
    try testing.expectError(error.MissedReleaseWindow, playReferenceClear(&game, &impossible_clear));
}
