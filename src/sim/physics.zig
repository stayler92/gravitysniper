//! Deterministic 2D gravity physics, swept segment-vs-circle & segment-vs-AABB collisions,
//! and trajectory simulation.
//!
//! Shared identically by live ECS projectile flight, real-time aiming previews, and
//! procedural reachability verification.
const std = @import("std");
const types = @import("types.zig");

const Vec2 = types.Vec2;
const MotionPath = types.MotionPath;
const ColliderShape = types.ColliderShape;
const StageSpec = types.StageSpec;
const Difficulty = types.Difficulty;
const ShotOutcome = types.ShotOutcome;

/// Parametric swept hit result along a segment `a -> b` (`t in [0, 1]`).
pub const HitFraction = struct {
    t: f32,
    point: Vec2,
};

/// Stack-packed gravitational attractor evaluated analytically from `stage_time`.
pub const GravityBody = struct {
    mass: f32,
    motion: MotionPath,
};

/// Stack-packed solid collider evaluated analytically from `stage_time`.
pub const ColliderBody = struct {
    entity_id: u32 = 0,
    shape: ColliderShape,
    motion: MotionPath,
    /// Classification hint for headless preview/procgen queries (ignored by live ECS collision events).
    preview_outcome: ShotOutcome = .hit_well,
};

pub const StepKind = enum(u8) {
    in_flight,
    hit_collider,
    out_of_bounds,
    expired,
};

pub const StepResult = struct {
    kind: StepKind = .in_flight,
    hit_collider_index: ?usize = null,
    hit_entity_id: u32 = 0,
    preview_outcome: ShotOutcome = .in_flight,
};

pub const FieldView = struct {
    gravity: []const GravityBody = &.{},
    colliders: []const ColliderBody = &.{},
    params: types.GravityParams = .{},
};

pub const ProjectileState = struct {
    pos: Vec2,
    vel: Vec2,
    flight_time: f32 = 0.0,
};

pub const ShotConfig = struct {
    max_duration: f32 = types.MAX_FLIGHT_SECONDS,
    record_points: bool = false,
};

pub const ShotSimResult = struct {
    outcome: ShotOutcome = .in_flight,
    hit_entity_id: ?u32 = null,
    flight_time: f32 = 0.0,
    final_pos: Vec2 = .{},
    points: [types.MAX_PREVIEW_POINTS]Vec2 = undefined,
    point_count: usize = 0,

    pub fn pointSlice(self: *const ShotSimResult) []const Vec2 {
        return self.points[0..self.point_count];
    }

    pub fn pushPoint(self: *ShotSimResult, p: Vec2) void {
        if (self.point_count < types.MAX_PREVIEW_POINTS) {
            self.points[self.point_count] = p;
            self.point_count += 1;
        }
    }
};

/// Packs a static `StageSpec` into stack-allocated `GravityBody` and `ColliderBody` slices
/// paired with `params` for headless procgen verification and unit tests.
pub fn packStageBodies(
    stage: *const StageSpec,
    params: types.GravityParams,
    gravity_buf: *[types.MAX_WELLS]GravityBody,
    collider_buf: *[types.MAX_COLLIDERS]ColliderBody,
) FieldView {
    var g_count: usize = 0;
    var c_count: usize = 0;

    for (stage.wellSlice(), 0..) |w, idx| {
        if (g_count < types.MAX_WELLS) {
            gravity_buf[g_count] = .{
                .mass = w.mass,
                .motion = w.motion,
            };
            g_count += 1;
        }
        if (c_count < types.MAX_COLLIDERS) {
            collider_buf[c_count] = .{
                .entity_id = @intCast(idx),
                .shape = .{ .circle = w.core_radius },
                .motion = w.motion,
                .preview_outcome = .hit_well,
            };
            c_count += 1;
        }
    }

    for (stage.blockSlice(), 0..) |b, idx| {
        if (c_count >= types.MAX_COLLIDERS) break;
        collider_buf[c_count] = .{
            .entity_id = @intCast(1000 + idx),
            .shape = .{ .rect = b.half_extents },
            .motion = b.motion,
            .preview_outcome = if (b.max_hp == 0) .hit_solid else if (b.max_hp <= 1) .block_destroyed else .hit_block,
        };
        c_count += 1;
    }

    for (stage.targetSlice(), 0..) |t, idx| {
        if (c_count >= types.MAX_COLLIDERS) break;
        collider_buf[c_count] = .{
            .entity_id = @intCast(2000 + idx),
            .shape = .{ .circle = t.radius },
            .motion = t.motion,
            .preview_outcome = .hit_target,
        };
        c_count += 1;
    }

    return .{
        .gravity = gravity_buf[0..g_count],
        .colliders = collider_buf[0..c_count],
        .params = params,
    };
}

