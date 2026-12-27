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
    /// backed by `zecs`'s `GameWorld.Snapshot` for all entity stores and POD singletons,
    /// plus a captured copy of the active `CoursePack`.
    pub const Snapshot = struct {
        world: WorldSnapshot = .empty,
        clock: ecs.FixedClock = ecs.FixedClock.init(types.FIXED_DT, 5),
        pack_id: types.PackId = .empty,
        pack_name: types.PackName = types.PackName.fromSlice("No Pack Loaded"),
        pack_chapter: u32 = 0,
        pack_holes: std.ArrayListUnmanaged(types.HoleSpec) = .empty,

        pub const empty: Snapshot = .{};

        pub fn deinit(self: *Snapshot, allocator: std.mem.Allocator) void {
            self.pack_holes.deinit(allocator);
            self.world.deinit(allocator);
        }

        pub fn capture(self: *Snapshot, allocator: std.mem.Allocator, game: *const Game) !void {
            try self.world.capture(allocator, &game.world);
            self.pack_id = game.active_pack.id;
            self.pack_name = game.active_pack.name;
            self.pack_chapter = game.active_pack.chapter;
            self.pack_holes.clearRetainingCapacity();
            try self.pack_holes.appendSlice(allocator, game.active_pack.holes);
            self.clock = game.clock;
        }

        pub fn restore(self: *const Snapshot, game: *Game) !void {
            try game.active_pack.copyFrom(
                game.allocator,
                self.pack_id,
                self.pack_name,
                self.pack_chapter,
                self.pack_holes.items,
            );
            try self.world.restore(&game.world);
            game.world.stores.hits.getMut().clearRetainingCapacity();
            game.clock = self.clock;
            try game.refreshSnapshot(game.clock.alpha());
        }
    };

    allocator: std.mem.Allocator,
    world: GameWorld,
    sim_schedule: SimSchedule,
    render_schedule: RenderSchedule,
    clock: ecs.FixedClock,
    snapshot: RenderSnapshot = .{},
    active_pack: course.CoursePack = .empty,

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
        rs.phase = .idle;
        rs.play_mode = .course;
        try game.refreshSnapshot(0.0);
        return game;
    }

    pub fn deinit(self: *Game) void {
        self.active_pack.deinit(self.allocator);
        self.render_schedule.deinit();
        self.sim_schedule.deinit();
        self.world.deinit();
    }

    pub fn activePack(self: *const Game) *const course.CoursePack {
        return &self.active_pack;
    }

    pub fn hasActivePack(self: *const Game) bool {
        return !self.active_pack.isEmpty();
    }

    /// Replaces the active `CoursePack` (cloning its holes), resets run progression,
    /// and refreshes title preview entities.
    pub fn setCoursePack(self: *Game, pack: *const course.CoursePack) !void {
        var cloned = try pack.clone(self.allocator);
        errdefer cloned.deinit(self.allocator);
        self.active_pack.deinit(self.allocator);
        self.active_pack = cloned;

        self.syncPackMetaToRunState();
        self.resetRunProgression();
        if (self.active_pack.holeByIndex(1)) |first_hole| {
            try self.loadHoleSpecInternal(first_hole, .{
                .emit_stage_loaded = false,
                .log_load = false,
            });
        } else {
            try self.clearStageEntities();
            try self.refreshSnapshot(0.0);
        }
    }

    /// Clears any loaded pack (e.g. when no disk packs exist) and resets run progression.
    pub fn clearCoursePack(self: *Game) !void {
        self.active_pack.deinit(self.allocator);
        self.syncPackMetaToRunState();
        self.resetRunProgression();
        try self.clearStageEntities();
        try self.refreshSnapshot(0.0);
    }

    fn resetRunProgression(self: *Game) void {
        const rs = self.world.stores.run.getMut();
        rs.hole_index = 1;
        rs.strokes_this_hole = 0;
        rs.total_strokes = 0;
        rs.holes_completed = 0;
        rs.hole_strokes = @splat(0);
        rs.course_par_completed = 0;
        rs.last_outcome = .in_flight;
        rs.score_submitted = false;
    }

    fn syncPackMetaToRunState(self: *Game) void {
        const rs = self.world.stores.run.getMut();
        rs.pack_id = self.active_pack.id;
        rs.pack_name = self.active_pack.name;
        rs.hole_count = self.active_pack.holeCount();
        rs.course_total_par = self.active_pack.totalPar();
        rs.hole_pars = @splat(0);
        for (self.active_pack.holeSlice(), 0..) |h, idx| {
            rs.hole_pars[idx] = h.par;
        }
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

    pub fn gravityParams(self: *const Game) types.GravityParams {
        return self.simConfig().gravity;
    }

    pub fn aimParams(self: *const Game) types.AimParams {
        return self.simConfig().aim;
    }

    /// Updates runtime gravity parameters (for headless tests / debug sessions) and refreshes aim ray.
    pub fn setGravityParams(self: *Game, params: types.GravityParams) void {
        const cfg = self.world.stores.sim_config.getMut();
        cfg.gravity = params.clamped();
        self.recomputePreviewNow();
    }

    /// Updates runtime launcher aim ramp parameters (clamped to valid bounds).
    pub fn setAimParams(self: *Game, params: types.AimParams) void {
        self.world.stores.sim_config.getMut().aim = params.clamped();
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

    /// Clears all held and latched simulation inputs (e.g., when a scene suspends).
    pub fn clearInput(self: *Game) void {
        self.world.stores.input.getMut().* = .{};
    }

    /// Starts a ranked Course Mode run from Hole 1 of the active pack with universal default gravity.
    pub fn startCourse(self: *Game) !void {
        const first_hole = self.active_pack.holeByIndex(1) orelse return;

        self.world.stores.sim_config.getMut().gravity = types.GravityParams.defaults;
        self.syncPackMetaToRunState();
        self.resetRunProgression();
        const rs = self.world.stores.run.getMut();
        rs.play_mode = .course;
        rs.phase = .playing;

        sim_log.info(.stage, "course_started pack={s} holes={d} course_par={d}", .{
            self.active_pack.idSlice(),
            rs.hole_count,
            rs.course_total_par,
        });
        try self.loadHoleSpec(first_hole);
    }

    fn initPracticeRunState(self: *Game, spec: types.HoleSpec) void {
        self.world.stores.sim_config.getMut().gravity = types.GravityParams.defaults;
        const rs = self.world.stores.run.getMut();
        rs.play_mode = .practice;
        if (!self.active_pack.isEmpty()) {
            self.syncPackMetaToRunState();
        } else {
            rs.hole_count = 1;
            rs.course_total_par = spec.par;
            rs.hole_pars = @splat(0);
            rs.hole_pars[0] = spec.par;
        }
        self.resetRunProgression();
        rs.hole_index = spec.hole_index;
        rs.phase = .playing;
    }

    /// Starts unranked Practice Mode on an arbitrary `HoleSpec` (pack or editor)
    /// with universal default gravity and clean run state.
    pub fn startPracticeSpec(self: *Game, spec: types.HoleSpec) !void {
        self.initPracticeRunState(spec);
        try self.loadHoleSpecInternal(spec, .{});
    }

    /// Synchronizes an edited `HoleSpec` for non-playable live preview (e.g., Level Editor)
    /// without emitting `.stage_loaded` gameplay events or stage-load logs.
    pub fn syncPreviewSpec(self: *Game, spec: types.HoleSpec) !void {
        self.initPracticeRunState(spec);
        try self.loadHoleSpecInternal(spec, .{
            .emit_stage_loaded = false,
            .log_load = false,
        });
    }

    /// Starts unranked Practice Mode directly on `hole_index` (`1..active_pack.holeCount()`).
    pub fn startPractice(self: *Game, hole_index: u32) !void {
        const hole = self.active_pack.holeByIndex(hole_index) orelse return;
        sim_log.info(.stage, "practice_started pack={s} hole={d}", .{
            self.active_pack.idSlice(),
            hole.hole_index,
        });
        try self.startPracticeSpec(hole);
    }

    /// Restarts the active pack's Course Mode from Hole 1 (or restarts active hole spec in Practice).
    pub fn restartCourse(self: *Game) !void {
        if (self.runState().play_mode == .practice) {
            try self.startPracticeSpec(self.runState().hole_spec);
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

        const total_holes = self.active_pack.holeCount();
        if (total_holes == 0) return;

        if (rs.play_mode == .course) {
            if (rs.hole_index >= total_holes) {
                rs.phase = .course_complete;
                try self.refreshSnapshot(0.0);
                return;
            }
            rs.hole_index += 1;
            rs.strokes_this_hole = 0;
            rs.last_outcome = .in_flight;
            rs.phase = .playing;
            if (self.active_pack.holeByIndex(rs.hole_index)) |next_spec| {
                try self.loadHoleSpec(next_spec);
            }
        } else {
            const next_hole = if (rs.hole_index >= total_holes) 1 else rs.hole_index + 1;
            try self.startPractice(next_hole);
        }
    }

    /// Marks the completed Course Mode score as submitted to the leaderboard.
    pub fn markScoreSubmitted(self: *Game) void {
        self.world.stores.run.getMut().score_submitted = true;
    }

    /// Explicitly sets aim angle (radians) and normalized power `[0, 1]` (tee position remains locked).
    pub fn setSniperPose(self: *Game, pose: SniperPose) !void {
        if (components.Projectile.windingUp(self.world.stores.projectile.values())) return error.ShotCommitted;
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
                sniper.aim_ramp.reset();
            }
            sniper.prev_aim_angle = sniper.aim_angle;
            if (pose.power) |power| {
                sniper.power = std.math.clamp(power, 0.0, 1.0);
            }
        }
        self.recomputePreviewNow();
        try self.refreshSnapshot(0.0);
    }

    const LoadHoleOpts = struct {
        emit_stage_loaded: bool = true,
        log_load: bool = true,
    };

    /// Replaces active hole entities with orthogonal ECS bundles from `spec` and resets
    /// `stage_time`, trails, hit queue, and straight aim ray.
    pub fn loadHoleSpec(self: *Game, spec: types.HoleSpec) !void {
        try self.loadHoleSpecInternal(spec, .{});
    }

    fn spawnWithMotion(self: *Game, bundle: anytype, motion: types.MotionPath) !void {
        const eid = try self.world.spawn(bundle);
        if (motion.isMoving()) {
            try self.world.addComponent(eid, .motion, components.Motion{ .path = motion });
        }
    }

    fn loadHoleSpecInternal(self: *Game, spec: types.HoleSpec, opts: LoadHoleOpts) !void {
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
            try self.spawnWithMotion(.{
                .pos = components.Position.fromVec2(w.motion.positionAt(0.0)),
                .gravity = components.GravitySource{ .mass = w.mass },
                .collider = components.Collider{ .shape = .{ .circle = w.core_radius } },
            }, w.motion);
        }

        // 3. Flat Angled Reflectors
        for (spec.reflectorSlice()) |r| {
            try self.spawnWithMotion(.{
                .pos = components.Position.fromVec2(r.motion.positionAt(0.0)),
                .reflector = components.Reflector{
                    .half_length = r.half_length,
                    .angle = r.angle,
                    .thickness = r.thickness,
                },
            }, r.motion);
        }

        // 4. Accelerator & Decelerator Speed Zones
        for (spec.speedZoneSlice()) |z| {
            try self.spawnWithMotion(.{
                .pos = components.Position.fromVec2(z.motion.positionAt(0.0)),
                .speed_zone = components.SpeedZone{
                    .kind = z.kind,
                    .shape = z.shape,
                    .rate = z.rate,
                },
            }, z.motion);
        }

        // 5. Bidirectional Wormhole Pairs (spawn linked A and B entities)
        for (spec.wormholeSlice()) |wh| {
            try self.spawnWithMotion(.{
                .pos = components.Position.fromVec2(wh.motion_a.positionAt(0.0)),
                .wormhole = components.Wormhole{ .pair_id = wh.pair_id, .endpoint = .a, .radius = wh.radius },
            }, wh.motion_a);
            try self.spawnWithMotion(.{
                .pos = components.Position.fromVec2(wh.motion_b.positionAt(0.0)),
                .wormhole = components.Wormhole{ .pair_id = wh.pair_id, .endpoint = .b, .radius = wh.radius },
            }, wh.motion_b);
        }

        // 6. Solid Blocks (indestructible when max_hp == 0)
        for (spec.blockSlice()) |b| {
            const eid = try self.world.spawn(.{
                .pos = components.Position.fromVec2(b.motion.positionAt(0.0)),
                .collider = components.Collider{ .shape = .{ .rect = b.half_extents } },
            });
            if (b.max_hp > 0) {
                try self.world.addComponent(eid, .health, components.Health.full(b.max_hp));
            }
            if (b.motion.isMoving()) {
                try self.world.addComponent(eid, .motion, components.Motion{ .path = b.motion });
            }
        }

        // 7. Objective Goals
        for (spec.targetSlice()) |t| {
            try self.spawnWithMotion(.{
                .pos = components.Position.fromVec2(t.motion.positionAt(0.0)),
                .collider = components.Collider{ .shape = .{ .circle = t.radius } },
                .health = components.Health.full(t.max_hp),
                .objective = components.Objective{},
            }, t.motion);
        }

        self.recomputePreviewNow();

        if (opts.emit_stage_loaded) {
            _ = self.world.stores.render_events.getMut().push(.{ .stage_loaded = .{
                .stage_index = spec.hole_index,
            } });
        }

        if (opts.log_load) {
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
        }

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
            .dt = self.clock.step_dt,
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

fn initTestGame(allocator: std.mem.Allocator) !Game {
    const fixtures = @import("test_fixtures.zig");
    var game = try Game.init(allocator, .{});
    errdefer game.deinit();
    var pack = try fixtures.createTestPack(allocator);
    defer pack.deinit(allocator);
    try game.setCoursePack(&pack);
    return game;
}

test "Game - locked tee, straight power-scaled aim ray, persistent power, and single ghost trail" {
    var game = try initTestGame(testing.allocator);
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
    for (0..types.windupTicks(chosen_power, types.FIXED_DT) + 6) |_| _ = try game.stepFrame(types.FIXED_DT);
    game.setInput(.{ .abort_shot = true });
    _ = try game.stepFrame(types.FIXED_DT);
    try testing.expect(!game.renderSnapshot().projectile.active);
    try testing.expectEqual(@as(usize, 1), game.renderSnapshot().ghostSlice().len);
    try testing.expectEqual(@as(u32, 1), game.runState().strokes_this_hole);
}

test "Game - Course Mode blocks free mid-hole replay and advances variable-length packs to course_complete" {
    const fixtures = @import("test_fixtures.zig");
    var game = try initTestGame(testing.allocator);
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

    // Variable hole-count pack (3 holes) transitions to .course_complete after Hole 3!
    var mini = try fixtures.createMiniPack(testing.allocator, "mini_3", "Mini 3-Hole Pack", 2);
    defer mini.deinit(testing.allocator);
    try game.setCoursePack(&mini);
    try game.startCourse();
    try testing.expectEqual(@as(u32, 3), game.runState().hole_count);
    try testing.expectEqualStrings("mini_3", game.renderSnapshot().packIdSlice());

    for (1..4) |h_usize| {
        const h: u32 = @intCast(h_usize);
        try testing.expectEqual(h, game.runState().hole_index);
        try game.loadHoleSpec(makeOpenGoalHole(h, 360.0, 2));
        game.setInput(.{ .fire = true });
        _ = try game.stepFrame(types.FIXED_DT);
        game.setInput(.{});
        for (0..200) |_| {
            _ = try game.stepFrame(types.FIXED_DT);
            if (game.runState().phase != .playing) break;
        }
        if (h < 3) {
            try testing.expectEqual(types.RunPhase.hole_clear, game.runState().phase);
            try game.continueFromSummary();
        } else {
            try testing.expectEqual(types.RunPhase.course_complete, game.runState().phase);
        }
    }
}

test "Game - Practice Mode allows selecting any hole and replaying freely, with unlimited strokes" {
    var game = try initTestGame(testing.allocator);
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
    var game = try initTestGame(testing.allocator);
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
    var enter_seq: ?u64 = null;
    var exit_seq: ?u64 = null;
    var last_seq: u64 = 0;

    for (0..220) |_| {
        _ = try game.stepFrame(types.FIXED_DT);
        for (game.renderSnapshot().eventSlice()) |ev| {
            if (ev.seq <= last_seq) continue;
            last_seq = ev.seq;
            switch (ev.payload) {
                .reflected => saw_reflected = true,
                .warp_entered => enter_seq = ev.seq,
                .warp_exited => exit_seq = ev.seq,
                else => {},
            }
        }
        if (game.runState().phase == .hole_clear) break;
    }

    try testing.expect(saw_reflected);
    try testing.expect(enter_seq != null and exit_seq != null);
    try testing.expect(enter_seq.? < exit_seq.?);
    try testing.expectEqual(types.RunPhase.hole_clear, game.runState().phase);
}

test "Game - initializes in idle preview phase and ignores gameplay input until started" {
    var game = try initTestGame(testing.allocator);
    defer game.deinit();

    try testing.expectEqual(types.RunPhase.idle, game.runState().phase);
    try testing.expectEqual(types.RunPhase.idle, game.renderSnapshot().phase);

    // Stepping while idle does not advance stage_time or fire shots.
    game.setInput(.{ .aim_ccw = true, .fire = true });
    _ = try game.stepFrame(types.FIXED_DT);
    try testing.expectEqual(types.RunPhase.idle, game.runState().phase);
    try testing.expectApproxEqAbs(@as(f32, 0.0), game.stageClock().stage_time, 1e-6);
    try testing.expect(!game.renderSnapshot().projectile.active);

    // clearInput clears both held and latched inputs.
    game.clearInput();
    try game.startCourse();
    try testing.expectEqual(types.RunPhase.playing, game.runState().phase);
    _ = try game.stepFrame(types.FIXED_DT);
    try testing.expect(!game.renderSnapshot().projectile.active);
}

test "Game - syncPreviewSpec updates snapshot entities silently without emitting stage_loaded" {
    var game = try Game.init(testing.allocator, .{});
    defer game.deinit();

    const events_before = game.renderSnapshot().eventSlice().len;

    const spec_a = makeOpenGoalHole(1, 240.0, 2);
    try game.syncPreviewSpec(spec_a);
    try testing.expectApproxEqAbs(@as(f32, 240.0), game.renderSnapshot().sniper.pos.y, 1e-4);
    try testing.expectEqual(events_before, game.renderSnapshot().eventSlice().len);

    const spec_b = makeOpenGoalHole(1, 410.0, 3);
    try game.syncPreviewSpec(spec_b);
    try testing.expectApproxEqAbs(@as(f32, 410.0), game.renderSnapshot().sniper.pos.y, 1e-4);
    try testing.expectEqual(events_before, game.renderSnapshot().eventSlice().len);

    // Starting playable practice still emits `.stage_loaded` once.
    try game.startPracticeSpec(spec_b);
    const evs = game.renderSnapshot().eventSlice();
    try testing.expectEqual(events_before + 1, evs.len);
    try testing.expect(evs[evs.len - 1].payload == .stage_loaded);
}

test "Game - Snapshot captures and restores active_pack across pack switches, and setCoursePack resets run progression" {
    const fixtures = @import("test_fixtures.zig");
    const alloc = testing.allocator;

    var game = try initTestGame(alloc);
    defer game.deinit();

    // Start Course Mode on the 10-hole pack and accrue a stroke on Hole 1.
    try game.startCourse();
    try game.loadHoleSpec(makeOpenGoalHole(1, 360.0, 2));
    game.setInput(.{ .fire = true });
    _ = try game.stepFrame(types.FIXED_DT);
    game.setInput(.{ .abort_shot = true });
    _ = try game.stepFrame(types.FIXED_DT);
    try testing.expectEqual(@as(u32, 1), game.runState().strokes_this_hole);
    try testing.expectEqual(@as(u32, 1), game.runState().total_strokes);
    try testing.expectEqualStrings(fixtures.TEST_PACK_ID, game.activePack().idSlice());
    try testing.expectEqual(@as(u32, 10), game.activePack().holeCount());

    var snap: Game.Snapshot = .empty;
    defer snap.deinit(alloc);
    try snap.capture(alloc, &game);

    // Switch to a 3-hole pack mid-run -> stale strokes/progression must reset cleanly.
    var mini = try fixtures.createMiniPack(alloc, "mini_3", "Mini 3-Hole Pack", 2);
    defer mini.deinit(alloc);
    try game.setCoursePack(&mini);
    try testing.expectEqualStrings("mini_3", game.activePack().idSlice());
    try testing.expectEqual(@as(u32, 3), game.activePack().holeCount());
    try testing.expectEqual(@as(u32, 0), game.runState().strokes_this_hole);
    try testing.expectEqual(@as(u32, 0), game.runState().total_strokes);
    try testing.expectEqual(@as(u32, 0), game.runState().holes_completed);
    try testing.expectEqual(@as(u32, 0), game.runState().course_par_completed);
    try testing.expectEqual(@as(u32, 1), game.runState().hole_index);
    try testing.expect(!game.runState().score_submitted);

    // Restoring snapshot restores both active_pack (10 holes) and RunState coherently.
    try snap.restore(&game);
    try testing.expectEqualStrings(fixtures.TEST_PACK_ID, game.activePack().idSlice());
    try testing.expectEqual(@as(u32, 10), game.activePack().holeCount());
    try testing.expectEqualStrings(fixtures.TEST_PACK_ID, game.runState().pack_id.slice());
    try testing.expectEqual(@as(u32, 10), game.runState().hole_count);
    try testing.expectEqual(@as(u32, 1), game.runState().strokes_this_hole);

    // Ad-hoc custom practice spec restarts accurately via restartCourse() even with no active pack.
    try game.clearCoursePack();
    const custom_spec = makeOpenGoalHole(4, 210.0, 5);
    try game.startPracticeSpec(custom_spec);
    game.setInput(.{ .fire = true });
    _ = try game.stepFrame(types.FIXED_DT);
    game.setInput(.{ .abort_shot = true });
    _ = try game.stepFrame(types.FIXED_DT);
    try testing.expectEqual(@as(u32, 1), game.runState().strokes_this_hole);

    try game.restartCourse();
    try testing.expectEqual(types.PlayMode.practice, game.runState().play_mode);
    try testing.expectEqual(@as(u32, 0), game.runState().strokes_this_hole);
    try testing.expectEqual(@as(u32, 4), game.runState().hole_index);
    try testing.expectApproxEqAbs(@as(f32, 210.0), game.renderSnapshot().sniper.pos.y, 1e-4);
}

fn countReleases(snap: *const RenderSnapshot) usize {
    var n: usize = 0;
    for (snap.eventSlice()) |event| {
        if (event.payload == .shot_fired) n += 1;
    }
    return n;
}

test "Windup locks the shot while obstacles keep moving and releases once at the selected power" {
    const cases = [_]struct { power: f32, ticks: u32, dt: f32 = types.FIXED_DT }{
        .{ .power = 0, .ticks = 6 },
        .{ .power = types.DEFAULT_POWER, .ticks = 19 },
        .{ .power = 1, .ticks = 30 },
        .{ .power = 0.75, .ticks = 48, .dt = 1.0 / 120.0 },
    };
    for (cases) |case| {
        var game = try Game.init(testing.allocator, .{ .fixed_dt = case.dt });
        defer game.deinit();
        var hole = makeOpenGoalHole(1, 360, 2);
        hole.block_count = 1;
        hole.blocks[0] = .{
            .half_extents = .{ .x = 10, .y = 20 },
            .motion = .{ .patrol = .{
                .origin = .{ .x = 500, .y = 200 },
                .delta = .{ .y = 100 },
                .freq_hz = 0.4,
                .phase = 0,
            } },
        };
        try game.startPracticeSpec(hole);
        const start_tick = game.stageClock().tick;
        try game.setSniperPose(.{ .power = case.power });
        const muzzle = game.renderSnapshot().previewSlice()[0];
        game.setInput(.{ .fire = true });
        for (0..case.ticks) |i| {
            _ = try game.stepTick();
            const snap = game.renderSnapshot();
            try testing.expect(snap.projectile.active and !snap.projectile.inFlight());
            try testing.expectEqual(muzzle, snap.projectile.pos);
            const elapsed = @as(f32, @floatFromInt(i + 1)) * case.dt;
            try testing.expectApproxEqAbs(elapsed, snap.stage_time, 1e-6);
            const path = hole.blocks[0].motion;
            try testing.expectApproxEqAbs(path.positionAt(elapsed).y, snap.blocks[0].pos.y, 1e-4);
            try testing.expectEqual(0, countReleases(snap));
            try testing.expectEqual(case.power, snap.sniper.power);
            try testing.expectEqual(0, snap.sniper.aim_angle);
            try testing.expectApproxEqAbs(@as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(case.ticks)), snap.projectile.windup_progress.?, 1e-5);
            try game.refreshSnapshot(0.5);
            try testing.expectApproxEqAbs(path.positionAt(elapsed + 0.5 * case.dt).y, snap.blocks[0].pos.y, 1e-4);
            game.setInput(.{ .aim_cw = true, .power_up = true, .fire = true });
        }
        try testing.expectError(error.ShotCommitted, game.setSniperPose(.{ .aim_angle = 0.4 }));
        _ = try game.stepTick();
        const snap = game.renderSnapshot();
        try testing.expect(snap.projectile.inFlight());
        try testing.expectApproxEqAbs(@as(f32, @floatFromInt(case.ticks + 1)) * case.dt, snap.stage_time, 1e-6);
        // The tick snapshot starts at the muzzle. Sample the end of the same tick.
        try testing.expectEqual(muzzle, snap.projectile.pos);
        try game.refreshSnapshot(0.5);
        try testing.expectApproxEqAbs(0.5 * case.dt, snap.projectile.flight_time, 1e-6);
        try game.refreshSnapshot(1);
        try testing.expectApproxEqAbs(muzzle.x + case.dt * types.launchSpeedFromPower(case.power), snap.projectile.pos.x, 1e-4);
        try testing.expectEqual(1, countReleases(snap));
        var recorded_tick: ?u64 = null;
        for (snap.eventSlice()) |ev| {
            if (ev.payload == .shot_fired) recorded_tick = ev.payload.shot_fired.tick;
        }
        try testing.expectEqual(@as(?u64, start_tick + case.ticks), recorded_tick);
        _ = try game.stepTick();
        try testing.expectEqual(case.power, snap.projectile.launch_power);
        try testing.expectEqual(1, snap.strokes_this_hole);
        try testing.expectEqual(1, countReleases(snap));
    }
}

