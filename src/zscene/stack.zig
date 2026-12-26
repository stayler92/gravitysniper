//! Comptime tagged-union scene stack with static hook dispatch, suspension
//! policies, error-safe deferred transitions, and allocation-free traversals.

const std = @import("std");
const policy_mod = @import("policy.zig");
const commands_mod = @import("commands.zig");

pub const Policy = policy_mod.Policy;

/// Configuration options for `Stack(SceneUnion, Context, opts)`.
pub const StackOptions = struct {
    max_depth: usize = 8,
    max_commands: usize = 16,
};

/// Allocation-free iterator yielding active stack indices from top to bottom
/// (`len - 1`, `len - 2`, ..., `0`).
pub const TopDownIterator = struct {
    remaining: usize,

    pub fn next(self: *TopDownIterator) ?usize {
        if (self.remaining == 0) return null;
        self.remaining -= 1;
        return self.remaining;
    }
};

fn collectHookErrorSet(comptime SceneUnion: type, comptime decl_names: []const []const u8) type {
    const u_info = @typeInfo(SceneUnion).@"union";
    var Err = error{};
    inline for (u_info.field_types) |S| {
        inline for (decl_names) |decl_name| {
            if (@hasDecl(S, decl_name)) {
                const decl = @field(S, decl_name);
                const decl_info = @typeInfo(@TypeOf(decl));
                if (decl_info != .@"fn") {
                    @compileError("zscene: hook `" ++ decl_name ++ "` on " ++ @typeName(S) ++ " must be a function");
                }
                if (decl_info.@"fn".is_generic) {
                    // Generic hook (e.g. `cmds: anytype`) has an instantiation-dependent return type.
                    Err = anyerror;
                } else if (decl_info.@"fn".return_type) |Ret| {
                    if (@typeInfo(Ret) == .error_union) {
                        Err = Err || @typeInfo(Ret).error_union.error_set;
                    }
                }
            }
        }
    }
    return Err;
}

fn validateLifecycleHook(comptime S: type, comptime Context: type, comptime name: []const u8) void {
    if (!@hasDecl(S, name)) return;
    const decl = @field(S, name);
    const info = @typeInfo(@TypeOf(decl));
    if (info != .@"fn") {
        @compileError("zscene: `" ++ name ++ "` on " ++ @typeName(S) ++ " must be a function");
    }
    const fn_info = info.@"fn";
    if (fn_info.return_type != void) {
        @compileError("zscene: `" ++ name ++ "` on " ++ @typeName(S) ++ " must return `void`");
    }
    const params = fn_info.param_types;
    if (params.len == 1) {
        if (params[0] != *S) {
            @compileError("zscene: `" ++ name ++ "` on " ++ @typeName(S) ++ " must take `*Self` as its first parameter");
        }
    } else if (params.len == 2) {
        if (params[0] != *S or params[1] != *Context) {
            @compileError("zscene: `" ++ name ++ "` on " ++ @typeName(S) ++ " must take `(*Self, *" ++ @typeName(Context) ++ ")`");
        }
    } else {
        @compileError("zscene: `" ++ name ++ "` on " ++ @typeName(S) ++ " must take `(*Self)` or `(*Self, *" ++ @typeName(Context) ++ ")`");
    }
}

fn validateUpdateHook(comptime S: type, comptime Context: type, comptime Queue: type, comptime name: []const u8) void {
    if (!@hasDecl(S, name)) return;
    const decl = @field(S, name);
    const info = @typeInfo(@TypeOf(decl));
    if (info != .@"fn") {
        @compileError("zscene: `" ++ name ++ "` on " ++ @typeName(S) ++ " must be a function");
    }
    const fn_info = info.@"fn";
    if (!fn_info.is_generic) {
        const Ret = fn_info.return_type orelse {
            @compileError("zscene: `" ++ name ++ "` on " ++ @typeName(S) ++ " must have a concrete return type");
        };
        const valid_ret = (Ret == void) or (@typeInfo(Ret) == .error_union and @typeInfo(Ret).error_union.payload == void);
        if (!valid_ret) {
            @compileError("zscene: `" ++ name ++ "` on " ++ @typeName(S) ++ " must return `void` or `!void`");
        }
    }
    const params = fn_info.param_types;
    const valid_params = switch (params.len) {
        1 => params[0] == *S,
        2 => params[0] == *S and params[1] == f32,
        3 => params[0] == *S and ((params[1] == *Context and params[2] == f32) or ((params[1] == *Queue or params[1] == null) and params[2] == f32)),
        4 => params[0] == *S and params[1] == *Context and (params[2] == *Queue or params[2] == null) and params[3] == f32,
        else => false,
    };
    if (!valid_params) {
        @compileError("zscene: `" ++ name ++ "` on " ++ @typeName(S) ++ " has unsupported signature; expected `(*Self, *" ++ @typeName(Context) ++ ", *CommandQueue, f32)` (or a shorter subset)");
    }
}

