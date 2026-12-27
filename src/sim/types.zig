//! Core domain types, constants, and math primitives for the headless Gravity Sniper simulation.
const std = @import("std");

/// Canonical logical world space dimensions (16:9 aspect ratio).
pub const WORLD_WIDTH: f32 = 1200.0;
pub const WORLD_HEIGHT: f32 = 720.0;

/// Fixed left-side boundary tee range. Each predetermined hole locks the player
/// to its configured `tee_y` within `[SNIPER_MIN_Y, SNIPER_MAX_Y]` at `x = SNIPER_RAIL_X`.
pub const SNIPER_RAIL_X: f32 = 72.0;
pub const SNIPER_MIN_Y: f32 = 80.0;
pub const SNIPER_MAX_Y: f32 = WORLD_HEIGHT - 80.0;
pub const SNIPER_BARREL_LEN: f32 = 28.0;

/// Aiming angular limits (radians, 0 = straight right, negative = up, positive = down).
pub const AIM_MIN_ANGLE: f32 = -1.25; // ~-71.6 deg
pub const AIM_MAX_ANGLE: f32 = 1.25; // ~+71.6 deg

/// Aiming rotation ramp defaults (radians / sec and ramp-up duration in seconds).
pub const AIM_MIN_ROTATE_SPEED: f32 = 0.20; // ~11.5 deg/s for fine micro-adjustments
pub const AIM_MAX_ROTATE_SPEED: f32 = 2.20; // ~126 deg/s for fast wide sweeps
pub const AIM_RAMP_DURATION: f32 = 0.55; // continuous hold time to reach max speed

/// Pre-set launch power bounds and continuous adjustment rate.
pub const MIN_LAUNCH_SPEED: f32 = 260.0;
pub const MAX_LAUNCH_SPEED: f32 = 860.0;
pub const DEFAULT_POWER: f32 = 0.55;
pub const POWER_ADJUST_RATE: f32 = 0.70; // normalized power units / sec

/// Straight gravity-free aim ray length bounds (scaled strictly by normalized power).
pub const AIM_RAY_MIN_LEN: f32 = 64.0;
pub const AIM_RAY_MAX_LEN: f32 = 300.0;

/// Safe projectile speed bounds when traversing accelerator / decelerator speed zones.
pub const MIN_ZONE_SPEED: f32 = 90.0;
pub const MAX_ZONE_SPEED: f32 = 1400.0;

/// Gravity physics constants (independent wells, softened inverse-square, clamped min/max).
pub const GRAVITY_G: f32 = 3200.0;
pub const GRAVITY_SOFTENING_SQ: f32 = 400.0; // 20^2 avoids near-core singularities
pub const GRAVITY_MIN_ACCEL: f32 = 6.0; // below this magnitude, contribution drops to 0
pub const GRAVITY_MAX_ACCEL: f32 = 5800.0; // upper acceleration clamp per well

/// Runtime-tunable gravity parameters for deterministic simulation & testing.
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