test "Predicted and live shots hit the same point on a target moving during windup" {
    const physics = @import("physics.zig");
    var game = try Game.init(testing.allocator, .{});
    defer game.deinit();
    var hole = makeOpenGoalHole(1, 360, 2);
    // The target crosses the firing line at 0.75 s. An instant launch would miss.
    hole.targets[0].motion = .{ .patrol = .{
        .origin = .{ .x = 300, .y = hole.tee_y },
        .delta = .{ .y = 120 },
        .freq_hz = 0.5,
        .phase = -0.75 * std.math.pi,
    } };
    var buffers: physics.FieldBuffers = .{};
    const field = physics.packHoleBodies(&hole, .{}, &buffers);
    for ([_]f32{ types.DEFAULT_POWER, 1.0 }, [_]usize{ 6, 0 }) |power, wait| {
        try game.startPracticeSpec(hole);
        try game.setSniperPose(.{ .power = power });
        for (0..wait) |_| _ = try game.stepTick();
        const predicted = physics.simulateFromTee(.{
            .tee_y = hole.tee_y,
            .angle = 0,
            .power = power,
            .fire_time = game.stageClock().stage_time,
        }, field, .{});
        try testing.expectEqual(types.ShotOutcome.hit_target, predicted.outcome);
        game.setInput(.{ .fire = true });
        for (0..60) |_| {
            _ = try game.stepTick();
            if (!game.renderSnapshot().projectile.active) break;
        }
        try testing.expectEqual(predicted.outcome, game.runState().last_outcome);
        const trail = game.renderSnapshot().active_trail.slice();
        try testing.expectApproxEqAbs(0, predicted.final_pos.dist(trail[trail.len - 1]), 1e-4);
    }
}

