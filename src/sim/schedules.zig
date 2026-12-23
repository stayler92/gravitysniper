//! Comptime-verified simulation and read-only render schedules for Gravity Sniper.
const std = @import("std");
const ecs = @import("ecs");
const world_mod = @import("world.zig");
const systems = @import("systems.zig");
const render_system = @import("render_system.zig");

pub const SimSchedule = ecs.Schedule(world_mod.GameWorld, world_mod.SimCtx, .{
    ecs.stage(.input, .{
        systems.SniperControlSystem,
    }),
    ecs.stage(.projectile, .{
        systems.ProjectilePhysicsSystem,
    }),
    ecs.stage(.motion, .{
        systems.MotionSystem,
    }),
    ecs.stage(.resolve, .{
        systems.DamageSystem,
        systems.ProjectileImpactSystem,
    }),
    ecs.stage(.objective, .{
        systems.ObjectiveSystem,
    }),
    ecs.stage(.preview, .{
        systems.PreviewSystem,
    }),
});

pub const RenderSchedule = ecs.Schedule(world_mod.GameWorld, world_mod.RenderCtx, .{
    ecs.stage(.render, .{
        render_system.RenderSystem,
    }),
});

comptime {
    // Compile-time guarantee that RenderSchedule can run on `*const GameWorld`.
    std.debug.assert(RenderSchedule.is_read_only);
}
