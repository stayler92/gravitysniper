//! Platform-agnostic Cosmic Golf game harness owning `GameWorld`, `SimSchedule`,
//! `RenderSchedule`, `FixedClock`, and `RenderSnapshot`.
const std = @import("std");
const ecs = @import("ecs");
const sim_log = @import("log.zig");
const types = @import("types.zig");
const course = @import("course.zig");
const components = @import("components.zig");
const world_mod = @import("world.zig");
const systems = @import("systems.zig");
const schedules = @import("schedules.zig");
const snapshot_mod = @import("snapshot.zig");

pub const GameWorld = world_mod.GameWorld;
pub const SimSchedule = schedules.SimSchedule;
pub const RenderSchedule = schedules.RenderSchedule;
pub const RenderSnapshot = snapshot_mod.RenderSnapshot;

pub const Config = struct {
    fixed_dt: f32 = types.FIXED_DT,
    max_catchup_steps: u32 = 5,
};

pub const FrameReport = struct {
    sim_steps: u32,
    alpha: f32,
    tick: u64,
};

pub const SniperPose = struct {
    aim_angle: ?f32 = null,
    power: ?f32 = null,
};

pub const Game = struct {
    pub const WorldSnapshot = GameWorld.Snapshot(.{
        .singletons = .{
            .input,
            .sim_config,
            .clock,
            .run,
            .active_trail,
            .ghost_trails,
            .preview,
            .render_events,
        },
    });

    /// Zero-allocation (once warmed) deterministic checkpoint of full simulation state,
    /// backed by `zecs`'s `GameWorld.Snapshot` for all entity stores and POD singletons.
    pub const Snapshot = struct {
        world: WorldSnapshot = .empty,
        clock: ecs.FixedClock = ecs.FixedClock.init(types.FIXED_DT, 5),
        phase_before_settings: types.RunPhase = .title,

        pub const empty: Snapshot = .{};

        pub fn deinit(self: *Snapshot, allocator: std.mem.Allocator) void {
            self.world.deinit(allocator);
        }

        pub fn capture(self: *Snapshot, allocator: std.mem.Allocator, game: *const Game) !void {
            try self.world.capture(allocator, &game.world);
            self.clock = game.clock;
            self.phase_before_settings = game.phase_before_settings;
        }

        pub fn restore(self: *const Snapshot, game: *Game) !void {
            try self.world.restore(&game.world);
            game.world.stores.hits.getMut().clearRetainingCapacity();
            game.clock = self.clock;
            game.phase_before_settings = self.phase_before_settings;
            try game.refreshSnapshot(game.clock.alpha());
        }
    };

    allocator: std.mem.Allocator,
    world: GameWorld,
    sim_schedule: SimSchedule,
    render_schedule: RenderSchedule,
    clock: ecs.FixedClock,
    snapshot: RenderSnapshot = .{},
    quit_requested: bool = false,
    phase_before_settings: types.RunPhase = .title,

    pub fn init(allocator: std.mem.Allocator, config: Config) !Game {
        var world = GameWorld.init(allocator);
        errdefer world.deinit();

        var sim_schedule = try SimSchedule.init(allocator);
        errdefer sim_schedule.deinit();

        var render_schedule = try RenderSchedule.init(allocator);
        errdefer render_schedule.deinit();

        var game: Game = .{
            .allocator = allocator,
            .world = world,
            .sim_schedule = sim_schedule,
            .render_schedule = render_schedule,
            .clock = ecs.FixedClock.init(config.fixed_dt, config.max_catchup_steps),
        };

        const rs = game.world.stores.run.getMut();
        rs.phase = .title;
        rs.play_mode = .course;
        rs.course_total_par = course.totalCoursePar();
        try game.loadHoleSpec(course.holeByIndex(1));
        return game;
    }

    pub fn deinit(self: *Game) void {
        self.render_schedule.deinit();
        self.sim_schedule.deinit();
        self.world.deinit();
    }

    pub fn runState(self: *const Game) *const components.RunState {
        return self.world.stores.run.get();
    }

    pub fn simConfig(self: *const Game) *const components.SimConfig {
        return self.world.stores.sim_config.get();
    }

    pub fn stageClock(self: *const Game) *const components.StageClock {
        return self.world.stores.clock.get();
    }

    pub fn renderSnapshot(self: *const Game) *const RenderSnapshot {
        return &self.snapshot;
    }

    pub fn shouldQuit(self: *const Game) bool {
        return self.quit_requested;
    }

    pub fn requestQuit(self: *Game) void {
        self.quit_requested = true;
    }

    pub fn gravityParams(self: *const Game) types.GravityParams {
        return self.simConfig().gravity;
    }

    /// Updates runtime gravity parameters (for headless tests / debug sessions) and refreshes aim ray.
    pub fn setGravityParams(self: *Game, params: types.GravityParams) void {
        const cfg = self.world.stores.sim_config.getMut();
        cfg.gravity = params.clamped();
        self.recomputePreviewNow();
    }

    fn recomputePreviewNow(self: *Game) void {
        systems.PreviewSystem.run(
            ecs.ReadSingleton(components.RunState).init(&self.world.stores.run),
            ecs.WriteSingleton(components.PreviewCache).init(&self.world.stores.preview),
            ecs.Read(components.Sniper).init(&self.world.stores.sniper),
            ecs.Read(components.Position).init(&self.world.stores.pos),
            ecs.Read(components.Projectile).init(&self.world.stores.projectile),
        );
    }

    pub fn setInput(self: *Game, input: components.SimInput) void {
        const dst = self.world.stores.input.getMut();
        const prev_fire = dst.fire;
        const prev_abort = dst.abort_shot;
        dst.* = input;
        dst.fire = prev_fire or input.fire;
        dst.abort_shot = prev_abort or input.abort_shot;
    }

    /// Starts a ranked 10-hole Course Mode run from Hole 1 with universal default gravity.
    pub fn startCourse(self: *Game) !void {
        self.world.stores.sim_config.getMut().gravity = types.GravityParams.defaults;
        const rs = self.world.stores.run.getMut();
        rs.play_mode = .course;
        rs.hole_index = 1;
        rs.strokes_this_hole = 0;
        rs.total_strokes = 0;
        rs.holes_completed = 0;
        rs.hole_strokes = @splat(0);
        rs.course_par_completed = 0;
        rs.course_total_par = course.totalCoursePar();
        rs.last_outcome = .in_flight;
        rs.score_submitted = false;
        rs.phase = .playing;

        sim_log.info(.stage, "course_started holes={d} course_par={d}", .{
            types.COURSE_HOLE_COUNT,
            rs.course_total_par,
        });
        try self.loadHoleSpec(course.holeByIndex(1));
    }

    /// Starts unranked Practice Mode on an arbitrary `HoleSpec` (shipped or custom/editor)
    /// with universal default gravity and clean run state.
    pub fn startPracticeSpec(self: *Game, spec: types.HoleSpec) !void {
        self.world.stores.sim_config.getMut().gravity = types.GravityParams.defaults;
        const rs = self.world.stores.run.getMut();
        rs.play_mode = .practice;
        rs.hole_index = spec.hole_index;
        rs.strokes_this_hole = 0;
        rs.total_strokes = 0;
        rs.holes_completed = 0;
        rs.hole_strokes = @splat(0);
        rs.course_par_completed = 0;
        rs.course_total_par = course.totalCoursePar();
        rs.last_outcome = .in_flight;
        rs.score_submitted = false;
        rs.phase = .playing;

        try self.loadHoleSpec(spec);
    }

    /// Starts unranked Practice Mode directly on `hole_index` (`1..10`).
    pub fn startPractice(self: *Game, hole_index: u32) !void {
        const clamped = std.math.clamp(hole_index, 1, @as(u32, types.COURSE_HOLE_COUNT));
        sim_log.info(.stage, "practice_started hole={d}", .{clamped});
        try self.startPracticeSpec(course.holeByIndex(clamped));
    }

    /// Restarts the entire 10-hole Course Mode from Hole 1 (or restarts active hole in Practice).
    pub fn restartCourse(self: *Game) !void {
        if (self.runState().play_mode == .practice) {
            try self.startPractice(self.runState().hole_index);
        } else {
            try self.startCourse();
        }
    }

    /// Replays the active hole from `stage_time = 0.0`.
    /// Strictly allowed ONLY in Practice Mode; returns `false` and does nothing in Course Mode
    /// to enforce no freebies on ranked runs.
    pub fn replayHole(self: *Game) !bool {
        const rs = self.world.stores.run.getMut();
        if (rs.play_mode != .practice) {
            return false;
        }
        rs.strokes_this_hole = 0;
        rs.last_outcome = .in_flight;
        rs.phase = .playing;
        const same_spec = rs.hole_spec;
        sim_log.info(.stage, "practice_hole_replay hole={d}", .{same_spec.hole_index});
        try self.loadHoleSpec(same_spec);
        return true;
    }

    /// Advances from `.hole_clear` to the next hole in Course Mode (or cycles/advances in Practice).
    pub fn continueFromSummary(self: *Game) !void {
        const rs = self.world.stores.run.getMut();
        if (rs.phase != .hole_clear) return;

        if (rs.play_mode == .course) {
            if (rs.hole_index >= types.COURSE_HOLE_COUNT) {
                rs.phase = .course_complete;
                try self.refreshSnapshot(0.0);
                return;
            }
            rs.hole_index += 1;
            rs.strokes_this_hole = 0;
            rs.last_outcome = .in_flight;
            rs.phase = .playing;
            try self.loadHoleSpec(course.holeByIndex(rs.hole_index));
        } else {
            const next_hole = if (rs.hole_index >= types.COURSE_HOLE_COUNT) 1 else rs.hole_index + 1;
            try self.startPractice(next_hole);
        }
    }

    /// Marks the completed Course Mode score as submitted to the leaderboard.
    pub fn markScoreSubmitted(self: *Game) void {
        self.world.stores.run.getMut().score_submitted = true;
    }

    /// Explicitly sets aim angle (radians) and normalized power `[0, 1]` (tee position remains locked).
    pub fn setSniperPose(self: *Game, pose: SniperPose) !void {
        const snipers = &self.world.stores.sniper;
        const positions = &self.world.stores.pos;
        for (snipers.entities(), snipers.valuesMut()) |seid, *sniper| {
            if (positions.getMut(seid)) |pos| {
                pos.x = types.SNIPER_RAIL_X;
                pos.y = std.math.clamp(sniper.tee_y, types.SNIPER_MIN_Y, types.SNIPER_MAX_Y);
                pos.snapshotPrev();
            }
            if (pose.aim_angle) |angle| {
                sniper.aim_angle = std.math.clamp(angle, types.AIM_MIN_ANGLE, types.AIM_MAX_ANGLE);
            }
            sniper.prev_aim_angle = sniper.aim_angle;
            if (pose.power) |power| {
                sniper.power = std.math.clamp(power, 0.0, 1.0);
            }
        }
        self.recomputePreviewNow();
        try self.refreshSnapshot(0.0);
    }

    pub fn openPracticeSelect(self: *Game) void {
        self.world.stores.run.getMut().phase = .practice_select;
    }

    pub fn openLeaderboard(self: *Game) void {
        self.world.stores.run.getMut().phase = .leaderboard;
    }

    pub fn togglePause(self: *Game) void {
        const rs = self.world.stores.run.getMut();
        if (rs.phase == .playing) {
            rs.phase = .paused;
        } else if (rs.phase == .paused) {
            rs.phase = .playing;
        }
    }

    pub fn openSettings(self: *Game) void {
        const rs = self.world.stores.run.getMut();
        if (rs.phase == .title or rs.phase == .paused) {
            self.phase_before_settings = rs.phase;
            rs.phase = .settings;
        } else if (rs.phase == .playing) {
            self.phase_before_settings = .paused;
            rs.phase = .settings;
        }
    }

    pub fn closeSettings(self: *Game) void {
        const rs = self.world.stores.run.getMut();
        if (rs.phase == .settings) {
            rs.phase = self.phase_before_settings;
        }
    }

    pub fn returnToTitle(self: *Game) void {
        self.world.stores.run.getMut().phase = .title;
    }

    /// Replaces active hole entities with orthogonal ECS bundles from `spec` and resets
    /// `stage_time`, trails, hit queue, and straight aim ray.
    pub fn loadHoleSpec(self: *Game, spec: types.HoleSpec) !void {
        try self.clearStageEntities();

        const rs = self.world.stores.run.getMut();
        rs.hole_spec = spec;
        rs.hole_index = spec.hole_index;
        self.world.stores.clock.getMut().stage_time = 0.0;
        self.world.stores.active_trail.getMut().clear();
        self.world.stores.ghost_trails.getMut().clear();
        self.world.stores.preview.getMut().clear();
        self.world.stores.hits.getMut().clearRetainingCapacity();
        self.world.stores.input.getMut().* = .{};

        const tee_y = std.math.clamp(spec.tee_y, types.SNIPER_MIN_Y, types.SNIPER_MAX_Y);

        // 1. Fixed-Tee Sniper = Position + Sniper
        _ = try self.world.spawn(.{
            .pos = components.Position.init(types.SNIPER_RAIL_X, tee_y),
            .sniper = components.Sniper{ .tee_y = tee_y, .power = types.DEFAULT_POWER },
        });

        // 2. Gravity Wells (Black Holes mass > 0, White Holes mass < 0)
        for (spec.wellSlice()) |w| {
            const wpos = w.motion.positionAt(0.0);
            if (w.motion.isMoving()) {
                _ = try self.world.spawn(.{
                    .pos = components.Position.fromVec2(wpos),
                    .gravity = components.GravitySource{ .mass = w.mass },
                    .collider = components.Collider{ .shape = .{ .circle = w.core_radius } },
                    .motion = components.Motion{ .path = w.motion },
                });
            } else {
                _ = try self.world.spawn(.{
                    .pos = components.Position.fromVec2(wpos),
                    .gravity = components.GravitySource{ .mass = w.mass },
                    .collider = components.Collider{ .shape = .{ .circle = w.core_radius } },
                });
            }
        }

        // 3. Flat Angled Reflectors
        for (spec.reflectorSlice()) |r| {
            const rpos = r.motion.positionAt(0.0);
            if (r.motion.isMoving()) {
                _ = try self.world.spawn(.{
                    .pos = components.Position.fromVec2(rpos),
                    .reflector = components.Reflector{
                        .half_length = r.half_length,
                        .angle = r.angle,
                        .thickness = r.thickness,
                    },
                    .motion = components.Motion{ .path = r.motion },
                });
            } else {
                _ = try self.world.spawn(.{
                    .pos = components.Position.fromVec2(rpos),
                    .reflector = components.Reflector{
                        .half_length = r.half_length,
                        .angle = r.angle,
                        .thickness = r.thickness,
                    },
                });
            }
        }

        // 4. Accelerator & Decelerator Speed Zones
        for (spec.speedZoneSlice()) |z| {
            const zpos = z.motion.positionAt(0.0);
            if (z.motion.isMoving()) {
                _ = try self.world.spawn(.{
                    .pos = components.Position.fromVec2(zpos),
                    .speed_zone = components.SpeedZone{
                        .kind = z.kind,
                        .shape = z.shape,
                        .rate = z.rate,
                    },
                    .motion = components.Motion{ .path = z.motion },
                });
            } else {
                _ = try self.world.spawn(.{
                    .pos = components.Position.fromVec2(zpos),
                    .speed_zone = components.SpeedZone{
                        .kind = z.kind,
                        .shape = z.shape,
                        .rate = z.rate,
                    },
                });
            }
        }

        // 5. Bidirectional Wormhole Pairs (spawn linked A and B entities)
        for (spec.wormholeSlice()) |wh| {
            const pa = wh.motion_a.positionAt(0.0);
            if (wh.motion_a.isMoving()) {
                _ = try self.world.spawn(.{
                    .pos = components.Position.fromVec2(pa),
                    .wormhole = components.Wormhole{ .pair_id = wh.pair_id, .endpoint = .a, .radius = wh.radius },
                    .motion = components.Motion{ .path = wh.motion_a },
                });
            } else {
                _ = try self.world.spawn(.{
                    .pos = components.Position.fromVec2(pa),
                    .wormhole = components.Wormhole{ .pair_id = wh.pair_id, .endpoint = .a, .radius = wh.radius },
                });
            }

            const pb = wh.motion_b.positionAt(0.0);
            if (wh.motion_b.isMoving()) {
                _ = try self.world.spawn(.{
                    .pos = components.Position.fromVec2(pb),
                    .wormhole = components.Wormhole{ .pair_id = wh.pair_id, .endpoint = .b, .radius = wh.radius },
                    .motion = components.Motion{ .path = wh.motion_b },
                });
            } else {
                _ = try self.world.spawn(.{
                    .pos = components.Position.fromVec2(pb),
                    .wormhole = components.Wormhole{ .pair_id = wh.pair_id, .endpoint = .b, .radius = wh.radius },
                });
            }
        }

        // 6. Solid Blocks (indestructible when max_hp == 0)
        for (spec.blockSlice()) |b| {
            const bpos = b.motion.positionAt(0.0);
            if (b.max_hp == 0) {
                if (b.motion.isMoving()) {
                    _ = try self.world.spawn(.{
                        .pos = components.Position.fromVec2(bpos),
                        .collider = components.Collider{ .shape = .{ .rect = b.half_extents } },
                        .motion = components.Motion{ .path = b.motion },
                    });
                } else {
                    _ = try self.world.spawn(.{
                        .pos = components.Position.fromVec2(bpos),
                        .collider = components.Collider{ .shape = .{ .rect = b.half_extents } },
                    });
                }
            } else if (b.motion.isMoving()) {
                _ = try self.world.spawn(.{
                    .pos = components.Position.fromVec2(bpos),
                    .collider = components.Collider{ .shape = .{ .rect = b.half_extents } },
                    .health = components.Health.full(b.max_hp),
                    .motion = components.Motion{ .path = b.motion },
                });
            } else {
                _ = try self.world.spawn(.{
                    .pos = components.Position.fromVec2(bpos),
                    .collider = components.Collider{ .shape = .{ .rect = b.half_extents } },
                    .health = components.Health.full(b.max_hp),
                });
            }
        }

        // 7. Objective Goals
        for (spec.targetSlice()) |t| {
            const tpos = t.motion.positionAt(0.0);
            if (t.motion.isMoving()) {
                _ = try self.world.spawn(.{
                    .pos = components.Position.fromVec2(tpos),
                    .collider = components.Collider{ .shape = .{ .circle = t.radius } },
                    .health = components.Health.full(t.max_hp),
                    .objective = components.Objective{},
                    .motion = components.Motion{ .path = t.motion },
                });
            } else {
                _ = try self.world.spawn(.{
                    .pos = components.Position.fromVec2(tpos),
                    .collider = components.Collider{ .shape = .{ .circle = t.radius } },
                    .health = components.Health.full(t.max_hp),
                    .objective = components.Objective{},
                });
            }
        }

        self.recomputePreviewNow();

        _ = self.world.stores.render_events.getMut().push(.{ .stage_loaded = .{
            .stage_index = spec.hole_index,
        } });

        sim_log.info(.stage, "hole_loaded hole={d} name={s} par={d} tee_y={d:.1} wells={d} refs={d} zones={d} wh={d}", .{
            spec.hole_index,
            spec.nameSlice(),
            spec.par,
            tee_y,
            spec.well_count,
            spec.reflector_count,
            spec.speed_zone_count,
            spec.wormhole_count,
        });

        try self.refreshSnapshot(0.0);
    }

    fn clearStageEntities(self: *Game) !void {
        const StoreField = std.meta.FieldEnum(world_mod.Stores);
        const stores_info = @typeInfo(world_mod.Stores).@"struct";
        inline for (stores_info.field_names, stores_info.field_types) |fname, FType| {
            if (comptime FType.store_kind == .entity_store) {
                try self.world.destroyAllInStore(@field(StoreField, fname));
            }
        }
    }

    pub fn stepTick(self: *Game) !FrameReport {
        const ctx: world_mod.SimCtx = .{ .dt = self.clock.step_dt };
        try self.sim_schedule.runSingleThreaded(&self.world, ctx);
        try self.refreshSnapshot(0.0);
        return .{
            .sim_steps = 1,
            .alpha = 0.0,
            .tick = self.stageClock().tick,
        };
    }

    pub fn stepFrame(self: *Game, frame_dt: f32) !FrameReport {
        self.clock.accumulate(frame_dt);

        var sim_steps: u32 = 0;
        while (self.clock.step()) {
            const ctx: world_mod.SimCtx = .{ .dt = self.clock.step_dt };
            try self.sim_schedule.runSingleThreaded(&self.world, ctx);
            sim_steps += 1;
        }

        const alpha = self.clock.alpha();
        try self.refreshSnapshot(alpha);

        return .{
            .sim_steps = sim_steps,
            .alpha = alpha,
            .tick = self.stageClock().tick,
        };
    }

    pub fn refreshSnapshot(self: *Game, alpha: f32) !void {
        const const_world: *const GameWorld = &self.world;
        try self.render_schedule.runSingleThreaded(const_world, .{
            .snapshot = &self.snapshot,
            .alpha = alpha,
        });
    }

    /// Evaluates all scripted `Motion` entities at `preview_time` without advancing
    /// projectiles or run state, then refreshes `RenderSnapshot`. Used by the Level Editor
    /// for live motion scrubbing.
    pub fn syncMotionPreviewAt(self: *Game, preview_time: f32) !void {
        const t = @max(@as(f32, 0.0), preview_time);
        self.world.stores.clock.getMut().stage_time = t;
        const motions = &self.world.stores.motion;
        const positions = &self.world.stores.pos;
        for (motions.entities(), motions.values()) |eid, motion| {
            if (positions.getMut(eid)) |pos| {
                const p = motion.path.positionAt(t);
                pos.x = p.x;
                pos.y = p.y;
                pos.snapshotPrev();
            }
        }
        self.recomputePreviewNow();
        try self.refreshSnapshot(0.0);
    }
};

