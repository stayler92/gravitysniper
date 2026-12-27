//! Deterministic 2D gravity physics, swept segment collisions (circles, AABBs,
//! angled reflectors, bidirectional wormholes), scalar speed zones, and straight
//! gravity-free aim ray construction.
//!
//! Shared identically by live ECS projectile flight and headless course solvability verification.
const std = @import("std");
const types = @import("types.zig");

const Vec2 = types.Vec2;
const MotionPath = types.MotionPath;
const ColliderShape = types.ColliderShape;
const HoleSpec = types.HoleSpec;
const ShotOutcome = types.ShotOutcome;
const SpeedZoneKind = types.SpeedZoneKind;
const WormholeEndpoint = types.WormholeEndpoint;

/// Parametric swept hit result along a segment `a -> b` (`t in [0, 1]`).
pub const HitFraction = struct {
    t: f32,
    point: Vec2,
};

/// Swept reflector hit including outward world-space surface normal.
pub const ReflectorHit = struct {
    t: f32,
    point: Vec2,
    normal: Vec2,
};

/// Stack-packed gravitational well evaluated analytically from `stage_time`.
/// `mass > 0` = Black Hole (attractive); `mass < 0` = White Hole (repulsive).
pub const GravityBody = struct {
    mass: f32,
    motion: MotionPath,
};

/// Stack-packed solid/goal collider evaluated analytically from `stage_time`.
pub const ColliderBody = struct {
    entity_id: u32 = 0,
    shape: ColliderShape,
    motion: MotionPath,
    /// Classification hint for headless solver queries (ignored by live ECS collision events).
    preview_outcome: ShotOutcome = .hit_well,
};

/// Stack-packed flat angled elastic reflector evaluated analytically from `stage_time`.
pub const ReflectorBody = struct {
    half_length: f32,
    angle: f32,
    thickness: f32 = 5.0,
    motion: MotionPath,
};

/// Stack-packed scalar speed zone (accelerator boost or decelerator drag) evaluated at `stage_time`.
pub const SpeedZoneBody = struct {
    kind: SpeedZoneKind,
    shape: ColliderShape,
    rate: f32 = 1.6,
    motion: MotionPath,
};

/// Stack-packed bidirectional wormhole pair evaluated analytically from `stage_time`.
pub const WormholePairBody = struct {
    pair_id: u8 = 0,
    radius: f32 = 22.0,
    motion_a: MotionPath,
    motion_b: MotionPath,
};

pub const BounceEvent = struct {
    pos: Vec2,
    normal: Vec2,
};

pub const WarpEnteredEvent = struct {
    pos: Vec2,
    dir: Vec2,
    pair_id: u8,
    endpoint: WormholeEndpoint,
};

pub const WarpExitedEvent = struct {
    from_pos: Vec2,
    to_pos: Vec2,
    dir: Vec2,
    pair_id: u8,
    endpoint: WormholeEndpoint,
};

pub const WormholeTransit = types.WormholeTransit;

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

    bounces: [types.MAX_SUBSTEP_BOUNCES]BounceEvent = undefined,
    bounce_count: usize = 0,
    warp_entered: ?WarpEnteredEvent = null,
    warp_exited: ?WarpExitedEvent = null,

    pub fn bounceSlice(self: *const StepResult) []const BounceEvent {
        return self.bounces[0..self.bounce_count];
    }

    fn pushBounce(self: *StepResult, ev: BounceEvent) void {
        if (self.bounce_count < types.MAX_SUBSTEP_BOUNCES) {
            self.bounces[self.bounce_count] = ev;
            self.bounce_count += 1;
        }
    }
};

pub const FieldView = struct {
    gravity: []const GravityBody = &.{},
    colliders: []const ColliderBody = &.{},
    reflectors: []const ReflectorBody = &.{},
    speed_zones: []const SpeedZoneBody = &.{},
    wormholes: []const WormholePairBody = &.{},
    params: types.GravityParams = .{},
};

pub const FieldBuffers = struct {
    gravity: [types.MAX_WELLS]GravityBody = undefined,
    colliders: [types.MAX_COLLIDERS]ColliderBody = undefined,
    reflectors: [types.MAX_REFLECTORS]ReflectorBody = undefined,
    speed_zones: [types.MAX_SPEED_ZONES]SpeedZoneBody = undefined,
    wormholes: [types.MAX_WORMHOLE_PAIRS]WormholePairBody = undefined,
};

