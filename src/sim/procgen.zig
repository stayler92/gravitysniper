//! Deterministic seeded procedural stage generator pairing hand-crafted target/block
//! formation templates with clearance- and reachability-verified gravity well layouts.
const std = @import("std");
const types = @import("types.zig");
const physics = @import("physics.zig");
const templates = @import("templates.zig");

const Vec2 = types.Vec2;
const MotionPath = types.MotionPath;
const WellSpec = types.WellSpec;
const StageSpec = types.StageSpec;
const TemplateKind = types.TemplateKind;
const FormationBounds = templates.FormationBounds;

/// Arena zone boundaries in logical `1200 x 720` world coordinates.
pub const FIELD_MIN_X: f32 = 240.0;
pub const FIELD_MAX_X: f32 = 885.0;
pub const FIELD_MIN_Y: f32 = 90.0;
pub const FIELD_MAX_Y: f32 = 630.0;

pub const MIN_WELL_CORRIDOR: f32 = 48.0;
pub const MIN_TARGET_CLEARANCE: f32 = 64.0;
pub const MAX_GEN_ATTEMPTS: u32 = 24;
pub const MIN_REQUIRED_HITS: u32 = 3;
pub const MIN_FUN_FLIGHT_TIME: f32 = 0.25;
pub const MAX_FUN_FLIGHT_TIME: f32 = 6.2;

pub const StageBudget = struct {
    min_wells: usize,
    max_wells: usize,
    moving_wells: usize,
    min_core_radius: f32,
    max_core_radius: f32,
    min_mass: f32,
    max_mass: f32,
    well_speed_scale: f32,

    pub fn forStage(stage_index: u32) StageBudget {
        const s = @max(stage_index, 1);
        if (s == 1) {
            return .{
                .min_wells = 1,
                .max_wells = 2,
                .moving_wells = 0,
                .min_core_radius = 20.0,
                .max_core_radius = 28.0,
                .min_mass = 1800.0,
                .max_mass = 2600.0,
                .well_speed_scale = 0.0,
            };
        } else if (s <= 3) {
            return .{
                .min_wells = 2,
                .max_wells = 3,
                .moving_wells = 0,
                .min_core_radius = 18.0,
                .max_core_radius = 34.0,
                .min_mass = 1700.0,
                .max_mass = 3200.0,
                .well_speed_scale = 0.0,
            };
        } else if (s <= 6) {
            const moving_w: usize = if (s == 4) 1 else 2;
            return .{
                .min_wells = 3,
                .max_wells = 4,
                .moving_wells = moving_w,
                .min_core_radius = 16.0,
                .max_core_radius = 36.0,
                .min_mass = 1600.0,
                .max_mass = 3600.0,
                .well_speed_scale = 0.75 + @as(f32, @floatFromInt(s - 4)) * 0.12,
            };
        } else {
            const extra = s - 7;
            const max_w = @min(@as(usize, 6), 4 + @as(usize, @intCast(extra / 3)));
            const min_w = @min(max_w, 4);
            const moving_w = @min(max_w - 1, 2 + @as(usize, @intCast(extra / 4)));
            const speed_scale = @min(@as(f32, 1.55), 1.05 + @as(f32, @floatFromInt(extra)) * 0.06);
            return .{
                .min_wells = min_w,
                .max_wells = max_w,
                .moving_wells = moving_w,
                .min_core_radius = 16.0,
                .max_core_radius = 40.0,
                .min_mass = 1600.0,
                .max_mass = 4200.0,
                .well_speed_scale = speed_scale,
            };
        }
    }
};

fn mixSeed(run_seed: u64, stage_index: u32, attempt: u32) u64 {
    var h: u64 = run_seed ^ 0x9E37_79B9_7F4A_7C15;
    h ^= (@as(u64, stage_index) << 32) | @as(u64, attempt);
    h = (h ^ (h >> 30)) *% 0xBF58_476D_1CE4_E5B9;
    h = (h ^ (h >> 27)) *% 0x94D0_49BB_1331_11EB;
    return h ^ (h >> 31);
}

