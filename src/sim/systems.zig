//! Orthogonal, single-responsibility ECS systems for Gravity Sniper:
//! - `SniperControlSystem` (.input)
//! - `ProjectilePhysicsSystem` (.projectile)
//! - `MotionSystem` (.motion)
//! - `DamageSystem` & `ProjectileImpactSystem` (.resolve)
//! - `ObjectiveSystem` (.objective)
//! - `PreviewSystem` (.preview)
//! - `RenderSystem` (read-only RenderSchedule)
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
const RenderCtx = world_mod.RenderCtx;

const ProjectileSpawnStores = struct {
    pos: ecs.SparseSet(Position),
    vel: ecs.SparseSet(Velocity),
    projectile: ecs.SparseSet(Projectile),
};

/// Optional damage/objective stores passed when packing bodies for preview classification.
pub const PreviewStores = struct {
    healths: *const ecs.SparseSet(Health),
    objectives: *const ecs.SparseSet(Objective),
};

/// Packs live ECS `GravitySource` and `Collider` entities into stack buffers so
/// live projectile physics and trajectory previews share bit-for-bit identical math.
pub fn packLiveWorldBodies(
    positions: *const ecs.SparseSet(Position),
    motions: *const ecs.SparseSet(Motion),
    colliders: *const ecs.SparseSet(Collider),
    gravities: *const ecs.SparseSet(GravitySource),
    preview_stores: ?PreviewStores,
    params: types.GravityParams,
    gravity_buf: *[types.MAX_WELLS]physics.GravityBody,
    collider_buf: *[types.MAX_COLLIDERS]physics.ColliderBody,
) physics.FieldView {
    var g_count: usize = 0;
    for (gravities.entities(), gravities.values()) |eid, g| {
        if (g_count >= types.MAX_WELLS) break;
        const motion_path: types.MotionPath = if (motions.get(eid)) |m|
            m.path
        else if (positions.get(eid)) |p|
            .{ .static = p.toVec2() }
        else
            continue;
        gravity_buf[g_count] = .{
            .mass = g.mass,
            .motion = motion_path,
        };
        g_count += 1;
    }

    var c_count: usize = 0;
    for (colliders.entities(), colliders.values()) |eid, c| {
        if (c_count >= types.MAX_COLLIDERS) break;
        const motion_path: types.MotionPath = if (motions.get(eid)) |m|
            m.path
        else if (positions.get(eid)) |p|
            .{ .static = p.toVec2() }
        else
            continue;

        var preview_outcome: types.ShotOutcome = if (gravities.contains(eid)) .hit_well else .hit_solid;
        if (preview_stores) |ps| {
            if (ps.objectives.contains(eid)) {
                preview_outcome = .hit_target;
            } else if (ps.healths.get(eid)) |hp| {
                preview_outcome = if (hp.current <= 1) .block_destroyed else .hit_block;
            }
        }

        collider_buf[c_count] = .{
            .entity_id = @intCast(eid),
            .shape = c.shape,
            .motion = motion_path,
            .preview_outcome = preview_outcome,
        };
        c_count += 1;
    }

    return .{
        .gravity = gravity_buf[0..g_count],
        .colliders = collider_buf[0..c_count],
        .params = params,
    };
}

