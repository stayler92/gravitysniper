//! Platform-agnostic read-only render snapshot emitted by `RenderSchedule`.
const types = @import("types.zig");
const components = @import("components.zig");

const Vec2 = types.Vec2;
const PlayMode = types.PlayMode;
const RunPhase = types.RunPhase;
const ShotOutcome = types.ShotOutcome;
const SpeedZoneKind = types.SpeedZoneKind;
const ColliderShape = types.ColliderShape;
const TrailBuffer = components.TrailBuffer;
pub const RenderEvent = components.RenderEvent;
pub const RenderEventPayload = components.RenderEventPayload;

pub const WellView = struct {
    pos: Vec2 = .{},
    core_radius: f32 = 0.0,
    /// Positive = Black Hole (attractive); Negative = White Hole (repulsive).
    mass: f32 = 0.0,
    is_moving: bool = false,

    pub fn isWhiteHole(self: WellView) bool {
        return self.mass < 0.0;
    }
};

pub const ReflectorView = struct {
    pos: Vec2 = .{},
    half_length: f32 = 44.0,
    angle: f32 = 0.0,
    thickness: f32 = 5.0,
    is_moving: bool = false,
};

pub const SpeedZoneView = struct {
    pos: Vec2 = .{},
    kind: SpeedZoneKind = .accelerator,
    shape: ColliderShape = .{ .circle = 60.0 },
    rate: f32 = 1.6,
    is_moving: bool = false,
};

pub const WormholePairView = struct {
    pair_id: u8 = 0,
    pos_a: Vec2 = .{},
    pos_b: Vec2 = .{},
    radius: f32 = 22.0,
    is_moving: bool = false,
};

pub const BlockView = struct {
    pos: Vec2 = .{},
    half_extents: Vec2 = .{},
    hp: u8 = 0,
    max_hp: u8 = 0,
    is_moving: bool = false,

    pub fn hpRatio(self: BlockView) f32 {
        if (self.max_hp == 0) return 0.0;
        return @as(f32, @floatFromInt(self.hp)) / @as(f32, @floatFromInt(self.max_hp));
    }
};

pub const TargetView = struct {
    pos: Vec2 = .{},
    radius: f32 = 0.0,
    hp: u8 = 1,
    max_hp: u8 = 1,
    is_moving: bool = false,
};

pub const SniperView = struct {
    present: bool = false,
    pos: Vec2 = .{},
    tee_y: f32 = 360.0,
    aim_angle: f32 = 0.0,
    power: f32 = types.DEFAULT_POWER,
};

pub const WormholeTransitView = struct {
    pair_id: u8 = 0,
    entry_endpoint: types.WormholeEndpoint = .a,
    exit_endpoint: types.WormholeEndpoint = .b,
    entry_pos: Vec2 = .{},
    entry_angle: f32 = 0.0,
    dir: Vec2 = .{ .x = 1.0, .y = 0.0 },
    progress: f32 = 0.0,
};

pub const LastWarpExitView = struct {
    pair_id: u8 = 0,
    exit_endpoint: types.WormholeEndpoint = .b,
    dir: Vec2 = .{ .x = 1.0, .y = 0.0 },
    since_exit: f32 = 0.0,
};

pub const ProjectileView = struct {
    launch_power: f32 = types.DEFAULT_POWER,
    /// Normalized chamber travel. Null once the ball has left the barrel.
    windup_progress: ?f32 = null,
    /// Active synchronized wormhole transit view. Null outside wormhole passage.
    wormhole_transit: ?WormholeTransitView = null,
    /// Most recent wormhole exit timing and geometry for stateless post-exit visuals.
    last_warp_exit: ?LastWarpExitView = null,
    active: bool = false,
    pos: Vec2 = .{},
    vel: Vec2 = .{},
    flight_time: f32 = 0.0,

    pub fn inFlight(self: ProjectileView) bool {
        return self.active and self.windup_progress == null and self.wormhole_transit == null;
    }
};