/// Runtime-tunable launcher aiming rotation ramp parameters.
/// Angular speed starts at `min_speed` for easy micro-adjustments and eases up
/// quadratically (`min + (max - min) * u^2`) to `max_speed` over `ramp_duration`.
pub const AimParams = struct {
    min_speed: f32 = AIM_MIN_ROTATE_SPEED,
    max_speed: f32 = AIM_MAX_ROTATE_SPEED,
    ramp_duration: f32 = AIM_RAMP_DURATION,

    pub const defaults: AimParams = .{};

    pub const MIN_SPEED_BOUND: f32 = 0.05;
    pub const MAX_SPEED_BOUND: f32 = 6.0;
    pub const MIN_RAMP_DURATION: f32 = 0.0;
    pub const MAX_RAMP_DURATION: f32 = 3.0;

    pub fn clamped(self: AimParams) AimParams {
        const min_s = std.math.clamp(self.min_speed, MIN_SPEED_BOUND, MAX_SPEED_BOUND);
        const max_s = std.math.clamp(@max(self.max_speed, min_s), MIN_SPEED_BOUND, MAX_SPEED_BOUND);
        return .{
            .min_speed = min_s,
            .max_speed = max_s,
            .ramp_duration = std.math.clamp(self.ramp_duration, MIN_RAMP_DURATION, MAX_RAMP_DURATION),
        };
    }

    pub fn approxEql(a: AimParams, b: AimParams) bool {
        return @abs(a.min_speed - b.min_speed) < 1e-4 and
            @abs(a.max_speed - b.max_speed) < 1e-4 and
            @abs(a.ramp_duration - b.ramp_duration) < 1e-4;
    }

    /// Instantaneous angular speed (rad/s) after holding continuously for `hold_time` seconds.
    pub fn speedAt(self: AimParams, hold_time: f32) f32 {
        const p = self.clamped();
        if (p.ramp_duration <= 0.0 or hold_time >= p.ramp_duration) return p.max_speed;
        const t = @max(@as(f32, 0.0), hold_time);
        const u = t / p.ramp_duration;
        return p.min_speed + (p.max_speed - p.min_speed) * (u * u);
    }

    /// Exact analytical angular displacement (radians, non-negative) integrated over
    /// `[hold_time, hold_time + dt]`, keeping aim motion independent of fixed timestep size.
    pub fn stepDistance(self: AimParams, hold_time: f32, dt: f32) f32 {
        if (dt <= 0.0) return 0.0;
        const p = self.clamped();
        if (p.ramp_duration <= 0.0) return p.max_speed * dt;

        const t0 = @max(@as(f32, 0.0), hold_time);
        const t1 = t0 + dt;
        const a = @min(t0, p.ramp_duration);
        const b = @min(t1, p.ramp_duration);

        var dist: f32 = 0.0;
        if (b > a) {
            const n0 = a / p.ramp_duration;
            const n1 = b / p.ramp_duration;
            const ramp_span = p.max_speed - p.min_speed;
            dist += p.min_speed * (b - a) +
                ramp_span * p.ramp_duration * (n1 * n1 * n1 - n0 * n0 * n0) / 3.0;
        }
        const sat_dt = @max(t1, p.ramp_duration) - @max(t0, p.ramp_duration);
        if (sat_dt > 0.0) {
            dist += p.max_speed * sat_dt;
        }
        return dist;
    }
};

/// Continuous directional hold state for a ramped digital input axis.
/// Releasing or reversing immediately resets the ramp so micro-adjustments
/// never inherit momentum from a prior sweep.
pub const AxisRamp = struct {
    dir: i8 = 0,
    hold_time: f32 = 0.0,

    pub fn reset(self: *AxisRamp) void {
        self.dir = 0;
        self.hold_time = 0.0;
    }

    /// Advances the ramp by `dt` for signed input direction (`< 0`, `0`, `> 0`)
    /// and returns the signed displacement for this tick.
    pub fn step(self: *AxisRamp, dir: i8, dt: f32, params: AimParams) f32 {
        const sign: i8 = std.math.sign(dir);
        if (sign == 0 or dt <= 0.0) {
            self.reset();
            return 0.0;
        }
        if (sign != self.dir) {
            self.dir = sign;
            self.hold_time = 0.0;
        }
        const clamped_params = params.clamped();
        const dist = clamped_params.stepDistance(self.hold_time, dt);
        self.hold_time = @min(self.hold_time + dt, clamped_params.ramp_duration);
        return @as(f32, @floatFromInt(sign)) * dist;
    }
};

/// Fixed-timestep integration constants.
pub const FIXED_DT: f32 = 1.0 / 60.0;
pub const PHYSICS_SUBSTEPS: u32 = 4;
pub const MAX_FLIGHT_SECONDS: f32 = 8.0;
pub const MAX_SUBSTEP_BOUNCES: usize = 4;
pub const WORMHOLE_TRANSIT_SECONDS: f32 = 0.130;

/// Deterministic bounded wormhole passage state shared between `physics.ProjectileState`
/// and ECS `components.Projectile`.
pub const WormholeTransit = struct {
    pair_id: u8,
    entry_endpoint: WormholeEndpoint,
    exit_endpoint: WormholeEndpoint,
    entry_pos: Vec2,
    /// Angle on the entry rim relative to the entry mouth center at contact time.
    entry_angle: f32,
    ticks: u32,
    elapsed: u32 = 0,

    pub fn progress(self: WormholeTransit, alpha: f32) f32 {
        if (self.ticks == 0) return 1.0;
        return std.math.clamp(
            (@as(f32, @floatFromInt(self.elapsed)) + std.math.clamp(alpha, 0.0, 1.0)) /
                @as(f32, @floatFromInt(self.ticks)),
            0.0,
            1.0,
        );
    }
};

