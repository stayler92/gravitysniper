const std = @import("std");
const types = @import("types.zig");
const backend_mod = @import("backend.zig");

pub const Color = types.Color;
pub const Rect = types.Rect;
pub const BlendMode = types.BlendMode;
pub const TextureHandle = types.TextureHandle;
pub const TargetHandle = types.TargetHandle;
pub const ShaderHandle = types.ShaderHandle;
pub const Vertex2D = types.Vertex2D;
pub const UniformBinding = types.UniformBinding;
pub const BackendCapabilities = backend_mod.BackendCapabilities;
pub const TextureDesc = backend_mod.TextureDesc;
pub const TargetDesc = backend_mod.TargetDesc;
pub const ShaderSource = backend_mod.ShaderSource;

/// Per-frame telemetry recorded by `NullBackend` for headless pipeline tests.
pub const FrameStats = struct {
    frame_width: u32 = 0,
    frame_height: u32 = 0,
    pass_count: u32 = 0,
    batch_count: u32 = 0,
    vertex_count: usize = 0,
    triangle_count: usize = 0,
    scissor_changes: u32 = 0,
    blend_changes: u32 = 0,
    shader_changes: u32 = 0,
    uniform_uploads: u32 = 0,
    target_resizes: u32 = 0,
    max_scissor_depth: u32 = 0,
    current_scissor_depth: u32 = 0,
};

const TextureEntry = struct {
    width: u32,
    height: u32,
};

const TargetEntry = struct {
    width: u32,
    height: u32,
    texture: TextureHandle,
};