/// Returns the world-space muzzle tip where projectiles spawn and previews start.
pub fn muzzlePosition(sniper_pos: Vec2, aim_angle: f32) Vec2 {
    return sniper_pos.add(Vec2.fromAngle(aim_angle, types.SNIPER_BARREL_LEN));
}

/// Computes gravitational acceleration exerted on `pos` by a single well at `well_pos`
/// using runtime `params`. Applies softening, minimum cutoff threshold, and maximum clamp.
pub fn computeWellAccel(pos: Vec2, well_pos: Vec2, mass: f32, params: types.GravityParams) Vec2 {
    const delta = well_pos.sub(pos);
    const r2 = delta.lenSq();
    if (r2 < 1e-8) return .{};

    const raw_mag = (params.gravity_g * params.effectiveMass(mass)) / (r2 + params.softeningSq());
    if (raw_mag < params.min_accel) {
        return .{};
    }

    const clamped_mag = @min(raw_mag, params.max_accel);
    const inv_r = 1.0 / @sqrt(r2);
    return .{
        .x = delta.x * inv_r * clamped_mag,
        .y = delta.y * inv_r * clamped_mag,
    };
}

/// Computes net additive gravitational acceleration from all active gravity bodies at `stage_time`.
pub fn computeTotalAccelAtTime(pos: Vec2, field: FieldView, stage_time: f32) Vec2 {
    var total: Vec2 = .{};
    for (field.gravity) |body| {
        const wpos = body.motion.positionAt(stage_time);
        const a = computeWellAccel(pos, wpos, body.mass, field.params);
        total.x += a.x;
        total.y += a.y;
    }
    return total;
}

/// Exact parametric swept segment-vs-circle intersection returning the earliest entry `t in [0, 1]`.
pub fn segmentCircleHitT(a: Vec2, b: Vec2, center: Vec2, radius: f32) ?HitFraction {
    const f = a.sub(center);
    const r2 = radius * radius;
    const qc = f.lenSq() - r2;
    if (qc <= 0.0) {
        return .{ .t = 0.0, .point = a };
    }

    const d = b.sub(a);
    const qa = d.lenSq();
    if (qa <= 1e-10) return null;

    const qb = f.dot(d);
    if (qb >= 0.0) return null;

    const disc = qb * qb - qa * qc;
    if (disc < 0.0) return null;

    const t = (-qb - @sqrt(disc)) / qa;
    if (t >= 0.0 and t <= 1.0) {
        return .{
            .t = t,
            .point = a.add(d.scale(t)),
        };
    }
    return null;
}

/// Kay-Kajiya slab intersection for a swept segment `a -> b` against an axis-aligned box
/// centered at `center` with `half_extents`, returning earliest `t in [0, 1]`.
pub fn segmentAabbHitT(a: Vec2, b: Vec2, center: Vec2, half_extents: Vec2) ?HitFraction {
    const min_x = center.x - half_extents.x;
    const max_x = center.x + half_extents.x;
    const min_y = center.y - half_extents.y;
    const max_y = center.y + half_extents.y;

    const d = b.sub(a);
    var t_min: f32 = 0.0;
    var t_max: f32 = 1.0;

    if (@abs(d.x) < 1e-8) {
        if (a.x < min_x or a.x > max_x) return null;
    } else {
        const inv_dx = 1.0 / d.x;
        const tx1 = (min_x - a.x) * inv_dx;
        const tx2 = (max_x - a.x) * inv_dx;
        t_min = @max(t_min, @min(tx1, tx2));
        t_max = @min(t_max, @max(tx1, tx2));
        if (t_min > t_max) return null;
    }

    if (@abs(d.y) < 1e-8) {
        if (a.y < min_y or a.y > max_y) return null;
    } else {
        const inv_dy = 1.0 / d.y;
        const ty1 = (min_y - a.y) * inv_dy;
        const ty2 = (max_y - a.y) * inv_dy;
        t_min = @max(t_min, @min(ty1, ty2));
        t_max = @min(t_max, @max(ty1, ty2));
        if (t_min > t_max) return null;
    }

    return .{
        .t = t_min,
        .point = a.add(d.scale(t_min)),
    };
}