fn randRange(rng: std.Random, min_val: f32, max_val: f32) f32 {
    if (max_val <= min_val) return min_val;
    return min_val + rng.float(f32) * (max_val - min_val);
}

/// Validates that a well's swept motion envelope stays inside the interior gravity field,
/// clears the formation's full swept bounding box, and maintains corridor spacing from existing wells.
pub fn wellFitsClearance(candidate: WellSpec, existing: []const WellSpec, formation_bounds: FormationBounds) bool {
    const c = candidate.motion.anchorCenter();
    const sr = candidate.sweptRadius();

    if (c.x - sr < FIELD_MIN_X or c.x + sr > FIELD_MAX_X) return false;
    if (c.y - sr < FIELD_MIN_Y or c.y + sr > FIELD_MAX_Y) return false;

    const min_f_dist = sr + MIN_TARGET_CLEARANCE;
    if (formation_bounds.distanceToPoint(c) < min_f_dist) return false;

    for (existing) |other| {
        const oc = other.motion.anchorCenter();
        const min_w_dist = sr + other.sweptRadius() + MIN_WELL_CORRIDOR;
        if (c.distSq(oc) < min_w_dist * min_w_dist) return false;
    }

    return true;
}

/// Validates every well, block, and target in a `StageSpec` against spatial and clearance rules.
pub fn validateStageClearance(stage: *const StageSpec) bool {
    if (stage.target_count == 0 or stage.target_count > types.MAX_TARGETS) return false;
    if (stage.block_count > types.MAX_BLOCKS) return false;

    const bounds = templates.computeSweptBounds(stage.blockSlice(), stage.targetSlice());
    if (!bounds.fitsInsideArena(16.0)) return false;

    const wells = stage.wellSlice();
    for (wells, 0..) |w, i| {
        if (!wellFitsClearance(w, wells[0..i], bounds)) return false;
    }
    return true;
}

/// Returns true if a non-introductory stage forces meaningful gravity bending near the corridor
/// between the sniper rail and the target formation under `params`.
pub fn passesAntiTriviality(stage: *const StageSpec, params: types.GravityParams) bool {
    if (stage.stage_index < 2) return true;

    const sniper_pos = Vec2{ .x = types.SNIPER_RAIL_X, .y = stage.sniper_start_y };
    const bounds = templates.computeSweptBounds(stage.blockSlice(), stage.targetSlice());
    const formation_center = bounds.center();

    var corridor_influenced = false;
    for (stage.wellSlice()) |w| {
        const wpos = w.motion.positionAt(0.0);
        if (physics.segmentCircleHitT(sniper_pos, formation_center, wpos, w.core_radius + 185.0) != null) {
            corridor_influenced = true;
            break;
        }
    }
    if (!corridor_influenced) return false;

    const direct_delta = formation_center.sub(sniper_pos);
    const direct_angle = std.math.atan2(direct_delta.y, direct_delta.x);

    var g_buf: [types.MAX_WELLS]physics.GravityBody = undefined;
    var c_buf: [types.MAX_COLLIDERS]physics.ColliderBody = undefined;
    const field = physics.packStageBodies(stage, params, &g_buf, &c_buf);

    const straight_shot = physics.simulateShot(
        physics.muzzlePosition(sniper_pos, direct_angle),
        Vec2.fromAngle(direct_angle, types.launchSpeedFromPower(0.65)),
        0.0,
        field,
        .{},
    );
    return straight_shot.outcome != .hit_target;
}