fn validateInitHook(comptime S: type, comptime Context: type) void {
    const has_args = @hasDecl(S, "LaunchArgs") and S.LaunchArgs != void;
    if (!@hasDecl(S, "init")) {
        if (has_args) {
            @compileError("zscene: scene " ++ @typeName(S) ++ " declares non-void `LaunchArgs` and must define `init`");
        }
        return;
    }
    const decl = @field(S, "init");
    const info = @typeInfo(@TypeOf(decl));
    if (info != .@"fn") {
        @compileError("zscene: `init` on " ++ @typeName(S) ++ " must be a function");
    }
    const fn_info = info.@"fn";
    const Ret = fn_info.return_type orelse {
        @compileError("zscene: `init` on " ++ @typeName(S) ++ " must have a concrete return type");
    };
    const valid_ret = (Ret == S) or (@typeInfo(Ret) == .error_union and @typeInfo(Ret).error_union.payload == S);
    if (!valid_ret) {
        @compileError("zscene: `init` on " ++ @typeName(S) ++ " must return `Self` or `!Self`");
    }
    const params = fn_info.param_types;
    if (has_args) {
        const Args = S.LaunchArgs;
        const ok = (params.len == 2 and params[0] == *Context and params[1] == Args) or
            (params.len == 1 and params[0] == Args);
        if (!ok) {
            @compileError("zscene: `init` on " ++ @typeName(S) ++ " must take `(*" ++ @typeName(Context) ++ ", LaunchArgs)` or `(LaunchArgs)`");
        }
    } else {
        const ok = (params.len == 1 and params[0] == *Context) or (params.len == 0);
        if (!ok) {
            @compileError("zscene: `init` on " ++ @typeName(S) ++ " must take `(*" ++ @typeName(Context) ++ ")` or `()`");
        }
    }
}

fn validateSceneHooks(comptime SceneUnion: type, comptime Context: type, comptime Queue: type) void {
    const u_info = @typeInfo(SceneUnion).@"union";
    inline for (u_info.field_types) |S| {
        validateInitHook(S, Context);
        validateLifecycleHook(S, Context, "deinit");
        validateLifecycleHook(S, Context, "onEnter");
        validateLifecycleHook(S, Context, "onExit");
        validateLifecycleHook(S, Context, "onSuspend");
        validateLifecycleHook(S, Context, "onResume");
        validateUpdateHook(S, Context, Queue, "update");
        validateUpdateHook(S, Context, Queue, "backgroundUpdate");
        // Validate policy declaration shape at comptime.
        if (@hasDecl(S, "policy")) {
            const dummy_ptr: *const S = undefined;
            _ = if (false) policy_mod.resolvePolicy(dummy_ptr) else {};
        }
    }
}