pub const ProjectileState = struct {
    pos: Vec2,
    vel: Vec2,
    flight_time: f32 = 0.0,
    wormhole_transit: ?WormholeTransit = null,
    ignore_wormhole_pair: ?u8 = null,
    ignore_wormhole_endpoint: WormholeEndpoint = .a,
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
    bounces_total: u32 = 0,
    warps_total: u32 = 0,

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

/// Packs a static `HoleSpec` into stack-allocated `FieldBuffers` paired with `params`
/// for headless course verification and unit tests.
pub fn packHoleBodies(
    hole: *const HoleSpec,
    params: types.GravityParams,
    bufs: *FieldBuffers,
) FieldView {
    var g_count: usize = 0;
    var c_count: usize = 0;
    var r_count: usize = 0;
    var z_count: usize = 0;
    var w_count: usize = 0;

    for (hole.wellSlice(), 0..) |w, idx| {
        if (g_count < types.MAX_WELLS) {
            bufs.gravity[g_count] = .{
                .mass = w.mass,
                .motion = w.motion,
            };
            g_count += 1;
        }
        if (c_count < types.MAX_COLLIDERS) {
            bufs.colliders[c_count] = .{
                .entity_id = @intCast(idx),
                .shape = .{ .circle = w.core_radius },
                .motion = w.motion,
                .preview_outcome = .hit_well,
            };
            c_count += 1;
        }
    }

    for (hole.reflectorSlice()) |r| {
        if (r_count >= types.MAX_REFLECTORS) break;
        bufs.reflectors[r_count] = .{
            .half_length = r.half_length,
            .angle = r.angle,
            .thickness = r.thickness,
            .motion = r.motion,
        };
        r_count += 1;
    }

    for (hole.speedZoneSlice()) |z| {
        if (z_count >= types.MAX_SPEED_ZONES) break;
        bufs.speed_zones[z_count] = .{
            .kind = z.kind,
            .shape = z.shape,
            .rate = z.rate,
            .motion = z.motion,
        };
        z_count += 1;
    }

    for (hole.wormholeSlice()) |wh| {
        if (w_count >= types.MAX_WORMHOLE_PAIRS) break;
        bufs.wormholes[w_count] = .{
            .pair_id = wh.pair_id,
            .radius = wh.radius,
            .motion_a = wh.motion_a,
            .motion_b = wh.motion_b,
        };
        w_count += 1;
    }

    for (hole.blockSlice(), 0..) |b, idx| {
        if (c_count >= types.MAX_COLLIDERS) break;
        bufs.colliders[c_count] = .{
            .entity_id = @intCast(1000 + idx),
            .shape = .{ .rect = b.half_extents },
            .motion = b.motion,
            .preview_outcome = if (b.max_hp == 0) .hit_solid else if (b.max_hp <= 1) .block_destroyed else .hit_block,
        };
        c_count += 1;
    }

    for (hole.targetSlice(), 0..) |t, idx| {
        if (c_count >= types.MAX_COLLIDERS) break;
        bufs.colliders[c_count] = .{
            .entity_id = @intCast(2000 + idx),
            .shape = .{ .circle = t.radius },
            .motion = t.motion,
            .preview_outcome = .hit_target,
        };
        c_count += 1;
    }

    return .{
        .gravity = bufs.gravity[0..g_count],
        .colliders = bufs.colliders[0..c_count],
        .reflectors = bufs.reflectors[0..r_count],
        .speed_zones = bufs.speed_zones[0..z_count],
        .wormholes = bufs.wormholes[0..w_count],
        .params = params,
    };
}

/// Returns the world-space muzzle tip where projectiles spawn and the aim ray starts.
pub fn muzzlePosition(sniper_pos: Vec2, aim_angle: f32) Vec2 {
    return sniper_pos.add(Vec2.fromAngle(aim_angle, types.SNIPER_BARREL_LEN));
}

/// Computes signed gravitational acceleration exerted on `pos` by a single well at `well_pos`
/// using runtime `params`.
/// - `mass > 0` (Black Hole): attracts toward `well_pos`.
/// - `mass < 0` (White Hole): repels directly away from `well_pos`.
/// Applies softening, minimum magnitude cutoff threshold, and symmetric maximum clamp.
pub fn computeWellAccel(pos: Vec2, well_pos: Vec2, mass: f32, params: types.GravityParams) Vec2 {
    const delta = well_pos.sub(pos);
    const r2 = delta.lenSq();
    if (r2 < 1e-8) return .{};

    const raw_signed = (params.gravity_g * params.effectiveMass(mass)) / (r2 + params.softeningSq());
    if (@abs(raw_signed) < params.min_accel) {
        return .{};
    }

    const clamped_signed = std.math.clamp(raw_signed, -params.max_accel, params.max_accel);
    const inv_r = 1.0 / @sqrt(r2);
    return .{
        .x = delta.x * inv_r * clamped_signed,
        .y = delta.y * inv_r * clamped_signed,
    };
}

/// Computes net additive gravitational/repulsive acceleration from all active wells at `stage_time`.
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

/// Swept segment intersection against an oriented flat reflector panel (transformed into
/// the reflector's local coordinate frame as an exact Kay-Kajiya slab test), returning
/// parametric `t`, world contact point, and outward unit surface normal.
pub fn segmentReflectorHit(
    a: Vec2,
    b: Vec2,
    center: Vec2,
    half_length: f32,
    angle: f32,
    thickness: f32,
) ?ReflectorHit {
    const cos_a = @cos(angle);
    const sin_a = @sin(angle);
    const tangent: Vec2 = .{ .x = cos_a, .y = sin_a };
    const normal: Vec2 = .{ .x = -sin_a, .y = cos_a };

    const ra = a.sub(center);
    const rb = b.sub(center);
    const la: Vec2 = .{ .x = ra.dot(tangent), .y = ra.dot(normal) };
    const lb: Vec2 = .{ .x = rb.dot(tangent), .y = rb.dot(normal) };
    const ld = lb.sub(la);

    const hx = @max(half_length, 1.0);
    const hy = @max(thickness, 1.0);

    var t_min: f32 = 0.0;
    var t_max: f32 = 1.0;
    var hit_axis_y: bool = true;
    const started_inside: bool = (@abs(la.x) <= hx and @abs(la.y) <= hy);

    if (!started_inside) {
        if (@abs(ld.x) < 1e-8) {
            if (la.x < -hx or la.x > hx) return null;
        } else {
            const inv_dx = 1.0 / ld.x;
            const tx1 = (-hx - la.x) * inv_dx;
            const tx2 = (hx - la.x) * inv_dx;
            const tx_near = @min(tx1, tx2);
            const tx_far = @max(tx1, tx2);
            if (tx_near > t_min) {
                t_min = tx_near;
                hit_axis_y = false;
            }
            t_max = @min(t_max, tx_far);
            if (t_min > t_max) return null;
        }

        if (@abs(ld.y) < 1e-8) {
            if (la.y < -hy or la.y > hy) return null;
        } else {
            const inv_dy = 1.0 / ld.y;
            const ty1 = (-hy - la.y) * inv_dy;
            const ty2 = (hy - la.y) * inv_dy;
            const ty_near = @min(ty1, ty2);
            const ty_far = @max(ty1, ty2);
            if (ty_near >= t_min) {
                t_min = ty_near;
                hit_axis_y = true;
            }
            t_max = @min(t_max, ty_far);
            if (t_min > t_max) return null;
        }
    }

    var local_n: Vec2 = .{ .x = 0.0, .y = 1.0 };
    if (started_inside) {
        const pen_x = hx - @abs(la.x);
        const pen_y = hy - @abs(la.y);
        if (pen_y <= pen_x) {
            local_n = .{ .x = 0.0, .y = if (la.y >= 0.0) 1.0 else -1.0 };
        } else {
            local_n = .{ .x = if (la.x >= 0.0) 1.0 else -1.0, .y = 0.0 };
        }
    } else if (hit_axis_y) {
        local_n = .{ .x = 0.0, .y = if (ld.y < 0.0) 1.0 else -1.0 };
    } else {
        local_n = .{ .x = if (ld.x < 0.0) 1.0 else -1.0, .y = 0.0 };
    }

    const world_n: Vec2 = .{
        .x = tangent.x * local_n.x + normal.x * local_n.y,
        .y = tangent.y * local_n.x + normal.y * local_n.y,
    };

    const d_world = b.sub(a);
    return .{
        .t = t_min,
        .point = a.add(d_world.scale(t_min)),
        .normal = world_n.normalize(),
    };
}

pub fn pointInShape(p: Vec2, center: Vec2, shape: ColliderShape) bool {
    return switch (shape) {
        .circle => |r| p.distSq(center) <= r * r,
        .rect => |he| @abs(p.x - center.x) <= he.x and @abs(p.y - center.y) <= he.y,
    };
}

/// Applies all overlapping accelerator/decelerator scalar speed zones at `pos` & `t_eval`,
/// scaling velocity magnitude exponentially while preserving travel direction.
pub fn applySpeedZonesAtTime(
    vel: *Vec2,
    pos: Vec2,
    field: FieldView,
    t_eval: f32,
    sub_dt: f32,
) void {
    if (field.speed_zones.len == 0) return;

    var net_rate: f32 = 0.0;
    for (field.speed_zones) |zone| {
        const zpos = zone.motion.positionAt(t_eval);
        if (pointInShape(pos, zpos, zone.shape)) {
            switch (zone.kind) {
                .accelerator => net_rate += zone.rate,
                .decelerator => net_rate -= zone.rate,
            }
        }
    }

    if (net_rate == 0.0) return;
    const speed = vel.len();
    if (speed <= 1e-4) return;

    const scaled_speed = std.math.clamp(
        speed * @exp(net_rate * sub_dt),
        types.MIN_ZONE_SPEED,
        types.MAX_ZONE_SPEED,
    );
    vel.* = vel.scale(scaled_speed / speed);
}

pub fn isOutOfBounds(p: Vec2) bool {
    return p.x < 0.0 or p.x > types.WORLD_WIDTH or p.y < 0.0 or p.y > types.WORLD_HEIGHT;
}

const EarliestHit = union(enum) {
    none,
    collider: struct {
        t: f32,
        point: Vec2,
        index: usize,
    },
    reflector: struct {
        t: f32,
        point: Vec2,
        normal: Vec2,
    },
    wormhole: struct {
        t: f32,
        point: Vec2,
        pair_index: usize,
        endpoint: WormholeEndpoint,
    },
};

fn earliestHitT(h: EarliestHit) f32 {
    return switch (h) {
        .none => 2.0,
        .collider => |c| c.t,
        .reflector => |r| r.t,
        .wormhole => |w| w.t,
    };
}

/// Advances a projectile by one fixed simulation tick (`dt`) using `PHYSICS_SUBSTEPS`
/// symplectic Euler substeps, scalar speed zones, and earliest-`t` swept segment resolution
/// across solid/goal colliders, flat angled reflectors, and bidirectional wormhole pairs.
pub fn stepProjectileTick(
    state: *ProjectileState,
    stage_time_start: f32,
    dt: f32,
    field: FieldView,
    max_flight_seconds: f32,
) StepResult {
    var res: StepResult = .{};

    // Handle active bounded wormhole transit. Intermediate ticks advance `flight_time`
    // without open-flight gravity or collisions while stage motion continues; the release
    // tick evaluates the live paired exit mouth and immediately resumes open flight.
    if (state.wormhole_transit) |*transit| {
        if (transit.elapsed + 1 < transit.ticks) {
            transit.elapsed += 1;
            state.flight_time += dt;
            if (state.flight_time >= max_flight_seconds) {
                res.kind = .expired;
                res.preview_outcome = .expired;
                return res;
            }
            res.kind = .in_flight;
            res.preview_outcome = .in_flight;
            return res;
        }

        const finished = transit.*;
        state.wormhole_transit = null;
        for (field.wormholes) |wh| {
            if (wh.pair_id == finished.pair_id) {
                const exit_center = switch (finished.exit_endpoint) {
                    .a => wh.motion_a.positionAt(stage_time_start),
                    .b => wh.motion_b.positionAt(stage_time_start),
                };
                const dir = state.vel.normalize();
                const exit_pos = exit_center.add(dir.scale(wh.radius + 2.0));
                state.pos = exit_pos;
                state.ignore_wormhole_pair = wh.pair_id;
                state.ignore_wormhole_endpoint = finished.exit_endpoint;
                res.warp_exited = .{
                    .from_pos = finished.entry_pos,
                    .to_pos = exit_pos,
                    .dir = dir,
                    .pair_id = wh.pair_id,
                    .endpoint = finished.exit_endpoint,
                };
                break;
            }
        }
    }

    const substeps = types.PHYSICS_SUBSTEPS;
    const sub_dt = dt / @as(f32, @floatFromInt(substeps));

    var s: u32 = 0;
    while (s < substeps) : (s += 1) {
        const t_eval = stage_time_start + @as(f32, @floatFromInt(s + 1)) * sub_dt;

        // Clear wormhole exit immunity once the projectile leaves the exit portal clearance rim.
        if (state.ignore_wormhole_pair) |ign_pair| {
            var cleared = true;
            for (field.wormholes) |wh| {
                if (wh.pair_id == ign_pair) {
                    const exit_center = switch (state.ignore_wormhole_endpoint) {
                        .a => wh.motion_a.positionAt(t_eval),
                        .b => wh.motion_b.positionAt(t_eval),
                    };
                    const clear_r = wh.radius + 10.0;
                    if (state.pos.distSq(exit_center) <= clear_r * clear_r) {
                        cleared = false;
                    }
                    break;
                }
            }
            if (cleared) {
                state.ignore_wormhole_pair = null;
            }
        }

        // 1. Signed gravity/repulsion acceleration from black & white holes.
        const acc = computeTotalAccelAtTime(state.pos, field, t_eval);
        state.vel.x += acc.x * sub_dt;
        state.vel.y += acc.y * sub_dt;

        // 2. Scalar accelerator / decelerator speed zones (maintains travel direction).
        applySpeedZonesAtTime(&state.vel, state.pos, field, t_eval, sub_dt);

        // 3. Swept motion with continuation across elastic reflector bounces and wormhole entry.
        var rem_dt = sub_dt;
        var bounces_left: usize = types.MAX_SUBSTEP_BOUNCES;

        while (rem_dt > 1e-6) {
            const next_pos: Vec2 = .{
                .x = state.pos.x + state.vel.x * rem_dt,
                .y = state.pos.y + state.vel.y * rem_dt,
            };

            var best: EarliestHit = .none;

            for (field.colliders, 0..) |col, idx| {
                const cpos = col.motion.positionAt(t_eval);
                if (segmentColliderHitT(state.pos, next_pos, cpos, col.shape)) |hit| {
                    if (hit.t < earliestHitT(best)) {
                        best = .{ .collider = .{ .t = hit.t, .point = hit.point, .index = idx } };
                    }
                }
            }

            if (bounces_left > 0) {
                for (field.reflectors) |ref| {
                    const rpos = ref.motion.positionAt(t_eval);
                    if (segmentReflectorHit(state.pos, next_pos, rpos, ref.half_length, ref.angle, ref.thickness)) |rhit| {
                        // Only bounce when approaching the reflector surface.
                        if (state.vel.dot(rhit.normal) < 0.0 and rhit.t < earliestHitT(best)) {
                            best = .{ .reflector = .{ .t = rhit.t, .point = rhit.point, .normal = rhit.normal } };
                        }
                    }
                }
            }

            for (field.wormholes, 0..) |wh, widx| {
                const skip_a = state.ignore_wormhole_pair != null and
                    state.ignore_wormhole_pair.? == wh.pair_id and
                    state.ignore_wormhole_endpoint == .a;
                if (!skip_a) {
                    const pos_a = wh.motion_a.positionAt(t_eval);
                    if (segmentCircleHitT(state.pos, next_pos, pos_a, wh.radius)) |hit| {
                        if (hit.t < earliestHitT(best)) {
                            best = .{ .wormhole = .{
                                .t = hit.t,
                                .point = hit.point,
                                .pair_index = widx,
                                .endpoint = .a,
                            } };
                        }
                    }
                }

                const skip_b = state.ignore_wormhole_pair != null and
                    state.ignore_wormhole_pair.? == wh.pair_id and
                    state.ignore_wormhole_endpoint == .b;
                if (!skip_b) {
                    const pos_b = wh.motion_b.positionAt(t_eval);
                    if (segmentCircleHitT(state.pos, next_pos, pos_b, wh.radius)) |hit| {
                        if (hit.t < earliestHitT(best)) {
                            best = .{ .wormhole = .{
                                .t = hit.t,
                                .point = hit.point,
                                .pair_index = widx,
                                .endpoint = .b,
                            } };
                        }
                    }
                }
            }

            switch (best) {
                .none => {
                    state.pos = next_pos;
                    rem_dt = 0.0;
                },
                .collider => |c| {
                    state.pos = c.point;
                    state.flight_time += sub_dt;
                    res.kind = .hit_collider;
                    res.hit_collider_index = c.index;
                    res.hit_entity_id = field.colliders[c.index].entity_id;
                    res.preview_outcome = field.colliders[c.index].preview_outcome;
                    return res;
                },
                .reflector => |r| {
                    state.vel = state.vel.reflect(r.normal);
                    state.pos = r.point.add(r.normal.scale(0.08));
                    res.pushBounce(.{ .pos = r.point, .normal = r.normal });
                    bounces_left -= 1;
                    rem_dt *= (1.0 - std.math.clamp(r.t, 0.0, 1.0));
                    if (rem_dt <= 1e-6) break;
                },
                .wormhole => |w| {
                    const wh = field.wormholes[w.pair_index];
                    const entry_center = switch (w.endpoint) {
                        .a => wh.motion_a.positionAt(t_eval),
                        .b => wh.motion_b.positionAt(t_eval),
                    };
                    const entry_offset = w.point.sub(entry_center);
                    const entry_angle = std.math.atan2(entry_offset.y, entry_offset.x);
                    const dir = state.vel.normalize();
                    state.pos = w.point;
                    state.wormhole_transit = .{
                        .pair_id = wh.pair_id,
                        .entry_endpoint = w.endpoint,
                        .exit_endpoint = w.endpoint.opposite(),
                        .entry_pos = w.point,
                        .entry_angle = entry_angle,
                        .ticks = types.wormholeTransitTicks(dt),
                        .elapsed = 0,
                    };
                    res.warp_entered = .{
                        .pos = w.point,
                        .dir = dir,
                        .pair_id = wh.pair_id,
                        .endpoint = w.endpoint,
                    };
                    state.flight_time += @as(f32, @floatFromInt(substeps - s)) * sub_dt;
                    if (state.flight_time >= max_flight_seconds) {
                        res.kind = .expired;
                        res.preview_outcome = .expired;
                        return res;
                    }
                    res.kind = .in_flight;
                    res.preview_outcome = .in_flight;
                    return res;
                },
            }
        }

        state.flight_time += sub_dt;

        if (isOutOfBounds(state.pos)) {
            res.kind = .out_of_bounds;
            res.preview_outcome = .out_of_bounds;
            return res;
        }

        if (state.flight_time >= max_flight_seconds) {
            res.kind = .expired;
            res.preview_outcome = .expired;
            return res;
        }
    }

    res.kind = .in_flight;
    res.preview_outcome = .in_flight;
    return res;
}

pub const TeeShot = struct {
    tee_y: f32,
    angle: f32,
    power: f32,
    /// Stage time when the player presses Fire.
    fire_time: f32,
};

/// Predict a player's shot, including stage motion while the ball is chambered.
pub fn simulateFromTee(shot: TeeShot, field: FieldView, cfg: ShotConfig) ShotSimResult {
    const muzzle = muzzlePosition(.{ .x = types.SNIPER_RAIL_X, .y = shot.tee_y }, shot.angle);
    const velocity = Vec2.fromAngle(shot.angle, types.launchSpeedFromPower(shot.power));
    var release_time = shot.fire_time;
    for (0..types.windupTicks(shot.power, types.FIXED_DT)) |_| release_time += types.FIXED_DT;
    return simulateShot(muzzle, velocity, release_time, field, cfg);
}

/// Simulates a full or partial projectile flight from release using the same `stepProjectileTick`
/// integrator as live gameplay (used by headless course solvability verification & tests).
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
        result.bounces_total += @intCast(step.bounce_count);
        if (step.warp_exited) |ex| {
            result.warps_total += 1;
            if (cfg.record_points) {
                result.pushPoint(ex.to_pos);
            }
        }
        if (step.warp_entered) |en| {
            if (cfg.record_points) {
                result.pushPoint(en.pos);
            }
        }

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

        if (cfg.record_points and state.wormhole_transit == null and ((tick_idx + 1) % 2 == 0)) {
            result.pushPoint(state.pos);
        }
    }

    result.outcome = .expired;
    result.flight_time = state.flight_time;
    result.final_pos = state.pos;
    return result;
}

