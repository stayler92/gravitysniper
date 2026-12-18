//! Core domain types, constants, and math primitives for the headless Gravity Sniper simulation.
const std = @import("std");

/// Canonical logical world space dimensions (16:9 aspect ratio).
pub const WORLD_WIDTH: f32 = 1200.0;
pub const WORLD_HEIGHT: f32 = 720.0;

/// Sniper vertical rail configuration on the left edge of the playfield.
pub const SNIPER_RAIL_X: f32 = 72.0;
pub const SNIPER_MIN_Y: f32 = 80.0;
pub const SNIPER_MAX_Y: f32 = WORLD_HEIGHT - 80.0;
pub const SNIPER_MOVE_SPEED: f32 = 340.0; // world units / sec
pub const SNIPER_BARREL_LEN: f32 = 28.0;

/// Aiming angular limits (radians, 0 = straight right, negative = up, positive = down).
pub const AIM_MIN_ANGLE: f32 = -1.25; // ~-71.6 deg
pub const AIM_MAX_ANGLE: f32 = 1.25; // ~+71.6 deg
pub const AIM_ROTATE_SPEED: f32 = 1.65; // radians / sec

/// Pre-set launch power bounds and continuous adjustment rate.
pub const MIN_LAUNCH_SPEED: f32 = 260.0;
pub const MAX_LAUNCH_SPEED: f32 = 860.0;
pub const DEFAULT_POWER: f32 = 0.55;
pub const POWER_ADJUST_RATE: f32 = 0.70; // normalized power units / sec

/// Gravity physics constants (independent wells, softened inverse-square, clamped min/max).
pub const GRAVITY_G: f32 = 3200.0;
pub const GRAVITY_SOFTENING_SQ: f32 = 400.0; // 20^2 avoids near-core singularities
pub const GRAVITY_MIN_ACCEL: f32 = 6.0; // below this magnitude, contribution drops to 0
pub const GRAVITY_MAX_ACCEL: f32 = 5800.0; // upper acceleration clamp per well

/// Runtime-tunable gravity parameters for live gameplay experimentation.
pub const GravityParams = struct {
    gravity_g: f32 = GRAVITY_G,
    softening_radius: f32 = @sqrt(GRAVITY_SOFTENING_SQ),
    min_accel: f32 = GRAVITY_MIN_ACCEL,
    max_accel: f32 = GRAVITY_MAX_ACCEL,
    mass_scale: f32 = 1.0,

    pub const defaults: GravityParams = .{};

    /// Classic (1x) preset: softer gravity wells and gentler max pull.
    pub const classic: GravityParams = .{
        .gravity_g = 1600.0,
        .softening_radius = 30.0,
        .min_accel = 6.0,
        .max_accel = 1450.0,
        .mass_scale = 1.0,
    };

    /// Hyper preset: intense gravity curvature and higher acceleration ceiling.
    pub const hyper: GravityParams = .{
        .gravity_g = 5600.0,
        .softening_radius = 16.0,
        .min_accel = 4.0,
        .max_accel = 9000.0,
        .mass_scale = 1.35,
    };

    pub const MIN_GRAVITY_G: f32 = 200.0;
    pub const MAX_GRAVITY_G: f32 = 10000.0;
    pub const MIN_SOFTENING: f32 = 4.0;
    pub const MAX_SOFTENING: f32 = 100.0;
    pub const MIN_CUTOFF_ACCEL: f32 = 0.0;
    pub const MAX_CUTOFF_ACCEL: f32 = 40.0;
    pub const MIN_CAP_ACCEL: f32 = 400.0;
    pub const MAX_CAP_ACCEL: f32 = 12000.0;
    pub const MIN_MASS_SCALE: f32 = 0.25;
    pub const MAX_MASS_SCALE: f32 = 3.0;

    pub fn softeningSq(self: GravityParams) f32 {
        return self.softening_radius * self.softening_radius;
    }

    pub fn effectiveMass(self: GravityParams, base_mass: f32) f32 {
        return base_mass * self.mass_scale;
    }

    /// Dimensionless field strength multiplier relative to `GravityParams.defaults`
    /// combining `mass_scale` and `gravity_g / defaults.gravity_g` (`1.0` at defaults).
    pub fn fieldScale(self: GravityParams) f32 {
        return self.mass_scale * (self.gravity_g / defaults.gravity_g);
    }

    pub fn clamped(self: GravityParams) GravityParams {
        return .{
            .gravity_g = std.math.clamp(self.gravity_g, MIN_GRAVITY_G, MAX_GRAVITY_G),
            .softening_radius = std.math.clamp(self.softening_radius, MIN_SOFTENING, MAX_SOFTENING),
            .min_accel = std.math.clamp(self.min_accel, MIN_CUTOFF_ACCEL, MAX_CUTOFF_ACCEL),
            .max_accel = std.math.clamp(self.max_accel, MIN_CAP_ACCEL, MAX_CAP_ACCEL),
            .mass_scale = std.math.clamp(self.mass_scale, MIN_MASS_SCALE, MAX_MASS_SCALE),
        };
    }

    pub fn approxEql(a: GravityParams, b: GravityParams) bool {
        return @abs(a.gravity_g - b.gravity_g) < 1e-3 and
            @abs(a.softening_radius - b.softening_radius) < 1e-3 and
            @abs(a.min_accel - b.min_accel) < 1e-3 and
            @abs(a.max_accel - b.max_accel) < 1e-3 and
            @abs(a.mass_scale - b.mass_scale) < 1e-3;
    }
};

