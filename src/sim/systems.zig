//! Orthogonal, single-responsibility fixed-tick ECS systems (`SimSchedule`) for Cosmic Golf:
//! - `SniperControlSystem` (.input)
//! - `ProjectilePhysicsSystem` (.projectile)
//! - `MotionSystem` (.motion)
//! - `DamageSystem` & `ProjectileImpactSystem` (.resolve)
//! - `ObjectiveSystem` (.objective)
//! - `PreviewSystem` (.preview)
//!
//! Read-only `RenderSystem` (`RenderSchedule`) lives in `render_system.zig`.
const std = @import("std");
const ecs = @import("ecs");
const sim_log = @import("log.zig");
const types = @import("types.zig");
const physics = @import("physics.zig");
const components = @import("components.zig");
const world_mod = @import("world.zig");

const Position = components.Position;
const Velocity = components.Velocity;
const Motion = components.Motion;
const Collider = components.Collider;
const GravitySource = components.GravitySource;
const Reflector = components.Reflector;
const SpeedZone = components.SpeedZone;
const Wormhole = components.Wormhole;
const Health = components.Health;
const Objective = components.Objective;
const Projectile = components.Projectile;
const Sniper = components.Sniper;
const SimInput = components.SimInput;
const HitEvent = components.HitEvent;
const HitKind = components.HitKind;
const SimConfig = components.SimConfig;
const StageClock = components.StageClock;
const RunState = components.RunState;
const TrailBuffer = components.TrailBuffer;
const GhostTrails = components.GhostTrails;
const PreviewCache = components.PreviewCache;
const RenderEvents = components.RenderEvents;
const SimCtx = world_mod.SimCtx;

const ProjectileSpawnStores = struct {
    pos: ecs.SparseSet(Position),
    vel: ecs.SparseSet(Velocity),
    projectile: ecs.SparseSet(Projectile),
};

pub const WormholePairEntities = struct {
    pair_id: u8 = 0,
    radius: f32 = 22.0,
    entity_a: ecs.EntityIdType = 0,
    entity_b: ecs.EntityIdType = 0,
};

fn resolveMotionPath(
    positions: *const ecs.SparseSet(Position),
    motions: *const ecs.SparseSet(Motion),
    eid: ecs.EntityIdType,
) ?types.MotionPath {
    if (motions.get(eid)) |m| return m.path;
    if (positions.get(eid)) |p| return .{ .static = p.toVec2() };
    return null;
}

/// Groups paired Wormhole entities by `pair_id` into a caller-provided stack buffer.
/// Single source of truth shared between `packLiveWorldBodies` and `RenderSystem`.
pub fn collectWormholePairs(
    wormholes: anytype,
    positions: anytype,
    motions: anytype,
    out: *[types.MAX_WORMHOLE_PAIRS]WormholePairEntities,
) []const WormholePairEntities {
    var slots: [types.MAX_WORMHOLE_PAIRS]WormholePairEntities = @splat(.{});
    var has_a: [types.MAX_WORMHOLE_PAIRS]bool = @splat(false);
    var has_b: [types.MAX_WORMHOLE_PAIRS]bool = @splat(false);
    var slot_count: usize = 0;

    for (wormholes.entities(), wormholes.values()) |eid, wh| {
        if (!motions.contains(eid) and !positions.contains(eid)) continue;

        var slot: ?usize = null;
        for (0..slot_count) |si| {
            if (slots[si].pair_id == wh.pair_id) {
                slot = si;
                break;
            }
        }
        if (slot == null) {
            if (slot_count >= types.MAX_WORMHOLE_PAIRS) continue;
            slot = slot_count;
            slots[slot_count].pair_id = wh.pair_id;
            slot_count += 1;
        }
        const si = slot.?;
        slots[si].radius = wh.radius;
        switch (wh.endpoint) {
            .a => {
                slots[si].entity_a = eid;
                has_a[si] = true;
            },
            .b => {
                slots[si].entity_b = eid;
                has_b[si] = true;
            },
        }
    }

    var count: usize = 0;
    for (0..slot_count) |si| {
        if (has_a[si] and has_b[si] and count < types.MAX_WORMHOLE_PAIRS) {
            out[count] = slots[si];
            count += 1;
        }
    }
    return out[0..count];
}

