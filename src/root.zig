//! Public module surface for `gravity_sniper` (strictly headless, `zecs`-only).
const std = @import("std");
const builtin = @import("builtin");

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
pub const render_system = @import("sim/render_system.zig");
pub const schedules = @import("sim/schedules.zig");
pub const game = @import("sim/game.zig");
pub const reference_clear = @import("sim/reference_clear.zig");

/// Headless-testing-only fixture set — strictly excluded from non-test builds.
pub const test_fixtures = if (builtin.is_test) @import("sim/test_fixtures.zig") else struct {};

pub const Game = game.Game;
pub const SniperPose = game.SniperPose;
pub const GameWorld = world.GameWorld;
pub const SimSchedule = schedules.SimSchedule;
pub const RenderSchedule = schedules.RenderSchedule;
pub const RenderSnapshot = snapshot.RenderSnapshot;
pub const CoursePack = course.CoursePack;
pub const CourseCatalog = course.CourseCatalog;
pub const LeaderboardStore = leaderboard.LeaderboardStore;

test {
    std.testing.refAllDecls(@This());
    _ = log;
    _ = types;
    _ = physics;
    _ = course;
    _ = test_fixtures;
    _ = level_adapter;
    _ = leaderboard;
    _ = game;
    _ = reference_clear;
}