/// Fixed-timestep integration constants.
pub const FIXED_DT: f32 = 1.0 / 60.0;
pub const PHYSICS_SUBSTEPS: u32 = 4;
pub const MAX_FLIGHT_SECONDS: f32 = 8.0;
pub const SNIPER_PARTIAL_PREVIEW_SECONDS: f32 = 1.9;

/// Fixed capacity bounds for zero-allocation snapshots, collision queries, and trails.
pub const MAX_WELLS: usize = 8;
pub const MAX_BLOCKS: usize = 24;
pub const MAX_TARGETS: usize = 6;
pub const MAX_COLLIDERS: usize = 48;
pub const MAX_PREVIEW_POINTS: usize = 256;
pub const MAX_TRAIL_POINTS: usize = 256;
pub const MAX_GHOST_TRAILS: usize = 1;

pub const Vec2 = struct {
    x: f32 = 0.0,
    y: f32 = 0.0,

    pub fn add(a: Vec2, b: Vec2) Vec2 {
        return .{ .x = a.x + b.x, .y = a.y + b.y };
    }

    pub fn sub(a: Vec2, b: Vec2) Vec2 {
        return .{ .x = a.x - b.x, .y = a.y - b.y };
    }

    pub fn scale(v: Vec2, s: f32) Vec2 {
        return .{ .x = v.x * s, .y = v.y * s };
    }

    pub fn dot(a: Vec2, b: Vec2) f32 {
        return a.x * b.x + a.y * b.y;
    }

    pub fn lenSq(v: Vec2) f32 {
        return v.x * v.x + v.y * v.y;
    }

    pub fn len(v: Vec2) f32 {
        return @sqrt(v.lenSq());
    }

    pub fn distSq(a: Vec2, b: Vec2) f32 {
        return sub(a, b).lenSq();
    }

    pub fn dist(a: Vec2, b: Vec2) f32 {
        return sub(a, b).len();
    }

    pub fn fromAngle(angle: f32, magnitude: f32) Vec2 {
        return .{
            .x = @cos(angle) * magnitude,
            .y = @sin(angle) * magnitude,
        };
    }

    pub fn lerp(a: Vec2, b: Vec2, t: f32) Vec2 {
        return .{
            .x = a.x + (b.x - a.x) * t,
            .y = a.y + (b.y - a.y) * t,
        };
    }
};