/// Applies vertical rail movement, aim rotation, persistent pre-set power adjustment,
/// instant firing, and active projectile abort during `.playing`.
pub const SniperControlSystem = struct {
    pub fn run(
        ctx: SimCtx,
        input_s: ecs.WriteSingleton(SimInput),
        run_s: ecs.WriteSingleton(RunState),
        trail_s: ecs.WriteSingleton(TrailBuffer),
        events_s: ecs.WriteSingleton(RenderEvents),
        hits_w: ecs.EventWriter(HitEvent),
        entities: ecs.Entities,
        snipers: ecs.Write(Sniper),
        positions: ecs.Write(Position),
        projectiles: ecs.Read(Projectile),
        cmds: *ecs.Commands(ProjectileSpawnStores),
    ) !void {
        const inp_ptr = input_s.getMut();
        const inp = inp_ptr.*;
        // Always consume one-shot edge triggers so stale clicks never fire across phases.
        inp_ptr.fire = false;
        inp_ptr.abort_shot = false;

        const run_state = run_s.getMut();
        if (run_state.phase != .playing) return;

        var has_projectile = projectiles.entities().len > 0;

        // Abort active projectile early if requested.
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

            // Vertical movement along the fixed left launch rail.
            var move_dir: f32 = 0.0;
            if (inp.move_up) move_dir -= 1.0;
            if (inp.move_down) move_dir += 1.0;
            pos.x = types.SNIPER_RAIL_X;
            pos.y = std.math.clamp(
                pos.y + move_dir * types.SNIPER_MOVE_SPEED * ctx.dt,
                types.SNIPER_MIN_Y,
                types.SNIPER_MAX_Y,
            );

            // Aim angle rotation clamped to forward-facing arc.
            var aim_dir: f32 = 0.0;
            if (inp.aim_ccw) aim_dir -= 1.0;
            if (inp.aim_cw) aim_dir += 1.0;
            sniper.aim_angle = std.math.clamp(
                sniper.aim_angle + aim_dir * types.AIM_ROTATE_SPEED * ctx.dt,
                types.AIM_MIN_ANGLE,
                types.AIM_MAX_ANGLE,
            );

            // Explicit pre-set power adjustment (persists across shots).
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

            if (move_dir != 0.0 or aim_dir != 0.0) {
                sim_log.trace(.sniper, "pose y={d:.1} angle={d:.3} power={d:.3}", .{
                    pos.y,
                    sniper.aim_angle,
                    sniper.power,
                });
            }

            // Instant fire at pre-set power when no projectile is currently in flight (unlimited attempts).
            if (inp.fire and !has_projectile and !inp.abort_shot) {
                const muzzle = physics.muzzlePosition(pos.toVec2(), sniper.aim_angle);
                const speed = types.launchSpeedFromPower(sniper.power);
                const launch_vel = types.Vec2.fromAngle(sniper.aim_angle, speed);

                const ref = try cmds.spawn();
                try cmds.add(ref, .pos, Position.fromVec2(muzzle));
                try cmds.add(ref, .vel, Velocity.fromVec2(launch_vel));
                try cmds.add(ref, .projectile, Projectile{ .flight_time = 0.0, .sample_tick = 0 });

                const active_trail = trail_s.getMut();
                active_trail.clear();
                active_trail.push(muzzle);

                _ = events_s.getMut().push(.{ .shot_fired = .{
                    .pos = muzzle,
                    .aim_angle = sniper.aim_angle,
                    .power = sniper.power,
                } });

                run_state.shots_this_stage += 1;
                run_state.total_shots += 1;
                run_state.last_outcome = .in_flight;

                sim_log.info(.sniper, "shot_fired stage={d} shot={d} x={d:.1} y={d:.1} angle={d:.3} power={d:.3} speed={d:.1}", .{
                    run_state.stage_index,
                    run_state.shots_this_stage,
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

/// Integrates active projectiles under live `GravitySource` entities and runs swept
/// earliest-`t` collision queries against all active `Collider` entities, emitting `HitEvent`s.
pub const ProjectilePhysicsSystem = struct {
    pub fn run(
        ctx: SimCtx,
        config_s: ecs.ReadSingleton(SimConfig),
        clock_s: ecs.ReadSingleton(StageClock),
        run_s: ecs.ReadSingleton(RunState),
        trail_s: ecs.WriteSingleton(TrailBuffer),
        hits_w: ecs.EventWriter(HitEvent),
        projectiles: ecs.Write(Projectile),
        positions: ecs.Write(Position),
        velocities: ecs.Write(Velocity),
        motions: ecs.Read(Motion),
        colliders: ecs.Read(Collider),
        gravities: ecs.Read(GravitySource),
    ) !void {
        const run_state = run_s.get();
        if (run_state.phase != .playing) return;
        if (projectiles.entities().len == 0) return;

        const sim_cfg = config_s.get();
        const clock = clock_s.get();

        var g_buf: [types.MAX_WELLS]physics.GravityBody = undefined;
        var c_buf: [types.MAX_COLLIDERS]physics.ColliderBody = undefined;
        const field = packLiveWorldBodies(
            positions.store,
            motions.store,
            colliders.store,
            gravities.store,
            null,
            sim_cfg.gravity,
            &g_buf,
            &c_buf,
        );

        const active_trail = trail_s.getMut();

        for (projectiles.entities(), projectiles.valuesMut()) |peid, *proj| {
            const p_comp = positions.getMut(peid) orelse continue;
            const v_comp = velocities.getMut(peid) orelse continue;
            p_comp.snapshotPrev();

            var state: physics.ProjectileState = .{
                .pos = p_comp.toVec2(),
                .vel = v_comp.toVec2(),
                .flight_time = proj.flight_time,
            };
            const step = physics.stepProjectileTick(
                &state,
                clock.stage_time,
                ctx.dt,
                field,
                types.MAX_FLIGHT_SECONDS,
            );

            p_comp.setVec2(state.pos);
            v_comp.* = Velocity.fromVec2(state.vel);
            proj.flight_time = state.flight_time;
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
            } else if (proj.sample_tick % 2 == 0) {
                active_trail.push(state.pos);
            }
        }
    }
};

/// Advances continuous stage time and updates `Position` for every entity carrying `Motion`
/// (wells, moving blocks, and moving targets alike) in one uniform pass.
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

/// Consumes `HitEvent`s and decrements `Health` on any hit entity possessing a `Health` component,
/// scheduling destruction via `Commands` when HP reaches 0 and emitting damage/destruction events.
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
            } else {
                sim_log.debug(.damage, "damaged entity={d} objective={} hp={d}/{d} outcome={s} x={d:.1} y={d:.1}", .{
                    target_eid,
                    is_objective,
                    hp.current,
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
/// ghost trail (when difficulty permits), and emit impact render events for non-health hits.
pub const ProjectileImpactSystem = struct {
    pub fn run(
        config_s: ecs.ReadSingleton(SimConfig),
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

        const sim_cfg = config_s.get();
        const run_state = run_s.getMut();
        const ghosts = ghosts_s.getMut();
        const render_events = events_s.getMut();

        for (hits_r.items()) |ev| {
            if (entities.ref(ev.projectile)) |ref| {
                try cmds.destroy(ref);
            }

            ghosts.record(trail_s.get(), sim_cfg.difficulty.maxGhostTrails());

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
            } else {
                sim_log.debug(.impact, "resolved proj={d} outcome={s} ghosts={d} x={d:.1} y={d:.1}", .{
                    ev.projectile,
                    @tagName(run_state.last_outcome),
                    ghosts.count,
                    ev.pos.x,
                    ev.pos.y,
                });
            }
        }
    }
};

/// Runs after `.resolve` flushes deferred entity destructions; clears the `HitEvent` queue
/// and transitions the stage to `.stage_clear` as soon as zero `Objective` entities remain.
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
            run_state.stages_cleared += 1;
            run_state.phase = .stage_clear;
            sim_log.info(.objective, "stage_clear stage={d} shots={d} total_shots={d}", .{
                run_state.stage_index,
                run_state.shots_this_stage,
                run_state.total_shots,
            });
        } else if (had_hits) {
            sim_log.debug(.objective, "remaining={d} stage={d}", .{
                remaining,
                run_state.stage_index,
            });
        }
    }
};

/// Computes the live difficulty-scaled trajectory preview from live ECS `GravitySource`,
/// `Collider`, and `Motion` entities so destroyed blocks immediately open the preview arc.
pub const PreviewSystem = struct {
    pub fn run(
        config_s: ecs.ReadSingleton(SimConfig),
        clock_s: ecs.ReadSingleton(StageClock),
        run_s: ecs.ReadSingleton(RunState),
        preview_s: ecs.WriteSingleton(PreviewCache),
        snipers: ecs.Read(Sniper),
        positions: ecs.Read(Position),
        motions: ecs.Read(Motion),
        colliders: ecs.Read(Collider),
        gravities: ecs.Read(GravitySource),
        healths: ecs.Read(Health),
        objectives: ecs.Read(Objective),
        projectiles: ecs.Read(Projectile),
    ) void {
        const sim_cfg = config_s.get();
        const clock = clock_s.get();
        const run_state = run_s.get();
        const cache = preview_s.getMut();

        if (run_state.phase != .playing or projectiles.entities().len > 0) {
            cache.clear();
            return;
        }

        var g_buf: [types.MAX_WELLS]physics.GravityBody = undefined;
        var c_buf: [types.MAX_COLLIDERS]physics.ColliderBody = undefined;
        const field = packLiveWorldBodies(
            positions.store,
            motions.store,
            colliders.store,
            gravities.store,
            .{ .healths = healths.store, .objectives = objectives.store },
            sim_cfg.gravity,
            &g_buf,
            &c_buf,
        );

        for (snipers.entities(), snipers.values()) |seid, sniper| {
            const p = positions.get(seid) orelse continue;
            const prev_outcome = cache.outcome;
            const sim = physics.buildPreview(
                sim_cfg.difficulty,
                p.toVec2(),
                sniper.aim_angle,
                sniper.power,
                clock.stage_time,
                field,
            );
            cache.count = sim.point_count;
            cache.outcome = sim.outcome;
            if (sim.point_count > 0) {
                @memcpy(cache.points[0..sim.point_count], sim.points[0..sim.point_count]);
            }
            if (prev_outcome != sim.outcome) {
                sim_log.debug(.preview, "outcome_changed prev={s} next={s} points={d}", .{
                    @tagName(prev_outcome),
                    @tagName(sim.outcome),
                    sim.point_count,
                });
            }
            sim_log.trace(.preview, "updated outcome={s} points={d}", .{
                @tagName(sim.outcome),
                sim.point_count,
            });
            return;
        }

        cache.clear();
    }
};

/// Strictly read-only render observer populating `RenderSnapshot` from `*const GameWorld`.
pub const RenderSystem = struct {
    pub const thread_affinity = .main_thread;

    pub fn run(
        ctx: RenderCtx,
        config_s: ecs.ReadSingleton(SimConfig),
        clock_s: ecs.ReadSingleton(StageClock),
        run_s: ecs.ReadSingleton(RunState),
        trail_s: ecs.ReadSingleton(TrailBuffer),
        ghosts_s: ecs.ReadSingleton(GhostTrails),
        preview_s: ecs.ReadSingleton(PreviewCache),
        events_s: ecs.ReadSingleton(RenderEvents),
        positions: ecs.Read(Position),
        velocities: ecs.Read(Velocity),
        motions: ecs.Read(Motion),
        colliders: ecs.Read(Collider),
        gravities: ecs.Read(GravitySource),
        healths: ecs.Read(Health),
        objectives: ecs.Read(Objective),
        snipers: ecs.Read(Sniper),
        projectiles: ecs.Read(Projectile),
    ) void {
        const snap = ctx.snapshot;
        snap.reset(ctx.alpha);

        const sim_cfg = config_s.get();
        const clock = clock_s.get();
        const rs = run_s.get();
        snap.tick = clock.tick;
        snap.stage_time = clock.stage_time;
        snap.difficulty = sim_cfg.difficulty;
        snap.phase = rs.phase;
        snap.run_seed = rs.run_seed;
        snap.stage_index = rs.stage_index;
        snap.template_kind = rs.stage_spec.template_kind;
        snap.shots_this_stage = rs.shots_this_stage;
        snap.total_shots = rs.total_shots;
        snap.stages_cleared = rs.stages_cleared;
        snap.remaining_objectives = @intCast(objectives.entities().len);
        snap.last_outcome = rs.last_outcome;
        snap.gravity = sim_cfg.gravity;

        const interpolate = rs.phase == .playing;
        const alpha = std.math.clamp(ctx.alpha, 0.0, 1.0);
        const interp_stage_time = if (interpolate)
            clock.stage_time + alpha * types.FIXED_DT
        else
            clock.stage_time;

        for (snipers.entities(), snipers.values()) |eid, s| {
            const p = positions.get(eid) orelse continue;
            const sniper_pos = if (interpolate) p.lerpVec2(alpha) else p.toVec2();
            const sniper_angle = if (interpolate)
                s.prev_aim_angle + (s.aim_angle - s.prev_aim_angle) * alpha
            else
                s.aim_angle;
            snap.sniper = .{
                .present = true,
                .pos = sniper_pos,
                .aim_angle = sniper_angle,
                .power = s.power,
            };
            break;
        }

        for (gravities.entities(), gravities.values()) |eid, g| {
            if (snap.well_count >= types.MAX_WELLS) break;
            const p = positions.get(eid) orelse continue;
            const core_r: f32 = if (colliders.get(eid)) |c| switch (c.shape) {
                .circle => |r| r,
                .rect => |he| @max(he.x, he.y),
            } else 22.0;

            const m_opt = motions.get(eid);
            const well_pos = if (interpolate and m_opt != null)
                m_opt.?.path.positionAt(interp_stage_time)
            else
                p.toVec2();
            snap.wells[snap.well_count] = .{
                .pos = well_pos,
                .core_radius = core_r,
                .mass = g.mass,
                .is_moving = if (m_opt) |m| m.path.isMoving() else false,
            };
            snap.well_count += 1;
        }

        for (objectives.entities()) |eid| {
            if (snap.target_count >= types.MAX_TARGETS) break;
            const p = positions.get(eid) orelse continue;
            const radius: f32 = if (colliders.get(eid)) |c| switch (c.shape) {
                .circle => |r| r,
                .rect => |he| @max(he.x, he.y),
            } else 22.0;
            const hp = if (healths.get(eid)) |h| h.* else Health.full(1);
            const m_opt = motions.get(eid);
            const target_pos = if (interpolate and m_opt != null)
                m_opt.?.path.positionAt(interp_stage_time)
            else
                p.toVec2();
            snap.targets[snap.target_count] = .{
                .pos = target_pos,
                .radius = radius,
                .hp = hp.current,
                .max_hp = hp.max,
                .is_moving = if (m_opt) |m| m.path.isMoving() else false,
            };
            snap.target_count += 1;
        }

        for (colliders.entities(), colliders.values()) |eid, c| {
            if (snap.block_count >= types.MAX_BLOCKS) break;
            const he = switch (c.shape) {
                .rect => |v| v,
                .circle => continue,
            };
            if (objectives.contains(eid) or gravities.contains(eid)) continue;
            const p = positions.get(eid) orelse continue;
            const hp: Health = if (healths.get(eid)) |h| h.* else .{ .current = 0, .max = 0 };
            const m_opt = motions.get(eid);
            const block_pos = if (interpolate and m_opt != null)
                m_opt.?.path.positionAt(interp_stage_time)
            else
                p.toVec2();
            snap.blocks[snap.block_count] = .{
                .pos = block_pos,
                .half_extents = he,
                .hp = hp.current,
                .max_hp = hp.max,
                .is_moving = if (m_opt) |m| m.path.isMoving() else false,
            };
            snap.block_count += 1;
        }

        for (projectiles.entities(), projectiles.values()) |eid, pr| {
            const p = positions.get(eid) orelse continue;
            const v = velocities.get(eid) orelse continue;
            const proj_pos = if (interpolate) p.lerpVec2(alpha) else p.toVec2();
            snap.projectile = .{
                .active = true,
                .pos = proj_pos,
                .vel = v.toVec2(),
                .flight_time = pr.flight_time,
            };
            break;
        }

        const prev = preview_s.get();
        snap.preview_count = prev.count;
        snap.preview_outcome = prev.outcome;
        if (prev.count > 0) {
            @memcpy(snap.preview_points[0..prev.count], prev.points[0..prev.count]);
        }

        snap.active_trail = trail_s.get().*;

        const ghosts = ghosts_s.get();
        const max_g = @min(ghosts.count, sim_cfg.difficulty.maxGhostTrails());
        snap.ghost_count = max_g;
        for (0..max_g) |i| {
            snap.ghost_trails[i] = ghosts.trails[i];
        }

        const ev_slice = events_s.get().slice();
        snap.event_count = ev_slice.len;
        if (ev_slice.len > 0) {
            @memcpy(snap.events[0..ev_slice.len], ev_slice);
        }

        sim_log.trace(.render, "snapshot tick={d} alpha={d:.2} wells={d} blocks={d} targets={d} proj={}", .{
            snap.tick,
            alpha,
            snap.well_count,
            snap.block_count,
            snap.target_count,
            snap.projectile.active,
        });
    }
};