/// Counts distinct trajectories hitting a formation target or outer destructible block across a
/// deterministic probe grid under `params`, returning early once `min_hits` valid shots are found.
pub fn countVerifiedHits(stage: *const StageSpec, params: types.GravityParams, min_hits: u32) u32 {
    var g_buf: [types.MAX_WELLS]physics.GravityBody = undefined;
    var c_buf: [types.MAX_COLLIDERS]physics.ColliderBody = undefined;
    const field = physics.packStageBodies(stage, params, &g_buf, &c_buf);

    const sniper_ys = [_]f32{ stage.sniper_start_y, 200.0, 520.0 };
    const powers = [_]f32{ 0.28, 0.46, 0.64, 0.82, 0.96 };
    const angle_steps: usize = 13;
    const min_ang: f32 = -0.84;
    const max_ang: f32 = 0.84;

    const has_moving = blk: {
        for (stage.wellSlice()) |w| {
            if (w.motion.isMoving()) break :blk true;
        }
        for (stage.blockSlice()) |b| {
            if (b.motion.isMoving()) break :blk true;
        }
        for (stage.targetSlice()) |t| {
            if (t.motion.isMoving()) break :blk true;
        }
        break :blk false;
    };
    const phases_static = [_]f32{0.0};
    const phases_moving = [_]f32{ 0.0, 0.8, 1.6 };
    const phases: []const f32 = if (has_moving) &phases_moving else &phases_static;

    var hits: u32 = 0;
    for (phases) |t0| {
        for (sniper_ys) |sy| {
            const sniper_pos = Vec2{ .x = types.SNIPER_RAIL_X, .y = sy };
            for (0..angle_steps) |ai| {
                const frac = @as(f32, @floatFromInt(ai)) / @as(f32, @floatFromInt(angle_steps - 1));
                const ang = min_ang + (max_ang - min_ang) * frac;
                const muzzle = physics.muzzlePosition(sniper_pos, ang);

                for (powers) |pw| {
                    const vel = Vec2.fromAngle(ang, types.launchSpeedFromPower(pw));
                    const res = physics.simulateShot(
                        muzzle,
                        vel,
                        t0,
                        field,
                        .{ .max_duration = MAX_FUN_FLIGHT_TIME, .record_points = false },
                    );
                    const reached_formation = res.outcome == .hit_target or
                        res.outcome == .hit_block or
                        res.outcome == .block_destroyed;
                    if (reached_formation and
                        res.flight_time >= MIN_FUN_FLIGHT_TIME and
                        res.flight_time <= MAX_FUN_FLIGHT_TIME)
                    {
                        hits += 1;
                        if (hits >= min_hits) return hits;
                    }
                }
            }
        }
    }
    return hits;
}

fn copyFormationToStage(stage: *StageSpec, form: *const templates.Formation) void {
    stage.template_kind = form.kind;
    stage.block_count = form.block_count;
    if (form.block_count > 0) {
        @memcpy(stage.blocks[0..form.block_count], form.blocks[0..form.block_count]);
    }
    stage.target_count = form.target_count;
    if (form.target_count > 0) {
        @memcpy(stage.targets[0..form.target_count], form.targets[0..form.target_count]);
    }
}