/// Selectable difficulty levels governing trajectory assistance, ghost trail retention, and HUD aids.
pub const Difficulty = enum(u8) {
    cadet,
    sniper,
    master,
    blind,

    pub fn label(self: Difficulty) []const u8 {
        return switch (self) {
            .cadet => "Cadet",
            .sniper => "Sniper",
            .master => "Master",
            .blind => "Blind",
        };
    }

    pub fn description(self: Difficulty) []const u8 {
        return switch (self) {
            .cadet => "Full live curve, 1 ghost trail",
            .sniper => "Partial curve preview, 1 ghost trail",
            .master => "Muzzle vector only, 1 faint ghost trail",
            .blind => "No curve or ghost trails, minimal HUD",
        };
    }

    pub fn maxGhostTrails(self: Difficulty) usize {
        return switch (self) {
            .cadet, .sniper, .master => 1,
            .blind => 0,
        };
    }
};

pub const RunPhase = enum(u8) {
    title,
    playing,
    stage_clear,
    paused,
    controls,
};

/// Hand-crafted target + destructible block formation styles.
pub const TemplateKind = enum(u8) {
    front_wall,
    layered_bunker,
    open_vault,
    shutter_gate,
    orbital_guard,
    twin_pods,

    pub fn label(self: TemplateKind) []const u8 {
        return switch (self) {
            .front_wall => "Front Wall",
            .layered_bunker => "Layered Bunker",
            .open_vault => "Open Vault",
            .shutter_gate => "Shutter Gate",
            .orbital_guard => "Orbital Guard",
            .twin_pods => "Twin Pods",
        };
    }
};

/// Deterministic scripted motion path evaluated purely from `stage_time`.
pub const MotionPath = union(enum) {
    static: Vec2,
    patrol: struct {
        origin: Vec2,
        delta: Vec2,
        freq_hz: f32,
        phase: f32,
    },
    orbit: struct {
        center: Vec2,
        radius: f32,
        angular_vel: f32,
        phase: f32,
    },

    pub fn positionAt(self: MotionPath, t: f32) Vec2 {
        return switch (self) {
            .static => |p| p,
            .patrol => |pat| {
                const s = @sin(std.math.tau * pat.freq_hz * t + pat.phase);
                return .{
                    .x = pat.origin.x + pat.delta.x * s,
                    .y = pat.origin.y + pat.delta.y * s,
                };
            },
            .orbit => |orb| {
                const ang = orb.angular_vel * t + orb.phase;
                return .{
                    .x = orb.center.x + @cos(ang) * orb.radius,
                    .y = orb.center.y + @sin(ang) * orb.radius,
                };
            },
        };
    }

    pub fn anchorCenter(self: MotionPath) Vec2 {
        return switch (self) {
            .static => |p| p,
            .patrol => |pat| pat.origin,
            .orbit => |orb| orb.center,
        };
    }

    /// Maximum radial excursion from `anchorCenter()` over all time.
    pub fn motionExtent(self: MotionPath) f32 {
        return switch (self) {
            .static => 0.0,
            .patrol => |pat| pat.delta.len(),
            .orbit => |orb| @abs(orb.radius),
        };
    }

    /// Maximum per-axis excursion from `anchorCenter()` over all time.
    pub fn axisExtent(self: MotionPath) Vec2 {
        return switch (self) {
            .static => .{ .x = 0.0, .y = 0.0 },
            .patrol => |pat| .{ .x = @abs(pat.delta.x), .y = @abs(pat.delta.y) },
            .orbit => |orb| .{ .x = @abs(orb.radius), .y = @abs(orb.radius) },
        };
    }

    pub fn isMoving(self: MotionPath) bool {
        return switch (self) {
            .static => false,
            .patrol => |pat| pat.delta.lenSq() > 0.0 and pat.freq_hz != 0.0,
            .orbit => |orb| orb.radius != 0.0 and orb.angular_vel != 0.0,
        };
    }
};