/// Flat per-frame read-only view consumed by both `WorldPass` and `UiShell`.
pub const RenderSnapshot = struct {
    alpha: f32 = 0.0,
    tick: u64 = 0,
    stage_time: f32 = 0.0,

    phase: RunPhase = .idle,
    play_mode: PlayMode = .course,
    pack_id: types.PackId = types.PackId.empty,
    pack_name: types.PackName = types.PackName.fromSlice("No Pack Loaded"),
    hole_count: u32 = 0,
    hole_index: u32 = 1,
    hole_name: types.HoleName = types.HoleName.fromSlice("Hole 1"),
    hole_par: u32 = 2,

    strokes_this_hole: u32 = 0,
    total_strokes: u32 = 0,
    holes_completed: u32 = 0,
    hole_strokes: [types.MAX_COURSE_HOLES]u32 = @splat(0),
    hole_pars: [types.MAX_COURSE_HOLES]u32 = @splat(0),
    course_par_completed: u32 = 0,
    course_total_par: u32 = 0,
    remaining_objectives: u32 = 0,
    last_outcome: ShotOutcome = .in_flight,
    score_submitted: bool = false,
    gravity: types.GravityParams = .{},

    sniper: SniperView = .{},
    projectile: ProjectileView = .{},

    wells: [types.MAX_WELLS]WellView = undefined,
    well_count: usize = 0,

    reflectors: [types.MAX_REFLECTORS]ReflectorView = undefined,
    reflector_count: usize = 0,

    speed_zones: [types.MAX_SPEED_ZONES]SpeedZoneView = undefined,
    speed_zone_count: usize = 0,

    wormholes: [types.MAX_WORMHOLE_PAIRS]WormholePairView = undefined,
    wormhole_count: usize = 0,

    blocks: [types.MAX_BLOCKS]BlockView = undefined,
    block_count: usize = 0,

    targets: [types.MAX_TARGETS]TargetView = undefined,
    target_count: usize = 0,

    preview_points: [types.MAX_PREVIEW_POINTS]Vec2 = undefined,
    preview_count: usize = 0,
    preview_outcome: ShotOutcome = .in_flight,

    active_trail: TrailBuffer = .{},
    ghost_trails: [types.MAX_GHOST_TRAILS]TrailBuffer = @splat(.{}),
    ghost_count: usize = 0,

    events: [components.MAX_RENDER_EVENTS]RenderEvent = undefined,
    event_count: usize = 0,

    pub fn reset(self: *RenderSnapshot, alpha: f32) void {
        self.alpha = alpha;
        self.well_count = 0;
        self.reflector_count = 0;
        self.speed_zone_count = 0;
        self.wormhole_count = 0;
        self.block_count = 0;
        self.target_count = 0;
        self.remaining_objectives = 0;
        self.preview_count = 0;
        self.ghost_count = 0;
        self.event_count = 0;
        self.sniper = .{};
        self.projectile = .{};
        self.active_trail.clear();
    }

    pub fn packIdSlice(self: *const RenderSnapshot) []const u8 {
        return self.pack_id.slice();
    }

    pub fn packNameSlice(self: *const RenderSnapshot) []const u8 {
        return self.pack_name.slice();
    }

    pub fn holeNameSlice(self: *const RenderSnapshot) []const u8 {
        return self.hole_name.slice();
    }

    pub fn wellSlice(self: *const RenderSnapshot) []const WellView {
        return self.wells[0..self.well_count];
    }

    pub fn reflectorSlice(self: *const RenderSnapshot) []const ReflectorView {
        return self.reflectors[0..self.reflector_count];
    }

    pub fn speedZoneSlice(self: *const RenderSnapshot) []const SpeedZoneView {
        return self.speed_zones[0..self.speed_zone_count];
    }

    pub fn wormholeSlice(self: *const RenderSnapshot) []const WormholePairView {
        return self.wormholes[0..self.wormhole_count];
    }

    pub fn blockSlice(self: *const RenderSnapshot) []const BlockView {
        return self.blocks[0..self.block_count];
    }

    pub fn targetSlice(self: *const RenderSnapshot) []const TargetView {
        return self.targets[0..self.target_count];
    }

    pub fn previewSlice(self: *const RenderSnapshot) []const Vec2 {
        return self.preview_points[0..self.preview_count];
    }

    pub fn ghostSlice(self: *const RenderSnapshot) []const TrailBuffer {
        return self.ghost_trails[0..self.ghost_count];
    }

    pub fn eventSlice(self: *const RenderSnapshot) []const RenderEvent {
        return self.events[0..self.event_count];
    }
};