pub fn segmentColliderHitT(a: Vec2, b: Vec2, center: Vec2, shape: ColliderShape) ?HitFraction {
    return switch (shape) {
        .circle => |r| segmentCircleHitT(a, b, center, r),
        .rect => |he| segmentAabbHitT(a, b, center, he),
    };
}

pub fn isOutOfBounds(p: Vec2) bool {
    return p.x < 0.0 or p.x > types.WORLD_WIDTH or p.y < 0.0 or p.y > types.WORLD_HEIGHT;
}

/// Advances a projectile by one fixed simulation tick (`dt`) using `PHYSICS_SUBSTEPS`
/// symplectic Euler substeps and earliest-`t` swept segment collisions against all active
/// circle and rectangle colliders.
pub fn stepProjectileTick(
    state: *ProjectileState,
    stage_time_start: f32,
    dt: f32,
    field: FieldView,
    max_flight_seconds: f32,
) StepResult {
    const substeps = types.PHYSICS_SUBSTEPS;
    const sub_dt = dt / @as(f32, @floatFromInt(substeps));

    var s: u32 = 0;
    while (s < substeps) : (s += 1) {
        const t_eval = stage_time_start + @as(f32, @floatFromInt(s + 1)) * sub_dt;
        const acc = computeTotalAccelAtTime(state.pos, field, t_eval);

        state.vel.x += acc.x * sub_dt;
        state.vel.y += acc.y * sub_dt;

        const next_pos: Vec2 = .{
            .x = state.pos.x + state.vel.x * sub_dt,
            .y = state.pos.y + state.vel.y * sub_dt,
        };

        // Evaluate all active colliders at `t_eval` and pick the earliest hit along the segment.
        var best_hit: ?HitFraction = null;
        var best_idx: usize = 0;
        for (field.colliders, 0..) |col, idx| {
            const cpos = col.motion.positionAt(t_eval);
            if (segmentColliderHitT(state.pos, next_pos, cpos, col.shape)) |hit| {
                if (best_hit == null or hit.t < best_hit.?.t) {
                    best_hit = hit;
                    best_idx = idx;
                }
            }
        }

        if (best_hit) |hit| {
            state.pos = hit.point;
            state.flight_time += sub_dt;
            return .{
                .kind = .hit_collider,
                .hit_collider_index = best_idx,
                .hit_entity_id = field.colliders[best_idx].entity_id,
                .preview_outcome = field.colliders[best_idx].preview_outcome,
            };
        }

        state.pos = next_pos;
        state.flight_time += sub_dt;

        if (isOutOfBounds(next_pos)) {
            return .{ .kind = .out_of_bounds, .preview_outcome = .out_of_bounds };
        }

        if (state.flight_time >= max_flight_seconds) {
            return .{ .kind = .expired, .preview_outcome = .expired };
        }
    }

    return .{ .kind = .in_flight, .preview_outcome = .in_flight };
}

/// Simulates a full or partial projectile shot using the exact same `stepProjectileTick`
/// integrator as live gameplay.
pub fn simulateShot(
    start_pos: Vec2,
    start_vel: Vec2,
    start_stage_time: f32,
    field: FieldView,
    cfg: ShotConfig,
) ShotSimResult {
    var result: ShotSimResult = .{
        .outcome = .in_flight,
        .hit_entity_id = null,
        .flight_time = 0.0,
        .final_pos = start_pos,
    };

    var state: ProjectileState = .{
        .pos = start_pos,
        .vel = start_vel,
        .flight_time = 0.0,
    };
    var sim_t = start_stage_time;
    const clamped_duration = @min(cfg.max_duration, types.MAX_FLIGHT_SECONDS);

    if (cfg.record_points) {
        result.pushPoint(state.pos);
    }

    // Record every 2 ticks (~30Hz polyline) so full 8.0s flight fits within 256 points.
    var tick_idx: u32 = 0;
    const max_ticks: u32 = @intFromFloat(@ceil(clamped_duration / types.FIXED_DT) + 1.0);

    while (tick_idx < max_ticks) : (tick_idx += 1) {
        const step = stepProjectileTick(
            &state,
            sim_t,
            types.FIXED_DT,
            field,
            clamped_duration,
        );
        sim_t += types.FIXED_DT;

        if (step.kind != .in_flight) {
            if (cfg.record_points) {
                result.pushPoint(state.pos);
            }
            result.outcome = step.preview_outcome;
            result.hit_entity_id = if (step.kind == .hit_collider) step.hit_entity_id else null;
            result.flight_time = state.flight_time;
            result.final_pos = state.pos;
            return result;
        }

        if (cfg.record_points and ((tick_idx + 1) % 2 == 0)) {
            result.pushPoint(state.pos);
        }
    }

    result.outcome = .expired;
    result.flight_time = state.flight_time;
    result.final_pos = state.pos;
    return result;
}

