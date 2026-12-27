//! ECS World schema and schedule run contexts for Gravity Sniper.
const ecs = @import("ecs");
const components = @import("components.zig");
const snapshot = @import("snapshot.zig");

pub const Stores = struct {
    pos: ecs.SparseSet(components.Position),
    vel: ecs.SparseSet(components.Velocity),
    motion: ecs.SparseSet(components.Motion),
    collider: ecs.SparseSet(components.Collider),
    gravity: ecs.SparseSet(components.GravitySource),
    reflector: ecs.SparseSet(components.Reflector),
    speed_zone: ecs.SparseSet(components.SpeedZone),
    wormhole: ecs.SparseSet(components.Wormhole),
    health: ecs.SparseSet(components.Health),
    objective: ecs.SparseSet(components.Objective),
    projectile: ecs.SparseSet(components.Projectile),
    sniper: ecs.SparseSet(components.Sniper),

    input: ecs.Singleton(components.SimInput),
    sim_config: ecs.Singleton(components.SimConfig),
    clock: ecs.Singleton(components.StageClock),
    run: ecs.Singleton(components.RunState),
    active_trail: ecs.Singleton(components.TrailBuffer),
    ghost_trails: ecs.Singleton(components.GhostTrails),
    preview: ecs.Singleton(components.PreviewCache),
    hits: ecs.Singleton(ecs.EventQueue(components.HitEvent)),
    render_events: ecs.Singleton(components.RenderEvents),
};

pub const GameWorld = ecs.World(.{
    .stores = Stores,
});

pub const SimCtx = struct {
    dt: f32,
};

pub const RenderCtx = struct {
    dt: f32,
    snapshot: *snapshot.RenderSnapshot,
    alpha: f32,
};