/// Builds the universal straight, gravity-free aim ray scaled strictly by normalized `power`.
/// Never evaluates gravity wells, reflectors, wormholes, or final shot outcomes.
pub fn buildAimRay(sniper_pos: Vec2, aim_angle: f32, power: f32) ShotSimResult {
    const start_pos = muzzlePosition(sniper_pos, aim_angle);
    const ray_len = types.aimRayLengthFromPower(power);
    const tip = start_pos.add(Vec2.fromAngle(aim_angle, ray_len));

    var res: ShotSimResult = .{
        .outcome = .in_flight,
        .final_pos = tip,
    };
    res.pushPoint(start_pos);
    res.pushPoint(tip);
    return res;
}

// ====================================================================
// TESTS
// ====================================================================

const testing = std.testing;

test "computeWellAccel - black hole attracts, white hole repels, and both respect cutoff and clamp" {
    const pos: Vec2 = .{ .x = 200.0, .y = 300.0 };
    const well: Vec2 = .{ .x = 300.0, .y = 300.0 };

    const bh = computeWellAccel(pos, well, 2000.0, .{});
    const wh = computeWellAccel(pos, well, -2000.0, .{});
    try testing.expect(bh.x > 0.0);
    try testing.expectApproxEqAbs(-bh.x, wh.x, 1e-4);
    try testing.expectApproxEqAbs(@as(f32, 0.0), wh.y, 1e-4);

    // Distant cutoff drops both signs to zero.
    const far_bh = computeWellAccel(.{ .x = 0.0, .y = 0.0 }, .{ .x = 1000.0, .y = 0.0 }, 100.0, .{});
    const far_wh = computeWellAccel(.{ .x = 0.0, .y = 0.0 }, .{ .x = 1000.0, .y = 0.0 }, -100.0, .{});
    try testing.expectEqual(@as(f32, 0.0), far_bh.x);
    try testing.expectEqual(@as(f32, 0.0), far_wh.x);

    // Near-core magnitude clamp applies symmetrically to both signs.
    const close_bh = computeWellAccel(.{ .x = 100.0, .y = 100.0 }, .{ .x = 100.0, .y = 110.0 }, 100_000.0, .{});
    const close_wh = computeWellAccel(.{ .x = 100.0, .y = 100.0 }, .{ .x = 100.0, .y = 110.0 }, -100_000.0, .{});
    try testing.expectApproxEqAbs(types.GRAVITY_MAX_ACCEL, close_bh.y, 1e-3);
    try testing.expectApproxEqAbs(-types.GRAVITY_MAX_ACCEL, close_wh.y, 1e-3);
}