fn buildCandidate(
    run_seed: u64,
    stage_index: u32,
    attempt: u32,
    kind: TemplateKind,
    budget: StageBudget,
) ?StageSpec {
    var prng = std.Random.DefaultPrng.init(mixSeed(run_seed, stage_index, attempt));
    const rng = prng.random();

    const sniper_y = randRange(rng, 220.0, 500.0);

    const lim = templates.anchorLimits(kind);
    const anchor: Vec2 = .{
        .x = randRange(rng, lim.min_x, lim.max_x),
        .y = randRange(rng, lim.min_y, lim.max_y),
    };
    const phase_offset = randRange(rng, 0.0, std.math.tau);
    const orbit_cw = rng.boolean();
    const form = templates.instantiate(kind, anchor, stage_index, phase_offset, orbit_cw);
    const formation_bounds = templates.computeSweptBounds(form.blockSlice(), form.targetSlice());

    var stage: StageSpec = .{
        .seed = run_seed,
        .stage_index = stage_index,
        .attempt_used = attempt,
        .used_fallback = false,
        .template_kind = kind,
        .sniper_start_y = sniper_y,
        .well_count = 0,
        .block_count = 0,
        .target_count = 0,
    };
    copyFormationToStage(&stage, &form);

    const desired_wells = if (budget.max_wells > budget.min_wells)
        budget.min_wells + rng.uintLessThan(usize, budget.max_wells - budget.min_wells + 1)
    else
        budget.min_wells;

    const formation_center = formation_bounds.center();

    var w_idx: usize = 0;
    while (w_idx < desired_wells) : (w_idx += 1) {
        const should_move = w_idx < budget.moving_wells;
        var placed = false;

        var tries: u32 = 0;
        while (tries < 40) : (tries += 1) {
            const core_r = randRange(rng, budget.min_core_radius, budget.max_core_radius);
            const size_frac = (core_r - budget.min_core_radius) / @max(@as(f32, 1.0), budget.max_core_radius - budget.min_core_radius);
            const mass_base = budget.min_mass + (budget.max_mass - budget.min_mass) * (0.45 * size_frac + 0.55 * rng.float(f32));

            var motion: MotionPath = undefined;
            if (!should_move) {
                const wx = if (w_idx == 0 and stage_index >= 2 and tries < 18)
                    randRange(rng, 420.0, 720.0)
                else
                    randRange(rng, FIELD_MIN_X + core_r + 4.0, FIELD_MAX_X - core_r - 4.0);
                const wy = if (w_idx == 0 and stage_index >= 2 and tries < 18)
                    std.math.clamp((sniper_y + formation_center.y) * 0.5 + randRange(rng, -95.0, 95.0), FIELD_MIN_Y + core_r + 4.0, FIELD_MAX_Y - core_r - 4.0)
                else
                    randRange(rng, FIELD_MIN_Y + core_r + 4.0, FIELD_MAX_Y - core_r - 4.0);
                motion = .{ .static = .{ .x = wx, .y = wy } };
            } else if (rng.boolean()) {
                const amp = randRange(rng, 42.0, 84.0);
                const pad = core_r + amp + 6.0;
                const wx = randRange(rng, FIELD_MIN_X + pad, FIELD_MAX_X - pad);
                const wy = randRange(rng, FIELD_MIN_Y + pad, FIELD_MAX_Y - pad);
                const dx = randRange(rng, -0.35, 0.35) * amp;
                const dy = @sqrt(@max(@as(f32, 1.0), amp * amp - dx * dx));
                motion = .{ .patrol = .{
                    .origin = .{ .x = wx, .y = wy },
                    .delta = .{ .x = dx, .y = dy },
                    .freq_hz = randRange(rng, 0.14, 0.24) * budget.well_speed_scale,
                    .phase = randRange(rng, 0.0, std.math.tau),
                } };
            } else {
                const orb_r = randRange(rng, 32.0, 58.0);
                const pad = core_r + orb_r + 6.0;
                const wx = randRange(rng, FIELD_MIN_X + pad, FIELD_MAX_X - pad);
                const wy = randRange(rng, FIELD_MIN_Y + pad, FIELD_MAX_Y - pad);
                const dir: f32 = if (rng.boolean()) 1.0 else -1.0;
                motion = .{ .orbit = .{
                    .center = .{ .x = wx, .y = wy },
                    .radius = orb_r,
                    .angular_vel = dir * randRange(rng, 0.65, 1.15) * budget.well_speed_scale,
                    .phase = randRange(rng, 0.0, std.math.tau),
                } };
            }

            const candidate: WellSpec = .{
                .core_radius = core_r,
                .mass = mass_base,
                .motion = motion,
            };
            if (wellFitsClearance(candidate, stage.wells[0..stage.well_count], formation_bounds)) {
                stage.wells[stage.well_count] = candidate;
                stage.well_count += 1;
                placed = true;
                break;
            }
        }

        if (!placed) return null;
    }

    return stage;
}