test "Abort during windup emits no release or ghost and restoring resumes the same charge" {
    var game = try initTestGame(testing.allocator);
    defer game.deinit();
    try game.startPracticeSpec(makeOpenGoalHole(1, 360, 2));
    game.setInput(.{ .fire = true });
    for (0..8) |_| _ = try game.stepFrame(types.FIXED_DT);
    var checkpoint: Game.Snapshot = .empty;
    defer checkpoint.deinit(testing.allocator);
    try checkpoint.capture(testing.allocator, &game);
    const before = game.renderSnapshot().projectile;
    game.setInput(.{ .abort_shot = true });
    _ = try game.stepTick();
    const snap = game.renderSnapshot();
    try testing.expect(!snap.projectile.active);
    try testing.expectEqual(1, snap.strokes_this_hole);
    try testing.expectEqual(0, countReleases(snap));
    try testing.expectEqual(0, snap.ghost_count);
    try checkpoint.restore(&game);
    try testing.expectEqual(before, snap.projectile);
    for (8..19) |_| _ = try game.stepFrame(types.FIXED_DT);
    try testing.expectEqual(0, countReleases(snap));
    _ = try game.stepFrame(types.FIXED_DT);
    try testing.expect(snap.projectile.inFlight());
    try testing.expectEqual(1, countReleases(snap));
}