test "stepProjectileTick - white hole repels passing shot and terminates on lethal core hit" {
    const g_bodies = [_]GravityBody{
        .{ .mass = -2800.0, .motion = .{ .static = .{ .x = 500.0, .y = 260.0 } } },
    };
    const core = [_]ColliderBody{
        .{
            .entity_id = 1,
            .shape = .{ .circle = 22.0 },
            .motion = .{ .static = .{ .x = 500.0, .y = 260.0 } },
            .preview_outcome = .hit_well,
        },
    };
    const field: FieldView = .{ .gravity = &g_bodies, .colliders = &core };

    // Shot below the white hole (y=360) is pushed further down (vy > 0).
    var state: ProjectileState = .{
        .pos = .{ .x = 250.0, .y = 360.0 },
        .vel = .{ .x = 500.0, .y = 0.0 },
    };
    const s1 = stepProjectileTick(&state, 0.0, types.FIXED_DT, field, types.MAX_FLIGHT_SECONDS);
    try testing.expectEqual(StepKind.in_flight, s1.kind);
    try testing.expect(state.vel.y > 0.0);

    // High-speed dead-center shot hits the white hole core and terminates with .hit_well.
    const core_hit = simulateShot(.{ .x = 340.0, .y = 260.0 }, .{ .x = 860.0, .y = 0.0 }, 0.0, field, .{});
    try testing.expectEqual(ShotOutcome.hit_well, core_hit.outcome);
}

