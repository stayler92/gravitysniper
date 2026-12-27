//! Pure data orthogonal ECS components, hit events, and singleton resources for Gravity Sniper.
const ecs = @import("ecs");
const types = @import("types.zig");

const Vec2 = types.Vec2;
const PlayMode = types.PlayMode;
const RunPhase = types.RunPhase;
const MotionPath = types.MotionPath;
const HoleSpec = types.HoleSpec;
const ShotOutcome = types.ShotOutcome;
const SpeedZoneKind = types.SpeedZoneKind;
const WormholeEndpoint = types.WormholeEndpoint;

pub const Position = struct {
    x: f32 = 0.0,
    y: f32 = 0.0,
    prev_x: f32 = 0.0,
    prev_y: f32 = 0.0,

    pub fn init(x: f32, y: f32) Position {
        return .{ .x = x, .y = y, .prev_x = x, .prev_y = y };
    }

    pub fn toVec2(self: Position) Vec2 {
        return .{ .x = self.x, .y = self.y };
    }

    pub fn fromVec2(v: Vec2) Position {
        return .{ .x = v.x, .y = v.y, .prev_x = v.x, .prev_y = v.y };
    }

    pub fn snapshotPrev(self: *Position) void {
        self.prev_x = self.x;
        self.prev_y = self.y;
    }

    pub fn setVec2(self: *Position, v: Vec2) void {
        self.x = v.x;
        self.y = v.y;
    }

    pub fn lerpVec2(self: Position, alpha: f32) Vec2 {
        return .{
            .x = self.prev_x + (self.x - self.prev_x) * alpha,
            .y = self.prev_y + (self.y - self.prev_y) * alpha,
        };
    }
};

pub const Velocity = struct {
    dx: f32 = 0.0,
    dy: f32 = 0.0,

    pub fn toVec2(self: Velocity) Vec2 {
        return .{ .x = self.dx, .y = self.dy };
    }

    pub fn fromVec2(v: Vec2) Velocity {
        return .{ .dx = v.x, .dy = v.y };
    }
};

/// Uniform scripted motion component evaluated analytically from `stage_time`.
pub const Motion = struct {
    path: MotionPath = .{ .static = .{} },
};

pub const ColliderShape = types.ColliderShape;

/// Generic solid collision shape component (circle or axis-aligned rectangle).
pub const Collider = struct {
    shape: ColliderShape = .{ .circle = 20.0 },
};

/// Gravitational well component: `mass > 0` is an attractive Black Hole;
/// `mass < 0` is a repulsive White Hole. Solid lethal core lives on `Collider`.
pub const GravitySource = struct {
    mass: f32 = 2000.0,

    pub fn isWhiteHole(self: GravitySource) bool {
        return self.mass < 0.0;
    }
};

/// Flat angled mirror obstacle that elastically reflects projectiles.
pub const Reflector = struct {
    half_length: f32 = 44.0,
    angle: f32 = 0.0,
    thickness: f32 = 5.0,
};

/// Scalar velocity-scaling field zone (accelerator boost zone or decelerator drag nebula).
pub const SpeedZone = struct {
    kind: SpeedZoneKind = .accelerator,
    shape: ColliderShape = .{ .circle = 60.0 },
    rate: f32 = 1.6,
};

/// One endpoint of a bidirectional paired wormhole.
pub const Wormhole = struct {
    pair_id: u8 = 0,
    endpoint: WormholeEndpoint = .a,
    radius: f32 = 22.0,
};

/// Generic destructibility component (goals or optional damageable entities).
pub const Health = struct {
    current: u8 = 1,
    max: u8 = 1,

    pub fn full(hp: u8) Health {
        const clamped = @max(hp, 1);
        return .{ .current = clamped, .max = clamped };
    }

    pub fn ratio(self: Health) f32 {
        if (self.max == 0) return 0.0;
        return @as(f32, @floatFromInt(self.current)) / @as(f32, @floatFromInt(self.max));
    }
};

/// Zero-size tag identifying entities that must be sunk to clear a hole.
pub const Objective = struct {};

pub const WormholeTransit = types.WormholeTransit;

