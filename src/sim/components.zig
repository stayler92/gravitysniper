//! Pure data orthogonal ECS components, hit events, and singleton resources for Gravity Sniper.
const ecs = @import("ecs");
const types = @import("types.zig");

const Vec2 = types.Vec2;
const Difficulty = types.Difficulty;
const RunPhase = types.RunPhase;
const MotionPath = types.MotionPath;
const StageSpec = types.StageSpec;
const ShotOutcome = types.ShotOutcome;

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

/// Gravitational attractor component (mass only; solid core lives on `Collider`).
pub const GravitySource = struct {
    mass: f32 = 2000.0,
};

/// Generic destructibility component (blocks, targets, or any damageable entity).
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

/// Zero-size tag identifying entities that must all be destroyed to clear a stage.
pub const Objective = struct {};

pub const Projectile = struct {
    flight_time: f32 = 0.0,
    sample_tick: u32 = 0,
};

pub const Sniper = struct {
    aim_angle: f32 = 0.0,
    prev_aim_angle: f32 = 0.0,
    power: f32 = types.DEFAULT_POWER,
};

/// Platform-agnostic gameplay input state fed by any frontend each frame.
pub const SimInput = struct {
    move_up: bool = false,
    move_down: bool = false,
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
    count: usize = 0,

    pub fn clear(self: *TrailBuffer) void {
        self.count = 0;
    }

    pub fn push(self: *TrailBuffer, p: Vec2) void {
        if (self.count < types.MAX_TRAIL_POINTS) {
            self.points[self.count] = p;
            self.count += 1;
        }
    }

    pub fn slice(self: *const TrailBuffer) []const Vec2 {
        return self.points[0..self.count];
    }
};

/// Ring buffer storing the most recent completed shot trail on the current stage.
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

    pub fn trimTo(self: *GhostTrails, max_keep: usize) void {
        const cap = @min(max_keep, types.MAX_GHOST_TRAILS);
        if (self.count <= cap) return;
        const drop = self.count - cap;
        var i: usize = 0;
        while (i < cap) : (i += 1) {
            self.trails[i] = self.trails[i + drop];
        }
        self.count = cap;
    }
};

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
    payload: RenderEventPayload = .{ .stage_loaded = .{ .stage_index = 0 } },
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

/// Tunable runtime simulation configuration (difficulty assistance & gravity tuning parameters).
pub const SimConfig = struct {
    difficulty: Difficulty = .cadet,
    gravity: types.GravityParams = .{},
};

/// Fixed-timestep simulation timing for the active stage.
pub const StageClock = struct {
    tick: u64 = 0,
    stage_time: f32 = 0.0,
};

/// Run and stage progression state owned by the headless simulation.
pub const RunState = struct {
    phase: RunPhase = .title,
    run_seed: u64 = 1,
    stage_index: u32 = 1,

    shots_this_stage: u32 = 0,
    total_shots: u32 = 0,
    stages_cleared: u32 = 0,
    last_outcome: ShotOutcome = .in_flight,

    stage_spec: StageSpec = .{
        .seed = 1,
        .stage_index = 1,
        .attempt_used = 0,
        .used_fallback = false,
        .template_kind = .front_wall,
        .sniper_start_y = 360.0,
        .well_count = 0,
        .block_count = 0,
        .target_count = 0,
    },
};
