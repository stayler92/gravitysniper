//! Deferred scene transition commands and comptime-derived typed launch payloads.
//!
//! Each scene variant in `SceneUnion` may optionally declare `pub const LaunchArgs = T;`.
//! `LaunchUnion(SceneUnion)` derives a matching tagged union whose variants carry
//! `T` (or `void` when `LaunchArgs` is omitted), enabling strongly typed calls such as:
//!   `try cmds.reset(.{ .gameplay = .{ .practice = 3 } });`
//!   `try cmds.push(.settings);`

const std = @import("std");

/// Comptime-validates that `SceneUnion` is a non-empty tagged union (`union(enum)`)
/// whose every variant payload is a struct type.
pub fn validateSceneUnion(comptime SceneUnion: type) void {
    const info = @typeInfo(SceneUnion);
    if (info != .@"union") {
        @compileError("zscene: SceneUnion must be a tagged union (`union(enum)`), got " ++ @typeName(SceneUnion));
    }
    const u_info = info.@"union";
    if (u_info.tag_type == null) {
        @compileError("zscene: SceneUnion must be a tagged union (`union(enum)`), untagged union " ++ @typeName(SceneUnion) ++ " is not supported");
    }
    if (u_info.field_names.len == 0) {
        @compileError("zscene: SceneUnion must declare at least one scene variant");
    }
    inline for (u_info.field_names, u_info.field_types) |fname, ftype| {
        if (@typeInfo(ftype) != .@"struct") {
            @compileError("zscene: scene variant '" ++ fname ++ "' must be a struct type, got " ++ @typeName(ftype));
        }
        if (@hasDecl(ftype, "LaunchArgs")) {
            if (@TypeOf(ftype.LaunchArgs) != type) {
                @compileError("zscene: `LaunchArgs` on scene '" ++ fname ++ "' (" ++ @typeName(ftype) ++ ") must be a type");
            }
        }
    }
}

/// Derives a tagged union sharing `std.meta.Tag(SceneUnion)` where each variant's
/// payload type is `Variant.LaunchArgs` when declared, or `void` otherwise.
pub fn LaunchUnion(comptime SceneUnion: type) type {
    comptime validateSceneUnion(SceneUnion);

    const u_info = @typeInfo(SceneUnion).@"union";
    const Tag = u_info.tag_type.?;
    const n = u_info.field_names.len;

    var launch_types: [n]type = undefined;
    for (u_info.field_types, 0..) |ftype, i| {
        launch_types[i] = if (@hasDecl(ftype, "LaunchArgs")) ftype.LaunchArgs else void;
    }
    const const_types = launch_types;
    const attrs: [n]std.builtin.Type.Union.FieldAttributes = @splat(.{});
    return @Union(.auto, Tag, u_info.field_names, &const_types, &attrs);
}

/// Fixed-capacity FIFO queue of deferred scene transition commands.
/// Scenes enqueue transitions during `update` or host event dispatch; the host
/// executes them deterministically at frame boundaries via `Stack.applyCommands`.
pub fn CommandQueue(comptime SceneUnion: type, comptime max_commands: usize) type {
    comptime {
        validateSceneUnion(SceneUnion);
        if (max_commands == 0) {
            @compileError("zscene.CommandQueue: max_commands must be > 0");
        }
    }

    return struct {
        const Self = @This();

        pub const SceneId = std.meta.Tag(SceneUnion);
        pub const Launch = LaunchUnion(SceneUnion);
        pub const capacity = max_commands;

        pub const Error = error{
            CommandQueueFull,
        };

        pub const Command = union(enum) {
            push: Launch,
            pop,
            replace: Launch,
            pop_to: SceneId,
            reset: Launch,
            quit,
        };

        items: [max_commands]Command = undefined,
        len: usize = 0,

        pub const empty: Self = .{};

        pub fn init() Self {
            return .{};
        }

        fn append(self: *Self, cmd: Command) Error!void {
            if (self.len >= max_commands) return error.CommandQueueFull;
            self.items[self.len] = cmd;
            self.len += 1;
        }

        pub fn push(self: *Self, launch: Launch) Error!void {
            try self.append(.{ .push = launch });
        }

        pub fn pop(self: *Self) Error!void {
            try self.append(.pop);
        }

        pub fn replace(self: *Self, launch: Launch) Error!void {
            try self.append(.{ .replace = launch });
        }

        pub fn popTo(self: *Self, id: SceneId) Error!void {
            try self.append(.{ .pop_to = id });
        }

        pub fn reset(self: *Self, launch: Launch) Error!void {
            try self.append(.{ .reset = launch });
        }

        pub fn quit(self: *Self) Error!void {
            try self.append(.quit);
        }

        pub fn clear(self: *Self) void {
            self.len = 0;
        }

        pub fn isEmpty(self: *const Self) bool {
            return self.len == 0;
        }

        pub fn count(self: *const Self) usize {
            return self.len;
        }

        pub fn slice(self: *const Self) []const Command {
            return self.items[0..self.len];
        }
    };
}