/// Builds the difficulty-scaled trajectory preview for the sniper's current aim & pre-set power.
pub fn buildPreview(
    difficulty: Difficulty,
    sniper_pos: Vec2,
    aim_angle: f32,
    power: f32,
    stage_time: f32,
    field: FieldView,
) ShotSimResult {
    const start_pos = muzzlePosition(sniper_pos, aim_angle);
    const speed = types.launchSpeedFromPower(power);
    const start_vel = Vec2.fromAngle(aim_angle, speed);

    return switch (difficulty) {
        .cadet => simulateShot(
            start_pos,
            start_vel,
            stage_time,
            field,
            .{ .max_duration = types.MAX_FLIGHT_SECONDS, .record_points = true },
        ),
        .sniper => simulateShot(
            start_pos,
            start_vel,
            stage_time,
            field,
            .{ .max_duration = types.SNIPER_PARTIAL_PREVIEW_SECONDS, .record_points = true },
        ),
        .master => blk: {
            var res: ShotSimResult = .{
                .outcome = .in_flight,
                .final_pos = start_pos,
            };
            const vector_len = 48.0 + std.math.clamp(power, 0.0, 1.0) * 120.0;
            const tip = start_pos.add(Vec2.fromAngle(aim_angle, vector_len));
            res.pushPoint(start_pos);
            res.pushPoint(tip);
            res.final_pos = tip;
            break :blk res;
        },
        .blind => .{
            .outcome = .in_flight,
            .final_pos = start_pos,
        },
    };
}

// ====================================================================
// TESTS
// ====================================================================

const testing = std.testing;

test "computeWellAccel - minimum cutoff and maximum clamp" {
    const far = computeWellAccel(.{ .x = 0.0, .y = 0.0 }, .{ .x = 1000.0, .y = 0.0 }, 100.0, .{});
    try testing.expectEqual(@as(f32, 0.0), far.x);
    try testing.expectEqual(@as(f32, 0.0), far.y);

    const close = computeWellAccel(.{ .x = 100.0, .y = 100.0 }, .{ .x = 100.0, .y = 110.0 }, 100_000.0, .{});
    try testing.expectApproxEqAbs(@as(f32, 0.0), close.x, 1e-4);
    try testing.expectApproxEqAbs(types.GRAVITY_MAX_ACCEL, close.y, 1e-3);
}

test "computeWellAccel - responds accurately to all varied GravityParams fields" {
    const pos: Vec2 = .{ .x = 200.0, .y = 300.0 };
    const well: Vec2 = .{ .x = 300.0, .y = 300.0 }; // dx = 100, r^2 = 10000
    const mass: f32 = 2000.0;

    const base = computeWellAccel(pos, well, mass, .{});
    try testing.expect(base.x > 0.0);

    // gravity_g scales acceleration linearly before clamp.
    const double_g = computeWellAccel(pos, well, mass, .{ .gravity_g = types.GRAVITY_G * 2.0 });
    try testing.expectApproxEqAbs(base.x * 2.0, double_g.x, 1e-3);

    // mass_scale scales acceleration linearly before clamp.
    const double_mass = computeWellAccel(pos, well, mass, .{ .mass_scale = 2.0 });
    try testing.expectApproxEqAbs(base.x * 2.0, double_mass.x, 1e-3);

    // Larger softening_radius weakens pull.
    const soft = computeWellAccel(pos, well, mass, .{ .softening_radius = 80.0 });
    try testing.expect(soft.x < base.x);

    // Higher min_accel drops weak distant contributions to zero.
    const far_zero = computeWellAccel(.{ .x = 0.0, .y = 0.0 }, .{ .x = 600.0, .y = 0.0 }, 1000.0, .{ .min_accel = 20.0 });
    const far_nonzero = computeWellAccel(.{ .x = 0.0, .y = 0.0 }, .{ .x = 600.0, .y = 0.0 }, 1000.0, .{ .min_accel = 0.0 });
    try testing.expectEqual(@as(f32, 0.0), far_zero.x);
    try testing.expect(far_nonzero.x > 0.0);

    // Custom max_accel clamps near-core pull.
    const capped = computeWellAccel(.{ .x = 100.0, .y = 100.0 }, .{ .x = 100.0, .y = 110.0 }, 100_000.0, .{ .max_accel = 900.0 });
    try testing.expectApproxEqAbs(@as(f32, 900.0), capped.y, 1e-3);
}

