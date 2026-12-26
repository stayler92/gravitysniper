//! Pure-Zig (`std`-only), game- and backend-agnostic scene stack engine module.
//!
//! Provides a comptime-verified tagged-union `Stack(SceneUnion, Context, opts)`
//! with static or dynamic per-scene blocking `Policy`, optional comptime-detected
//! lifecycle hooks, a bounded deferred `CommandQueue` with typed per-scene
//! `LaunchArgs`, and allocation-free stack traversal helpers.

const std = @import("std");

pub const policy = @import("policy.zig");
pub const commands = @import("commands.zig");
pub const stack = @import("stack.zig");

pub const Policy = policy.Policy;
pub const resolvePolicy = policy.resolvePolicy;

pub const validateSceneUnion = commands.validateSceneUnion;
pub const LaunchUnion = commands.LaunchUnion;
pub const CommandQueue = commands.CommandQueue;

pub const StackOptions = stack.StackOptions;
pub const TopDownIterator = stack.TopDownIterator;
pub const Stack = stack.Stack;

test {
    std.testing.refAllDecls(@This());
}