fn stepTickAndAngle(game: *Game) !f32 {
    _ = try game.stepTick();
    try game.refreshSnapshot(1.0);
    return game.renderSnapshot().sniper.aim_angle;
}

test "Game - launcher aiming ramps up on hold, resets on release/reverse/windup, and honors AimParams & Snapshot" {
    var game = try initTestGame(testing.allocator);
    defer game.deinit();

    try game.startPracticeSpec(makeOpenGoalHole(1, 360.0, 2));

    // 1. Default AimParams: small initial tap step, accelerating continuously up to max speed.
    game.setInput(.{ .aim_cw = true });
    const first_step = try stepTickAndAngle(&game);
    try testing.expect(first_step > 0.0);
    try testing.expect(std.math.radiansToDegrees(first_step) < 0.25);

    var prev_angle = first_step;
    var prev_delta = first_step;
    for (1..40) |_| {
        const cur = try stepTickAndAngle(&game);
        const delta = cur - prev_angle;
        try testing.expect(delta >= prev_delta - 1e-6);
        prev_delta = delta;
        prev_angle = cur;
    }
    const max_step = game.aimParams().max_speed * types.FIXED_DT;
    try testing.expectApproxEqAbs(max_step, prev_delta, 1e-5);

    // 2. Reversing direction immediately resets ramp to fine initial step (no overshoot momentum).
    game.setInput(.{ .aim_ccw = true });
    const after_rev = try stepTickAndAngle(&game);
    const rev_delta = prev_angle - after_rev;
    try testing.expectApproxEqAbs(first_step, rev_delta, 1e-6);

    // 3. Releasing resets ramp; holding both directions cancels and resets ramp.
    for (0..25) |_| _ = try game.stepTick();
    try game.refreshSnapshot(1.0);
    const before_cancel = game.renderSnapshot().sniper.aim_angle;
    game.setInput(.{ .aim_ccw = true, .aim_cw = true });
    try testing.expectApproxEqAbs(before_cancel, try stepTickAndAngle(&game), 1e-6);

    game.setInput(.{ .aim_cw = true });
    try testing.expectApproxEqAbs(first_step, (try stepTickAndAngle(&game)) - before_cancel, 1e-6);

    // 4. Snapshot captures & restores mid-ramp state identically.
    for (0..15) |_| _ = try game.stepTick();
    try game.refreshSnapshot(1.0);
    var checkpoint: Game.Snapshot = .empty;
    defer checkpoint.deinit(testing.allocator);
    try checkpoint.capture(testing.allocator, &game);

    const before_next = game.renderSnapshot().sniper.aim_angle;
    const expected_step = (try stepTickAndAngle(&game)) - before_next;
    try testing.expect(expected_step > first_step * 1.5);

    game.setInput(.{});
    _ = try game.stepTick();
    try checkpoint.restore(&game);
    game.setInput(.{ .aim_cw = true });
    try testing.expectApproxEqAbs(expected_step, (try stepTickAndAngle(&game)) - before_next, 1e-6);

    // 5. Firing triggers windup, which resets aim_ramp so post-windup aiming starts fine again.
    try game.setSniperPose(.{ .aim_angle = 0.0, .power = 0.0 });
    game.setInput(.{ .aim_cw = true });
    for (0..30) |_| _ = try game.stepTick();
    game.setInput(.{ .aim_cw = true, .fire = true });
    const locked_angle = try stepTickAndAngle(&game); // commits shot on this tick
    game.setInput(.{ .aim_cw = true });
    const windup = types.windupTicks(0.0, types.FIXED_DT);
    for (0..windup - 1) |_| {
        try testing.expectApproxEqAbs(locked_angle, try stepTickAndAngle(&game), 1e-6);
    }
    // On the release tick, SniperControlSystem still sees windup before ProjectilePhysicsSystem clears it;
    // on the following tick, aiming resumes cleanly from the reset ramp.
    try testing.expectApproxEqAbs(locked_angle, try stepTickAndAngle(&game), 1e-6);
    try testing.expectApproxEqAbs(first_step, (try stepTickAndAngle(&game)) - locked_angle, 1e-6);

    // 6. Varied AimParams (including linear ramp_duration = 0.0) work through setAimParams.
    try game.startPracticeSpec(makeOpenGoalHole(1, 360.0, 2));
    game.setAimParams(.{ .min_speed = 0.4, .max_speed = 1.6, .ramp_duration = 0.0 });
    game.setInput(.{ .aim_cw = true });
    try testing.expectApproxEqAbs(@as(f32, 1.6) * types.FIXED_DT, try stepTickAndAngle(&game), 1e-6);
}

