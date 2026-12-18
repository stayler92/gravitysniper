//! Platform-agnostic read-only render snapshot emitted by `RenderSchedule`.
const types = @import("types.zig");
const components = @import("components.zig");

const Vec2 = types.Vec2;
const Difficulty = types.Difficulty;
const RunPhase = types.RunPhase;
const ShotOutcome = types.ShotOutcome;
const TemplateKind = types.TemplateKind;
const TrailBuffer = components.TrailBuffer;
pub const RenderEvent = components.RenderEvent;
pub const RenderEventPayload = components.RenderEventPayload;

pub const WellView = struct {
    pos: Vec2 = .{},
    core_radius: f32 = 0.0,
    mass: f32 = 0.0,
    is_moving: bool = false,
};

pub const BlockView = struct {
    pos: Vec2 = .{},
    half_extents: Vec2 = .{},
    hp: u8 = 1,
    max_hp: u8 = 1,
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
    aim_angle: f32 = 0.0,
    power: f32 = types.DEFAULT_POWER,
};

pub const ProjectileView = struct {
    active: bool = false,
    pos: Vec2 = .{},
    vel: Vec2 = .{},
    flight_time: f32 = 0.0,
};

/// Flat per-frame read-only view consumed by both `WorldPass` and `UiShell`.
pub const RenderSnapshot = struct {
    alpha: f32 = 0.0,
    tick: u64 = 0,
    stage_time: f32 = 0.0,

    difficulty: Difficulty = .cadet,
    phase: RunPhase = .title,
    run_seed: u64 = 1,
    stage_index: u32 = 1,
    template_kind: TemplateKind = .front_wall,

    shots_this_stage: u32 = 0,
    total_shots: u32 = 0,
    stages_cleared: u32 = 0,
    remaining_objectives: u32 = 0,
    last_outcome: ShotOutcome = .in_flight,
    gravity: types.GravityParams = .{},

    sniper: SniperView = .{},
    projectile: ProjectileView = .{},

    wells: [types.MAX_WELLS]WellView = undefined,
    well_count: usize = 0,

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

    pub fn wellSlice(self: *const RenderSnapshot) []const WellView {
        return self.wells[0..self.well_count];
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