test "LaunchUnion derives typed payloads and void defaults" {
    const t = std.testing;

    const TitleScene = struct {};
    const GameplayScene = struct {
        pub const LaunchArgs = struct {
            hole: u32,
            practice: bool = false,
        };
    };
    const SettingsScene = struct {
        pub const LaunchArgs = void;
    };

    const TestScenes = union(enum) {
        title: TitleScene,
        gameplay: GameplayScene,
        settings: SettingsScene,
    };

    const Launch = LaunchUnion(TestScenes);
    const l_title: Launch = .title;
    const l_play: Launch = .{ .gameplay = .{ .hole = 4, .practice = true } };
    const l_settings: Launch = .settings;

    try t.expectEqual(std.meta.Tag(TestScenes).title, std.meta.activeTag(l_title));
    try t.expectEqual(std.meta.Tag(TestScenes).settings, std.meta.activeTag(l_settings));
    try t.expectEqual(@as(u32, 4), l_play.gameplay.hole);
    try t.expect(l_play.gameplay.practice);
}

test "CommandQueue preserves FIFO order and enforces bounded capacity" {
    const t = std.testing;

    const A = struct {};
    const B = struct {
        pub const LaunchArgs = u32;
    };
    const Scenes = union(enum) {
        a: A,
        b: B,
    };

    const Queue = CommandQueue(Scenes, 4);
    var q = Queue.init();
    try t.expect(q.isEmpty());
    try t.expectEqual(@as(usize, 0), q.count());

    try q.push(.a);
    try q.replace(.{ .b = 42 });
    try q.popTo(.a);
    try q.quit();

    try t.expect(!q.isEmpty());
    try t.expectEqual(@as(usize, 4), q.count());

    // Overflow returns explicit error without corrupting queued items.
    try t.expectError(error.CommandQueueFull, q.pop());
    try t.expectError(error.CommandQueueFull, q.reset(.a));
    try t.expectEqual(@as(usize, 4), q.count());

    const items = q.slice();
    try t.expectEqual(std.meta.Tag(Queue.Command).push, std.meta.activeTag(items[0]));
    try t.expectEqual(Queue.SceneId.a, std.meta.activeTag(items[0].push));
    try t.expectEqual(std.meta.Tag(Queue.Command).replace, std.meta.activeTag(items[1]));
    try t.expectEqual(@as(u32, 42), items[1].replace.b);
    try t.expectEqual(Queue.SceneId.a, items[2].pop_to);
    try t.expectEqual(std.meta.Tag(Queue.Command).quit, std.meta.activeTag(items[3]));

    q.clear();
    try t.expect(q.isEmpty());
    try t.expectEqual(@as(usize, 0), q.count());
    try q.reset(.{ .b = 7 });
    try t.expectEqual(@as(u32, 7), q.slice()[0].reset.b);
}