test "Game - wormhole transit preserves live-vs-preview parity across moving obstacles, sub-tick alpha, and non-playing freeze" {
    const physics = @import("physics.zig");
    var game = try Game.init(testing.allocator, .{});
    defer game.deinit();

    var hole: types.HoleSpec = .{
        .hole_index = 1,
        .name = types.HoleName.fromSlice("Moving Transit Parity"),
        .par = 2,
        .tee_y = 360.0,
        .wormhole_count = 1,
        .target_count = 1,
    };
    hole.wormholes[0] = .{
        .pair_id = 0,
        .radius = 24.0,
        .motion_a = .{ .static = .{ .x = 280.0, .y = 360.0 } },
        .motion_b = .{ .patrol = .{
            .origin = .{ .x = 760.0, .y = 260.0 },
            .delta = .{ .x = 0.0, .y = 70.0 },
            .freq_hz = 0.4,
            .phase = 0.2,
        } },
    };
    // Moving target positioned along the post-exit path after windup + 8-tick transit.
    hole.targets[0] = .{
        .radius = 34.0,
        .motion = .{ .patrol = .{
            .origin = .{ .x = 980.0, .y = 290.0 },
            .delta = .{ .x = 0.0, .y = 65.0 },
            .freq_hz = 0.35,
            .phase = 0.0,
        } },
    };

    var bufs: physics.FieldBuffers = .{};
    const field = physics.packHoleBodies(&hole, .{}, &bufs);

    try game.startPracticeSpec(hole);
    try game.setSniperPose(.{ .aim_angle = 0.0, .power = 0.6 });
    const predicted = physics.simulateFromTee(.{
        .tee_y = hole.tee_y,
        .angle = 0.0,
        .power = 0.6,
        .fire_time = game.stageClock().stage_time,
    }, field, .{});
    try testing.expectEqual(@as(u32, 1), predicted.warps_total);

    game.setInput(.{ .fire = true });
    var enter_tick: ?u64 = null;
    var exit_tick: ?u64 = null;
    var enter_seq: ?u64 = null;
    var exit_seq: ?u64 = null;
    var last_seq: u64 = 0;
    var saw_transit_interpolation = false;
    var saw_post_exit_view = false;

    for (0..180) |_| {
        _ = try game.stepTick();
        game.setInput(.{});
        const snap = game.renderSnapshot();
        for (snap.eventSlice()) |ev| {
            if (ev.seq <= last_seq) continue;
            last_seq = ev.seq;
            switch (ev.payload) {
                .warp_entered => {
                    enter_tick = snap.tick;
                    enter_seq = ev.seq;
                },
                .warp_exited => {
                    exit_tick = snap.tick;
                    exit_seq = ev.seq;
                },
                else => {},
            }
        }

        if (snap.projectile.wormhole_transit) |tr0| {
            try testing.expect(!snap.projectile.inFlight());
            try game.refreshSnapshot(0.5);
            const tr_mid = game.renderSnapshot().projectile.wormhole_transit.?;
            try game.refreshSnapshot(1.0);
            const tr_end = game.renderSnapshot().projectile.wormhole_transit.?;
            try testing.expect(tr_mid.progress > tr0.progress);
            try testing.expect(tr_end.progress > tr_mid.progress);

            // Freeze progress when phase is not `.playing` (paused / non-playing state).
            const prev_phase = game.world.stores.run.get().phase;
            game.world.stores.run.getMut().phase = .idle;
            try game.refreshSnapshot(0.9);
            const tr_frozen = game.renderSnapshot().projectile.wormhole_transit.?;
            try testing.expectApproxEqAbs(tr0.progress, tr_frozen.progress, 1e-6);
            game.world.stores.run.getMut().phase = prev_phase;
            try game.refreshSnapshot(0.0);

            saw_transit_interpolation = true;
        } else if (exit_tick != null and snap.projectile.inFlight()) {
            const ex0 = snap.projectile.last_warp_exit.?;
            try game.refreshSnapshot(0.5);
            const ex_mid = game.renderSnapshot().projectile.last_warp_exit.?;
            try testing.expect(ex_mid.since_exit > ex0.since_exit);
            try game.refreshSnapshot(0.0);
            saw_post_exit_view = true;
        }

        if (!game.renderSnapshot().projectile.active and enter_tick != null) break;
    }

    try testing.expect(saw_transit_interpolation);
    try testing.expect(saw_post_exit_view);
    try testing.expect(enter_tick != null and exit_tick != null);
    try testing.expectEqual(@as(u64, types.wormholeTransitTicks(types.FIXED_DT)), exit_tick.? - enter_tick.?);
    try testing.expect(enter_seq.? < exit_seq.?);
    try testing.expectEqual(predicted.outcome, game.runState().last_outcome);

    const trail = game.renderSnapshot().active_trail.slice();
    try testing.expectApproxEqAbs(@as(f32, 0.0), predicted.final_pos.dist(trail[trail.len - 1]), 1e-3);
}