/// Metadata for the most recent wormhole exit, enabling stateless post-exit visuals.
pub const LastWarpExit = struct {
    pair_id: u8,
    exit_endpoint: WormholeEndpoint,
    dir: Vec2,
    exit_flight_time: f32,
};

pub const Projectile = struct {
    launch_power: f32 = types.DEFAULT_POWER,
    /// Null from the release tick onward, independent of trail sampling.
    windup: ?Windup = null,
    /// Active while traversing a wormhole pair's synchronized aperture fold.
    wormhole_transit: ?WormholeTransit = null,
    /// Metadata for the most recent wormhole release on this shot.
    last_warp_exit: ?LastWarpExit = null,
    flight_time: f32 = 0.0,
    sample_tick: u32 = 0,
    ignore_wormhole_pair: ?u8 = null,
    ignore_wormhole_endpoint: WormholeEndpoint = .a,

    pub const Windup = struct {
        ticks: u32,
        elapsed: u32 = 0,

        pub fn progress(self: Windup, alpha: f32) f32 {
            const previous: f32 = @floatFromInt(self.elapsed -| 1);
            return (previous + alpha) / @as(f32, @floatFromInt(self.ticks));
        }
    };

    pub fn windingUp(active: []const Projectile) bool {
        return active.len != 0 and active[0].windup != null;
    }
};

pub const Sniper = struct {
    tee_y: f32 = 360.0,
    aim_angle: f32 = 0.0,
    prev_aim_angle: f32 = 0.0,
    aim_ramp: types.AxisRamp = .{},
    power: f32 = types.DEFAULT_POWER,
};

/// Platform-agnostic gameplay input state fed by any frontend each frame.
/// Note: player is locked to the hole's predetermined tee (no vertical rail movement).
pub const SimInput = struct {
    aim_ccw: bool = false,
    aim_cw: bool = false,
    power_down: bool = false,
    power_up: bool = false,
    fire: bool = false,
    abort_shot: bool = false,
};

pub const HitKind = enum(u8) {
    collider,
    out_of_bounds,
    expired,
    aborted,
};

/// Inter-system collision / termination event communicated via `EventQueue(HitEvent)`.
pub const HitEvent = struct {
    projectile: ecs.EntityIdType,
    hit_entity: ?ecs.EntityIdType = null,
    pos: Vec2 = .{},
    kind: HitKind,
};

pub const TrailBuffer = struct {
    points: [types.MAX_TRAIL_POINTS]Vec2 = undefined,
    /// When `breaks[i]` is true, renderers skip drawing a connecting segment from `i - 1` to `i`
    /// (used for clean visual discontinuities across wormhole teleports).
    breaks: [types.MAX_TRAIL_POINTS]bool = @splat(false),
    count: usize = 0,

    pub fn clear(self: *TrailBuffer) void {
        self.count = 0;
    }

    pub fn push(self: *TrailBuffer, p: Vec2) void {
        if (self.count < types.MAX_TRAIL_POINTS) {
            self.points[self.count] = p;
            self.breaks[self.count] = false;
            self.count += 1;
        }
    }

    pub fn pushBreak(self: *TrailBuffer, p: Vec2) void {
        if (self.count < types.MAX_TRAIL_POINTS) {
            self.points[self.count] = p;
            self.breaks[self.count] = true;
            self.count += 1;
        }
    }

    pub fn slice(self: *const TrailBuffer) []const Vec2 {
        return self.points[0..self.count];
    }

    pub fn breakSlice(self: *const TrailBuffer) []const bool {
        return self.breaks[0..self.count];
    }
};

/// Ring buffer storing the single most recent completed shot trail on the current hole.
pub const GhostTrails = struct {
    trails: [types.MAX_GHOST_TRAILS]TrailBuffer = @splat(.{}),
    count: usize = 0,

    pub fn clear(self: *GhostTrails) void {
        self.count = 0;
        for (&self.trails) |*t| t.clear();
    }

    pub fn record(self: *GhostTrails, trail: *const TrailBuffer, max_keep: usize) void {
        if (max_keep == 0 or trail.count < 2) return;
        const cap = @min(max_keep, types.MAX_GHOST_TRAILS);

        if (self.count < cap) {
            self.trails[self.count] = trail.*;
            self.count += 1;
        } else {
            var i: usize = 1;
            while (i < cap) : (i += 1) {
                self.trails[i - 1] = self.trails[i];
            }
            self.trails[cap - 1] = trail.*;
            self.count = cap;
        }
    }
};