/// Pure-Zig headless backend for `zig build test`.
///
/// Tracks all live resource handles (detecting leaks or use-after-free), validates
/// scissor balance at pass boundaries, and records exact `FrameStats` telemetry.
pub const NullBackend = struct {
    pub const capabilities: BackendCapabilities = .{
        .render_targets = true,
        .shaders = true,
    };

    allocator: std.mem.Allocator,
    white_tex: TextureHandle = @fromBackingInt(@intCast(1)),
    next_texture_id: u32 = 2,
    next_target_id: u32 = 1,
    next_shader_id: u32 = 1,

    textures: std.AutoHashMapUnmanaged(TextureHandle, TextureEntry) = .empty,
    targets: std.AutoHashMapUnmanaged(TargetHandle, TargetEntry) = .empty,
    shaders: std.AutoHashMapUnmanaged(ShaderHandle, void) = .empty,

    in_frame: bool = false,
    in_pass: bool = false,
    active_target: ?TargetHandle = null,
    active_blend: BlendMode = .alpha,
    active_shader: ?ShaderHandle = null,
    active_scissor: ?Rect = null,

    stats: FrameStats = .{},
    total_resizes: u32 = 0,
    invalid_handle_uses: u32 = 0,
    unbalanced_scissor_passes: u32 = 0,
    /// Test hook: when true, the next `createShader` call clears this flag and returns
    /// `error.ShaderCreationFailed` without registering a shader handle.
    fail_next_shader_create: bool = false,

    pub fn init(allocator: std.mem.Allocator) NullBackend {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *NullBackend) void {
        self.textures.deinit(self.allocator);
        self.targets.deinit(self.allocator);
        self.shaders.deinit(self.allocator);
    }

    /// Number of user-created GPU resources still live (excluding the built-in white texture).
    pub fn liveResourceCount(self: *const NullBackend) usize {
        return self.textures.count() + self.targets.count() + self.shaders.count();
    }

    pub fn hasLeaks(self: *const NullBackend) bool {
        return self.liveResourceCount() > 0;
    }

    pub fn targetDimensions(self: *const NullBackend, handle: TargetHandle) ?[2]u32 {
        const entry = self.targets.get(handle) orelse return null;
        return .{ entry.width, entry.height };
    }

    fn isLiveTexture(self: *const NullBackend, handle: TextureHandle) bool {
        if (handle == self.white_tex) return true;
        if (self.textures.contains(handle)) return true;
        var it = self.targets.valueIterator();
        while (it.next()) |t| {
            if (t.texture == handle) return true;
        }
        return false;
    }

    pub fn whiteTexture(self: *const NullBackend) TextureHandle {
        return self.white_tex;
    }

    pub fn createTexture(self: *NullBackend, desc: TextureDesc) !TextureHandle {
        const id: TextureHandle = @fromBackingInt(@intCast(self.next_texture_id));
        self.next_texture_id += 1;
        try self.textures.put(self.allocator, id, .{
            .width = desc.width,
            .height = desc.height,
        });
        return id;
    }

    pub fn destroyTexture(self: *NullBackend, handle: TextureHandle) void {
        if (handle == .invalid or handle == self.white_tex) return;
        if (!self.textures.remove(handle)) {
            self.invalid_handle_uses += 1;
        }
    }

    pub fn createTarget(self: *NullBackend, _: TargetDesc, width: u32, height: u32) !TargetHandle {
        const tid: TargetHandle = @fromBackingInt(@intCast(self.next_target_id));
        self.next_target_id += 1;
        const tex: TextureHandle = @fromBackingInt(@intCast(self.next_texture_id));
        self.next_texture_id += 1;
        try self.targets.put(self.allocator, tid, .{
            .width = @max(width, 1),
            .height = @max(height, 1),
            .texture = tex,
        });
        return tid;
    }

    pub fn resizeTarget(self: *NullBackend, handle: TargetHandle, width: u32, height: u32) !void {
        if (self.targets.getPtr(handle)) |entry| {
            entry.width = @max(width, 1);
            entry.height = @max(height, 1);
            self.stats.target_resizes += 1;
            self.total_resizes += 1;
        } else {
            self.invalid_handle_uses += 1;
            return error.InvalidTargetHandle;
        }
    }

    pub fn destroyTarget(self: *NullBackend, handle: TargetHandle) void {
        if (handle == .invalid) return;
        if (!self.targets.remove(handle)) {
            self.invalid_handle_uses += 1;
        }
    }

    pub fn targetTexture(self: *const NullBackend, handle: TargetHandle) TextureHandle {
        const entry = self.targets.get(handle) orelse return .invalid;
        return entry.texture;
    }

    pub fn createShader(self: *NullBackend, _: ShaderSource) !ShaderHandle {
        if (self.fail_next_shader_create) {
            self.fail_next_shader_create = false;
            return error.ShaderCreationFailed;
        }
        const id: ShaderHandle = @fromBackingInt(@intCast(self.next_shader_id));
        self.next_shader_id += 1;
        try self.shaders.put(self.allocator, id, {});
        return id;
    }

    pub fn destroyShader(self: *NullBackend, handle: ShaderHandle) void {
        if (handle == .invalid) return;
        if (!self.shaders.remove(handle)) {
            self.invalid_handle_uses += 1;
        }
    }

    pub fn beginFrame(self: *NullBackend, width: u32, height: u32) void {
        std.debug.assert(!self.in_frame);
        self.in_frame = true;
        self.stats = .{
            .frame_width = width,
            .frame_height = height,
        };
    }

    pub fn endFrame(self: *NullBackend) void {
        std.debug.assert(self.in_frame);
        std.debug.assert(!self.in_pass);
        self.in_frame = false;
    }

    pub fn beginPass(self: *NullBackend, target: ?TargetHandle, _: ?Color) void {
        std.debug.assert(self.in_frame);
        std.debug.assert(!self.in_pass);
        if (target) |t| {
            if (!self.targets.contains(t)) {
                self.invalid_handle_uses += 1;
            }
        }
        self.in_pass = true;
        self.active_target = target;
        self.stats.pass_count += 1;
    }

    pub fn endPass(self: *NullBackend) void {
        std.debug.assert(self.in_pass);
        if (self.stats.current_scissor_depth != 0) {
            self.unbalanced_scissor_passes += 1;
            self.stats.current_scissor_depth = 0;
            self.active_scissor = null;
        }
        self.in_pass = false;
        self.active_target = null;
    }

    pub fn setScissor(self: *NullBackend, rect: ?Rect) void {
        self.active_scissor = rect;
        self.stats.scissor_changes += 1;
        if (rect != null) {
            self.stats.current_scissor_depth = 1;
            self.stats.max_scissor_depth = @max(self.stats.max_scissor_depth, 1);
        } else {
            self.stats.current_scissor_depth = 0;
        }
    }

    pub fn setBlendMode(self: *NullBackend, mode: BlendMode) void {
        if (self.active_blend != mode) {
            self.active_blend = mode;
            self.stats.blend_changes += 1;
        }
    }

    pub fn setShader(self: *NullBackend, shader: ?ShaderHandle, uniform_bindings: []const UniformBinding) void {
        if (shader) |s| {
            if (!self.shaders.contains(s)) {
                self.invalid_handle_uses += 1;
            }
        }
        if (self.active_shader != shader) {
            self.active_shader = shader;
            self.stats.shader_changes += 1;
        }
        if (shader != null) {
            self.stats.uniform_uploads += @intCast(uniform_bindings.len);
        }
    }

    pub fn submitMesh(self: *NullBackend, verts: []const Vertex2D, indices: []const u32, texture: TextureHandle) void {
        std.debug.assert(self.in_pass);
        std.debug.assert(indices.len % 3 == 0);
        if (!self.isLiveTexture(texture)) {
            self.invalid_handle_uses += 1;
        }
        for (indices) |idx| {
            std.debug.assert(idx < verts.len);
        }
        self.stats.batch_count += 1;
        self.stats.vertex_count += verts.len;
        self.stats.triangle_count += indices.len / 3;
    }
};