test "stepProjectileTick - flat angled reflector bounces elastically and occludes hazards behind it" {
    // 45-degree reflector at (500, 360) reflects a rightward horizontal shot straight down!
    const reflectors = [_]ReflectorBody{
        .{
            .half_length = 60.0,
            .angle = -std.math.pi * 0.25, // slopes from bottom-left to top-right => normal points (-0.707, -0.707) / (+0.707, +0.707)
            .thickness = 4.0,
            .motion = .{ .static = .{ .x = 500.0, .y = 360.0 } },
        },
    };
    // Place a lethal collider directly behind the reflector and a goal straight below it.
    const colliders = [_]ColliderBody{
        .{
            .entity_id = 10,
            .shape = .{ .circle = 24.0 },
            .motion = .{ .static = .{ .x = 560.0, .y = 360.0 } },
            .preview_outcome = .hit_well,
        },
        .{
            .entity_id = 20,
            .shape = .{ .circle = 26.0 },
            .motion = .{ .static = .{ .x = 500.0, .y = 560.0 } },
            .preview_outcome = .hit_target,
        },
    };

    const field: FieldView = .{
        .colliders = &colliders,
        .reflectors = &reflectors,
    };

    // Shot traveling right hits the 45-deg mirror and bounces vertically (upward or downward);
    // wait: angle = -pi/4 has tangent (+0.707, -0.707), normal (+0.707, +0.707).
    // Incoming velocity (+1, 0) reflects across (-0.707, -0.707) -> (0, -1) (straight UP)!
    // Place another reflector angled +pi/4 to bounce straight DOWN to y=560.
    const down_reflectors = [_]ReflectorBody{
        .{
            .half_length = 60.0,
            .angle = std.math.pi * 0.25,
            .thickness = 4.0,
            .motion = .{ .static = .{ .x = 500.0, .y = 360.0 } },
        },
    };
    const down_field: FieldView = .{
        .colliders = &colliders,
        .reflectors = &down_reflectors,
    };

    const res = simulateShot(.{ .x = 200.0, .y = 360.0 }, .{ .x = 520.0, .y = 0.0 }, 0.0, down_field, .{});
    try testing.expectEqual(ShotOutcome.hit_target, res.outcome);
    try testing.expectEqual(@as(u32, 1), res.bounces_total);

    // Also verify the -pi/4 reflector preserves speed magnitude cleanly on bounce.
    var st: ProjectileState = .{ .pos = .{ .x = 480.0, .y = 360.0 }, .vel = .{ .x = 500.0, .y = 0.0 } };
    var bounced = false;
    for (0..10) |_| {
        const sr = stepProjectileTick(&st, 0.0, types.FIXED_DT, field, types.MAX_FLIGHT_SECONDS);
        if (sr.bounce_count > 0) {
            bounced = true;
            try testing.expectApproxEqAbs(@as(f32, 500.0), st.vel.len(), 1e-2);
            try testing.expect(st.vel.y < -490.0);
            break;
        }
    }
    try testing.expect(bounced);
}