/// Comptime-parameterized fixed-capacity scene stack over a tagged union `SceneUnion`.
pub fn Stack(comptime SceneUnion: type, comptime Context: type, comptime opts: StackOptions) type {
    comptime {
        commands_mod.validateSceneUnion(SceneUnion);
        if (opts.max_depth == 0) {
            @compileError("zscene.Stack: opts.max_depth must be > 0");
        }
        if (opts.max_commands == 0) {
            @compileError("zscene.Stack: opts.max_commands must be > 0");
        }
        validateSceneHooks(SceneUnion, Context, commands_mod.CommandQueue(SceneUnion, opts.max_commands));
    }

    return struct {
        const Self = @This();

        pub const Scene = SceneUnion;
        pub const SceneId = std.meta.Tag(SceneUnion);
        pub const Launch = commands_mod.LaunchUnion(SceneUnion);
        pub const CommandQueue = commands_mod.CommandQueue(SceneUnion, opts.max_commands);
        pub const Command = CommandQueue.Command;
        pub const max_depth = opts.max_depth;
        pub const max_commands = opts.max_commands;

        pub const Error = error{
            StackFull,
            SceneNotFound,
        };
        pub const InitError = collectHookErrorSet(SceneUnion, &.{"init"});
        pub const ApplyError = Error || InitError;
        pub const UpdateError = collectHookErrorSet(SceneUnion, &.{ "update", "backgroundUpdate" });

        entries: [opts.max_depth]SceneUnion = undefined,
        len: usize = 0,
        quit_requested: bool = false,

        pub fn init() Self {
            return .{};
        }

        /// Unwinds every active scene top-to-bottom (`onExit` + `deinit`).
        pub fn deinit(self: *Self, ctx: *Context) void {
            self.unwindAll(ctx);
        }

        fn unwindAll(self: *Self, ctx: *Context) void {
            while (self.len > 0) {
                const idx = self.len - 1;
                callLifecycleHook(&self.entries[idx], "onExit", ctx);
                callLifecycleHook(&self.entries[idx], "deinit", ctx);
                self.len -= 1;
            }
        }

        fn initScene(ctx: *Context, launch: Launch) InitError!SceneUnion {
            switch (launch) {
                inline else => |args, tag| {
                    const name = @tagName(tag);
                    const S = @FieldType(SceneUnion, name);
                    const has_args = comptime (@hasDecl(S, "LaunchArgs") and S.LaunchArgs != void);

                    const constructed: S = if (comptime @hasDecl(S, "init")) blk: {
                        const fn_info = @typeInfo(@TypeOf(S.init)).@"fn";
                        const Ret = fn_info.return_type.?;
                        const is_err = @typeInfo(Ret) == .error_union;
                        if (has_args) {
                            if (fn_info.param_types.len == 2) {
                                break :blk if (is_err) try S.init(ctx, args) else S.init(ctx, args);
                            } else {
                                break :blk if (is_err) try S.init(args) else S.init(args);
                            }
                        } else {
                            if (fn_info.param_types.len == 1) {
                                break :blk if (is_err) try S.init(ctx) else S.init(ctx);
                            } else {
                                break :blk if (is_err) try S.init() else S.init();
                            }
                        }
                    } else .{};

                    return @unionInit(SceneUnion, name, constructed);
                },
            }
        }

        fn callLifecycleHook(scene: *SceneUnion, comptime hook_name: []const u8, ctx: *Context) void {
            switch (scene.*) {
                inline else => |*s| {
                    const S = @TypeOf(s.*);
                    if (comptime @hasDecl(S, hook_name)) {
                        const decl = @field(S, hook_name);
                        const fn_info = @typeInfo(@TypeOf(decl)).@"fn";
                        if (fn_info.param_types.len == 2) {
                            decl(s, ctx);
                        } else {
                            decl(s);
                        }
                    }
                },
            }
        }

        fn callUpdateHook(
            scene: *SceneUnion,
            comptime hook_name: []const u8,
            ctx: *Context,
            cmds: *CommandQueue,
            dt: f32,
        ) UpdateError!void {
            switch (scene.*) {
                inline else => |*s| {
                    const S = @TypeOf(s.*);
                    if (comptime @hasDecl(S, hook_name)) {
                        const decl = @field(S, hook_name);
                        const fn_info = @typeInfo(@TypeOf(decl)).@"fn";
                        const params = fn_info.param_types;
                        const res = switch (params.len) {
                            4 => decl(s, ctx, cmds, dt),
                            3 => if (params[1] == *Context) decl(s, ctx, dt) else decl(s, cmds, dt),
                            2 => decl(s, dt),
                            1 => decl(s),
                            else => unreachable,
                        };
                        const Res = @TypeOf(res);
                        if (Res == void) {
                            return;
                        } else if (@typeInfo(Res) == .error_union and @typeInfo(Res).error_union.payload == void) {
                            try res;
                        } else {
                            @compileError("zscene: `" ++ hook_name ++ "` on " ++ @typeName(S) ++ " must return `void` or `!void`");
                        }
                    }
                },
            }
        }

        /// Executes all queued commands in FIFO order and clears `cmds`.
        /// Scene construction runs before mutating existing entries so failed
        /// `init` calls preserve stack integrity without partial state or
        /// spurious `onSuspend`/`onResume` churn.
        pub fn applyCommands(self: *Self, ctx: *Context, cmds: *CommandQueue) ApplyError!void {
            defer cmds.clear();

            for (cmds.slice()) |cmd| {
                switch (cmd) {
                    .push => |launch| {
                        if (self.len >= opts.max_depth) return error.StackFull;
                        const new_scene = try initScene(ctx, launch);
                        if (self.len > 0) {
                            callLifecycleHook(&self.entries[self.len - 1], "onSuspend", ctx);
                        }
                        self.entries[self.len] = new_scene;
                        self.len += 1;
                        callLifecycleHook(&self.entries[self.len - 1], "onEnter", ctx);
                    },
                    .pop => {
                        if (self.len == 0) continue;
                        const top_idx = self.len - 1;
                        callLifecycleHook(&self.entries[top_idx], "onExit", ctx);
                        callLifecycleHook(&self.entries[top_idx], "deinit", ctx);
                        self.len -= 1;
                        if (self.len > 0) {
                            callLifecycleHook(&self.entries[self.len - 1], "onResume", ctx);
                        }
                    },
                    .replace => |launch| {
                        const new_scene = try initScene(ctx, launch);
                        if (self.len > 0) {
                            const top_idx = self.len - 1;
                            callLifecycleHook(&self.entries[top_idx], "onExit", ctx);
                            callLifecycleHook(&self.entries[top_idx], "deinit", ctx);
                            self.entries[top_idx] = new_scene;
                        } else {
                            self.entries[0] = new_scene;
                            self.len = 1;
                        }
                        callLifecycleHook(&self.entries[self.len - 1], "onEnter", ctx);
                    },
                    .pop_to => |target_id| {
                        var found: ?usize = null;
                        var search = self.len;
                        while (search > 0) {
                            search -= 1;
                            if (std.meta.activeTag(self.entries[search]) == target_id) {
                                found = search;
                                break;
                            }
                        }
                        const target_idx = found orelse return error.SceneNotFound;
                        if (target_idx + 1 < self.len) {
                            while (self.len > target_idx + 1) {
                                const top_idx = self.len - 1;
                                callLifecycleHook(&self.entries[top_idx], "onExit", ctx);
                                callLifecycleHook(&self.entries[top_idx], "deinit", ctx);
                                self.len -= 1;
                            }
                            callLifecycleHook(&self.entries[target_idx], "onResume", ctx);
                        }
                    },
                    .reset => |launch| {
                        const new_scene = try initScene(ctx, launch);
                        self.unwindAll(ctx);
                        self.entries[0] = new_scene;
                        self.len = 1;
                        callLifecycleHook(&self.entries[0], "onEnter", ctx);
                    },
                    .quit => {
                        self.quit_requested = true;
                    },
                }
            }
        }

        /// Updates active scenes top-down until a scene's policy has `blocks_update = true`,
        /// then invokes `backgroundUpdate` on suspended scenes beneath it that declare the hook.
        pub fn update(self: *Self, ctx: *Context, cmds: *CommandQueue, dt: f32) UpdateError!void {
            var blocked = false;
            var it = self.topDownIndices();
            while (it.next()) |idx| {
                if (!blocked) {
                    try callUpdateHook(&self.entries[idx], "update", ctx, cmds, dt);
                    if (policyOf(&self.entries[idx]).blocks_update) {
                        blocked = true;
                    }
                } else {
                    try callUpdateHook(&self.entries[idx], "backgroundUpdate", ctx, cmds, dt);
                }
            }
        }

        /// Resolves the effective `Policy` of any `SceneUnion` entry.
        pub fn policyOf(scene: *const SceneUnion) Policy {
            return switch (scene.*) {
                inline else => |*s| policy_mod.resolvePolicy(s),
            };
        }

        /// Resolves the effective `Policy` of the entry at `idx`.
        pub fn policyAt(self: *const Self, idx: usize) Policy {
            std.debug.assert(idx < self.len);
            return policyOf(&self.entries[idx]);
        }

        /// Returns the lowest stack index visible for rendering (starting at the highest
        /// scene with `blocks_render = true`, or `0` if every scene is translucent).
        pub fn visibleStartIndex(self: *const Self) usize {
            if (self.len == 0) return 0;
            var it = self.topDownIndices();
            while (it.next()) |idx| {
                if (policyOf(&self.entries[idx]).blocks_render) {
                    return idx;
                }
            }
            return 0;
        }

        /// Returns the bottom-up slice of visible scenes for rendering/UI passes.
        pub fn visibleSlice(self: *const Self) []const SceneUnion {
            if (self.len == 0) return self.entries[0..0];
            return self.entries[self.visibleStartIndex()..self.len];
        }

        /// Mutable bottom-up slice of visible scenes.
        pub fn visibleSliceMut(self: *Self) []SceneUnion {
            if (self.len == 0) return self.entries[0..0];
            return self.entries[self.visibleStartIndex()..self.len];
        }

        /// Returns all active scenes bottom-to-top.
        pub fn slice(self: *const Self) []const SceneUnion {
            return self.entries[0..self.len];
        }

        /// Mutable slice of all active scenes bottom-to-top.
        pub fn sliceMut(self: *Self) []SceneUnion {
            return self.entries[0..self.len];
        }

        pub fn at(self: *const Self, idx: usize) *const SceneUnion {
            std.debug.assert(idx < self.len);
            return &self.entries[idx];
        }

        pub fn atMut(self: *Self, idx: usize) *SceneUnion {
            std.debug.assert(idx < self.len);
            return &self.entries[idx];
        }

        /// Allocation-free iterator yielding indices from top (`len - 1`) down to `0`.
        pub fn topDownIndices(self: *const Self) TopDownIterator {
            return .{ .remaining = self.len };
        }

        pub fn top(self: *const Self) ?*const SceneUnion {
            if (self.len == 0) return null;
            return &self.entries[self.len - 1];
        }

        pub fn topMut(self: *Self) ?*SceneUnion {
            if (self.len == 0) return null;
            return &self.entries[self.len - 1];
        }

        pub fn topId(self: *const Self) ?SceneId {
            if (self.len == 0) return null;
            return std.meta.activeTag(self.entries[self.len - 1]);
        }

        pub fn contains(self: *const Self, id: SceneId) bool {
            for (self.entries[0..self.len]) |entry| {
                if (std.meta.activeTag(entry) == id) return true;
            }
            return false;
        }

        pub fn depth(self: *const Self) usize {
            return self.len;
        }

        pub fn isEmpty(self: *const Self) bool {
            return self.len == 0;
        }

        pub fn shouldQuit(self: *const Self) bool {
            return self.quit_requested;
        }
    };
}