pub const ColliderShape = union(enum) {
    circle: f32,
    rect: Vec2, // half_extents (hx, hy)
};

pub const WellSpec = struct {
    core_radius: f32,
    mass: f32,
    motion: MotionPath,

    pub fn sweptRadius(self: WellSpec) f32 {
        return self.core_radius + self.motion.motionExtent();
    }
};

pub const BlockSpec = struct {
    half_extents: Vec2,
    max_hp: u8,
    motion: MotionPath,

    pub fn sweptRadius(self: BlockSpec) f32 {
        return self.half_extents.len() + self.motion.motionExtent();
    }
};

pub const TargetSpec = struct {
    radius: f32,
    max_hp: u8 = 1,
    motion: MotionPath,

    pub fn sweptRadius(self: TargetSpec) f32 {
        return self.radius + self.motion.motionExtent();
    }
};

pub const StageSpec = struct {
    seed: u64,
    stage_index: u32,
    attempt_used: u32,
    used_fallback: bool,
    template_kind: TemplateKind = .front_wall,
    sniper_start_y: f32,
    wells: [MAX_WELLS]WellSpec = undefined,
    well_count: usize = 0,
    blocks: [MAX_BLOCKS]BlockSpec = undefined,
    block_count: usize = 0,
    targets: [MAX_TARGETS]TargetSpec = undefined,
    target_count: usize = 0,

    pub fn wellSlice(self: *const StageSpec) []const WellSpec {
        return self.wells[0..self.well_count];
    }

    pub fn blockSlice(self: *const StageSpec) []const BlockSpec {
        return self.blocks[0..self.block_count];
    }

    pub fn targetSlice(self: *const StageSpec) []const TargetSpec {
        return self.targets[0..self.target_count];
    }
};

pub const ShotOutcome = enum(u8) {
    in_flight,
    hit_target,
    hit_block,
    block_destroyed,
    hit_well,
    hit_solid,
    out_of_bounds,
    expired,
    aborted,
};

pub fn launchSpeedFromPower(power: f32) f32 {
    const p = std.math.clamp(power, 0.0, 1.0);
    return MIN_LAUNCH_SPEED + (MAX_LAUNCH_SPEED - MIN_LAUNCH_SPEED) * p;
}

// ====================================================================
// TESTS
// ====================================================================

test "MotionPath - pure time evaluation for static, patrol, and orbit" {
    const testing = std.testing;

    const s = MotionPath{ .static = .{ .x = 100.0, .y = 200.0 } };
    try testing.expect(!s.isMoving());
    try testing.expectApproxEqAbs(@as(f32, 100.0), s.positionAt(5.0).x, 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 0.0), s.motionExtent(), 1e-5);

    const p = MotionPath{ .patrol = .{
        .origin = .{ .x = 500.0, .y = 300.0 },
        .delta = .{ .x = 0.0, .y = 80.0 },
        .freq_hz = 0.25,
        .phase = 0.0,
    } };
    try testing.expect(p.isMoving());
    try testing.expectApproxEqAbs(@as(f32, 300.0), p.positionAt(0.0).y, 1e-4);
    try testing.expectApproxEqAbs(@as(f32, 380.0), p.positionAt(1.0).y, 1e-4);
    try testing.expectApproxEqAbs(@as(f32, 220.0), p.positionAt(3.0).y, 1e-4);

    const o = MotionPath{ .orbit = .{
        .center = .{ .x = 400.0, .y = 360.0 },
        .radius = 50.0,
        .angular_vel = std.math.pi,
        .phase = 0.0,
    } };
    try testing.expect(o.isMoving());
    try testing.expectApproxEqAbs(@as(f32, 450.0), o.positionAt(0.0).x, 1e-4);
    try testing.expectApproxEqAbs(@as(f32, 360.0), o.positionAt(0.0).y, 1e-4);
    try testing.expectApproxEqAbs(@as(f32, 350.0), o.positionAt(1.0).x, 1e-4);
}