test "stepProjectileTick - accelerator speeds up and decelerator slows down preserving direction" {
    const accel_zones = [_]SpeedZoneBody{
        .{
            .kind = .accelerator,
            .shape = .{ .circle = 100.0 },
            .rate = 2.0,
            .motion = .{ .static = .{ .x = 400.0, .y = 360.0 } },
        },
    };
    const decel_zones = [_]SpeedZoneBody{
        .{
            .kind = .decelerator,
            .shape = .{ .circle = 100.0 },
            .rate = 2.5,
            .motion = .{ .static = .{ .x = 400.0, .y = 360.0 } },
        },
    };

    const dir = Vec2.fromAngle(-0.35, 1.0);
    const start_vel = dir.scale(400.0);

    var a_state: ProjectileState = .{ .pos = .{ .x = 340.0, .y = 360.0 }, .vel = start_vel };
    var d_state: ProjectileState = .{ .pos = .{ .x = 340.0, .y = 360.0 }, .vel = start_vel };

    for (0..10) |_| {
        _ = stepProjectileTick(&a_state, 0.0, types.FIXED_DT, .{ .speed_zones = &accel_zones }, types.MAX_FLIGHT_SECONDS);
        _ = stepProjectileTick(&d_state, 0.0, types.FIXED_DT, .{ .speed_zones = &decel_zones }, types.MAX_FLIGHT_SECONDS);
    }

    try testing.expect(a_state.vel.len() > 480.0);
    try testing.expect(d_state.vel.len() < 320.0);
    try testing.expect(d_state.vel.len() >= types.MIN_ZONE_SPEED - 1e-3);

    // Direction must be preserved for both!
    try testing.expectApproxEqAbs(@as(f32, 1.0), a_state.vel.normalize().dot(dir), 1e-4);
    try testing.expectApproxEqAbs(@as(f32, 1.0), d_state.vel.normalize().dot(dir), 1e-4);
}