// ====================================================================
// TESTS
// ====================================================================

const testing = std.testing;

fn makeOpenGoalHole(hole_index: u32, tee_y: f32, par: u32) types.HoleSpec {
    var spec: types.HoleSpec = .{
        .hole_index = hole_index,
        .name = types.HoleName.fromSlice("Test Hole"),
        .par = par,
        .tee_y = tee_y,
        .target_count = 1,
    };
    spec.targets[0] = .{
        .radius = 28.0,
        .motion = .{ .static = .{ .x = 860.0, .y = tee_y } },
    };
    return spec;
}

test "Game - locked tee, straight power-scaled aim ray, persistent power, and single ghost trail" {
    var game = try Game.init(testing.allocator, .{});
    defer game.deinit();

    try game.startCourse();
    try game.loadHoleSpec(makeOpenGoalHole(1, 280.0, 2));

    const s0 = game.renderSnapshot().*;
    try testing.expectApproxEqAbs(@as(f32, 280.0), s0.sniper.pos.y, 1e-4);
    try testing.expectEqual(@as(usize, 2), s0.previewSlice().len);
    try testing.expectEqual(types.ShotOutcome.in_flight, s0.preview_outcome);
    const len0 = s0.previewSlice()[0].dist(s0.previewSlice()[1]);

    // Rotate aim and increase power; position must stay strictly locked at tee_y = 280.
    game.setInput(.{ .aim_ccw = true, .power_up = true });
    for (0..15) |_| _ = try game.stepFrame(types.FIXED_DT);

    const s1 = game.renderSnapshot().*;
    try testing.expectApproxEqAbs(@as(f32, 280.0), s1.sniper.pos.y, 1e-4);
    try testing.expect(s1.sniper.aim_angle < 0.0);
    try testing.expect(s1.sniper.power > s0.sniper.power);
    try testing.expectEqual(@as(usize, 2), s1.previewSlice().len);
    try testing.expect(s1.previewSlice()[0].dist(s1.previewSlice()[1]) > len0);
    const chosen_power = s1.sniper.power;

    // Fire shot -> aim ray clears during flight, power persists.
    game.setInput(.{ .fire = true });
    _ = try game.stepFrame(types.FIXED_DT);
    try testing.expect(game.renderSnapshot().projectile.active);
    try testing.expectEqual(@as(usize, 0), game.renderSnapshot().previewSlice().len);
    try testing.expectApproxEqAbs(chosen_power, game.renderSnapshot().sniper.power, 1e-4);

    // Abort shot -> retains strictly 1 ghost trail.
    game.setInput(.{});
    for (0..6) |_| _ = try game.stepFrame(types.FIXED_DT);
    game.setInput(.{ .abort_shot = true });
    _ = try game.stepFrame(types.FIXED_DT);
    try testing.expect(!game.renderSnapshot().projectile.active);
    try testing.expectEqual(@as(usize, 1), game.renderSnapshot().ghostSlice().len);
    try testing.expectEqual(@as(u32, 1), game.runState().strokes_this_hole);
}