test "segmentAabbHitT - swept box entry, miss, and starting inside" {
    const center: Vec2 = .{ .x = 500.0, .y = 360.0 };
    const half: Vec2 = .{ .x = 10.0, .y = 30.0 }; // x in [490, 510], y in [330, 390]

    // Fast horizontal segment spanning completely across a thin block -> hits left face at x = 490.
    const hit = segmentAabbHitT(.{ .x = 400.0, .y = 360.0 }, .{ .x = 600.0, .y = 360.0 }, center, half).?;
    try testing.expectApproxEqAbs(@as(f32, 0.45), hit.t, 1e-4);
    try testing.expectApproxEqAbs(@as(f32, 490.0), hit.point.x, 1e-3);
    try testing.expectApproxEqAbs(@as(f32, 360.0), hit.point.y, 1e-3);

    // Parallel segment missing above the box -> null.
    try testing.expect(segmentAabbHitT(.{ .x = 400.0, .y = 310.0 }, .{ .x = 600.0, .y = 310.0 }, center, half) == null);

    // Segment stopping short of the box -> null.
    try testing.expect(segmentAabbHitT(.{ .x = 400.0, .y = 360.0 }, .{ .x = 480.0, .y = 360.0 }, center, half) == null);

    // Segment starting inside the box -> t = 0 at start point.
    const inside = segmentAabbHitT(.{ .x = 500.0, .y = 360.0 }, .{ .x = 600.0, .y = 360.0 }, center, half).?;
    try testing.expectApproxEqAbs(@as(f32, 0.0), inside.t, 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 500.0), inside.point.x, 1e-5);
}

test "stepProjectileTick - front block occludes target behind it within the same substep" {
    // Place target FIRST in the collider array and thin shield block SECOND, right in front of target.
    // Earliest-t resolution must still resolve against the closer front block!
    const colliders = [_]ColliderBody{
        .{
            .entity_id = 99,
            .shape = .{ .circle = 24.0 },
            .motion = .{ .static = .{ .x = 530.0, .y = 360.0 } },
            .preview_outcome = .hit_target,
        },
        .{
            .entity_id = 42,
            .shape = .{ .rect = .{ .x = 4.0, .y = 40.0 } },
            .motion = .{ .static = .{ .x = 496.0, .y = 360.0 } },
            .preview_outcome = .hit_block,
        },
    };

    // High-speed shot jumping from x=480 to x=560 in a single substep (spans both block and target).
    var state: ProjectileState = .{
        .pos = .{ .x = 480.0, .y = 360.0 },
        .vel = .{ .x = 19200.0, .y = 0.0 }, // 19200 * (1/240) = 80 units/substep
    };
    const step = stepProjectileTick(&state, 0.0, types.FIXED_DT, .{ .colliders = &colliders }, types.MAX_FLIGHT_SECONDS);
    try testing.expectEqual(StepKind.hit_collider, step.kind);
    try testing.expectEqual(@as(u32, 42), step.hit_entity_id);
    try testing.expectEqual(ShotOutcome.hit_block, step.preview_outcome);
    try testing.expectApproxEqAbs(@as(f32, 492.0), state.pos.x, 1e-3);
}

test "stepProjectileTick - moving patrolling block collision at analytical substep time" {
    // Block starts at y=280 at t=0 and patrols down through y=360.
    const moving_block = ColliderBody{
        .entity_id = 7,
        .shape = .{ .rect = .{ .x = 14.0, .y = 26.0 } },
        .motion = .{
            .patrol = .{
                .origin = .{ .x = 550.0, .y = 360.0 },
                .delta = .{ .x = 0.0, .y = 80.0 },
                .freq_hz = 0.25,
                .phase = -std.math.pi * 0.5, // y(0) = 280, y(1.0) = 360!
            },
        },
        .preview_outcome = .hit_block,
    };

    // Shot starts at x=100, speed=450 -> arrives at x=550 around t=1.0s when block crosses y=360!
    const res = simulateShot(
        .{ .x = 100.0, .y = 360.0 },
        .{ .x = 450.0, .y = 0.0 },
        0.0,
        .{ .colliders = &.{moving_block} },
        .{},
    );
    try testing.expectEqual(ShotOutcome.hit_block, res.outcome);
    try testing.expectEqual(@as(?u32, 7), res.hit_entity_id);
    try testing.expect(res.flight_time > 0.85 and res.flight_time < 1.15);
}