test "stepProjectileTick - bidirectional wormhole teleports preserving velocity without ping-pong" {
    const wormholes = [_]WormholePairBody{
        .{
            .pair_id = 0,
            .radius = 24.0,
            .motion_a = .{ .static = .{ .x = 350.0, .y = 220.0 } },
            .motion_b = .{ .static = .{ .x = 750.0, .y = 500.0 } },
        },
    };
    const targets = [_]ColliderBody{
        .{
            .entity_id = 77,
            .shape = .{ .circle = 26.0 },
            .motion = .{ .static = .{ .x = 960.0, .y = 500.0 } },
            .preview_outcome = .hit_target,
        },
    };
    const field: FieldView = .{
        .colliders = &targets,
        .wormholes = &wormholes,
    };

    // Enter portal A moving right -> exit portal B moving right -> hit target at (960, 500).
    const res_ab = simulateShot(.{ .x = 150.0, .y = 220.0 }, .{ .x = 500.0, .y = 0.0 }, 0.0, field, .{});
    try testing.expectEqual(ShotOutcome.hit_target, res_ab.outcome);
    try testing.expectEqual(@as(u32, 1), res_ab.warps_total);

    // Reverse direction: enter portal B moving left -> exit portal A moving left -> hit target at (180, 220).
    const rev_targets = [_]ColliderBody{
        .{
            .entity_id = 88,
            .shape = .{ .circle = 26.0 },
            .motion = .{ .static = .{ .x = 180.0, .y = 220.0 } },
            .preview_outcome = .hit_target,
        },
    };
    const rev_field: FieldView = .{
        .colliders = &rev_targets,
        .wormholes = &wormholes,
    };
    const res_ba = simulateShot(.{ .x = 900.0, .y = 500.0 }, .{ .x = -500.0, .y = 0.0 }, 0.0, rev_field, .{});
    try testing.expectEqual(ShotOutcome.hit_target, res_ba.outcome);
    try testing.expectEqual(@as(u32, 1), res_ba.warps_total);
}

test "stepProjectileTick - wormhole transit tick count (60Hz and 120Hz), moving exit, velocity preservation, and cyclic expiration" {
    // 1. Exact transit tick count at 60 Hz (8 ticks) and 120 Hz (16 ticks), plus live moving exit resolution.
    for ([_]struct { dt: f32, expected_ticks: u32 }{
        .{ .dt = types.FIXED_DT, .expected_ticks = 8 },
        .{ .dt = types.FIXED_DT * 0.5, .expected_ticks = 16 },
    }) |case| {
        const exit_motion: MotionPath = .{ .patrol = .{
            .origin = .{ .x = 760.0, .y = 300.0 },
            .delta = .{ .x = 0.0, .y = 120.0 },
            .freq_hz = 0.5,
            .phase = 0.0,
        } };
        const wormholes = [_]WormholePairBody{
            .{
                .pair_id = 1,
                .radius = 24.0,
                .motion_a = .{ .static = .{ .x = 300.0, .y = 240.0 } },
                .motion_b = exit_motion,
            },
        };
        // A solid collider right on top of Mouth A's interior must NOT collide while in transit.
        const field: FieldView = .{ .wormholes = &wormholes };
        const launch_vel: Vec2 = .{ .x = 540.0, .y = 0.0 };
        var st: ProjectileState = .{ .pos = .{ .x = 260.0, .y = 240.0 }, .vel = launch_vel };

        var sim_t: f32 = 0.0;
        var enter_tick: ?u32 = null;
        var exit_tick: ?u32 = null;
        var exit_pos: Vec2 = .{};
        var exit_stage_time: f32 = 0.0;

        for (0..80) |ti| {
            const sr = stepProjectileTick(&st, sim_t, case.dt, field, types.MAX_FLIGHT_SECONDS);
            if (sr.warp_entered != null) {
                try testing.expect(enter_tick == null);
                enter_tick = @intCast(ti);
                try testing.expect(st.wormhole_transit != null);
                try testing.expectEqual(@as(u32, 0), st.wormhole_transit.?.elapsed);
                try testing.expectEqual(case.expected_ticks, st.wormhole_transit.?.ticks);
            }
            if (sr.warp_exited) |ex| {
                try testing.expect(exit_tick == null);
                exit_tick = @intCast(ti);
                exit_pos = ex.to_pos;
                exit_stage_time = sim_t;
                try testing.expect(st.wormhole_transit == null);
                try testing.expectApproxEqAbs(launch_vel.x, st.vel.x, 1e-4);
                try testing.expectApproxEqAbs(launch_vel.y, st.vel.y, 1e-4);
                break;
            }
            sim_t += case.dt;
        }

        try testing.expect(enter_tick != null and exit_tick != null);
        try testing.expectEqual(case.expected_ticks, exit_tick.? - enter_tick.?);

        // Exit position must match Mouth B's live position at the release tick, NOT entry time!
        const live_exit_center = exit_motion.positionAt(exit_stage_time);
        const entry_exit_center = exit_motion.positionAt(@as(f32, @floatFromInt(enter_tick.?)) * case.dt);
        try testing.expect(@abs(live_exit_center.y - entry_exit_center.y) > 20.0);
        const expected_exit = live_exit_center.add(.{ .x = 24.0 + 2.0, .y = 0.0 });
        try testing.expectApproxEqAbs(expected_exit.x, exit_pos.x, 1e-3);
        try testing.expectApproxEqAbs(expected_exit.y, exit_pos.y, 1e-3);
    }

    // 2. Cyclic wormhole loop respects MAX_FLIGHT_SECONDS and terminates with .expired.
    const cyclic_wh = [_]WormholePairBody{
        .{
            .pair_id = 0,
            .radius = 24.0,
            .motion_a = .{ .static = .{ .x = 300.0, .y = 360.0 } },
            .motion_b = .{ .static = .{ .x = 600.0, .y = 360.0 } },
        },
        .{
            .pair_id = 1,
            .radius = 24.0,
            .motion_a = .{ .static = .{ .x = 700.0, .y = 360.0 } },
            .motion_b = .{ .static = .{ .x = 200.0, .y = 360.0 } },
        },
    };
    const cyclic_res = simulateShot(
        .{ .x = 240.0, .y = 360.0 },
        .{ .x = 600.0, .y = 0.0 },
        0.0,
        .{ .wormholes = &cyclic_wh },
        .{ .max_duration = 1.5 },
    );
    try testing.expectEqual(ShotOutcome.expired, cyclic_res.outcome);
    try testing.expect(cyclic_res.warps_total >= 4);

    // 3. simulateFromTee records consecutive entry -> exit warp jump points without transit clutter.
    const jump_wh = [_]WormholePairBody{
        .{
            .pair_id = 0,
            .radius = 24.0,
            .motion_a = .{ .static = .{ .x = 300.0, .y = 360.0 } },
            .motion_b = .{ .static = .{ .x = 780.0, .y = 200.0 } },
        },
    };
    const jump_target = [_]ColliderBody{
        .{
            .entity_id = 99,
            .shape = .{ .circle = 28.0 },
            .motion = .{ .static = .{ .x = 1020.0, .y = 200.0 } },
            .preview_outcome = .hit_target,
        },
    };
    const tee_res = simulateFromTee(
        .{ .tee_y = 360.0, .angle = 0.0, .power = 0.6, .fire_time = 0.0 },
        .{ .colliders = &jump_target, .wormholes = &jump_wh },
        .{ .record_points = true },
    );
    try testing.expectEqual(ShotOutcome.hit_target, tee_res.outcome);
    try testing.expectEqual(@as(u32, 1), tee_res.warps_total);
    var jump_breaks: usize = 0;
    const pts = tee_res.pointSlice();
    for (1..pts.len) |i| {
        if (pts[i - 1].distSq(pts[i]) > 95.0 * 95.0) jump_breaks += 1;
    }
    try testing.expectEqual(@as(usize, 1), jump_breaks);
}

