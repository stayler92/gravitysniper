//! Per-scene traversal and suspension policies for `zscene`.
//!
//! Each concrete scene struct can optionally declare how it blocks underlying
//! scenes in the stack:
//! - Omit `policy` to default to `Policy.opaque_blocking` (all blocking).
//! - Declare `pub const policy: zscene.Policy = ...;` for a static policy.
//! - Declare `pub fn policy(self: *const Self) zscene.Policy` for a dynamic
//!   policy evaluated at runtime.

const std = @import("std");

/// Controls how a scene interacts with scenes underneath it in the stack.
pub const Policy = struct {
    /// When `true`, scenes below this one do not receive active input.
    blocks_input: bool = true,
    /// When `true`, scenes below this one skip `update` (and may run
    /// `backgroundUpdate` instead if declared).
    blocks_update: bool = true,
    /// When `true`, `visibleSlice()` stops at this scene and omits lower scenes.
    blocks_render: bool = true,

    /// Standard full-screen opaque scene (Title, Gameplay, Level Editor).
    pub const opaque_blocking: Policy = .{
        .blocks_input = true,
        .blocks_update = true,
        .blocks_render = true,
    };

    /// Translucent modal overlay (Pause, Settings, Practice Select, Leaderboard).
    pub const modal_overlay: Policy = .{
        .blocks_input = true,
        .blocks_update = true,
        .blocks_render = false,
    };

    /// Non-blocking HUD or toast overlay that lets everything underneath run.
    pub const passthrough_overlay: Policy = .{
        .blocks_input = false,
        .blocks_update = false,
        .blocks_render = false,
    };
};

/// Resolves the effective `Policy` for a pointer to a concrete scene struct.
/// Supports static `pub const policy: Policy`, dynamic `pub fn policy(*const Self) Policy`
/// (or `pub fn policy(Self) Policy`), or omitted policy (defaulting to `Policy.opaque_blocking`).
pub fn resolvePolicy(scene_ptr: anytype) Policy {
    const Ptr = @TypeOf(scene_ptr);
    const ptr_info = @typeInfo(Ptr);
    if (ptr_info != .pointer or ptr_info.pointer.size != .one) {
        @compileError("zscene.resolvePolicy expects a single-item pointer to a scene struct, got " ++ @typeName(Ptr));
    }

    const Scene = ptr_info.pointer.child;
    if (@typeInfo(Scene) != .@"struct") {
        @compileError("zscene.resolvePolicy expects a pointer to a struct scene type, got " ++ @typeName(Scene));
    }

    if (!@hasDecl(Scene, "policy")) {
        return Policy.opaque_blocking;
    }

    const decl = @field(Scene, "policy");
    const DeclType = @TypeOf(decl);
    if (DeclType == Policy) {
        return decl;
    }

    const decl_info = @typeInfo(DeclType);
    if (decl_info == .@"fn") {
        const fn_info = decl_info.@"fn";
        if (fn_info.param_types.len != 1) {
            @compileError("zscene: dynamic `policy` method on " ++ @typeName(Scene) ++ " must take 1 parameter (`*const Self` or `Self`)");
        }
        const Param = fn_info.param_types[0] orelse {
            @compileError("zscene: dynamic `policy` method on " ++ @typeName(Scene) ++ " must have a concrete parameter type");
        };
        if (Param != *const Scene and Param != Scene) {
            @compileError("zscene: dynamic `policy` method on " ++ @typeName(Scene) ++ " must accept `*const " ++ @typeName(Scene) ++ "` or `" ++ @typeName(Scene) ++ "`, got " ++ @typeName(Param));
        }
        if (fn_info.return_type != Policy) {
            @compileError("zscene: dynamic `policy` method on " ++ @typeName(Scene) ++ " must return `zscene.Policy`");
        }
        return if (Param == Scene) decl(scene_ptr.*) else decl(scene_ptr);
    }

    @compileError("zscene: `policy` declaration on " ++ @typeName(Scene) ++ " must be `pub const policy: zscene.Policy` or `pub fn policy(*const Self) zscene.Policy`, got " ++ @typeName(DeclType));
}

test "Policy defaults and presets" {
    const t = std.testing;

    const default_policy: Policy = .{};
    try t.expectEqual(Policy.opaque_blocking, default_policy);
    try t.expect(default_policy.blocks_input);
    try t.expect(default_policy.blocks_update);
    try t.expect(default_policy.blocks_render);

    try t.expect(Policy.modal_overlay.blocks_input);
    try t.expect(Policy.modal_overlay.blocks_update);
    try t.expect(!Policy.modal_overlay.blocks_render);

    try t.expect(!Policy.passthrough_overlay.blocks_input);
    try t.expect(!Policy.passthrough_overlay.blocks_update);
    try t.expect(!Policy.passthrough_overlay.blocks_render);
}

test "resolvePolicy handles omitted, static, and dynamic scene policies" {
    const t = std.testing;

    const DefaultScene = struct {
        value: u32 = 0,
    };

    const StaticModalScene = struct {
        pub const policy: Policy = Policy.modal_overlay;
    };

    const DynamicScene = struct {
        translucent: bool = false,

        pub fn policy(self: *const @This()) Policy {
            return .{
                .blocks_input = true,
                .blocks_update = !self.translucent,
                .blocks_render = !self.translucent,
            };
        }
    };

    const ValueDynamicScene = struct {
        passthrough: bool = true,

        pub fn policy(self: @This()) Policy {
            return if (self.passthrough) Policy.passthrough_overlay else Policy.opaque_blocking;
        }
    };

    var def_scene: DefaultScene = .{};
    try t.expectEqual(Policy.opaque_blocking, resolvePolicy(&def_scene));

    const modal_scene: StaticModalScene = .{};
    try t.expectEqual(Policy.modal_overlay, resolvePolicy(&modal_scene));

    var dyn_scene: DynamicScene = .{ .translucent = false };
    try t.expectEqual(Policy.opaque_blocking, resolvePolicy(&dyn_scene));
    dyn_scene.translucent = true;
    try t.expectEqual(Policy{
        .blocks_input = true,
        .blocks_update = false,
        .blocks_render = false,
    }, resolvePolicy(&dyn_scene));

    var val_dyn: ValueDynamicScene = .{ .passthrough = true };
    try t.expectEqual(Policy.passthrough_overlay, resolvePolicy(&val_dyn));
    val_dyn.passthrough = false;
    try t.expectEqual(Policy.opaque_blocking, resolvePolicy(&val_dyn));
}