/// Course & leaderboard fixed capacity bounds.
pub const MAX_COURSE_HOLES: usize = 32;
pub const MAX_LEADERBOARD_ENTRIES: usize = 10;

/// Fixed capacity bounds for zero-allocation snapshots, collision queries, and trails.
pub const MAX_WELLS: usize = 8;
pub const MAX_REFLECTORS: usize = 12;
pub const MAX_SPEED_ZONES: usize = 8;
pub const MAX_WORMHOLE_PAIRS: usize = 4;
pub const MAX_BLOCKS: usize = 16;
pub const MAX_TARGETS: usize = 4;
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

    pub fn normalize(v: Vec2) Vec2 {
        const l = v.len();
        if (l <= 1e-8) return .{ .x = 1.0, .y = 0.0 };
        return .{ .x = v.x / l, .y = v.y / l };
    }

    pub fn reflect(v: Vec2, normal: Vec2) Vec2 {
        const d = v.dot(normal);
        return .{
            .x = v.x - 2.0 * d * normal.x,
            .y = v.y - 2.0 * d * normal.y,
        };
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

/// Active gameplay mode: ranked 10-hole sequential course vs. unranked practice.
pub const PlayMode = enum(u8) {
    course,
    practice,

    pub fn label(self: PlayMode) []const u8 {
        return switch (self) {
            .course => "Course",
            .practice => "Practice",
        };
    }
};

pub const RunPhase = enum(u8) {
    idle,
    playing,
    hole_clear,
    course_complete,
};

pub const SpeedZoneKind = enum(u8) {
    accelerator,
    decelerator,
};

pub const WormholeEndpoint = enum(u8) {
    a,
    b,

    pub fn opposite(self: WormholeEndpoint) WormholeEndpoint {
        return switch (self) {
            .a => .b,
            .b => .a,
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

/// Gravity well specification: positive `mass` = Black Hole (attractive),
/// negative `mass` = White Hole (repulsive).
pub const WellSpec = struct {
    core_radius: f32,
    mass: f32,
    motion: MotionPath,

    pub fn isWhiteHole(self: WellSpec) bool {
        return self.mass < 0.0;
    }

    pub fn sweptRadius(self: WellSpec) f32 {
        return self.core_radius + self.motion.motionExtent();
    }
};

/// Flat angled elastic reflector panel specification.
pub const ReflectorSpec = struct {
    half_length: f32,
    angle: f32,
    thickness: f32 = 5.0,
    motion: MotionPath,
};

/// Scalar velocity-scaling field zone (accelerator boost zone or decelerator drag nebula).
pub const SpeedZoneSpec = struct {
    kind: SpeedZoneKind,
    shape: ColliderShape,
    /// Exponential speed rate per second (`speed *= exp(±rate * dt)`).
    rate: f32 = 1.6,
    motion: MotionPath,
};

/// Bidirectional paired wormhole portals preserving projectile velocity.
pub const WormholePairSpec = struct {
    pair_id: u8 = 0,
    radius: f32 = 22.0,
    motion_a: MotionPath,
    motion_b: MotionPath,
};

pub const BlockSpec = struct {
    half_extents: Vec2,
    max_hp: u8 = 0,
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

pub const MAX_HOLE_NAME_LEN: usize = 64;
pub const MAX_PACK_ID_LEN: usize = 64;
pub const MAX_PACK_NAME_LEN: usize = 64;

/// Fixed-capacity value-owned ASCII/UTF-8 string safe across POD snapshots,
/// `HoleSpec` copies, and zero-allocation simulation state.
pub fn FixedString(comptime capacity: usize) type {
    return struct {
        const Self = @This();
        buf: [capacity]u8 = @splat(0),
        len: u8 = 0,

        pub const empty: Self = .{};

        pub fn fromSlice(raw: []const u8) Self {
            var out: Self = .{};
            const n = @min(raw.len, capacity);
            @memcpy(out.buf[0..n], raw[0..n]);
            out.len = @intCast(n);
            return out;
        }

        pub fn slice(self: *const Self) []const u8 {
            return self.buf[0..self.len];
        }

        pub fn isEmpty(self: *const Self) bool {
            return self.len == 0;
        }

        pub fn eql(a: *const Self, b: *const Self) bool {
            return std.mem.eql(u8, a.slice(), b.slice());
        }

        pub fn eqlSlice(self: *const Self, other: []const u8) bool {
            return std.mem.eql(u8, self.slice(), other);
        }
    };
}

/// Fixed-capacity value-owned hole name safe across `HoleSpec` and `RenderSnapshot`
/// value copies and heap-loaded `.level.json` documents.
pub const HoleName = FixedString(MAX_HOLE_NAME_LEN);
pub const PackId = FixedString(MAX_PACK_ID_LEN);
pub const PackName = FixedString(MAX_PACK_NAME_LEN);

/// Sanitizes a raw pack identifier to delimiter-safe ASCII characters
/// (`[A-Za-z0-9_.-]`, up to `MAX_PACK_ID_LEN`), falling back to `"pack"` if empty.
pub fn sanitizePackId(raw: []const u8) PackId {
    var out: PackId = .empty;
    for (raw) |ch| {
        if (out.len >= MAX_PACK_ID_LEN) break;
        if (std.ascii.isAlphanumeric(ch) or ch == '_' or ch == '-' or ch == '.') {
            out.buf[out.len] = ch;
            out.len += 1;
        }
    }
    if (out.len == 0) {
        return PackId.fromSlice("pack");
    }
    return out;
}

/// Complete declarative definition of a predetermined Cosmic Golf hole.
pub const HoleSpec = struct {
    hole_index: u32 = 1,
    name: HoleName = HoleName.fromSlice("Hole 1"),
    par: u32 = 3,
    tee_y: f32 = 360.0,

    wells: [MAX_WELLS]WellSpec = undefined,
    well_count: usize = 0,

    reflectors: [MAX_REFLECTORS]ReflectorSpec = undefined,
    reflector_count: usize = 0,

    speed_zones: [MAX_SPEED_ZONES]SpeedZoneSpec = undefined,
    speed_zone_count: usize = 0,

    wormholes: [MAX_WORMHOLE_PAIRS]WormholePairSpec = undefined,
    wormhole_count: usize = 0,

    blocks: [MAX_BLOCKS]BlockSpec = undefined,
    block_count: usize = 0,

    targets: [MAX_TARGETS]TargetSpec = undefined,
    target_count: usize = 0,

    pub fn wellSlice(self: *const HoleSpec) []const WellSpec {
        return self.wells[0..self.well_count];
    }

    pub fn nameSlice(self: *const HoleSpec) []const u8 {
        return self.name.slice();
    }

    pub fn reflectorSlice(self: *const HoleSpec) []const ReflectorSpec {
        return self.reflectors[0..self.reflector_count];
    }

    pub fn speedZoneSlice(self: *const HoleSpec) []const SpeedZoneSpec {
        return self.speed_zones[0..self.speed_zone_count];
    }

    pub fn wormholeSlice(self: *const HoleSpec) []const WormholePairSpec {
        return self.wormholes[0..self.wormhole_count];
    }

    pub fn blockSlice(self: *const HoleSpec) []const BlockSpec {
        return self.blocks[0..self.block_count];
    }

    pub fn targetSlice(self: *const HoleSpec) []const TargetSpec {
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

pub fn windupDuration(power: f32) f32 {
    return 0.1 + 0.4 * std.math.clamp(power, 0, 1);
}

pub fn windupTicks(power: f32, dt: f32) u32 {
    return @intFromFloat(@max(1, @round(windupDuration(power) / dt)));
}

pub fn wormholeTransitTicks(dt: f32) u32 {
    return @intFromFloat(@max(1.0, @round(WORMHOLE_TRANSIT_SECONDS / dt)));
}

pub fn launchSpeedFromPower(power: f32) f32 {
    const p = std.math.clamp(power, 0.0, 1.0);
    return MIN_LAUNCH_SPEED + (MAX_LAUNCH_SPEED - MIN_LAUNCH_SPEED) * p;
}

pub fn aimRayLengthFromPower(power: f32) f32 {
    const p = std.math.clamp(power, 0.0, 1.0);
    return AIM_RAY_MIN_LEN + (AIM_RAY_MAX_LEN - AIM_RAY_MIN_LEN) * p;
}

/// Golf relative-to-par signed delta (`strokes - par`).
pub fn parDelta(strokes: u32, par: u32) i32 {
    return @as(i32, @intCast(strokes)) - @as(i32, @intCast(par));
}

/// Human-readable golf callout for a completed hole score.
pub fn parCallout(strokes: u32, par: u32) []const u8 {
    if (strokes == 1) return "HOLE-IN-ONE!";
    const d = parDelta(strokes, par);
    if (d <= -3) return "ALBATROSS!";
    if (d == -2) return "EAGLE!";
    if (d == -1) return "BIRDIE!";
    if (d == 0) return "PAR";
    if (d == 1) return "BOGEY";
    if (d == 2) return "DOUBLE BOGEY";
    return "OVER PAR";
}

/// Formats a signed par delta as `"E"`, `"-2"`, `"+3"`, etc. into `buf`.
pub fn formatParDelta(buf: []u8, delta: i32) []const u8 {
    if (delta == 0) {
        return std.fmt.bufPrint(buf, "E", .{}) catch "E";
    } else if (delta > 0) {
        return std.fmt.bufPrint(buf, "+{d}", .{delta}) catch "+";
    } else {
        return std.fmt.bufPrint(buf, "{d}", .{delta}) catch "-";
    }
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

test "Power launch speed, straight aim ray scaling, and par scoring helpers" {
    const testing = std.testing;

    try testing.expectApproxEqAbs(MIN_LAUNCH_SPEED, launchSpeedFromPower(-0.2), 1e-4);
    try testing.expectApproxEqAbs(MAX_LAUNCH_SPEED, launchSpeedFromPower(1.5), 1e-4);
    try testing.expectApproxEqAbs((MIN_LAUNCH_SPEED + MAX_LAUNCH_SPEED) * 0.5, launchSpeedFromPower(0.5), 1e-4);

    try testing.expectApproxEqAbs(AIM_RAY_MIN_LEN, aimRayLengthFromPower(0.0), 1e-4);
    try testing.expectApproxEqAbs(AIM_RAY_MAX_LEN, aimRayLengthFromPower(1.0), 1e-4);
    try testing.expect(aimRayLengthFromPower(0.8) > aimRayLengthFromPower(0.3));

    try testing.expectEqual(@as(i32, -2), parDelta(1, 3));
    try testing.expectEqual(@as(i32, 0), parDelta(3, 3));
    try testing.expectEqual(@as(i32, 2), parDelta(5, 3));
    try testing.expectEqualStrings("HOLE-IN-ONE!", parCallout(1, 3));
    try testing.expectEqualStrings("BIRDIE!", parCallout(2, 3));
    try testing.expectEqualStrings("PAR", parCallout(3, 3));
    try testing.expectEqualStrings("BOGEY", parCallout(4, 3));

    var buf: [16]u8 = undefined;
    try testing.expectEqualStrings("E", formatParDelta(&buf, 0));
    try testing.expectEqualStrings("-2", formatParDelta(&buf, -2));
    try testing.expectEqualStrings("+3", formatParDelta(&buf, 3));
}

test "GravityParams - presets and fieldScale" {
    const testing = std.testing;

    try testing.expectApproxEqAbs(@as(f32, 1.0), GravityParams.defaults.fieldScale(), 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 0.5), GravityParams.classic.fieldScale(), 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 1.35 * (5600.0 / 3200.0)), GravityParams.hyper.fieldScale(), 1e-5);

    try testing.expect(GravityParams.approxEql(GravityParams.classic, GravityParams.classic.clamped()));
    try testing.expect(GravityParams.approxEql(GravityParams.defaults, GravityParams.defaults.clamped()));
    try testing.expect(GravityParams.approxEql(GravityParams.hyper, GravityParams.hyper.clamped()));
}

test "sanitizePackId preserves valid IDs, strips delimiters, and falls back when empty" {
    const testing = std.testing;

    try testing.expectEqualStrings("01_black_hole", sanitizePackId("01_black_hole").slice());
    try testing.expectEqualStrings("pack-v1.2", sanitizePackId("pack-v1.2").slice());
    try testing.expectEqualStrings("badidhere", sanitizePackId("bad|id\n\r here").slice());
    try testing.expectEqualStrings("pack", sanitizePackId("").slice());
    try testing.expectEqualStrings("pack", sanitizePackId("||| \n\r\t").slice());
}

test "AimParams & AxisRamp - fine start, smooth ramp, max speed saturation, and dt invariance" {
    const testing = std.testing;
    const p = AimParams.defaults;

    // Clamping enforces bounds and max_speed >= min_speed.
    const bad: AimParams = .{ .min_speed = 1.5, .max_speed = 0.5, .ramp_duration = -2.0 };
    const fixed = bad.clamped();
    try testing.expectApproxEqAbs(@as(f32, 1.5), fixed.min_speed, 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 1.5), fixed.max_speed, 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 0.0), fixed.ramp_duration, 1e-5);

    // Speed eases monotonically from min_speed to max_speed over ramp_duration.
    try testing.expectApproxEqAbs(p.min_speed, p.speedAt(0.0), 1e-5);
    try testing.expect(p.speedAt(p.ramp_duration * 0.5) > p.min_speed);
    try testing.expect(p.speedAt(p.ramp_duration * 0.5) < (p.min_speed + p.max_speed) * 0.5); // quadratic ease-in stays slower early
    try testing.expectApproxEqAbs(p.max_speed, p.speedAt(p.ramp_duration), 1e-5);
    try testing.expectApproxEqAbs(p.max_speed, p.speedAt(p.ramp_duration * 2.0), 1e-5);

    // Single tick at 60 Hz starts near min_speed (sub-degree precision), and later ticks accelerate.
    var ramp60: AxisRamp = .{};
    const d1 = ramp60.step(1, FIXED_DT, p);
    try testing.expect(d1 > 0.0);
    try testing.expect(std.math.radiansToDegrees(d1) < 0.25);

    var prev_d = d1;
    var total60 = d1;
    for (1..60) |_| {
        const d = ramp60.step(1, FIXED_DT, p);
        try testing.expect(d >= prev_d - 1e-6);
        prev_d = d;
        total60 += d;
    }
    // After ramp_duration has elapsed, tick step matches max_speed * dt.
    try testing.expectApproxEqAbs(p.max_speed * FIXED_DT, prev_d, 1e-5);

    // Analytical integration keeps total displacement invariant across fixed timestep sizes (60 Hz vs 120 Hz).
    var ramp120: AxisRamp = .{};
    var total120: f32 = 0.0;
    for (0..120) |_| {
        total120 += ramp120.step(1, FIXED_DT * 0.5, p);
    }
    try testing.expectApproxEqAbs(total60, total120, 1e-4);

    // Immediate direction reversal resets ramp without carrying momentum.
    const rev_d = ramp60.step(-1, FIXED_DT, p);
    try testing.expectApproxEqAbs(-d1, rev_d, 1e-6);

    // Release resets ramp so repeated taps stay fine-grained.
    try testing.expectApproxEqAbs(@as(f32, 0.0), ramp60.step(0, FIXED_DT, p), 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0.0), ramp60.hold_time, 1e-6);
    try testing.expectEqual(@as(i8, 0), ramp60.dir);
    try testing.expectApproxEqAbs(d1, ramp60.step(1, FIXED_DT, p), 1e-6);

    // Zero ramp_duration degenerates cleanly to linear max_speed movement.
    const linear: AimParams = .{ .min_speed = 0.2, .max_speed = 1.5, .ramp_duration = 0.0 };
    var lin_ramp: AxisRamp = .{};
    try testing.expectApproxEqAbs(@as(f32, 1.5) * FIXED_DT, lin_ramp.step(1, FIXED_DT, linear), 1e-6);
}

test "wormholeTransitTicks and WormholeTransit.progress stay bounded across dt values" {
    const testing = std.testing;
    try testing.expectEqual(@as(u32, 8), wormholeTransitTicks(FIXED_DT));
    try testing.expectEqual(@as(u32, 16), wormholeTransitTicks(FIXED_DT * 0.5));
    try testing.expectEqual(@as(u32, 1), wormholeTransitTicks(0.5));

    const tr: WormholeTransit = .{
        .pair_id = 0,
        .entry_endpoint = .a,
        .exit_endpoint = .b,
        .entry_pos = .{ .x = 300.0, .y = 200.0 },
        .entry_angle = std.math.pi,
        .ticks = 8,
        .elapsed = 3,
    };
    try testing.expectApproxEqAbs(@as(f32, 3.0 / 8.0), tr.progress(0.0), 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 3.5 / 8.0), tr.progress(0.5), 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 4.0 / 8.0), tr.progress(1.0), 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 3.0 / 8.0), tr.progress(-0.2), 1e-6);
}