/// Packs live ECS obstacle and collider entities into stack buffers so
/// live projectile physics and headless course verification share bit-for-bit identical math.
pub fn packLiveWorldBodies(
    positions: *const ecs.SparseSet(Position),
    motions: *const ecs.SparseSet(Motion),
    colliders: *const ecs.SparseSet(Collider),
    gravities: *const ecs.SparseSet(GravitySource),
    reflectors: *const ecs.SparseSet(Reflector),
    speed_zones: *const ecs.SparseSet(SpeedZone),
    wormholes: *const ecs.SparseSet(Wormhole),
    params: types.GravityParams,
    bufs: *physics.FieldBuffers,
) physics.FieldView {
    var g_count: usize = 0;
    for (gravities.entities(), gravities.values()) |eid, g| {
        if (g_count >= types.MAX_WELLS) break;
        const motion_path = resolveMotionPath(positions, motions, eid) orelse continue;
        bufs.gravity[g_count] = .{
            .mass = g.mass,
            .motion = motion_path,
        };
        g_count += 1;
    }

    var c_count: usize = 0;
    for (colliders.entities(), colliders.values()) |eid, c| {
        if (c_count >= types.MAX_COLLIDERS) break;
        const motion_path = resolveMotionPath(positions, motions, eid) orelse continue;

        bufs.colliders[c_count] = .{
            .entity_id = @intCast(eid),
            .shape = c.shape,
            .motion = motion_path,
            .preview_outcome = if (gravities.contains(eid)) .hit_well else .hit_solid,
        };
        c_count += 1;
    }

    var r_count: usize = 0;
    for (reflectors.entities(), reflectors.values()) |eid, r| {
        if (r_count >= types.MAX_REFLECTORS) break;
        const motion_path = resolveMotionPath(positions, motions, eid) orelse continue;
        bufs.reflectors[r_count] = .{
            .half_length = r.half_length,
            .angle = r.angle,
            .thickness = r.thickness,
            .motion = motion_path,
        };
        r_count += 1;
    }

    var z_count: usize = 0;
    for (speed_zones.entities(), speed_zones.values()) |eid, z| {
        if (z_count >= types.MAX_SPEED_ZONES) break;
        const motion_path = resolveMotionPath(positions, motions, eid) orelse continue;
        bufs.speed_zones[z_count] = .{
            .kind = z.kind,
            .shape = z.shape,
            .rate = z.rate,
            .motion = motion_path,
        };
        z_count += 1;
    }

    var wh_buf: [types.MAX_WORMHOLE_PAIRS]WormholePairEntities = undefined;
    var w_count: usize = 0;
    for (collectWormholePairs(wormholes, positions, motions, &wh_buf)) |pair| {
        if (w_count >= types.MAX_WORMHOLE_PAIRS) break;
        const motion_a = resolveMotionPath(positions, motions, pair.entity_a) orelse continue;
        const motion_b = resolveMotionPath(positions, motions, pair.entity_b) orelse continue;
        bufs.wormholes[w_count] = .{
            .pair_id = pair.pair_id,
            .radius = pair.radius,
            .motion_a = motion_a,
            .motion_b = motion_b,
        };
        w_count += 1;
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

/// Applies aim rotation, persistent pre-set power adjustment, instant firing,
/// and active projectile abort during `.playing`. Strictly locks the player to the
/// hole's predetermined fixed left-boundary tee (`SNIPER_RAIL_X`, `sniper.tee_y`).
pub const SniperControlSystem = struct {
    pub fn run(
        ctx: SimCtx,
        config_s: ecs.ReadSingleton(SimConfig),
        input_s: ecs.WriteSingleton(SimInput),
        run_s: ecs.WriteSingleton(RunState),
        trail_s: ecs.WriteSingleton(TrailBuffer),
        hits_w: ecs.EventWriter(HitEvent),
        entities: ecs.Entities,
        snipers: ecs.Write(Sniper),
        positions: ecs.Write(Position),
        projectiles: ecs.Read(Projectile),
        cmds: *ecs.Commands(ProjectileSpawnStores),
    ) !void {
        const sim_cfg = config_s.get();
        const inp_ptr = input_s.getMut();
        const inp = inp_ptr.*;
        inp_ptr.fire = false;
        inp_ptr.abort_shot = false;

        const run_state = run_s.getMut();
        if (run_state.phase != .playing) return;

        var has_projectile = projectiles.entities().len > 0;

        // Abort active projectile early if requested (still counts as the fired stroke).
        if (has_projectile and inp.abort_shot) {
            for (projectiles.entities()) |peid| {
                const abort_pos = if (positions.get(peid)) |p| p.toVec2() else types.Vec2{};
                try hits_w.push(.{
                    .projectile = peid,
                    .hit_entity = null,
                    .pos = abort_pos,
                    .kind = .aborted,
                });
                if (entities.ref(peid)) |ref| {
                    try cmds.destroy(ref);
                }
                sim_log.debug(.sniper, "abort_shot proj={d} x={d:.1} y={d:.1}", .{
                    peid,
                    abort_pos.x,
                    abort_pos.y,
                });
            }
            has_projectile = false;
        }

        for (snipers.entities(), snipers.valuesMut()) |seid, *sniper| {
            const pos = positions.getMut(seid) orelse continue;
            pos.snapshotPrev();
            sniper.prev_aim_angle = sniper.aim_angle;

            // Player is strictly locked to the hole's predetermined tee along the left boundary.
            pos.x = types.SNIPER_RAIL_X;
            pos.y = std.math.clamp(sniper.tee_y, types.SNIPER_MIN_Y, types.SNIPER_MAX_Y);

            if (has_projectile and Projectile.windingUp(projectiles.values())) {
                sniper.aim_ramp.reset();
                continue;
            }

            // Aim angle rotation with hold ramp-up, clamped to forward-facing arc.
            var aim_dir: i8 = 0;
            if (inp.aim_ccw) aim_dir -= 1;
            if (inp.aim_cw) aim_dir += 1;
            const aim_delta = sniper.aim_ramp.step(aim_dir, ctx.dt, sim_cfg.aim);
            sniper.aim_angle = std.math.clamp(
                sniper.aim_angle + aim_delta,
                types.AIM_MIN_ANGLE,
                types.AIM_MAX_ANGLE,
            );

            // Explicit pre-set power adjustment (persists across shots on the hole).
            var power_dir: f32 = 0.0;
            if (inp.power_down) power_dir -= 1.0;
            if (inp.power_up) power_dir += 1.0;
            if (power_dir != 0.0) {
                const prev_power = sniper.power;
                sniper.power = std.math.clamp(
                    sniper.power + power_dir * types.POWER_ADJUST_RATE * ctx.dt,
                    0.0,
                    1.0,
                );
                if (sniper.power != prev_power) {
                    sim_log.debug(.sniper, "power_adjust power={d:.3} speed={d:.1}", .{
                        sniper.power,
                        types.launchSpeedFromPower(sniper.power),
                    });
                }
            }

            if (aim_dir != 0) {
                sim_log.trace(.sniper, "pose y={d:.1} angle={d:.3} power={d:.3}", .{
                    pos.y,
                    sniper.aim_angle,
                    sniper.power,
                });
            }

            // Lock the muzzle and count the stroke on commit, even if aborted during windup.
            if (inp.fire and !has_projectile and !inp.abort_shot) {
                const muzzle = physics.muzzlePosition(pos.toVec2(), sniper.aim_angle);
                const speed = types.launchSpeedFromPower(sniper.power);
                const launch_vel = types.Vec2.fromAngle(sniper.aim_angle, speed);

                const ref = try cmds.spawn();
                try cmds.add(ref, .pos, Position.fromVec2(muzzle));
                try cmds.add(ref, .vel, Velocity.fromVec2(launch_vel));
                try cmds.add(ref, .projectile, Projectile{
                    .launch_power = sniper.power,
                    .windup = .{ .ticks = types.windupTicks(sniper.power, ctx.dt) },
                });

                const active_trail = trail_s.getMut();
                active_trail.clear();
                active_trail.push(muzzle);

                run_state.strokes_this_hole += 1;
                run_state.total_strokes += 1;
                run_state.last_outcome = .in_flight;

                sim_log.info(.sniper, "shot_committed hole={d} stroke={d} x={d:.1} y={d:.1} angle={d:.3} power={d:.3} speed={d:.1}", .{
                    run_state.hole_index,
                    run_state.strokes_this_hole,
                    muzzle.x,
                    muzzle.y,
                    sniper.aim_angle,
                    sniper.power,
                    speed,
                });
            }
        }
    }
};

/// Integrates active projectiles under all live obstacles (Black/White Holes, Reflectors,
/// Accelerator/Decelerator Speed Zones, Wormhole Pairs, and Colliders), emitting
/// `.reflected` / `.warp_entered` / `.warp_exited` render events and terminal `HitEvent`s.
pub const ProjectilePhysicsSystem = struct {
    pub fn run(
        ctx: SimCtx,
        config_s: ecs.ReadSingleton(SimConfig),
        clock_s: ecs.ReadSingleton(StageClock),
        run_s: ecs.ReadSingleton(RunState),
        trail_s: ecs.WriteSingleton(TrailBuffer),
        events_s: ecs.WriteSingleton(RenderEvents),
        hits_w: ecs.EventWriter(HitEvent),
        projectiles: ecs.Write(Projectile),
        positions: ecs.Write(Position),
        velocities: ecs.Write(Velocity),
        motions: ecs.Read(Motion),
        colliders: ecs.Read(Collider),
        gravities: ecs.Read(GravitySource),
        reflectors: ecs.Read(Reflector),
        speed_zones: ecs.Read(SpeedZone),
        wormholes: ecs.Read(Wormhole),
    ) !void {
        const run_state = run_s.get();
        if (run_state.phase != .playing) return;
        if (projectiles.entities().len == 0) return;

        const sim_cfg = config_s.get();
        const clock = clock_s.get();

        var bufs: physics.FieldBuffers = .{};
        const field = packLiveWorldBodies(
            positions.store,
            motions.store,
            colliders.store,
            gravities.store,
            reflectors.store,
            speed_zones.store,
            wormholes.store,
            sim_cfg.gravity,
            &bufs,
        );

        const active_trail = trail_s.getMut();
        const render_events = events_s.getMut();

        for (projectiles.entities(), projectiles.valuesMut()) |peid, *proj| {
            const p_comp = positions.getMut(peid) orelse continue;
            const v_comp = velocities.getMut(peid) orelse continue;
            if (proj.windup) |*windup| {
                if (windup.elapsed < windup.ticks) {
                    windup.elapsed += 1;
                    continue;
                }
                proj.windup = null;
                _ = render_events.push(.{ .shot_fired = .{
                    .pos = p_comp.toVec2(),
                    .aim_angle = std.math.atan2(v_comp.dy, v_comp.dx),
                    .power = proj.launch_power,
                    .tick = clock.tick,
                } });
            }
            p_comp.snapshotPrev();

            const flight_time_before_tick = proj.flight_time;
            var state: physics.ProjectileState = .{
                .pos = p_comp.toVec2(),
                .vel = v_comp.toVec2(),
                .flight_time = proj.flight_time,
                .wormhole_transit = proj.wormhole_transit,
                .ignore_wormhole_pair = proj.ignore_wormhole_pair,
                .ignore_wormhole_endpoint = proj.ignore_wormhole_endpoint,
            };
            const step = physics.stepProjectileTick(
                &state,
                clock.stage_time,
                ctx.dt,
                field,
                types.MAX_FLIGHT_SECONDS,
            );

            // Emit non-terminal warp exit, reflection, and warp entry events & trail markers
            // in chronological order within the tick.
            if (step.warp_exited) |ex| {
                active_trail.pushBreak(ex.to_pos);
                // Prevent interpolation streaking across the map on warp release tick.
                p_comp.prev_x = ex.to_pos.x;
                p_comp.prev_y = ex.to_pos.y;
                proj.last_warp_exit = .{
                    .pair_id = ex.pair_id,
                    .exit_endpoint = ex.endpoint,
                    .dir = ex.dir,
                    .exit_flight_time = flight_time_before_tick,
                };
                _ = render_events.push(.{ .warp_exited = .{
                    .from_pos = ex.from_pos,
                    .to_pos = ex.to_pos,
                    .dir = ex.dir,
                    .pair_id = ex.pair_id,
                    .endpoint = ex.endpoint,
                } });
            }
            for (step.bounceSlice()) |b| {
                active_trail.push(b.pos);
                _ = render_events.push(.{ .reflected = .{
                    .pos = b.pos,
                    .normal = b.normal,
                } });
            }
            if (step.warp_entered) |en| {
                active_trail.push(en.pos);
                _ = render_events.push(.{ .warp_entered = .{
                    .pos = en.pos,
                    .dir = en.dir,
                    .pair_id = en.pair_id,
                    .endpoint = en.endpoint,
                } });
            }

            p_comp.setVec2(state.pos);
            v_comp.* = Velocity.fromVec2(state.vel);
            proj.flight_time = state.flight_time;
            proj.wormhole_transit = state.wormhole_transit;
            proj.ignore_wormhole_pair = state.ignore_wormhole_pair;
            proj.ignore_wormhole_endpoint = state.ignore_wormhole_endpoint;
            proj.sample_tick += 1;

            sim_log.trace(.physics, "step proj={d} t={d:.3} x={d:.1} y={d:.1} vx={d:.1} vy={d:.1}", .{
                peid,
                proj.flight_time,
                state.pos.x,
                state.pos.y,
                state.vel.x,
                state.vel.y,
            });

            if (step.kind != .in_flight) {
                active_trail.push(state.pos);
                const hit_kind: HitKind = switch (step.kind) {
                    .hit_collider => .collider,
                    .out_of_bounds => .out_of_bounds,
                    .expired => .expired,
                    .in_flight => unreachable,
                };
                const hit_entity: ?ecs.EntityIdType = if (step.kind == .hit_collider)
                    @intCast(step.hit_entity_id)
                else
                    null;

                try hits_w.push(.{
                    .projectile = peid,
                    .hit_entity = hit_entity,
                    .pos = state.pos,
                    .kind = hit_kind,
                });

                sim_log.debug(.physics, "hit proj={d} kind={s} entity={?d} x={d:.1} y={d:.1} flight={d:.3}", .{
                    peid,
                    @tagName(hit_kind),
                    hit_entity,
                    state.pos.x,
                    state.pos.y,
                    proj.flight_time,
                });
            } else if (state.wormhole_transit == null and proj.sample_tick % 2 == 0) {
                active_trail.push(state.pos);
            }
        }
    }
};

/// Advances continuous stage time and updates `Position` for every entity carrying `Motion`
/// (wells, reflectors, speed zones, wormholes, solids, and moving goals) in one uniform pass.
pub const MotionSystem = struct {
    pub fn run(
        ctx: SimCtx,
        run_s: ecs.ReadSingleton(RunState),
        clock_s: ecs.WriteSingleton(StageClock),
        motions: ecs.Read(Motion),
        positions: ecs.Write(Position),
    ) void {
        if (run_s.get().phase != .playing) return;

        const clock = clock_s.getMut();
        clock.stage_time += ctx.dt;
        clock.tick += 1;

        for (motions.entities(), motions.values()) |eid, m| {
            if (positions.getMut(eid)) |p| {
                p.snapshotPrev();
                p.setVec2(m.path.positionAt(clock.stage_time));
            }
        }

        sim_log.trace(.motion, "tick={d} stage_time={d:.3} movers={d}", .{
            clock.tick,
            clock.stage_time,
            motions.entities().len,
        });
    }
};

/// Consumes `HitEvent`s and decrements `Health` on any hit entity possessing `Health`,
/// scheduling destruction via `Commands` when HP reaches 0 and emitting impact events.
pub const DamageSystem = struct {
    pub fn run(
        run_s: ecs.WriteSingleton(RunState),
        events_s: ecs.WriteSingleton(RenderEvents),
        hits_r: ecs.EventReader(HitEvent),
        entities: ecs.Entities,
        healths: ecs.Write(Health),
        objectives: ecs.Read(Objective),
        cmds: *ecs.Commands(ecs.Empty),
    ) !void {
        if (hits_r.isEmpty()) return;

        const run_state = run_s.getMut();
        const render_events = events_s.getMut();

        for (hits_r.items()) |ev| {
            if (ev.kind != .collider) continue;
            const target_eid = ev.hit_entity orelse continue;
            const hp = healths.getMut(target_eid) orelse continue;

            hp.current -|= 1;
            const is_objective = objectives.contains(target_eid);
            const destroyed = hp.current == 0;
            const outcome: types.ShotOutcome = if (is_objective)
                .hit_target
            else if (destroyed)
                .block_destroyed
            else
                .hit_block;

            run_state.last_outcome = outcome;
            _ = render_events.push(.{ .impact = .{
                .pos = ev.pos,
                .outcome = outcome,
            } });

            if (destroyed) {
                if (entities.ref(target_eid)) |ref| {
                    try cmds.destroy(ref);
                }
                sim_log.debug(.damage, "destroyed entity={d} objective={} hp=0/{d} outcome={s} x={d:.1} y={d:.1}", .{
                    target_eid,
                    is_objective,
                    hp.max,
                    @tagName(outcome),
                    ev.pos.x,
                    ev.pos.y,
                });
            }
        }
    }
};

/// Consumes `HitEvent`s to destroy terminated projectiles, archive the single previous
/// ghost trail for calibration, and emit impact render events for non-health hits.
pub const ProjectileImpactSystem = struct {
    pub fn run(
        run_s: ecs.WriteSingleton(RunState),
        trail_s: ecs.ReadSingleton(TrailBuffer),
        ghosts_s: ecs.WriteSingleton(GhostTrails),
        events_s: ecs.WriteSingleton(RenderEvents),
        hits_r: ecs.EventReader(HitEvent),
        entities: ecs.Entities,
        healths: ecs.Read(Health),
        gravities: ecs.Read(GravitySource),
        cmds: *ecs.Commands(ecs.Empty),
    ) !void {
        if (hits_r.isEmpty()) return;

        const run_state = run_s.getMut();
        const ghosts = ghosts_s.getMut();
        const render_events = events_s.getMut();

        for (hits_r.items()) |ev| {
            if (entities.ref(ev.projectile)) |ref| {
                try cmds.destroy(ref);
            }

            // Always record the single previous completed shot trail for dial-in calibration.
            ghosts.record(trail_s.get(), types.MAX_GHOST_TRAILS);

            const hit_has_health = if (ev.hit_entity) |eid| healths.contains(eid) else false;
            if (!hit_has_health) {
                const outcome: types.ShotOutcome = switch (ev.kind) {
                    .collider => if (ev.hit_entity) |eid|
                        if (gravities.contains(eid)) .hit_well else .hit_solid
                    else
                        .hit_solid,
                    .out_of_bounds => .out_of_bounds,
                    .expired => .expired,
                    .aborted => .aborted,
                };
                run_state.last_outcome = outcome;
                _ = render_events.push(.{ .impact = .{
                    .pos = ev.pos,
                    .outcome = outcome,
                } });
                sim_log.debug(.impact, "resolved proj={d} outcome={s} ghosts={d} x={d:.1} y={d:.1}", .{
                    ev.projectile,
                    @tagName(outcome),
                    ghosts.count,
                    ev.pos.x,
                    ev.pos.y,
                });
            }
        }
    }
};

/// Runs after `.resolve` flushes deferred entity destructions; clears `HitEvent` queue
/// and transitions to `.hole_clear` (or `.course_complete` after Hole 10 in Course Mode)
/// as soon as zero `Objective` entities remain.
pub const ObjectiveSystem = struct {
    pub fn run(
        run_s: ecs.WriteSingleton(RunState),
        hits_q: ecs.WriteSingleton(ecs.EventQueue(HitEvent)),
        objectives: ecs.Read(Objective),
    ) void {
        const had_hits = !hits_q.get().isEmpty();
        hits_q.getMut().clearRetainingCapacity();

        const run_state = run_s.getMut();
        if (run_state.phase != .playing) return;

        const remaining = objectives.entities().len;
        if (remaining == 0) {
            if (run_state.play_mode == .course) {
                const total_holes = @max(@min(run_state.hole_count, @as(u32, types.MAX_COURSE_HOLES)), 1);
                const idx = std.math.clamp(run_state.hole_index, 1, total_holes) - 1;
                run_state.hole_strokes[idx] = run_state.strokes_this_hole;
                run_state.hole_pars[idx] = run_state.hole_spec.par;
                run_state.holes_completed += 1;
                run_state.course_par_completed += run_state.hole_spec.par;
                if (run_state.hole_index >= total_holes) {
                    run_state.phase = .course_complete;
                } else {
                    run_state.phase = .hole_clear;
                }
            } else {
                run_state.phase = .hole_clear;
            }
            sim_log.info(.objective, "hole_clear mode={s} hole={d} strokes={d} par={d} total_strokes={d}", .{
                @tagName(run_state.play_mode),
                run_state.hole_index,
                run_state.strokes_this_hole,
                run_state.hole_spec.par,
                run_state.total_strokes,
            });
        } else if (had_hits) {
            sim_log.debug(.objective, "remaining={d} hole={d}", .{
                remaining,
                run_state.hole_index,
            });
        }
    }
};

/// Computes the universal straight, gravity-free, power-scaled aim ray while aiming.
/// Never evaluates gravity wells or predicts shot outcomes.
pub const PreviewSystem = struct {
    pub fn run(
        run_s: ecs.ReadSingleton(RunState),
        preview_s: ecs.WriteSingleton(PreviewCache),
        snipers: ecs.Read(Sniper),
        positions: ecs.Read(Position),
        projectiles: ecs.Read(Projectile),
    ) void {
        const run_state = run_s.get();
        const cache = preview_s.getMut();

        if (run_state.phase != .playing or projectiles.entities().len > 0) {
            cache.clear();
            return;
        }

        for (snipers.entities(), snipers.values()) |seid, sniper| {
            const p = positions.get(seid) orelse continue;
            const ray = physics.buildAimRay(p.toVec2(), sniper.aim_angle, sniper.power);
            cache.count = ray.point_count;
            cache.outcome = .in_flight;
            if (ray.point_count > 0) {
                @memcpy(cache.points[0..ray.point_count], ray.points[0..ray.point_count]);
            }
            return;
        }

        cache.clear();
    }
};