comptime {
    backend_mod.verifyBackend(NullBackend);
}

test "NullBackend tracks live handles, detects leaks, resizes targets, and records stats" {
    const allocator = std.testing.allocator;
    var nb = NullBackend.init(allocator);
    defer nb.deinit();

    const tex = try nb.createTexture(.{ .width = 16, .height = 16, .pixels = &.{} });
    const target = try nb.createTarget(.{ .sizing = .viewport }, 800, 600);
    const shader = try nb.createShader(.{});

    try std.testing.expect(nb.hasLeaks());
    try std.testing.expectEqual(@as(usize, 3), nb.liveResourceCount());

    nb.beginFrame(1280, 720);
    try nb.resizeTarget(target, 1280, 720);
    try std.testing.expectEqual(@as([2]u32, .{ 1280, 720 }), nb.targetDimensions(target).?);

    nb.beginPass(target, Color.black);
    nb.setBlendMode(.additive);
    nb.setShader(shader, &.{.{ .name = "u_time", .value = .{ .float = 1.0 } }});
    nb.setScissor(.{ .x = 0, .y = 0, .width = 100, .height = 100 });
    const verts = [_]Vertex2D{
        .{ .x = 0, .y = 0, .u = 0, .v = 0, .color = Color.white },
        .{ .x = 0, .y = 10, .u = 0, .v = 1, .color = Color.white },
        .{ .x = 10, .y = 10, .u = 1, .v = 1, .color = Color.white },
    };
    const indices = [_]u32{ 0, 1, 2 };
    nb.submitMesh(&verts, &indices, tex);
    nb.setScissor(null);
    nb.setShader(null, &.{});
    nb.setBlendMode(.alpha);
    nb.endPass();
    nb.endFrame();

    try std.testing.expectEqual(@as(u32, 1), nb.stats.pass_count);
    try std.testing.expectEqual(@as(u32, 1), nb.stats.batch_count);
    try std.testing.expectEqual(@as(usize, 1), nb.stats.triangle_count);
    try std.testing.expectEqual(@as(u32, 1), nb.stats.target_resizes);
    try std.testing.expectEqual(@as(u32, 1), nb.stats.uniform_uploads);
    try std.testing.expectEqual(@as(u32, 0), nb.stats.current_scissor_depth);
    try std.testing.expectEqual(@as(u32, 0), nb.invalid_handle_uses);
    try std.testing.expectEqual(@as(u32, 0), nb.unbalanced_scissor_passes);

    nb.destroyShader(shader);
    nb.destroyTarget(target);
    nb.destroyTexture(tex);
    try std.testing.expect(!nb.hasLeaks());
}