test "Difficulty ghost trail cap and pre-set power launch speed" {
    const testing = std.testing;

    try testing.expectEqual(@as(usize, 1), MAX_GHOST_TRAILS);
    try testing.expectEqual(@as(usize, 1), Difficulty.cadet.maxGhostTrails());
    try testing.expectEqual(@as(usize, 1), Difficulty.sniper.maxGhostTrails());
    try testing.expectEqual(@as(usize, 1), Difficulty.master.maxGhostTrails());
    try testing.expectEqual(@as(usize, 0), Difficulty.blind.maxGhostTrails());

    try testing.expectApproxEqAbs(MIN_LAUNCH_SPEED, launchSpeedFromPower(-0.2), 1e-4);
    try testing.expectApproxEqAbs(MAX_LAUNCH_SPEED, launchSpeedFromPower(1.5), 1e-4);
    try testing.expectApproxEqAbs((MIN_LAUNCH_SPEED + MAX_LAUNCH_SPEED) * 0.5, launchSpeedFromPower(0.5), 1e-4);

    const block: BlockSpec = .{
        .half_extents = .{ .x = 12.0, .y = 16.0 },
        .max_hp = 2,
        .motion = .{ .patrol = .{
            .origin = .{ .x = 900.0, .y = 360.0 },
            .delta = .{ .x = 0.0, .y = 40.0 },
            .freq_hz = 0.2,
            .phase = 0.0,
        } },
    };
    try testing.expectApproxEqAbs(@as(f32, 60.0), block.sweptRadius(), 1e-4);
}

test "MotionPath.axisExtent - static, patrol, and orbit per-axis envelopes" {
    const testing = std.testing;

    const s = MotionPath{ .static = .{ .x = 100.0, .y = 200.0 } };
    try testing.expectApproxEqAbs(@as(f32, 0.0), s.axisExtent().x, 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 0.0), s.axisExtent().y, 1e-5);

    const p = MotionPath{ .patrol = .{
        .origin = .{ .x = 500.0, .y = 300.0 },
        .delta = .{ .x = -15.0, .y = 42.0 },
        .freq_hz = 0.25,
        .phase = 0.0,
    } };
    try testing.expectApproxEqAbs(@as(f32, 15.0), p.axisExtent().x, 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 42.0), p.axisExtent().y, 1e-5);

    const o = MotionPath{ .orbit = .{
        .center = .{ .x = 400.0, .y = 360.0 },
        .radius = -50.0,
        .angular_vel = 1.0,
        .phase = 0.0,
    } };
    try testing.expectApproxEqAbs(@as(f32, 50.0), o.axisExtent().x, 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 50.0), o.axisExtent().y, 1e-5);
}

test "GravityParams - presets and fieldScale" {
    const testing = std.testing;

    try testing.expectApproxEqAbs(@as(f32, 1.0), GravityParams.defaults.fieldScale(), 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 0.5), GravityParams.classic.fieldScale(), 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 1.35 * (5600.0 / 3200.0)), GravityParams.hyper.fieldScale(), 1e-5);

    // All presets remain within valid clamped bounds.
    try testing.expect(GravityParams.approxEql(GravityParams.classic, GravityParams.classic.clamped()));
    try testing.expect(GravityParams.approxEql(GravityParams.defaults, GravityParams.defaults.clamped()));
    try testing.expect(GravityParams.approxEql(GravityParams.hyper, GravityParams.hyper.clamped()));

    const scaled: GravityParams = .{ .gravity_g = GRAVITY_G * 2.0, .mass_scale = 1.5 };
    try testing.expectApproxEqAbs(@as(f32, 3.0), scaled.fieldScale(), 1e-5);
}