// -----------------------------------------------------------------------------
// Unit Tests
// -----------------------------------------------------------------------------

const TestLog = struct {
    entries: [64][]const u8 = undefined,
    len: usize = 0,

    fn record(self: *TestLog, msg: []const u8) void {
        std.debug.assert(self.len < self.entries.len);
        self.entries[self.len] = msg;
        self.len += 1;
    }

    fn slice(self: *const TestLog) []const []const u8 {
        return self.entries[0..self.len];
    }

    fn clear(self: *TestLog) void {
        self.len = 0;
    }
};

fn expectLog(actual: []const []const u8, expected: []const []const u8) !void {
    const t = std.testing;
    try t.expectEqual(expected.len, actual.len);
    for (expected, actual) |exp, act| {
        try t.expectEqualStrings(exp, act);
    }
}

test "minimal scenes omitting optional hooks compile and run cleanly" {
    const t = std.testing;

    const Ctx = struct {
        ticks: u32 = 0,
    };

    const BareScene = struct {};
    const UpdateOnlyScene = struct {
        pub const policy: Policy = Policy.modal_overlay;
        pub fn update(_: *@This(), ctx: *Ctx, dt: f32) void {
            if (dt > 0) ctx.ticks += 1;
        }
    };

    const Scenes = union(enum) {
        bare: BareScene,
        updater: UpdateOnlyScene,
    };

    const TestStack = Stack(Scenes, Ctx, .{});
    var ctx: Ctx = .{};
    var stack = TestStack.init();
    defer stack.deinit(&ctx);
    var cmds = TestStack.CommandQueue.init();

    try t.expect(stack.isEmpty());
    try t.expectEqual(@as(?TestStack.SceneId, null), stack.topId());
    try t.expectEqual(@as(?*const Scenes, null), stack.top());

    // Popping an empty stack is a safe no-op.
    try cmds.pop();
    try stack.applyCommands(&ctx, &cmds);
    try t.expect(stack.isEmpty());

    try cmds.push(.bare);
    try cmds.push(.updater);
    try stack.applyCommands(&ctx, &cmds);

    try t.expectEqual(@as(usize, 2), stack.depth());
    try t.expectEqual(@as(?TestStack.SceneId, .updater), stack.topId());
    try t.expect(stack.contains(.bare));
    try t.expect(stack.contains(.updater));

    try stack.update(&ctx, &cmds, 0.016);
    try t.expectEqual(@as(u32, 1), ctx.ticks);
}