test "stepProjectileTick - curves toward well, absorbs at core, exits OOB, and expires" {
    const g_bodies = [_]GravityBody{
        .{ .mass = 2600.0, .motion = .{ .static = .{ .x = 500.0, .y = 260.0 } } },
    };
    const well_col = [_]ColliderBody{
        .{
            .entity_id = 1,
            .shape = .{ .circle = 24.0 },
            .motion = .{ .static = .{ .x = 500.0, .y = 260.0 } },
            .preview_outcome = .hit_well,
        },
    };
    const well_field: FieldView = .{ .gravity = &g_bodies, .colliders = &well_col };

    var state: ProjectileState = .{
        .pos = .{ .x = 200.0, .y = 400.0 },
        .vel = .{ .x = 500.0, .y = 0.0 },
    };
    const o1 = stepProjectileTick(&state, 0.0, types.FIXED_DT, well_field, types.MAX_FLIGHT_SECONDS);
    try testing.expectEqual(StepKind.in_flight, o1.kind);
    try testing.expect(state.vel.y < 0.0);

    const core_res = simulateShot(.{ .x = 300.0, .y = 260.0 }, .{ .x = 600.0, .y = 0.0 }, 0.0, well_field, .{});
    try testing.expectEqual(ShotOutcome.hit_well, core_res.outcome);

    const oob_res = simulateShot(.{ .x = 100.0, .y = 30.0 }, .{ .x = 0.0, .y = -500.0 }, 0.0, .{}, .{});
    try testing.expectEqual(ShotOutcome.out_of_bounds, oob_res.outcome);
    try testing.expect(oob_res.final_pos.y < 0.0);

    const exp_res = simulateShot(.{ .x = 100.0, .y = 100.0 }, .{ .x = 0.0, .y = 0.0 }, 0.0, .{}, .{ .max_duration = 0.5 });
    try testing.expectEqual(ShotOutcome.expired, exp_res.outcome);
}

