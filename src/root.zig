//! Public module surface for `gravity_sniper` (strictly headless, `zecs`-only).
const std = @import("std");

pub const log = @import("sim/log.zig");
pub const types = @import("sim/types.zig");
pub const physics = @import("sim/physics.zig");
pub const templates = @import("sim/templates.zig");
pub const procgen = @import("sim/procgen.zig");
pub const components = @import("sim/components.zig");
pub const snapshot = @import("sim/snapshot.zig");
pub const world = @import("sim/world.zig");
pub const systems = @import("sim/systems.zig");
pub const schedules = @import("sim/schedules.zig");
pub const game = @import("sim/game.zig");

pub const Game = game.Game;
pub const SniperPose = game.SniperPose;
pub const GameWorld = world.GameWorld;
pub const SimSchedule = schedules.SimSchedule;
pub const RenderSchedule = schedules.RenderSchedule;
pub const RenderSnapshot = snapshot.RenderSnapshot;

test {
    std.testing.refAllDecls(@This());
    _ = log;
    _ = types;
    _ = physics;
    _ = templates;
    _ = procgen;
    _ = game;
}
