//! Platform-agnostic Gravity Sniper game harness owning `GameWorld`, `SimSchedule`,
//! `RenderSchedule`, `FixedClock`, and `RenderSnapshot`.
const std = @import("std");
const ecs = @import("ecs");
const sim_log = @import("log.zig");
const types = @import("types.zig");
const procgen = @import("procgen.zig");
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
    initial_seed: u64 = 2026_1211,
};

pub const FrameReport = struct {
    sim_steps: u32,
    alpha: f32,
    tick: u64,
};

pub const Game = struct {
    allocator: std.mem.Allocator,
    world: GameWorld,
    sim_schedule: SimSchedule,
    render_schedule: RenderSchedule,
    clock: ecs.FixedClock,
    snapshot: RenderSnapshot = .{},
    quit_requested: bool = false,
    phase_before_controls: types.RunPhase = .title,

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

        game.world.stores.run.getMut().run_seed = config.initial_seed;
        game.world.stores.run.getMut().phase = .title;
        try game.loadStageSpec(procgen.generateStage(config.initial_seed, 1, game.gravityParams()));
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

    pub fn setDifficulty(self: *Game, difficulty: types.Difficulty) void {
        self.world.stores.sim_config.getMut().difficulty = difficulty;
        self.world.stores.ghost_trails.getMut().trimTo(difficulty.maxGhostTrails());
        self.recomputePreviewNow();
        sim_log.debug(.stage, "difficulty_changed difficulty={s}", .{@tagName(difficulty)});
    }

    pub fn gravityParams(self: *const Game) types.GravityParams {
        return self.simConfig().gravity;
    }

    /// Updates runtime gravity parameters and refreshes the live trajectory preview immediately.
    pub fn setGravityParams(self: *Game, params: types.GravityParams) void {
        const cfg = self.world.stores.sim_config.getMut();
        cfg.gravity = params.clamped();
        self.recomputePreviewNow();
        sim_log.debug(.stage, "gravity_params g={d:.1} soft={d:.1} mass_scale={d:.2}", .{
            cfg.gravity.gravity_g,
            cfg.gravity.softening_radius,
            cfg.gravity.mass_scale,
        });
    }

    fn recomputePreviewNow(self: *Game) void {
        systems.PreviewSystem.run(
            ecs.ReadSingleton(components.SimConfig).init(&self.world.stores.sim_config),
            ecs.ReadSingleton(components.StageClock).init(&self.world.stores.clock),
            ecs.ReadSingleton(components.RunState).init(&self.world.stores.run),
            ecs.WriteSingleton(components.PreviewCache).init(&self.world.stores.preview),
            ecs.Read(components.Sniper).init(&self.world.stores.sniper),
            ecs.Read(components.Position).init(&self.world.stores.pos),
            ecs.Read(components.Motion).init(&self.world.stores.motion),
            ecs.Read(components.Collider).init(&self.world.stores.collider),
            ecs.Read(components.GravitySource).init(&self.world.stores.gravity),
            ecs.Read(components.Health).init(&self.world.stores.health),
            ecs.Read(components.Objective).init(&self.world.stores.objective),
            ecs.Read(components.Projectile).init(&self.world.stores.projectile),
        );
    }

    pub fn setInput(self: *Game, input: components.SimInput) void {
        const dst = self.world.stores.input.getMut();
        const prev_fire = dst.fire;
        const prev_abort = dst.abort_shot;
        dst.* = input;
        // Edge-latch single-frame taps so they are never lost between fixed ticks.
        dst.fire = prev_fire or input.fire;
        dst.abort_shot = prev_abort or input.abort_shot;
    }

    /// Starts a fresh solo sandbox run at Stage 1.
    pub fn startRun(self: *Game, difficulty: types.Difficulty, seed: u64) !void {
        self.world.stores.sim_config.getMut().difficulty = difficulty;
        const rs = self.world.stores.run.getMut();
        rs.run_seed = seed;
        rs.stage_index = 1;
        rs.shots_this_stage = 0;
        rs.total_shots = 0;
        rs.stages_cleared = 0;
        rs.last_outcome = .in_flight;
        rs.phase = .playing;

        sim_log.info(.stage, "run_started seed={d} difficulty={s}", .{ seed, @tagName(difficulty) });

        const spec = procgen.generateStage(seed, 1, self.gravityParams());
        try self.loadStageSpec(spec);
    }

    pub fn restartRun(self: *Game, new_seed: u64) !void {
        try self.startRun(self.simConfig().difficulty, new_seed);
    }

    /// Replays the exact current seeded stage from `stage_time = 0.0`, restoring all blocks and targets.
    pub fn replayStage(self: *Game) !void {
        const rs = self.world.stores.run.getMut();
        rs.shots_this_stage = 0;
        rs.last_outcome = .in_flight;
        rs.phase = .playing;
        const same_spec = rs.stage_spec;
        sim_log.info(.stage, "stage_replay stage={d} seed={d} template={s}", .{
            same_spec.stage_index,
            same_spec.seed,
            @tagName(same_spec.template_kind),
        });
        try self.loadStageSpec(same_spec);
    }

    /// Advances from `.stage_clear` to `stage_index + 1`.
    pub fn continueFromSummary(self: *Game) !void {
        const rs = self.world.stores.run.getMut();
        if (rs.phase != .stage_clear) return;

        rs.stage_index += 1;
        rs.shots_this_stage = 0;
        rs.last_outcome = .in_flight;
        rs.phase = .playing;
        const next_spec = procgen.generateStage(rs.run_seed, rs.stage_index, self.gravityParams());
        try self.loadStageSpec(next_spec);
    }

    pub fn togglePause(self: *Game) void {
        const rs = self.world.stores.run.getMut();
        if (rs.phase == .playing) {
            rs.phase = .paused;
            sim_log.debug(.stage, "phase_changed phase=paused stage={d}", .{rs.stage_index});
        } else if (rs.phase == .paused) {
            rs.phase = .playing;
            sim_log.debug(.stage, "phase_changed phase=playing stage={d}", .{rs.stage_index});
        }
    }

    pub fn openControls(self: *Game) void {
        const rs = self.world.stores.run.getMut();
        if (rs.phase == .title or rs.phase == .paused) {
            self.phase_before_controls = rs.phase;
            rs.phase = .controls;
        } else if (rs.phase == .playing) {
            self.phase_before_controls = .paused;
            rs.phase = .controls;
        }
    }

    pub fn closeControls(self: *Game) void {
        const rs = self.world.stores.run.getMut();
        if (rs.phase == .controls) {
            rs.phase = self.phase_before_controls;
        }
    }

    pub fn returnToTitle(self: *Game) void {
        const rs = self.world.stores.run.getMut();
        rs.phase = .title;
        sim_log.debug(.stage, "phase_changed phase=title", .{});
    }

    /// Replaces active stage entities with orthogonal ECS bundles from `spec` and resets
    /// `stage_time`, trails, hit queue, and live preview.
    pub fn loadStageSpec(self: *Game, spec: types.StageSpec) !void {
        try self.clearStageEntities();

        const rs = self.world.stores.run.getMut();
        rs.stage_spec = spec;
        self.world.stores.clock.getMut().stage_time = 0.0;
        self.world.stores.active_trail.getMut().clear();
        self.world.stores.ghost_trails.getMut().clear();
        self.world.stores.preview.getMut().clear();
        self.world.stores.hits.getMut().clearRetainingCapacity();
        self.world.stores.input.getMut().* = .{};

        // 1. Sniper = Position + Sniper
        _ = try self.world.spawn(.{
            .pos = components.Position.init(types.SNIPER_RAIL_X, spec.sniper_start_y),
            .sniper = components.Sniper{ .power = types.DEFAULT_POWER },
        });

        // 2. Gravity Wells = Position + GravitySource + Collider(.circle) + [Motion]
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

        // 3. Blocks = Position + Collider(.rect) + [Health (when max_hp > 0)] + [Motion]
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

        // 4. Objective Targets = Position + Collider(.circle) + Health + Objective + [Motion]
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
            .stage_index = spec.stage_index,
        } });

        sim_log.info(.stage, "stage_loaded stage={d} seed={d} template={s} wells={d} blocks={d} targets={d} fallback={}", .{
            spec.stage_index,
            spec.seed,
            @tagName(spec.template_kind),
            spec.well_count,
            spec.block_count,
            spec.target_count,
            spec.used_fallback,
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

    /// Advances the fixed-timestep simulation and executes the strictly read-only
    /// `RenderSchedule` into `self.snapshot`.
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
};

// ====================================================================
// TESTS
// ====================================================================

const testing = std.testing;

fn makeSimpleTestStage(seed: u64, stage_index: u32, moving_well: bool) types.StageSpec {
    var spec: types.StageSpec = .{
        .seed = seed,
        .stage_index = stage_index,
        .attempt_used = 0,
        .used_fallback = false,
        .template_kind = .front_wall,
        .sniper_start_y = 360.0,
        .well_count = if (moving_well) 1 else 0,
        .block_count = 0,
        .target_count = 1,
    };
    spec.targets[0] = .{
        .radius = 28.0,
        .max_hp = 1,
        .motion = .{ .static = .{ .x = 900.0, .y = 360.0 } },
    };
    if (moving_well) {
        spec.wells[0] = .{
            .core_radius = 22.0,
            .mass = 1500.0,
            .motion = .{ .patrol = .{
                .origin = .{ .x = 520.0, .y = 180.0 },
                .delta = .{ .x = 0.0, .y = 40.0 },
                .freq_hz = 0.5,
                .phase = 0.0,
            } },
        };
    }
    return spec;
}

fn makeBurrowStage(seed: u64) types.StageSpec {
    var spec: types.StageSpec = .{
        .seed = seed,
        .stage_index = 1,
        .attempt_used = 0,
        .used_fallback = false,
        .template_kind = .front_wall,
        .sniper_start_y = 360.0,
        .well_count = 0,
        .block_count = 1,
        .target_count = 1,
    };
    spec.blocks[0] = .{
        .half_extents = .{ .x = 14.0, .y = 40.0 },
        .max_hp = 2,
        .motion = .{ .static = .{ .x = 600.0, .y = 360.0 } },
    };
    spec.targets[0] = .{
        .radius = 28.0,
        .max_hp = 1,
        .motion = .{ .static = .{ .x = 900.0, .y = 360.0 } },
    };
    return spec;
}

fn makeMultiTargetStage(seed: u64) types.StageSpec {
    var spec: types.StageSpec = .{
        .seed = seed,
        .stage_index = 2,
        .attempt_used = 0,
        .used_fallback = false,
        .template_kind = .twin_pods,
        .sniper_start_y = 260.0,
        .well_count = 0,
        .block_count = 0,
        .target_count = 2,
    };
    spec.targets[0] = .{
        .radius = 26.0,
        .max_hp = 1,
        .motion = .{ .static = .{ .x = 880.0, .y = 260.0 } },
    };
    spec.targets[1] = .{
        .radius = 26.0,
        .max_hp = 1,
        .motion = .{ .static = .{ .x = 880.0, .y = 460.0 } },
    };
    return spec;
}

test "Game - pre-set persistent power, instant fire, abort, and single ghost trail" {
    var game = try Game.init(testing.allocator, .{});
    defer game.deinit();

    try game.startRun(.cadet, 777);
    try game.loadStageSpec(makeSimpleTestStage(777, 1, true));

    const start_y = game.renderSnapshot().sniper.pos.y;
    const start_well_y = game.renderSnapshot().wellSlice()[0].pos.y;
    const start_power = game.renderSnapshot().sniper.power;
    try testing.expectApproxEqAbs(types.DEFAULT_POWER, start_power, 1e-4);

    // Move up, rotate CCW, and raise pre-set power.
    game.setInput(.{ .move_up = true, .aim_ccw = true, .power_up = true });
    for (0..15) |_| _ = try game.stepFrame(types.FIXED_DT);

    const s1 = game.renderSnapshot();
    try testing.expect(s1.sniper.pos.y < start_y);
    try testing.expect(s1.sniper.aim_angle < 0.0);
    try testing.expect(s1.sniper.power > start_power);
    try testing.expect(s1.wellSlice()[0].pos.y != start_well_y);
    try testing.expect(s1.previewSlice().len > 2);
    const chosen_power = s1.sniper.power;

    // Instant fire on single press -> launches immediately and preserves power!
    game.setInput(.{ .fire = true });
    _ = try game.stepFrame(types.FIXED_DT);
    try testing.expect(game.renderSnapshot().projectile.active);
    try testing.expectApproxEqAbs(chosen_power, game.renderSnapshot().sniper.power, 1e-4);

    // Abort shot -> destroys projectile and stores 1 ghost trail.
    game.setInput(.{});
    for (0..6) |_| _ = try game.stepFrame(types.FIXED_DT);
    game.setInput(.{ .abort_shot = true });
    _ = try game.stepFrame(types.FIXED_DT);
    try testing.expect(!game.renderSnapshot().projectile.active);
    try testing.expectEqual(types.ShotOutcome.aborted, game.runState().last_outcome);
    try testing.expectEqual(@as(usize, 1), game.renderSnapshot().ghostSlice().len);

    // Fire a second shot and abort -> still retains strictly 1 ghost trail (latest replaces previous).
    game.setInput(.{ .fire = true });
    _ = try game.stepFrame(types.FIXED_DT);
    game.setInput(.{});
    for (0..6) |_| _ = try game.stepFrame(types.FIXED_DT);
    game.setInput(.{ .abort_shot = true });
    _ = try game.stepFrame(types.FIXED_DT);
    try testing.expectEqual(@as(usize, 1), game.renderSnapshot().ghostSlice().len);
    try testing.expectApproxEqAbs(chosen_power, game.renderSnapshot().sniper.power, 1e-4);

    // Switching to Blind hides ghost trails.
    game.setDifficulty(.blind);
    try game.refreshSnapshot(0.0);
    try testing.expectEqual(@as(usize, 0), game.renderSnapshot().ghostSlice().len);
}

test "Game - unlimited attempts never trigger run-over even after 20 consecutive misses" {
    var game = try Game.init(testing.allocator, .{});
    defer game.deinit();

    try game.startRun(.sniper, 100);
    try game.loadStageSpec(makeSimpleTestStage(100, 1, false));

    for (0..20) |_| {
        game.setInput(.{ .fire = true });
        _ = try game.stepFrame(types.FIXED_DT);
        try testing.expect(game.renderSnapshot().projectile.active);

        game.setInput(.{ .abort_shot = true });
        _ = try game.stepFrame(types.FIXED_DT);
        try testing.expect(!game.renderSnapshot().projectile.active);
        try testing.expectEqual(types.RunPhase.playing, game.runState().phase);
    }

    try testing.expectEqual(@as(u32, 20), game.runState().shots_this_stage);
    try testing.expectEqual(types.RunPhase.playing, game.runState().phase);
}

test "Game - burrowing through destructible block dynamically extends live trajectory preview" {
    var game = try Game.init(testing.allocator, .{});
    defer game.deinit();

    try game.startRun(.cadet, 202);
    try game.loadStageSpec(makeBurrowStage(202));

    // Initial preview stops at the 2-HP block at x=600 (left face x=586).
    const snap0 = game.renderSnapshot().*;
    try testing.expectEqual(@as(usize, 1), snap0.blockSlice().len);
    try testing.expectEqual(@as(u8, 2), snap0.blockSlice()[0].hp);
    try testing.expectEqual(types.ShotOutcome.hit_block, snap0.preview_outcome);
    const preview_end_0 = snap0.previewSlice()[snap0.preview_count - 1];
    try testing.expect(preview_end_0.x < 620.0);

    // Shot 1: hits block -> HP drops 2 -> 1, block survives, preview now shows .block_destroyed.
    game.setInput(.{ .fire = true });
    _ = try game.stepFrame(types.FIXED_DT);
    game.setInput(.{});
    for (0..180) |_| {
        _ = try game.stepFrame(types.FIXED_DT);
        if (!game.renderSnapshot().projectile.active) break;
    }
    const snap1 = game.renderSnapshot().*;
    try testing.expectEqual(types.RunPhase.playing, snap1.phase);
    try testing.expectEqual(types.ShotOutcome.hit_block, snap1.last_outcome);
    try testing.expectEqual(@as(usize, 1), snap1.blockSlice().len);
    try testing.expectEqual(@as(u8, 1), snap1.blockSlice()[0].hp);
    try testing.expectEqual(types.ShotOutcome.block_destroyed, snap1.preview_outcome);

    // Shot 2: destroys block -> block removed, preview immediately extends to target at x=900!
    game.setInput(.{ .fire = true });
    _ = try game.stepFrame(types.FIXED_DT);
    game.setInput(.{});
    for (0..180) |_| {
        _ = try game.stepFrame(types.FIXED_DT);
        if (!game.renderSnapshot().projectile.active) break;
    }
    const snap2 = game.renderSnapshot().*;
    try testing.expectEqual(types.RunPhase.playing, snap2.phase);
    try testing.expectEqual(types.ShotOutcome.block_destroyed, snap2.last_outcome);
    try testing.expectEqual(@as(usize, 0), snap2.blockSlice().len);
    try testing.expectEqual(types.ShotOutcome.hit_target, snap2.preview_outcome);
    const preview_end_2 = snap2.previewSlice()[snap2.preview_count - 1];
    try testing.expect(preview_end_2.x > 850.0);

    // Shot 3: travels through the cleared corridor and destroys target -> stage_clear!
    game.setInput(.{ .fire = true });
    _ = try game.stepFrame(types.FIXED_DT);
    game.setInput(.{});
    for (0..180) |_| {
        _ = try game.stepFrame(types.FIXED_DT);
        if (game.runState().phase == .stage_clear) break;
    }
    try testing.expectEqual(types.RunPhase.stage_clear, game.runState().phase);
    try testing.expectEqual(@as(u32, 0), game.renderSnapshot().remaining_objectives);
    try testing.expectEqual(@as(u32, 1), game.runState().stages_cleared);
}

test "Game - multi-target stage clears only after final objective is destroyed, and replayStage restores full stage" {
    var game = try Game.init(testing.allocator, .{});
    defer game.deinit();

    try game.startRun(.cadet, 303);
    try game.loadStageSpec(makeMultiTargetStage(303));
    try testing.expectEqual(@as(u32, 2), game.renderSnapshot().remaining_objectives);

    // Destroy target 1 at y=260.
    game.setInput(.{ .fire = true });
    _ = try game.stepFrame(types.FIXED_DT);
    game.setInput(.{});
    for (0..180) |_| {
        _ = try game.stepFrame(types.FIXED_DT);
        if (!game.renderSnapshot().projectile.active) break;
    }
    try testing.expectEqual(types.RunPhase.playing, game.runState().phase);
    try testing.expectEqual(@as(u32, 1), game.renderSnapshot().remaining_objectives);

    // Move down to y=460 and destroy target 2 -> stage_clear.
    game.setInput(.{ .move_down = true });
    for (0..36) |_| {
        _ = try game.stepFrame(types.FIXED_DT);
        if (game.renderSnapshot().sniper.pos.y >= 458.0) break;
    }
    game.setInput(.{ .fire = true });
    _ = try game.stepFrame(types.FIXED_DT);
    game.setInput(.{});
    for (0..180) |_| {
        _ = try game.stepFrame(types.FIXED_DT);
        if (game.runState().phase == .stage_clear) break;
    }
    try testing.expectEqual(types.RunPhase.stage_clear, game.runState().phase);
    try testing.expectEqual(@as(u32, 0), game.renderSnapshot().remaining_objectives);

    // Replay restores both targets, resets stage_time and shots_this_stage, and returns to .playing.
    try game.replayStage();
    try testing.expectEqual(types.RunPhase.playing, game.runState().phase);
    try testing.expectEqual(@as(f32, 0.0), game.stageClock().stage_time);
    try testing.expectEqual(@as(u32, 0), game.runState().shots_this_stage);
    try testing.expectEqual(@as(u32, 2), game.renderSnapshot().remaining_objectives);
}

test "Game - RenderSystem interpolates moving wells and moving blocks at alpha = 0.5 with zero drift when paused" {
    var game = try Game.init(testing.allocator, .{});
    defer game.deinit();

    try game.startRun(.cadet, 404);
    var stage = makeSimpleTestStage(404, 1, true);
    stage.block_count = 1;
    stage.blocks[0] = .{
        .half_extents = .{ .x = 12.0, .y = 24.0 },
        .max_hp = 2,
        .motion = .{ .patrol = .{
            .origin = .{ .x = 760.0, .y = 360.0 },
            .delta = .{ .x = 0.0, .y = 50.0 },
            .freq_hz = 0.5,
            .phase = 0.0,
        } },
    };
    try game.loadStageSpec(stage);

    game.setInput(.{ .move_down = true, .aim_cw = true });
    for (0..8) |_| _ = try game.stepFrame(types.FIXED_DT);
    game.setInput(.{ .move_down = true, .aim_cw = true, .fire = true });
    _ = try game.stepFrame(types.FIXED_DT);
    game.setInput(.{ .move_down = true, .aim_cw = true });
    for (0..3) |_| _ = try game.stepFrame(types.FIXED_DT);

    try game.refreshSnapshot(0.0);
    const s0 = game.renderSnapshot().*;
    try game.refreshSnapshot(0.5);
    const s_half = game.renderSnapshot().*;
    try game.refreshSnapshot(1.0);
    const s1 = game.renderSnapshot().*;

    try testing.expect(s_half.wellSlice()[0].pos.y != s0.wellSlice()[0].pos.y);
    try testing.expect(s_half.wellSlice()[0].pos.y != s1.wellSlice()[0].pos.y);
    try testing.expect(s_half.blockSlice()[0].pos.y != s0.blockSlice()[0].pos.y);
    try testing.expect(s_half.blockSlice()[0].pos.y != s1.blockSlice()[0].pos.y);
    try testing.expectApproxEqAbs((s0.sniper.pos.y + s1.sniper.pos.y) * 0.5, s_half.sniper.pos.y, 1e-4);
    try testing.expectApproxEqAbs((s0.projectile.pos.x + s1.projectile.pos.x) * 0.5, s_half.projectile.pos.x, 1e-3);

    game.togglePause();
    try testing.expectEqual(types.RunPhase.paused, game.runState().phase);
    try game.refreshSnapshot(0.0);
    const p0 = game.renderSnapshot().*;
    try game.refreshSnapshot(0.5);
    const p_half = game.renderSnapshot().*;

    try testing.expectEqual(p0.wellSlice()[0].pos.y, p_half.wellSlice()[0].pos.y);
    try testing.expectEqual(p0.blockSlice()[0].pos.y, p_half.blockSlice()[0].pos.y);
    try testing.expectEqual(p0.sniper.pos.y, p_half.sniper.pos.y);
    try testing.expectEqual(p0.projectile.pos.x, p_half.projectile.pos.x);
}

test "Game - cross-system sim_log emits structured trace across stage, sniper, physics, damage, impact, and objective" {
    if (comptime !sim_log.compiled_in) return;

    const LogCapture = struct {
        var saw_stage: bool = false;
        var saw_sniper: bool = false;
        var saw_physics: bool = false;
        var saw_damage: bool = false;
        var saw_impact: bool = false;
        var saw_objective: bool = false;

        fn reset() void {
            saw_stage = false;
            saw_sniper = false;
            saw_physics = false;
            saw_damage = false;
            saw_impact = false;
            saw_objective = false;
        }

        fn sink(_: sim_log.Level, cat: sim_log.Category, msg: []const u8) void {
            switch (cat) {
                .stage => if (std.mem.indexOf(u8, msg, "stage_loaded") != null) {
                    saw_stage = true;
                },
                .sniper => if (std.mem.indexOf(u8, msg, "shot_fired") != null) {
                    saw_sniper = true;
                },
                .physics => if (std.mem.indexOf(u8, msg, "hit ") != null) {
                    saw_physics = true;
                },
                .damage => if (std.mem.indexOf(u8, msg, "destroyed ") != null) {
                    saw_damage = true;
                },
                .impact => if (std.mem.indexOf(u8, msg, "resolved ") != null) {
                    saw_impact = true;
                },
                .objective => if (std.mem.indexOf(u8, msg, "stage_clear") != null) {
                    saw_objective = true;
                },
                else => {},
            }
        }
    };

    const prev_level = sim_log.getLevel();
    const prev_cats = sim_log.getCategories();
    defer {
        sim_log.setSink(null);
        sim_log.setCategories(prev_cats);
        sim_log.setLevel(prev_level);
    }

    LogCapture.reset();
    sim_log.setCategories(.all);
    sim_log.setSink(LogCapture.sink);
    sim_log.setLevel(.debug);

    var game = try Game.init(testing.allocator, .{});
    defer game.deinit();

    try game.startRun(.cadet, 505);
    try game.loadStageSpec(makeSimpleTestStage(505, 1, false));

    game.setInput(.{ .fire = true });
    _ = try game.stepFrame(types.FIXED_DT);
    game.setInput(.{});
    for (0..180) |_| {
        _ = try game.stepFrame(types.FIXED_DT);
        if (game.runState().phase == .stage_clear) break;
    }

    try testing.expectEqual(types.RunPhase.stage_clear, game.runState().phase);
    try testing.expect(LogCapture.saw_stage);
    try testing.expect(LogCapture.saw_sniper);
    try testing.expect(LogCapture.saw_physics);
    try testing.expect(LogCapture.saw_damage);
    try testing.expect(LogCapture.saw_impact);
    try testing.expect(LogCapture.saw_objective);
}

test "Game - setGravityParams updates live trajectory preview and effective snapshot well mass" {
    var game = try Game.init(testing.allocator, .{});
    defer game.deinit();

    try game.startRun(.cadet, 606);
    try game.loadStageSpec(makeSimpleTestStage(606, 1, true));

    const snap0 = game.renderSnapshot().*;
    const base_mass = snap0.wellSlice()[0].mass;
    const base_preview_end = snap0.previewSlice()[snap0.preview_count - 1];

    game.setGravityParams(.{
        .gravity_g = 7200.0,
        .softening_radius = 15.0,
        .min_accel = 2.0,
        .max_accel = 9000.0,
        .mass_scale = 2.0,
    });
    try game.refreshSnapshot(0.0);

    const snap1 = game.renderSnapshot().*;
    try testing.expectApproxEqAbs(@as(f32, 7200.0), snap1.gravity.gravity_g, 1e-3);
    try testing.expectApproxEqAbs(base_mass, snap1.wellSlice()[0].mass, 1e-3);
    try testing.expectApproxEqAbs(base_mass * 2.0, snap1.gravity.effectiveMass(snap1.wellSlice()[0].mass), 1e-3);
    const new_preview_end = snap1.previewSlice()[snap1.preview_count - 1];
    try testing.expect(new_preview_end.dist(base_preview_end) > 1.0);
}

test "Game - immediate preview recomputation matches PreviewSystem across playing, active-projectile, and non-playing phases" {
    var game = try Game.init(testing.allocator, .{});
    defer game.deinit();

    // During .title (non-.playing), preview cache must stay empty just like PreviewSystem.
    try testing.expectEqual(types.RunPhase.title, game.runState().phase);
    try testing.expectEqual(@as(usize, 0), game.renderSnapshot().previewSlice().len);
    game.setGravityParams(types.GravityParams.hyper);
    try game.refreshSnapshot(0.0);
    try testing.expectEqual(@as(usize, 0), game.renderSnapshot().previewSlice().len);

    // During .playing with no active projectile, immediate recomputation matches scheduled PreviewSystem.
    try game.startRun(.cadet, 707);
    try game.loadStageSpec(makeSimpleTestStage(707, 1, true));
    game.setGravityParams(types.GravityParams.classic);
    const immediate_count = game.world.stores.preview.get().count;
    const immediate_outcome = game.world.stores.preview.get().outcome;
    const immediate_last = game.world.stores.preview.get().points[immediate_count - 1];
    try testing.expect(immediate_count > 2);

    // Pausing and changing difficulty clears preview just like PreviewSystem.
    game.togglePause();
    game.setDifficulty(.sniper);
    try testing.expectEqual(@as(usize, 0), game.world.stores.preview.get().count);

    // Resuming and changing back to .cadet restores the exact same preview.
    game.togglePause();
    game.setDifficulty(.cadet);
    try testing.expectEqual(immediate_count, game.world.stores.preview.get().count);
    try testing.expectEqual(immediate_outcome, game.world.stores.preview.get().outcome);
    try testing.expectEqual(immediate_last.x, game.world.stores.preview.get().points[immediate_count - 1].x);
    try testing.expectEqual(immediate_last.y, game.world.stores.preview.get().points[immediate_count - 1].y);

    // While a projectile is in flight, calling setGravityParams / setDifficulty keeps preview empty.
    game.setInput(.{ .fire = true });
    _ = try game.stepFrame(types.FIXED_DT);
    try testing.expect(game.renderSnapshot().projectile.active);
    game.setGravityParams(types.GravityParams.defaults);
    try testing.expectEqual(@as(usize, 0), game.world.stores.preview.get().count);
}

test "Game - indestructible solid collider classifies as hit_solid in preview, live impact, and BlockView" {
    var game = try Game.init(testing.allocator, .{});
    defer game.deinit();

    try game.startRun(.cadet, 808);
    var stage = makeBurrowStage(808);
    stage.blocks[0].max_hp = 0; // indestructible armored solid (spawned without Health)
    try game.loadStageSpec(stage);

    const snap0 = game.renderSnapshot().*;
    try testing.expectEqual(@as(usize, 1), snap0.blockSlice().len);
    try testing.expectEqual(@as(u8, 0), snap0.blockSlice()[0].hp);
    try testing.expectEqual(@as(u8, 0), snap0.blockSlice()[0].max_hp);
    try testing.expectEqual(types.ShotOutcome.hit_solid, snap0.preview_outcome);

    // Fire directly into the indestructible solid -> terminates as .hit_solid without destroying it.
    game.setInput(.{ .fire = true });
    _ = try game.stepFrame(types.FIXED_DT);
    game.setInput(.{});
    for (0..180) |_| {
        _ = try game.stepFrame(types.FIXED_DT);
        if (!game.renderSnapshot().projectile.active) break;
    }

    const snap1 = game.renderSnapshot().*;
    try testing.expectEqual(types.RunPhase.playing, snap1.phase);
    try testing.expectEqual(types.ShotOutcome.hit_solid, snap1.last_outcome);
    try testing.expectEqual(@as(usize, 1), snap1.blockSlice().len);
    try testing.expectEqual(@as(u8, 0), snap1.blockSlice()[0].max_hp);

    // Confirm latest impact RenderEvent carries .hit_solid (not .hit_well).
    var saw_hit_solid = false;
    for (snap1.eventSlice()) |ev| {
        if (ev.payload == .impact and ev.payload.impact.outcome == .hit_solid) {
            saw_hit_solid = true;
        }
    }
    try testing.expect(saw_hit_solid);
}

test "Game - SimConfig, StageClock, RunState, and shell flags have decoupled lifecycles" {
    var game = try Game.init(testing.allocator, .{});
    defer game.deinit();

    // Non-ECS shell flags work independently of ECS stores.
    try testing.expect(!game.shouldQuit());
    game.openControls();
    try testing.expectEqual(types.RunPhase.controls, game.runState().phase);
    game.closeControls();
    try testing.expectEqual(types.RunPhase.title, game.runState().phase);
    game.requestQuit();
    try testing.expect(game.shouldQuit());

    try game.startRun(.sniper, 909);
    try game.loadStageSpec(makeSimpleTestStage(909, 1, true));

    const cfg_before_tick = game.simConfig().*;
    _ = try game.stepFrame(types.FIXED_DT);
    try testing.expectEqual(@as(u64, 1), game.stageClock().tick);
    try testing.expect(game.stageClock().stage_time > 0.0);
    // Advancing simulation clock does not mutate SimConfig.
    try testing.expectEqual(cfg_before_tick.difficulty, game.simConfig().difficulty);
    try testing.expect(types.GravityParams.approxEql(cfg_before_tick.gravity, game.simConfig().gravity));

    const clock_before_cfg = game.stageClock().*;
    game.setGravityParams(types.GravityParams.hyper);
    // Updating SimConfig does not mutate StageClock.
    try testing.expectEqual(clock_before_cfg.tick, game.stageClock().tick);
    try testing.expectEqual(clock_before_cfg.stage_time, game.stageClock().stage_time);
    try testing.expect(types.GravityParams.approxEql(types.GravityParams.hyper, game.simConfig().gravity));
}