test "lifecycle ordering for push, pop, replace, popTo, reset, quit, and deinit" {
    const t = std.testing;

    const Ctx = struct {
        allocator: std.mem.Allocator,
        log: TestLog = .{},
        fail_c_init: bool = false,
    };

    const SceneA = struct {
        pub const policy: Policy = Policy.opaque_blocking;
        buf: []u8,

        pub fn init(ctx: *Ctx) !@This() {
            ctx.log.record("A.init");
            return .{ .buf = try ctx.allocator.alloc(u8, 8) };
        }
        pub fn deinit(self: *@This(), ctx: *Ctx) void {
            ctx.log.record("A.deinit");
            ctx.allocator.free(self.buf);
        }
        pub fn onEnter(_: *@This(), ctx: *Ctx) void {
            ctx.log.record("A.enter");
        }
        pub fn onExit(_: *@This(), ctx: *Ctx) void {
            ctx.log.record("A.exit");
        }
        pub fn onSuspend(_: *@This(), ctx: *Ctx) void {
            ctx.log.record("A.suspend");
        }
        pub fn onResume(_: *@This(), ctx: *Ctx) void {
            ctx.log.record("A.resume");
        }
    };

    const SceneB = struct {
        pub const policy: Policy = Policy.modal_overlay;
        pub const LaunchArgs = struct { id: u32 };
        id: u32,

        pub fn init(ctx: *Ctx, args: LaunchArgs) @This() {
            ctx.log.record("B.init");
            return .{ .id = args.id };
        }
        pub fn deinit(_: *@This(), ctx: *Ctx) void {
            ctx.log.record("B.deinit");
        }
        pub fn onEnter(_: *@This(), ctx: *Ctx) void {
            ctx.log.record("B.enter");
        }
        pub fn onExit(_: *@This(), ctx: *Ctx) void {
            ctx.log.record("B.exit");
        }
        pub fn onSuspend(_: *@This(), ctx: *Ctx) void {
            ctx.log.record("B.suspend");
        }
        pub fn onResume(_: *@This(), ctx: *Ctx) void {
            ctx.log.record("B.resume");
        }
    };

    const SceneC = struct {
        pub const policy: Policy = Policy.modal_overlay;

        pub fn init(ctx: *Ctx) error{Boom}!@This() {
            ctx.log.record("C.init");
            if (ctx.fail_c_init) return error.Boom;
            return .{};
        }
        pub fn deinit(_: *@This(), ctx: *Ctx) void {
            ctx.log.record("C.deinit");
        }
        pub fn onEnter(_: *@This(), ctx: *Ctx) void {
            ctx.log.record("C.enter");
        }
        pub fn onExit(_: *@This(), ctx: *Ctx) void {
            ctx.log.record("C.exit");
        }
    };

    const Scenes = union(enum) {
        a: SceneA,
        b: SceneB,
        c: SceneC,
    };

    const TestStack = Stack(Scenes, Ctx, .{ .max_depth = 3, .max_commands = 8 });
    var ctx: Ctx = .{ .allocator = t.allocator };
    var stack = TestStack.init();
    var cmds = TestStack.CommandQueue.init();

    // Push A then push B.
    try cmds.push(.a);
    try cmds.push(.{ .b = .{ .id = 9 } });
    try stack.applyCommands(&ctx, &cmds);
    try expectLog(ctx.log.slice(), &.{
        "A.init",
        "A.enter",
        "B.init",
        "A.suspend",
        "B.enter",
    });
    try t.expectEqual(@as(u32, 9), stack.top().?.b.id);
    ctx.log.clear();

    // Replace B with C: A must remain suspended (no A.resume / A.suspend).
    try cmds.replace(.c);
    try stack.applyCommands(&ctx, &cmds);
    try expectLog(ctx.log.slice(), &.{
        "C.init",
        "B.exit",
        "B.deinit",
        "C.enter",
    });
    try t.expectEqual(@as(?TestStack.SceneId, .c), stack.topId());
    try t.expectEqual(@as(usize, 2), stack.depth());
    ctx.log.clear();

    // Pop C resumes A.
    try cmds.pop();
    try stack.applyCommands(&ctx, &cmds);
    try expectLog(ctx.log.slice(), &.{
        "C.exit",
        "C.deinit",
        "A.resume",
    });
    try t.expectEqual(@as(?TestStack.SceneId, .a), stack.topId());
    ctx.log.clear();

    // Build [A, B, C] then popTo(.a) unwinds C then B and resumes A.
    try cmds.push(.{ .b = .{ .id = 1 } });
    try cmds.push(.c);
    try stack.applyCommands(&ctx, &cmds);
    try t.expectEqual(@as(usize, 3), stack.depth());
    ctx.log.clear();

    // Overflow at max_depth = 3 returns error.StackFull without calling init or onSuspend.
    try cmds.push(.a);
    try t.expectError(error.StackFull, stack.applyCommands(&ctx, &cmds));
    try expectLog(ctx.log.slice(), &.{});
    try t.expectEqual(@as(usize, 3), stack.depth());

    // popTo(.a) unwinds C, then B, then resumes A.
    try cmds.popTo(.a);
    try stack.applyCommands(&ctx, &cmds);
    try expectLog(ctx.log.slice(), &.{
        "C.exit",
        "C.deinit",
        "B.exit",
        "B.deinit",
        "A.resume",
    });
    try t.expectEqual(@as(usize, 1), stack.depth());
    ctx.log.clear();

    // popTo(.a) when already top is a no-op (no spurious resume).
    try cmds.popTo(.a);
    try stack.applyCommands(&ctx, &cmds);
    try expectLog(ctx.log.slice(), &.{});

    // popTo absent scene returns error.SceneNotFound without mutating stack.
    try cmds.popTo(.c);
    try t.expectError(error.SceneNotFound, stack.applyCommands(&ctx, &cmds));
    try t.expectEqual(@as(usize, 1), stack.depth());
    ctx.log.clear();

    // Failed init on push/replace/reset preserves stack untouched.
    ctx.fail_c_init = true;
    try cmds.push(.c);
    try t.expectError(error.Boom, stack.applyCommands(&ctx, &cmds));
    try expectLog(ctx.log.slice(), &.{"C.init"});
    try t.expectEqual(@as(usize, 1), stack.depth());
    try t.expectEqual(@as(?TestStack.SceneId, .a), stack.topId());
    ctx.log.clear();

    try cmds.replace(.c);
    try t.expectError(error.Boom, stack.applyCommands(&ctx, &cmds));
    try expectLog(ctx.log.slice(), &.{"C.init"});
    try t.expectEqual(@as(usize, 1), stack.depth());
    try t.expectEqual(@as(?TestStack.SceneId, .a), stack.topId());
    ctx.log.clear();

    try cmds.reset(.c);
    try t.expectError(error.Boom, stack.applyCommands(&ctx, &cmds));
    try expectLog(ctx.log.slice(), &.{"C.init"});
    try t.expectEqual(@as(usize, 1), stack.depth());
    try t.expectEqual(@as(?TestStack.SceneId, .a), stack.topId());
    ctx.log.clear();
    ctx.fail_c_init = false;

    // Reset unwinds existing stack top-to-bottom and initializes new root with payload.
    try cmds.push(.c);
    try stack.applyCommands(&ctx, &cmds);
    ctx.log.clear();

    try cmds.reset(.{ .b = .{ .id = 77 } });
    try stack.applyCommands(&ctx, &cmds);
    try expectLog(ctx.log.slice(), &.{
        "B.init",
        "C.exit",
        "C.deinit",
        "A.exit",
        "A.deinit",
        "B.enter",
    });
    try t.expectEqual(@as(usize, 1), stack.depth());
    try t.expectEqual(@as(u32, 77), stack.top().?.b.id);
    ctx.log.clear();

    // Quit flags termination without forcing stack teardown.
    try t.expect(!stack.shouldQuit());
    try cmds.quit();
    try stack.applyCommands(&ctx, &cmds);
    try t.expect(stack.shouldQuit());
    try t.expectEqual(@as(usize, 1), stack.depth());
    try expectLog(ctx.log.slice(), &.{});

    // deinit unwinds remaining scenes cleanly.
    stack.deinit(&ctx);
    try expectLog(ctx.log.slice(), &.{
        "B.exit",
        "B.deinit",
    });
    try t.expect(stack.isEmpty());
}