/// Guaranteed-valid fallback stage scaled to `stage_index` if all random attempts fail.
fn buildFallbackStage(run_seed: u64, stage_index: u32, kind: TemplateKind, budget: StageBudget) StageSpec {
    const form = templates.instantiate(kind, .{ .x = 1072.0, .y = 360.0 }, stage_index, 0.0, true);
    var stage: StageSpec = .{
        .seed = run_seed,
        .stage_index = stage_index,
        .attempt_used = MAX_GEN_ATTEMPTS,
        .used_fallback = true,
        .template_kind = kind,
        .sniper_start_y = 360.0,
        .well_count = 0,
        .block_count = 0,
        .target_count = 0,
    };
    copyFormationToStage(&stage, &form);

    stage.wells[0] = .{
        .core_radius = 24.0,
        .mass = 2200.0,
        .motion = if (budget.moving_wells >= 1) .{
            .patrol = .{
                .origin = .{ .x = 500.0, .y = 260.0 },
                .delta = .{ .x = 0.0, .y = 55.0 },
                .freq_hz = 0.18,
                .phase = 0.0,
            },
        } else .{
            .static = .{ .x = 500.0, .y = 290.0 },
        },
    };
    stage.well_count = 1;

    if (stage_index >= 2) {
        stage.wells[1] = .{
            .core_radius = 20.0,
            .mass = 1900.0,
            .motion = .{ .static = .{ .x = 710.0, .y = 450.0 } },
        };
        stage.well_count = 2;
    }

    return stage;
}

/// Generates a deterministic, rule-compliant, reachability-verified stage for
/// `(run_seed, stage_index, params)`.
pub fn generateStage(run_seed: u64, stage_index: u32, params: types.GravityParams) StageSpec {
    const safe_stage = @max(stage_index, 1);
    const budget = StageBudget.forStage(safe_stage);
    const kind = templates.selectTemplate(run_seed, safe_stage);

    var attempt: u32 = 0;
    while (attempt < MAX_GEN_ATTEMPTS) : (attempt += 1) {
        const candidate = buildCandidate(run_seed, safe_stage, attempt, kind, budget) orelse continue;
        if (!validateStageClearance(&candidate)) continue;
        if (!passesAntiTriviality(&candidate, params)) continue;
        if (countVerifiedHits(&candidate, params, MIN_REQUIRED_HITS) >= MIN_REQUIRED_HITS) {
            return candidate;
        }
    }

    return buildFallbackStage(run_seed, safe_stage, kind, budget);
}

// ====================================================================
// TESTS
// ====================================================================

const testing = std.testing;

test "generateStage - deterministic output for identical seed and stage" {
    const a = generateStage(42_1337, 5, types.GravityParams.defaults);
    const b = generateStage(42_1337, 5, types.GravityParams.defaults);

    try testing.expectEqual(a.seed, b.seed);
    try testing.expectEqual(a.stage_index, b.stage_index);
    try testing.expectEqual(a.template_kind, b.template_kind);
    try testing.expectEqual(a.attempt_used, b.attempt_used);
    try testing.expectEqual(a.well_count, b.well_count);
    try testing.expectEqual(a.block_count, b.block_count);
    try testing.expectEqual(a.target_count, b.target_count);
    try testing.expectEqual(a.sniper_start_y, b.sniper_start_y);

    for (a.wellSlice(), b.wellSlice()) |wa, wb| {
        try testing.expectEqual(wa.core_radius, wb.core_radius);
        try testing.expectEqual(wa.mass, wb.mass);
        try testing.expectEqual(wa.motion.positionAt(1.5).x, wb.motion.positionAt(1.5).x);
        try testing.expectEqual(wa.motion.positionAt(1.5).y, wb.motion.positionAt(1.5).y);
    }
    for (a.blockSlice(), b.blockSlice()) |ba, bb| {
        try testing.expectEqual(ba.max_hp, bb.max_hp);
        try testing.expectEqual(ba.motion.positionAt(1.5).x, bb.motion.positionAt(1.5).x);
        try testing.expectEqual(ba.motion.positionAt(1.5).y, bb.motion.positionAt(1.5).y);
    }
}