test "Game - aborting mid-wormhole-transit emits no warp_exited or post-exit ghost trail" {
    var game = try initTestGame(testing.allocator);
    defer game.deinit();

    var hole: types.HoleSpec = .{
        .hole_index = 1,
        .name = types.HoleName.fromSlice("Mid-Transit Abort"),
        .par = 2,
        .tee_y = 360.0,
        .wormhole_count = 1,
        .target_count = 1,
    };
    hole.wormholes[0] = .{
        .pair_id = 0,
        .radius = 24.0,
        .motion_a = .{ .static = .{ .x = 260.0, .y = 360.0 } },
        .motion_b = .{ .static = .{ .x = 840.0, .y = 180.0 } },
    };
    hole.targets[0] = .{
        .radius = 26.0,
        .motion = .{ .static = .{ .x = 1040.0, .y = 180.0 } },
    };

    try game.startPracticeSpec(hole);
    try game.setSniperPose(.{ .aim_angle = 0.0, .power = 0.55 });
    game.setInput(.{ .fire = true });

    var entered = false;
    for (0..80) |_| {
        _ = try game.stepTick();
        game.setInput(.{});
        if (game.renderSnapshot().projectile.wormhole_transit != null) {
            entered = true;
            break;
        }
    }
    try testing.expect(entered);

    // Step two more ticks inside transit, then abort before release.
    _ = try game.stepTick();
    _ = try game.stepTick();
    try testing.expect(game.renderSnapshot().projectile.wormhole_transit != null);

    game.setInput(.{ .abort_shot = true });
    _ = try game.stepTick();
    game.setInput(.{});

    const snap = game.renderSnapshot();
    try testing.expect(!snap.projectile.active);
    try testing.expectEqual(types.ShotOutcome.aborted, snap.last_outcome);

    var saw_enter = false;
    var saw_exit = false;
    var saw_abort = false;
    for (snap.eventSlice()) |ev| {
        switch (ev.payload) {
            .warp_entered => saw_enter = true,
            .warp_exited => saw_exit = true,
            .impact => |imp| if (imp.outcome == .aborted) {
                saw_abort = true;
            },
            else => {},
        }
    }
    try testing.expect(saw_enter);
    try testing.expect(!saw_exit);
    try testing.expect(saw_abort);

    // Ghost trail must only contain pre-entry points (all x < 400, nowhere near Mouth B at x = 840).
    try testing.expectEqual(@as(usize, 1), snap.ghost_count);
    for (snap.ghostSlice()[0].slice()) |pt| {
        try testing.expect(pt.x < 400.0);
    }
}