test "buildPreview - Cadet preview matches live stepped projectile bit-for-bit with moving wells and blocks" {
    const well_m1: MotionPath = .{ .patrol = .{
        .origin = .{ .x = 520.0, .y = 320.0 },
        .delta = .{ .x = 0.0, .y = 90.0 },
        .freq_hz = 0.35,
        .phase = 0.7,
    } };
    const well_m2: MotionPath = .{ .orbit = .{
        .center = .{ .x = 780.0, .y = 420.0 },
        .radius = 55.0,
        .angular_vel = 1.1,
        .phase = 1.4,
    } };
    const block_m: MotionPath = .{ .patrol = .{
        .origin = .{ .x = 990.0, .y = 360.0 },
        .delta = .{ .x = 0.0, .y = 75.0 },
        .freq_hz = 0.30,
        .phase = 0.4,
    } };
    const target_m: MotionPath = .{ .static = .{ .x = 1080.0, .y = 360.0 } };

    const g_bodies = [_]GravityBody{
        .{ .mass = 2400.0, .motion = well_m1 },
        .{ .mass = 1800.0, .motion = well_m2 },
    };
    const colliders = [_]ColliderBody{
        .{ .entity_id = 1, .shape = .{ .circle = 22.0 }, .motion = well_m1, .preview_outcome = .hit_well },
        .{ .entity_id = 2, .shape = .{ .circle = 18.0 }, .motion = well_m2, .preview_outcome = .hit_well },
        .{ .entity_id = 3, .shape = .{ .rect = .{ .x = 14.0, .y = 34.0 } }, .motion = block_m, .preview_outcome = .hit_block },
        .{ .entity_id = 4, .shape = .{ .circle = 24.0 }, .motion = target_m, .preview_outcome = .hit_target },
    };

    const sniper_pos = Vec2{ .x = types.SNIPER_RAIL_X, .y = 360.0 };
    const aim_angle: f32 = -0.18;
    const power: f32 = 0.65;
    const start_t: f32 = 1.25;

    const default_field: FieldView = .{
        .gravity = &g_bodies,
        .colliders = &colliders,
        .params = types.GravityParams.defaults,
    };
    const preview = buildPreview(.cadet, sniper_pos, aim_angle, power, start_t, default_field);
    try testing.expect(preview.point_count >= 3);

    var state: ProjectileState = .{
        .pos = muzzlePosition(sniper_pos, aim_angle),
        .vel = Vec2.fromAngle(aim_angle, types.launchSpeedFromPower(power)),
    };
    var sim_t = start_t;
    var sample_idx: usize = 0;

    try testing.expectEqual(preview.points[sample_idx].x, state.pos.x);
    try testing.expectEqual(preview.points[sample_idx].y, state.pos.y);
    sample_idx += 1;

    var tick: u32 = 0;
    while (tick < 600) : (tick += 1) {
        const step = stepProjectileTick(&state, sim_t, types.FIXED_DT, default_field, types.MAX_FLIGHT_SECONDS);
        sim_t += types.FIXED_DT;

        if (step.kind != .in_flight) {
            try testing.expectEqual(preview.outcome, step.preview_outcome);
            try testing.expectEqual(preview.final_pos.x, state.pos.x);
            try testing.expectEqual(preview.final_pos.y, state.pos.y);
            break;
        }
        if ((tick + 1) % 2 == 0 and sample_idx < preview.point_count) {
            try testing.expectEqual(preview.points[sample_idx].x, state.pos.x);
            try testing.expectEqual(preview.points[sample_idx].y, state.pos.y);
            sample_idx += 1;
        }
    }

    // Verify bit-for-bit parity under non-default GravityParams AND measurable divergence from default.
    const custom_params: types.GravityParams = .{
        .gravity_g = 4800.0,
        .softening_radius = 14.0,
        .min_accel = 2.0,
        .max_accel = 8200.0,
        .mass_scale = 1.4,
    };
    const custom_field: FieldView = .{
        .gravity = &g_bodies,
        .colliders = &colliders,
        .params = custom_params,
    };
    const custom_preview = buildPreview(.cadet, sniper_pos, aim_angle, power, start_t, custom_field);
    try testing.expect(custom_preview.point_count >= 3);
    try testing.expect(custom_preview.final_pos.dist(preview.final_pos) > 5.0);

    var custom_state: ProjectileState = .{
        .pos = muzzlePosition(sniper_pos, aim_angle),
        .vel = Vec2.fromAngle(aim_angle, types.launchSpeedFromPower(power)),
    };
    sim_t = start_t;
    sample_idx = 0;
    try testing.expectEqual(custom_preview.points[sample_idx].x, custom_state.pos.x);
    try testing.expectEqual(custom_preview.points[sample_idx].y, custom_state.pos.y);
    sample_idx += 1;

    tick = 0;
    while (tick < 600) : (tick += 1) {
        const step = stepProjectileTick(&custom_state, sim_t, types.FIXED_DT, custom_field, types.MAX_FLIGHT_SECONDS);
        sim_t += types.FIXED_DT;

        if (step.kind != .in_flight) {
            try testing.expectEqual(custom_preview.outcome, step.preview_outcome);
            try testing.expectEqual(custom_preview.final_pos.x, custom_state.pos.x);
            try testing.expectEqual(custom_preview.final_pos.y, custom_state.pos.y);
            break;
        }
        if ((tick + 1) % 2 == 0 and sample_idx < custom_preview.point_count) {
            try testing.expectEqual(custom_preview.points[sample_idx].x, custom_state.pos.x);
            try testing.expectEqual(custom_preview.points[sample_idx].y, custom_state.pos.y);
            sample_idx += 1;
        }
    }

    const sniper_prev = buildPreview(.sniper, sniper_pos, aim_angle, power, start_t, default_field);
    const master_prev = buildPreview(.master, sniper_pos, aim_angle, power, start_t, default_field);
    const blind_prev = buildPreview(.blind, sniper_pos, aim_angle, power, start_t, default_field);

    try testing.expect(sniper_prev.point_count > 2);
    try testing.expect(sniper_prev.flight_time <= types.SNIPER_PARTIAL_PREVIEW_SECONDS + 0.05);
    try testing.expectEqual(@as(usize, 2), master_prev.point_count);
    try testing.expectEqual(@as(usize, 0), blind_prev.point_count);
}