test "generateStage - stages 1 to 20 obey clearance, template progression, and reachability" {
    var saw_moving_block = false;
    var stage_idx: u32 = 1;
    while (stage_idx <= 20) : (stage_idx += 1) {
        const st = generateStage(0xCAFE_BABE, stage_idx, types.GravityParams.defaults);

        try testing.expect(validateStageClearance(&st));
        try testing.expect(st.well_count >= 1 and st.well_count <= types.MAX_WELLS);
        try testing.expect(st.target_count >= 1 and st.target_count <= types.MAX_TARGETS);
        try testing.expect(st.block_count >= 3 and st.block_count <= types.MAX_BLOCKS);

        if (stage_idx == 1) {
            try testing.expectEqual(TemplateKind.front_wall, st.template_kind);
            for (st.wellSlice()) |w| try testing.expect(!w.motion.isMoving());
            for (st.blockSlice()) |b| try testing.expect(!b.motion.isMoving());
        }

        if (stage_idx >= 4) {
            for (st.blockSlice()) |b| {
                if (b.motion.isMoving()) saw_moving_block = true;
            }
        }

        if (stage_idx >= 5) {
            var moving_wells: usize = 0;
            for (st.wellSlice()) |w| {
                if (w.motion.isMoving()) moving_wells += 1;
            }
            try testing.expect(moving_wells >= 1);
        }

        try testing.expect(countVerifiedHits(&st, types.GravityParams.defaults, 1) >= 1);
    }

    try testing.expect(saw_moving_block);
}

test "generateStage - multi-seed reachability, anti-triviality, and fallback validity" {
    const seeds = [_]u64{ 1, 99, 2026, 987654321 };
    for (seeds) |seed| {
        for ([_]u32{ 1, 2, 4, 8, 12 }) |stage_idx| {
            const st = generateStage(seed, stage_idx, types.GravityParams.defaults);
            try testing.expect(validateStageClearance(&st));
            try testing.expect(countVerifiedHits(&st, types.GravityParams.defaults, 1) >= 1);
            if (stage_idx >= 2 and !st.used_fallback) {
                try testing.expect(passesAntiTriviality(&st, types.GravityParams.defaults));
            }
        }
    }

    // Explicitly test fallback stage across all 6 templates.
    const all_kinds = [_]TemplateKind{
        .front_wall,
        .layered_bunker,
        .open_vault,
        .shutter_gate,
        .orbital_guard,
        .twin_pods,
    };
    for (all_kinds) |kind| {
        const fb = buildFallbackStage(77, 6, kind, StageBudget.forStage(6));
        try testing.expect(validateStageClearance(&fb));
        try testing.expect(countVerifiedHits(&fb, types.GravityParams.defaults, 1) >= 1);
    }
}

test "generateStage - deterministic and reachable under classic, defaults, and hyper GravityParams presets" {
    const presets = [_]types.GravityParams{
        types.GravityParams.classic,
        types.GravityParams.defaults,
        types.GravityParams.hyper,
    };
    for (presets) |params| {
        for ([_]u32{ 1, 3, 6 }) |stage_idx| {
            const a = generateStage(2026_1211, stage_idx, params);
            const b = generateStage(2026_1211, stage_idx, params);
            try testing.expectEqual(a.attempt_used, b.attempt_used);
            try testing.expectEqual(a.well_count, b.well_count);
            try testing.expectEqual(a.sniper_start_y, b.sniper_start_y);
            try testing.expect(validateStageClearance(&a));
            try testing.expect(countVerifiedHits(&a, params, 1) >= 1);
            if (stage_idx >= 2 and !a.used_fallback) {
                try testing.expect(passesAntiTriviality(&a, params));
            }
        }
    }
}