test "update, backgroundUpdate, deferred commands, visibleSlice, dynamic policy, and topDownIndices" {
    const t = std.testing;

    const Ctx = struct {
        title_updates: u32 = 0,
        game_updates: u32 = 0,
        game_bg_updates: u32 = 0,
        pause_updates: u32 = 0,
        toast_updates: u32 = 0,
    };

    const TitleScene = struct {
        pub const policy: Policy = Policy.opaque_blocking;
        pub fn update(_: *@This(), ctx: *Ctx, _: f32) void {
            ctx.title_updates += 1;
        }
    };

    const GameplayScene = struct {
        pub const policy: Policy = Policy.opaque_blocking;
        pub fn update(_: *@This(), ctx: *Ctx, _: f32) void {
            ctx.game_updates += 1;
        }
        pub fn backgroundUpdate(_: *@This(), ctx: *Ctx, _: f32) void {
            ctx.game_bg_updates += 1;
        }
    };

    const PauseScene = struct {
        opaque_bg: bool = false,

        pub fn policy(self: *const @This()) Policy {
            return .{
                .blocks_input = true,
                .blocks_update = true,
                .blocks_render = self.opaque_bg,
            };
        }

        pub fn update(_: *@This(), ctx: *Ctx, _: f32) void {
            ctx.pause_updates += 1;
        }
    };

    const ToastScene = struct {
        pub const policy: Policy = Policy.passthrough_overlay;
        pub fn update(_: *@This(), ctx: *Ctx, cmds: anytype, _: f32) !void {
            ctx.toast_updates += 1;
            try cmds.pop();
        }
    };

    const TestScenes = union(enum) {
        title: TitleScene,
        gameplay: GameplayScene,
        pause: PauseScene,
        toast: ToastScene,
    };

    const TestStack = Stack(TestScenes, Ctx, .{});
    var ctx: Ctx = .{};
    var stack = TestStack.init();
    defer stack.deinit(&ctx);
    var cmds = TestStack.CommandQueue.init();

    // Stack: [Title (opaque), Gameplay (opaque), Pause (translucent), Toast (passthrough)]
    try cmds.push(.title);
    try cmds.push(.gameplay);
    try cmds.push(.pause);
    try cmds.push(.toast);
    try stack.applyCommands(&ctx, &cmds);

    // visibleSlice stops at Gameplay (highest blocks_render=true) and yields bottom-to-top.
    const vis = stack.visibleSlice();
    try t.expectEqual(@as(usize, 3), vis.len);
    try t.expectEqual(TestStack.SceneId.gameplay, std.meta.activeTag(vis[0]));
    try t.expectEqual(TestStack.SceneId.pause, std.meta.activeTag(vis[1]));
    try t.expectEqual(TestStack.SceneId.toast, std.meta.activeTag(vis[2]));

    // topDownIndices yields [3, 2, 1, 0].
    var it = stack.topDownIndices();
    try t.expectEqual(@as(?usize, 3), it.next());
    try t.expectEqual(@as(?usize, 2), it.next());
    try t.expectEqual(@as(?usize, 1), it.next());
    try t.expectEqual(@as(?usize, 0), it.next());
    try t.expectEqual(@as(?usize, null), it.next());

    // Dynamic policy flip on Pause (blocks_render -> true) immediately narrows visibleSlice.
    stack.atMut(2).pause.opaque_bg = true;
    const vis_after_flip = stack.visibleSlice();
    try t.expectEqual(@as(usize, 2), vis_after_flip.len);
    try t.expectEqual(TestStack.SceneId.pause, std.meta.activeTag(vis_after_flip[0]));
    try t.expectEqual(TestStack.SceneId.toast, std.meta.activeTag(vis_after_flip[1]));
    stack.atMut(2).pause.opaque_bg = false;

    // update: Toast (passthrough) runs update and enqueues pop (deferred!);
    // Pause (blocks_update=true) runs update and blocks below;
    // Gameplay runs backgroundUpdate (not update);
    // Title has no backgroundUpdate so neither runs.
    try stack.update(&ctx, &cmds, 0.016);
    try t.expectEqual(@as(u32, 1), ctx.toast_updates);
    try t.expectEqual(@as(u32, 1), ctx.pause_updates);
    try t.expectEqual(@as(u32, 0), ctx.game_updates);
    try t.expectEqual(@as(u32, 1), ctx.game_bg_updates);
    try t.expectEqual(@as(u32, 0), ctx.title_updates);

    // Deferred command has not mutated stack yet!
    try t.expectEqual(@as(usize, 4), stack.depth());
    try t.expectEqual(@as(?TestStack.SceneId, .toast), stack.topId());

    // applyCommands pops Toast now.
    try stack.applyCommands(&ctx, &cmds);
    try t.expectEqual(@as(usize, 3), stack.depth());
    try t.expectEqual(@as(?TestStack.SceneId, .pause), stack.topId());
}