test "Game - Course Mode blocks free mid-hole replay and advances 1..10 to course_complete" {
    var game = try Game.init(testing.allocator, .{});
    defer game.deinit();

    try game.startCourse();
    try game.loadHoleSpec(makeOpenGoalHole(1, 360.0, 2));

    // Take 1 aborted shot then try replayHole -> rejected in Course Mode!
    game.setInput(.{ .fire = true });
    _ = try game.stepFrame(types.FIXED_DT);
    game.setInput(.{ .abort_shot = true });
    _ = try game.stepFrame(types.FIXED_DT);
    try testing.expectEqual(@as(u32, 1), game.runState().strokes_this_hole);
    try testing.expect(!(try game.replayHole()));
    try testing.expectEqual(@as(u32, 1), game.runState().strokes_this_hole);

    // Sink Hole 1 on stroke 2 -> .hole_clear with strokes_this_hole == 2.
    game.setInput(.{ .fire = true });
    _ = try game.stepFrame(types.FIXED_DT);
    game.setInput(.{});
    for (0..200) |_| {
        _ = try game.stepFrame(types.FIXED_DT);
        if (game.runState().phase == .hole_clear) break;
    }
    try testing.expectEqual(types.RunPhase.hole_clear, game.runState().phase);
    try testing.expectEqual(@as(u32, 2), game.runState().hole_strokes[0]);

    // Continue advances to Hole 2.
    try game.continueFromSummary();
    try testing.expectEqual(types.RunPhase.playing, game.runState().phase);
    try testing.expectEqual(@as(u32, 2), game.runState().hole_index);

    // Jump to Hole 10 and sink -> transitions directly to .course_complete!
    game.world.stores.run.getMut().hole_index = 10;
    try game.loadHoleSpec(makeOpenGoalHole(10, 360.0, 4));
    game.setInput(.{ .fire = true });
    _ = try game.stepFrame(types.FIXED_DT);
    game.setInput(.{});
    for (0..200) |_| {
        _ = try game.stepFrame(types.FIXED_DT);
        if (game.runState().phase == .course_complete) break;
    }
    try testing.expectEqual(types.RunPhase.course_complete, game.runState().phase);
    try testing.expectEqual(@as(u32, 1), game.runState().hole_strokes[9]);
}