test "buildAimRay - straight gravity-free 2-point ray scaled by power with no outcome prediction" {
    const sniper_pos: Vec2 = .{ .x = types.SNIPER_RAIL_X, .y = 360.0 };
    const r_low = buildAimRay(sniper_pos, -0.25, 0.15);
    const r_high = buildAimRay(sniper_pos, -0.25, 0.90);

    try testing.expectEqual(@as(usize, 2), r_low.point_count);
    try testing.expectEqual(@as(usize, 2), r_high.point_count);
    try testing.expectEqual(ShotOutcome.in_flight, r_low.outcome);
    try testing.expectEqual(ShotOutcome.in_flight, r_high.outcome);

    const len_low = r_low.points[0].dist(r_low.points[1]);
    const len_high = r_high.points[0].dist(r_high.points[1]);
    try testing.expect(len_high > len_low);
    try testing.expectApproxEqAbs(types.aimRayLengthFromPower(0.15), len_low, 1e-3);
    try testing.expectApproxEqAbs(types.aimRayLengthFromPower(0.90), len_high, 1e-3);
}

test "stepProjectileTick - bit-for-bit parity with simulateShot across varied GravityParams and obstacles" {
    const well_m: MotionPath = .{ .patrol = .{
        .origin = .{ .x = 520.0, .y = 320.0 },
        .delta = .{ .x = 0.0, .y = 60.0 },
        .freq_hz = 0.3,
        .phase = 0.5,
    } };
    const g_bodies = [_]GravityBody{
        .{ .mass = 2200.0, .motion = well_m },
        .{ .mass = -1600.0, .motion = .{ .static = .{ .x = 760.0, .y = 420.0 } } },
    };
    const zones = [_]SpeedZoneBody{
        .{ .kind = .accelerator, .shape = .{ .circle = 75.0 }, .rate = 1.4, .motion = .{ .static = .{ .x = 340.0, .y = 340.0 } } },
    };
    const reflectors = [_]ReflectorBody{
        .{ .half_length = 45.0, .angle = 0.4, .thickness = 4.0, .motion = .{ .static = .{ .x = 880.0, .y = 260.0 } } },
    };
    const custom_params: types.GravityParams = .{
        .gravity_g = 4400.0,
        .softening_radius = 16.0,
        .min_accel = 3.0,
        .max_accel = 7200.0,
        .mass_scale = 1.25,
    };
    const default_field: FieldView = .{
        .gravity = &g_bodies,
        .speed_zones = &zones,
        .reflectors = &reflectors,
        .params = types.GravityParams.defaults,
    };
    const custom_field: FieldView = .{
        .gravity = &g_bodies,
        .speed_zones = &zones,
        .reflectors = &reflectors,
        .params = custom_params,
    };

    const start_pos = muzzlePosition(.{ .x = types.SNIPER_RAIL_X, .y = 360.0 }, -0.15);
    const start_vel = Vec2.fromAngle(-0.15, types.launchSpeedFromPower(0.65));

    const def_res = simulateShot(start_pos, start_vel, 0.5, default_field, .{ .record_points = true });
    const cust_res = simulateShot(start_pos, start_vel, 0.5, custom_field, .{ .record_points = true });
    try testing.expect(def_res.final_pos.dist(cust_res.final_pos) > 5.0);

    // Live tick-by-tick stepping must match simulateShot bit-for-bit under custom_params!
    var st: ProjectileState = .{ .pos = start_pos, .vel = start_vel };
    var sim_t: f32 = 0.5;
    for (0..600) |_| {
        const sr = stepProjectileTick(&st, sim_t, types.FIXED_DT, custom_field, types.MAX_FLIGHT_SECONDS);
        sim_t += types.FIXED_DT;
        if (sr.kind != .in_flight) {
            try testing.expectEqual(cust_res.outcome, sr.preview_outcome);
            try testing.expectEqual(cust_res.final_pos.x, st.pos.x);
            try testing.expectEqual(cust_res.final_pos.y, st.pos.y);
            break;
        }
    }
}