const ConcreteCmdTest = struct {
    const Ctx = struct {
        steps: u32 = 0,
    };

    const Cmds = commands_mod.CommandQueue(Scenes, 4);

    const First = struct {
        pub fn update(_: *@This(), ctx: *Ctx, cmds: *Cmds, _: f32) Cmds.Error!void {
            ctx.steps += 1;
            try cmds.replace(.second);
        }
    };

    const Second = struct {
        pub fn update(_: *@This(), ctx: *Ctx, _: *Cmds, _: f32) void {
            ctx.steps += 10;
        }
    };

    const Scenes = union(enum) {
        first: First,
        second: Second,
    };
};

test "concrete CommandQueue parameter yields exact narrow UpdateError without cycles" {
    const t = std.testing;
    const TestStack = Stack(ConcreteCmdTest.Scenes, ConcreteCmdTest.Ctx, .{ .max_depth = 4, .max_commands = 4 });
    try t.expectEqual(ConcreteCmdTest.Cmds.Error, TestStack.UpdateError);

    var ctx: ConcreteCmdTest.Ctx = .{};
    var stack = TestStack.init();
    defer stack.deinit(&ctx);
    var cmds = TestStack.CommandQueue.init();

    try cmds.push(.first);
    try stack.applyCommands(&ctx, &cmds);
    try stack.update(&ctx, &cmds, 0.016);
    try t.expectEqual(@as(u32, 1), ctx.steps);
    try t.expectEqual(@as(?TestStack.SceneId, .first), stack.topId());

    try stack.applyCommands(&ctx, &cmds);
    try t.expectEqual(@as(?TestStack.SceneId, .second), stack.topId());
    try stack.update(&ctx, &cmds, 0.016);
    try t.expectEqual(@as(u32, 11), ctx.steps);
}
