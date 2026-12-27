//! Strictly read-only `RenderSchedule` observer populating `RenderSnapshot`
//! from `*const GameWorld`.
//!
//! Separated from mutating `SimSchedule` systems in `systems.zig` to reflect
//! its distinct per-render-frame lifecycle and read-only ECS contract.
const std = @import("std");
const ecs = @import("ecs");
const sim_log = @import("log.zig");
const types = @import("types.zig");
const components = @import("components.zig");
const snapshot = @import("snapshot.zig");
const world_mod = @import("world.zig");
const systems = @import("systems.zig");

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
const SimConfig = components.SimConfig;
const StageClock = components.StageClock;
const RunState = components.RunState;
const TrailBuffer = components.TrailBuffer;
const GhostTrails = components.GhostTrails;
const PreviewCache = components.PreviewCache;
const RenderEvents = components.RenderEvents;
const RenderCtx = world_mod.RenderCtx;

const RenderPos = struct {
    pos: types.Vec2,
    is_moving: bool,
};

fn evalRenderPos(
    positions: ecs.Read(Position),
    motions: ecs.Read(Motion),
    eid: ecs.EntityIdType,
    interpolate: bool,
    interp_stage_time: f32,
) ?RenderPos {
    const p = positions.get(eid) orelse return null;
    const m_opt = motions.get(eid);
    return .{
        .pos = if (interpolate and m_opt != null)
            m_opt.?.path.positionAt(interp_stage_time)
        else
            p.toVec2(),
        .is_moving = if (m_opt) |m| m.path.isMoving() else false,
    };
}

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
        reflectors: ecs.Read(Reflector),
        speed_zones: ecs.Read(SpeedZone),
        wormholes: ecs.Read(Wormhole),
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
        snap.phase = rs.phase;
        snap.play_mode = rs.play_mode;
        snap.pack_id = rs.pack_id;
        snap.pack_name = rs.pack_name;
        snap.hole_count = rs.hole_count;
        snap.hole_index = rs.hole_index;
        snap.hole_name = rs.hole_spec.name;
        snap.hole_par = rs.hole_spec.par;
        snap.strokes_this_hole = rs.strokes_this_hole;
        snap.total_strokes = rs.total_strokes;
        snap.holes_completed = rs.holes_completed;
        snap.hole_strokes = rs.hole_strokes;
        snap.hole_pars = rs.hole_pars;
        snap.course_par_completed = rs.course_par_completed;
        snap.course_total_par = rs.course_total_par;
        snap.remaining_objectives = @intCast(objectives.entities().len);
        snap.last_outcome = rs.last_outcome;
        snap.score_submitted = rs.score_submitted;
        snap.gravity = sim_cfg.gravity;

        const interpolate = rs.phase == .playing;
        const alpha = std.math.clamp(ctx.alpha, 0.0, 1.0);
        const interp_stage_time = if (interpolate)
            clock.stage_time + alpha * ctx.dt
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
                .tee_y = s.tee_y,
                .aim_angle = sniper_angle,
                .power = s.power,
            };
            break;
        }

        for (gravities.entities(), gravities.values()) |eid, g| {
            if (snap.well_count >= types.MAX_WELLS) break;
            const rp = evalRenderPos(positions, motions, eid, interpolate, interp_stage_time) orelse continue;
            const core_r: f32 = if (colliders.get(eid)) |c| switch (c.shape) {
                .circle => |r| r,
                .rect => |he| @max(he.x, he.y),
            } else 22.0;

            snap.wells[snap.well_count] = .{
                .pos = rp.pos,
                .core_radius = core_r,
                .mass = g.mass,
                .is_moving = rp.is_moving,
            };
            snap.well_count += 1;
        }

        for (reflectors.entities(), reflectors.values()) |eid, r| {
            if (snap.reflector_count >= types.MAX_REFLECTORS) break;
            const rp = evalRenderPos(positions, motions, eid, interpolate, interp_stage_time) orelse continue;
            snap.reflectors[snap.reflector_count] = .{
                .pos = rp.pos,
                .half_length = r.half_length,
                .angle = r.angle,
                .thickness = r.thickness,
                .is_moving = rp.is_moving,
            };
            snap.reflector_count += 1;
        }

        for (speed_zones.entities(), speed_zones.values()) |eid, z| {
            if (snap.speed_zone_count >= types.MAX_SPEED_ZONES) break;
            const rp = evalRenderPos(positions, motions, eid, interpolate, interp_stage_time) orelse continue;
            snap.speed_zones[snap.speed_zone_count] = .{
                .pos = rp.pos,
                .kind = z.kind,
                .shape = z.shape,
                .rate = z.rate,
                .is_moving = rp.is_moving,
            };
            snap.speed_zone_count += 1;
        }

        var wh_buf: [types.MAX_WORMHOLE_PAIRS]systems.WormholePairEntities = undefined;
        for (systems.collectWormholePairs(wormholes, positions, motions, &wh_buf)) |pair| {
            if (snap.wormhole_count >= types.MAX_WORMHOLE_PAIRS) break;
            const rpa = evalRenderPos(positions, motions, pair.entity_a, interpolate, interp_stage_time) orelse continue;
            const rpb = evalRenderPos(positions, motions, pair.entity_b, interpolate, interp_stage_time) orelse continue;
            snap.wormholes[snap.wormhole_count] = .{
                .pair_id = pair.pair_id,
                .pos_a = rpa.pos,
                .pos_b = rpb.pos,
                .radius = pair.radius,
                .is_moving = rpa.is_moving or rpb.is_moving,
            };
            snap.wormhole_count += 1;
        }

        for (objectives.entities()) |eid| {
            if (snap.target_count >= types.MAX_TARGETS) break;
            const rp = evalRenderPos(positions, motions, eid, interpolate, interp_stage_time) orelse continue;
            const radius: f32 = if (colliders.get(eid)) |c| switch (c.shape) {
                .circle => |r| r,
                .rect => |he| @max(he.x, he.y),
            } else 22.0;
            const hp = if (healths.get(eid)) |h| h.* else Health.full(1);
            snap.targets[snap.target_count] = .{
                .pos = rp.pos,
                .radius = radius,
                .hp = hp.current,
                .max_hp = hp.max,
                .is_moving = rp.is_moving,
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
            const rp = evalRenderPos(positions, motions, eid, interpolate, interp_stage_time) orelse continue;
            const hp: Health = if (healths.get(eid)) |h| h.* else .{ .current = 0, .max = 0 };
            snap.blocks[snap.block_count] = .{
                .pos = rp.pos,
                .half_extents = he,
                .hp = hp.current,
                .max_hp = hp.max,
                .is_moving = rp.is_moving,
            };
            snap.block_count += 1;
        }

        for (projectiles.entities(), projectiles.values()) |eid, pr| {
            const p = positions.get(eid) orelse continue;
            const v = velocities.get(eid) orelse continue;
            const vel = v.toVec2();
            const proj_pos = if (interpolate) p.lerpVec2(alpha) else p.toVec2();
            // Match the age of the interpolated head, including the release frame.
            const interp_flight_time = if (interpolate) @max(@as(f32, 0.0), pr.flight_time - (1.0 - alpha) * ctx.dt) else pr.flight_time;
            const transit_view: ?snapshot.WormholeTransitView = if (pr.wormhole_transit) |tr| .{
                .pair_id = tr.pair_id,
                .entry_endpoint = tr.entry_endpoint,
                .exit_endpoint = tr.exit_endpoint,
                .entry_pos = tr.entry_pos,
                .entry_angle = tr.entry_angle,
                .dir = vel.normalize(),
                .progress = tr.progress(if (interpolate) alpha else 0.0),
            } else null;
            const last_exit_view: ?snapshot.LastWarpExitView = if (pr.last_warp_exit) |ex| .{
                .pair_id = ex.pair_id,
                .exit_endpoint = ex.exit_endpoint,
                .dir = ex.dir,
                .since_exit = @max(@as(f32, 0.0), interp_flight_time - ex.exit_flight_time),
            } else null;
            snap.projectile = .{
                .active = true,
                .pos = proj_pos,
                .vel = vel,
                .flight_time = interp_flight_time,
                .launch_power = pr.launch_power,
                .windup_progress = if (pr.windup) |windup| windup.progress(if (interpolate) alpha else 0.0) else null,
                .wormhole_transit = transit_view,
                .last_warp_exit = last_exit_view,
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
        const max_g = @min(ghosts.count, types.MAX_GHOST_TRAILS);
        snap.ghost_count = max_g;
        for (0..max_g) |i| {
            snap.ghost_trails[i] = ghosts.trails[i];
        }

        const ev_slice = events_s.get().slice();
        snap.event_count = ev_slice.len;
        if (ev_slice.len > 0) {
            @memcpy(snap.events[0..ev_slice.len], ev_slice);
        }

        sim_log.trace(.render, "snapshot tick={d} alpha={d:.2} wells={d} refs={d} zones={d} wh={d} blocks={d} targets={d}", .{
            snap.tick,
            alpha,
            snap.well_count,
            snap.reflector_count,
            snap.speed_zone_count,
            snap.wormhole_count,
            snap.block_count,
            snap.target_count,
        });
    }
};