test "Game - Practice Mode allows selecting any hole and replaying freely, with unlimited strokes" {
    var game = try Game.init(testing.allocator, .{});
    defer game.deinit();

    try game.startPractice(7);
    try testing.expectEqual(types.PlayMode.practice, game.runState().play_mode);
    try testing.expectEqual(@as(u32, 7), game.runState().hole_index);

    // 12 consecutive aborted misses never fail the hole (unlimited attempts).
    for (0..12) |_| {
        game.setInput(.{ .fire = true });
        _ = try game.stepFrame(types.FIXED_DT);
        game.setInput(.{ .abort_shot = true });
        _ = try game.stepFrame(types.FIXED_DT);
        try testing.expectEqual(types.RunPhase.playing, game.runState().phase);
    }
    try testing.expectEqual(@as(u32, 12), game.runState().strokes_this_hole);

    // Practice Mode allows replayHole to reset strokes & stage_time cleanly.
    try testing.expect(try game.replayHole());
    try testing.expectEqual(@as(u32, 0), game.runState().strokes_this_hole);
    try testing.expectEqual(@as(f32, 0.0), game.stageClock().stage_time);
}

test "Game - live ECS reflector bounce and wormhole warp emit RenderEvents" {
    var game = try Game.init(testing.allocator, .{});
    defer game.deinit();

    try game.startPractice(1);
    var spec: types.HoleSpec = .{
        .hole_index = 1,
        .name = types.HoleName.fromSlice("Bounce Warp Test"),
        .par = 3,
        .tee_y = 360.0,
        .reflector_count = 1,
        .wormhole_count = 1,
        .target_count = 1,
    };
    // 45-deg mirror at (400, 360) bounces rightward shot straight down into Wormhole A at (400, 520),
    // which warps downward to Wormhole B at (760, 200) -> hits goal at (760, 420)!
    spec.reflectors[0] = .{
        .half_length = 60.0,
        .angle = std.math.pi * 0.25,
        .thickness = 5.0,
        .motion = .{ .static = .{ .x = 400.0, .y = 360.0 } },
    };
    spec.wormholes[0] = .{
        .pair_id = 0,
        .radius = 28.0,
        .motion_a = .{ .static = .{ .x = 400.0, .y = 520.0 } },
        .motion_b = .{ .static = .{ .x = 760.0, .y = 200.0 } },
    };
    spec.targets[0] = .{
        .radius = 30.0,
        .motion = .{ .static = .{ .x = 760.0, .y = 420.0 } },
    };

    try game.loadHoleSpec(spec);
    try game.setSniperPose(.{ .aim_angle = 0.0, .power = 0.55 });
    game.setInput(.{ .fire = true });
    _ = try game.stepFrame(types.FIXED_DT);
    game.setInput(.{});

    var saw_reflected = false;
    var saw_warped = false;
    var last_seq: u64 = 0;

    for (0..220) |_| {
        _ = try game.stepFrame(types.FIXED_DT);
        for (game.renderSnapshot().eventSlice()) |ev| {
            if (ev.seq <= last_seq) continue;
            last_seq = ev.seq;
            switch (ev.payload) {
                .reflected => saw_reflected = true,
                .warped => saw_warped = true,
                else => {},
            }
        }
        if (game.runState().phase == .hole_clear) break;
    }

    try testing.expect(saw_reflected);
    try testing.expect(saw_warped);
    try testing.expectEqual(types.RunPhase.hole_clear, game.runState().phase);
}

test "Game - openSettings and closeSettings preserve return phase across title, playing, and paused" {
    var game = try Game.init(testing.allocator, .{});
    defer game.deinit();

    try testing.expectEqual(types.RunPhase.title, game.runState().phase);
    game.openSettings();
    try testing.expectEqual(types.RunPhase.settings, game.runState().phase);
    game.closeSettings();
    try testing.expectEqual(types.RunPhase.title, game.runState().phase);

    try game.startCourse();
    try testing.expectEqual(types.RunPhase.playing, game.runState().phase);
    game.openSettings();
    try testing.expectEqual(types.RunPhase.settings, game.runState().phase);
    game.closeSettings();
    try testing.expectEqual(types.RunPhase.paused, game.runState().phase);

    game.openSettings();
    try testing.expectEqual(types.RunPhase.settings, game.runState().phase);
    game.closeSettings();
    try testing.expectEqual(types.RunPhase.paused, game.runState().phase);
}
