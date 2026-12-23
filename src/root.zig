//! Public module surface for `gravity_sniper` (strictly headless, `zecs`-only).
const std = @import("std");

pub const log = @import("sim/log.zig");
pub const types = @import("sim/types.zig");
pub const physics = @import("sim/physics.zig");
pub const course = @import("sim/course.zig");
pub const level_adapter = @import("sim/level_adapter.zig");
pub const leaderboard = @import("sim/leaderboard.zig");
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
pub const LeaderboardStore = leaderboard.LeaderboardStore;

test {
    std.testing.refAllDecls(@This());
    _ = log;
    _ = types;
    _ = physics;
    _ = course;
    _ = level_adapter;
    _ = leaderboard;
    _ = game;
}