/// Straight gravity-free aim ray cache (never leaks final outcomes).
pub const PreviewCache = struct {
    points: [types.MAX_PREVIEW_POINTS]Vec2 = undefined,
    count: usize = 0,
    outcome: ShotOutcome = .in_flight,

    pub fn clear(self: *PreviewCache) void {
        self.count = 0;
        self.outcome = .in_flight;
    }

    pub fn slice(self: *const PreviewCache) []const Vec2 {
        return self.points[0..self.count];
    }
};

pub const MAX_RENDER_EVENTS: usize = 16;

pub const RenderEventPayload = union(enum) {
    shot_fired: struct {
        pos: Vec2,
        aim_angle: f32,
        power: f32,
        tick: u64 = 0,
    },
    reflected: struct {
        pos: Vec2,
        normal: Vec2,
    },
    warp_entered: struct {
        pos: Vec2,
        dir: Vec2,
        pair_id: u8,
        endpoint: WormholeEndpoint,
    },
    warp_exited: struct {
        from_pos: Vec2,
        to_pos: Vec2,
        dir: Vec2,
        pair_id: u8,
        endpoint: WormholeEndpoint,
    },
    impact: struct {
        pos: Vec2,
        outcome: ShotOutcome,
    },
    stage_loaded: struct {
        stage_index: u32,
    },
};

pub const RenderEvent = struct {
    seq: u64 = 0,
    payload: RenderEventPayload = .{ .stage_loaded = .{ .stage_index = 1 } },
};

/// Fixed-capacity chronological ring of recent simulation events with strictly monotonic `seq`.
pub const RenderEvents = struct {
    events: [MAX_RENDER_EVENTS]RenderEvent = undefined,
    count: usize = 0,
    next_seq: u64 = 1,

    pub fn push(self: *RenderEvents, payload: RenderEventPayload) u64 {
        const seq = self.next_seq;
        self.next_seq += 1;
        const ev: RenderEvent = .{ .seq = seq, .payload = payload };
        if (self.count < MAX_RENDER_EVENTS) {
            self.events[self.count] = ev;
            self.count += 1;
        } else {
            var i: usize = 1;
            while (i < MAX_RENDER_EVENTS) : (i += 1) {
                self.events[i - 1] = self.events[i];
            }
            self.events[MAX_RENDER_EVENTS - 1] = ev;
        }
        return seq;
    }

    pub fn slice(self: *const RenderEvents) []const RenderEvent {
        return self.events[0..self.count];
    }
};

/// Universal simulation configuration (no difficulty tiers or handicaps).
pub const SimConfig = struct {
    gravity: types.GravityParams = .{},
    aim: types.AimParams = .{},
};

/// Fixed-timestep simulation timing for the active hole.
pub const StageClock = struct {
    tick: u64 = 0,
    stage_time: f32 = 0.0,
};

/// Course & Practice progression state owned by the headless simulation.
pub const RunState = struct {
    phase: RunPhase = .idle,
    play_mode: PlayMode = .course,
    pack_id: types.PackId = types.PackId.empty,
    pack_name: types.PackName = types.PackName.fromSlice("No Pack Loaded"),
    hole_count: u32 = 0,
    hole_index: u32 = 1,

    strokes_this_hole: u32 = 0,
    total_strokes: u32 = 0,
    holes_completed: u32 = 0,
    hole_strokes: [types.MAX_COURSE_HOLES]u32 = @splat(0),
    hole_pars: [types.MAX_COURSE_HOLES]u32 = @splat(0),
    course_par_completed: u32 = 0,
    course_total_par: u32 = 0,
    last_outcome: ShotOutcome = .in_flight,
    score_submitted: bool = false,

    hole_spec: HoleSpec = .{
        .hole_index = 1,
        .name = types.HoleName.fromSlice("Hole 1"),
        .par = 2,
        .tee_y = 360.0,
    },
};
