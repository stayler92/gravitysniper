//! Thin Raylib 6.2 / `rlgl` execution backend implementing the `zrend` GPU contract.
//!
//! All 2D geometry tessellation, sorting, and glyph quad layout happen in pure Zig
//! inside `zrend`. This backend executes only low-level frame, render-target, texture,
//! shader, scissor, blend, and indexed mesh operations.
const std = @import("std");
const zrend = @import("zrend");
const c = @import("c.zig");

const rl = c.rl;
const rlgl = c.rlgl;

pub const Color = zrend.Color;
pub const Rect = zrend.Rect;
pub const BlendMode = zrend.BlendMode;
pub const TextureHandle = zrend.TextureHandle;
pub const TargetHandle = zrend.TargetHandle;
pub const ShaderHandle = zrend.ShaderHandle;
pub const Vertex2D = zrend.Vertex2D;
pub const UniformBinding = zrend.UniformBinding;
pub const BackendCapabilities = zrend.BackendCapabilities;
pub const TextureDesc = zrend.TextureDesc;
pub const TextureFilter = zrend.TextureFilter;
pub const TargetDesc = zrend.TargetDesc;
pub const ShaderSource = zrend.ShaderSource;

const BoundShaderTexture = struct {
    loc: c_int,
    tex: rl.Texture2D,
};

const TextureEntry = struct {
    tex: rl.Texture2D,
    owned: bool,
};

const TargetEntry = struct {
    rt: rl.RenderTexture2D,
    tex_handle: TextureHandle,
    filter: TextureFilter,
};

/// Per-shader uniform location cache avoiding repeated `glGetUniformLocation` lookups
/// across per-object uniform uploads. Owns duplicated key slices for lifetime safety.
const UniformLocCache = struct {
    locs: std.StringHashMapUnmanaged(c_int) = .empty,

    fn deinit(self: *UniformLocCache, allocator: std.mem.Allocator) void {
        var it = self.locs.keyIterator();
        while (it.next()) |key| {
            allocator.free(key.*);
        }
        self.locs.deinit(allocator);
    }

    fn getOrResolve(
        self: *UniformLocCache,
        allocator: std.mem.Allocator,
        name: [:0]const u8,
        resolver_ctx: anytype,
        comptime resolve_fn: fn (@TypeOf(resolver_ctx), [:0]const u8) c_int,
    ) c_int {
        if (self.locs.get(name)) |cached| return cached;
        const loc = resolve_fn(resolver_ctx, name);
        const owned_key = allocator.dupe(u8, name) catch return loc;
        self.locs.put(allocator, owned_key, loc) catch {
            allocator.free(owned_key);
        };
        return loc;
    }
};

const ShaderEntry = struct {
    shader: rl.Shader,
    uniform_locs: UniformLocCache = .{},

    fn deinit(self: *ShaderEntry, allocator: std.mem.Allocator) void {
        self.uniform_locs.deinit(allocator);
        rl.UnloadShader(self.shader);
    }

    fn queryRlLocation(sh: rl.Shader, name: [:0]const u8) c_int {
        return rl.GetShaderLocation(sh, name.ptr);
    }

    fn resolveUniformLocation(self: *ShaderEntry, allocator: std.mem.Allocator, name: [:0]const u8) c_int {
        return self.uniform_locs.getOrResolve(allocator, name, self.shader, queryRlLocation);
    }
};

fn toRlColor(col: Color) rl.Color {
    return .{ .r = col.r, .g = col.g, .b = col.b, .a = col.a };
}

fn toRlFilter(filter: TextureFilter) c_int {
    return switch (filter) {
        .nearest => rl.TEXTURE_FILTER_POINT,
        .linear => rl.TEXTURE_FILTER_BILINEAR,
    };
}

/// Thin Raylib 6.2 + `rlgl` backend conforming to `zrend.verifyBackend`.
pub const RaylibBackend = struct {
    pub const capabilities: BackendCapabilities = .{
        .render_targets = true,
        .shaders = true,
        .target_origin_bottom_left = true,
    };

    /// Maximum triangle vertices emitted per `rlBegin`/`rlEnd` chunk.
    /// Must be a multiple of 3 and comfortably below `rlgl`'s internal batch buffer.
    pub const max_chunk_verts: usize = 512 * 3;

    allocator: std.mem.Allocator,
    white_tex_handle: TextureHandle = @fromBackingInt(@intCast(1)),
    next_texture_id: u32 = 2,
    next_target_id: u32 = 1,
    next_shader_id: u32 = 1,

    textures: std.AutoHashMapUnmanaged(TextureHandle, TextureEntry) = .empty,
    targets: std.AutoHashMapUnmanaged(TargetHandle, TargetEntry) = .empty,
    shaders: std.AutoHashMapUnmanaged(ShaderHandle, ShaderEntry) = .empty,

    active_target: ?TargetHandle = null,
    active_capture_pass: bool = false,
    active_scissor: bool = false,
    active_blend: BlendMode = .alpha,
    active_shader: ?ShaderHandle = null,
    active_shader_textures: [4]BoundShaderTexture = undefined,
    active_shader_texture_count: usize = 0,

    capture_rt: ?rl.RenderTexture2D = null,
    capture_width: u32 = 0,
    capture_height: u32 = 0,
    capture_active: bool = false,

    frame_start_time: f64 = 0.0,
    /// CPU time spent between `beginFrame` and `rl.EndDrawing` (excluding VSync / FPS-cap sleep), in ms.
    last_render_ms: f32 = 0.0,

    pub fn init(allocator: std.mem.Allocator) RaylibBackend {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *RaylibBackend) void {
        if (self.capture_rt) |rt| {
            rl.UnloadRenderTexture(rt);
            self.capture_rt = null;
            self.capture_width = 0;
            self.capture_height = 0;
            self.capture_active = false;
            self.active_capture_pass = false;
        }

        var sh_it = self.shaders.valueIterator();
        while (sh_it.next()) |entry| {
            entry.deinit(self.allocator);
        }
        self.shaders.deinit(self.allocator);

        var rt_it = self.targets.valueIterator();
        while (rt_it.next()) |entry| {
            _ = self.textures.remove(entry.tex_handle);
            rl.UnloadRenderTexture(entry.rt);
        }
        self.targets.deinit(self.allocator);

        var tex_it = self.textures.valueIterator();
        while (tex_it.next()) |entry| {
            if (entry.owned and entry.tex.id != 0) {
                rl.UnloadTexture(entry.tex);
            }
        }
        self.textures.deinit(self.allocator);
    }

    pub fn whiteTexture(self: *const RaylibBackend) TextureHandle {
        return self.white_tex_handle;
    }

    /// Registers an existing Raylib `Texture2D` under a `zrend.TextureHandle`.
    pub fn registerTexture(self: *RaylibBackend, tex: rl.Texture2D, owned: bool) !TextureHandle {
        const handle: TextureHandle = @fromBackingInt(@intCast(self.next_texture_id));
        self.next_texture_id += 1;
        try self.textures.put(self.allocator, handle, .{ .tex = tex, .owned = owned });
        return handle;
    }

    pub fn createTexture(self: *RaylibBackend, desc: TextureDesc) !TextureHandle {
        const w: c_int = @intCast(@max(desc.width, 1));
        const h: c_int = @intCast(@max(desc.height, 1));
        const expected_bytes: usize = @as(usize, @intCast(w)) * @as(usize, @intCast(h)) * 4;

        var tex: rl.Texture2D = undefined;
        if (desc.pixels.len >= expected_bytes) {
            const img: rl.Image = .{
                .data = @ptrCast(@constCast(desc.pixels.ptr)),
                .width = w,
                .height = h,
                .mipmaps = 1,
                .format = rl.PIXELFORMAT_UNCOMPRESSED_R8G8B8A8,
            };
            tex = rl.LoadTextureFromImage(img);
        } else {
            // Fallback 1x1 white image if caller provided an empty placeholder buffer.
            var pixel = [4]u8{ 255, 255, 255, 255 };
            const img: rl.Image = .{
                .data = @ptrCast(&pixel),
                .width = 1,
                .height = 1,
                .mipmaps = 1,
                .format = rl.PIXELFORMAT_UNCOMPRESSED_R8G8B8A8,
            };
            tex = rl.LoadTextureFromImage(img);
        }

        if (tex.id == 0) return error.TextureCreationFailed;
        rl.SetTextureFilter(tex, toRlFilter(desc.filter));
        return self.registerTexture(tex, true);
    }

    pub fn destroyTexture(self: *RaylibBackend, handle: TextureHandle) void {
        if (handle == .invalid or handle == self.white_tex_handle) return;
        if (self.textures.fetchRemove(handle)) |kv| {
            if (kv.value.owned and kv.value.tex.id != 0) {
                rl.UnloadTexture(kv.value.tex);
            }
        }
    }

    pub fn createTarget(self: *RaylibBackend, desc: TargetDesc, width: u32, height: u32) !TargetHandle {
        const w: c_int = @intCast(@max(width, 1));
        const h: c_int = @intCast(@max(height, 1));
        const rt = rl.LoadRenderTexture(w, h);
        if (rt.id == 0) return error.TargetCreationFailed;
        rl.SetTextureFilter(rt.texture, toRlFilter(desc.filter));
        rl.SetTextureWrap(rt.texture, rl.TEXTURE_WRAP_CLAMP);

        const tex_handle = try self.registerTexture(rt.texture, false);
        errdefer _ = self.textures.remove(tex_handle);

        const target_handle: TargetHandle = @fromBackingInt(@intCast(self.next_target_id));
        self.next_target_id += 1;
        try self.targets.put(self.allocator, target_handle, .{
            .rt = rt,
            .tex_handle = tex_handle,
            .filter = desc.filter,
        });
        return target_handle;
    }

    pub fn resizeTarget(self: *RaylibBackend, handle: TargetHandle, width: u32, height: u32) !void {
        const entry = self.targets.getPtr(handle) orelse return error.InvalidTargetHandle;
        const w: c_int = @intCast(@max(width, 1));
        const h: c_int = @intCast(@max(height, 1));
        if (entry.rt.texture.width == w and entry.rt.texture.height == h) return;

        const new_rt = rl.LoadRenderTexture(w, h);
        if (new_rt.id == 0) return error.TargetResizeFailed;
        rl.SetTextureFilter(new_rt.texture, toRlFilter(entry.filter));
        rl.SetTextureWrap(new_rt.texture, rl.TEXTURE_WRAP_CLAMP);

        rl.UnloadRenderTexture(entry.rt);
        entry.rt = new_rt;
        if (self.textures.getPtr(entry.tex_handle)) |tex_entry| {
            tex_entry.tex = new_rt.texture;
        }
    }

    pub fn destroyTarget(self: *RaylibBackend, handle: TargetHandle) void {
        if (handle == .invalid) return;
        if (self.targets.fetchRemove(handle)) |kv| {
            _ = self.textures.remove(kv.value.tex_handle);
            rl.UnloadRenderTexture(kv.value.rt);
        }
    }

    pub fn targetTexture(self: *const RaylibBackend, handle: TargetHandle) TextureHandle {
        const entry = self.targets.get(handle) orelse return .invalid;
        return entry.tex_handle;
    }

    pub fn createShader(self: *RaylibBackend, src: ShaderSource) !ShaderHandle {
        const vs_ptr: [*c]const u8 = if (src.vertex_src) |s| s.ptr else null;
        const fs_ptr: [*c]const u8 = if (src.fragment_src) |s| s.ptr else null;
        const sh = rl.LoadShaderFromMemory(vs_ptr, fs_ptr);
        const default_id = rlgl.rlGetShaderIdDefault();
        if (!rl.IsShaderValid(sh) or sh.id == 0 or sh.id == default_id) {
            if (sh.id != 0 and sh.id != default_id) {
                rl.UnloadShader(sh);
            }
            return error.ShaderCreationFailed;
        }

        const handle: ShaderHandle = @fromBackingInt(@intCast(self.next_shader_id));
        self.next_shader_id += 1;
        try self.shaders.put(self.allocator, handle, .{ .shader = sh });
        return handle;
    }

    /// Prepares an offscreen `RenderTexture2D` at `(width, height)` and redirects subsequent
    /// `.swapchain` (`null` target) passes into it until `endCaptureAndExportPng` or `cancelCapture`.
    pub fn beginCapture(self: *RaylibBackend, width: u32, height: u32) !void {
        const w = @max(width, 1);
        const h = @max(height, 1);
        if (self.capture_rt == null or self.capture_width != w or self.capture_height != h) {
            const new_rt = rl.LoadRenderTexture(@intCast(w), @intCast(h));
            if (new_rt.id == 0) return error.TargetCreationFailed;
            if (self.capture_rt) |old_rt| {
                rl.UnloadRenderTexture(old_rt);
            }
            self.capture_rt = new_rt;
            self.capture_width = w;
            self.capture_height = h;
        }
        self.capture_active = true;
        self.active_capture_pass = false;
    }

    /// Cancels an active offscreen capture without exporting an image.
    pub fn cancelCapture(self: *RaylibBackend) void {
        self.capture_active = false;
        self.active_capture_pass = false;
    }

    /// Ends offscreen capture, flips the FBO texture into top-left orientation, and writes a PNG file.
    pub fn endCaptureAndExportPng(self: *RaylibBackend, path: [:0]const u8) !void {
        defer {
            self.capture_active = false;
            self.active_capture_pass = false;
        }
        const rt = self.capture_rt orelse return error.CaptureNotActive;
        rlgl.rlDrawRenderBatchActive();
        var img = rl.LoadImageFromTexture(rt.texture);
        if (img.data == null) return error.CaptureReadbackFailed;
        defer rl.UnloadImage(img);
        rl.ImageFlipVertical(&img);
        if (!rl.ExportImage(img, path.ptr)) return error.PngExportFailed;
    }

    pub fn destroyShader(self: *RaylibBackend, handle: ShaderHandle) void {
        if (handle == .invalid) return;
        if (self.shaders.fetchRemove(handle)) |kv| {
            var entry = kv.value;
            entry.deinit(self.allocator);
        }
    }

    pub fn nowSeconds(_: *const RaylibBackend) f64 {
        return rl.GetTime();
    }

    pub fn beginFrame(self: *RaylibBackend, _: u32, _: u32) void {
        self.frame_start_time = rl.GetTime();
        if (!self.capture_active) {
            rl.BeginDrawing();
        }
    }

    pub fn endFrame(self: *RaylibBackend) void {
        rlgl.rlDrawRenderBatchActive();
        self.last_render_ms = @floatCast(@max(0.0, (rl.GetTime() - self.frame_start_time) * 1000.0));
        if (!self.capture_active) {
            rl.EndDrawing();
        }
    }

    pub fn beginPass(self: *RaylibBackend, target: ?TargetHandle, clear_color: ?Color) void {
        rlgl.rlDrawRenderBatchActive();
        if (target) |tid| {
            if (self.targets.get(tid)) |entry| {
                rl.BeginTextureMode(entry.rt);
                self.active_target = tid;
            }
        } else if (self.capture_active) {
            if (self.capture_rt) |rt| {
                rl.BeginTextureMode(rt);
                self.active_capture_pass = true;
            }
            self.active_target = null;
        } else {
            self.active_target = null;
        }
        if (clear_color) |col| {
            rl.ClearBackground(toRlColor(col));
        }
    }

    pub fn endPass(self: *RaylibBackend) void {
        rlgl.rlDrawRenderBatchActive();
        if (self.active_scissor) {
            rl.EndScissorMode();
            self.active_scissor = false;
        }
        if (self.active_shader != null) {
            rl.EndShaderMode();
            self.active_shader = null;
            self.active_shader_texture_count = 0;
        }
        if (self.active_blend != .alpha) {
            rl.EndBlendMode();
            self.active_blend = .alpha;
        }
        if (self.active_target != null) {
            rl.EndTextureMode();
            self.active_target = null;
        } else if (self.active_capture_pass) {
            rl.EndTextureMode();
            self.active_capture_pass = false;
        }
    }

    pub fn setScissor(self: *RaylibBackend, rect: ?Rect) void {
        rlgl.rlDrawRenderBatchActive();
        if (self.active_scissor) {
            rl.EndScissorMode();
            self.active_scissor = false;
        }
        if (rect) |r| {
            const x: c_int = @intFromFloat(@round(r.x));
            const y: c_int = @intFromFloat(@round(r.y));
            const w: c_int = @intFromFloat(@max(0.0, @round(r.width)));
            const h: c_int = @intFromFloat(@max(0.0, @round(r.height)));
            rl.BeginScissorMode(x, y, w, h);
            self.active_scissor = true;
        }
    }

    pub fn setBlendMode(self: *RaylibBackend, mode: BlendMode) void {
        if (self.active_blend == mode) return;
        rlgl.rlDrawRenderBatchActive();
        if (self.active_blend != .alpha) {
            rl.EndBlendMode();
        }
        switch (mode) {
            .alpha => {},
            .additive => rl.BeginBlendMode(rl.BLEND_ADDITIVE),
            .premultiplied => rl.BeginBlendMode(rl.BLEND_ALPHA_PREMULTIPLY),
        }
        self.active_blend = mode;
    }

    pub fn setShader(self: *RaylibBackend, shader: ?ShaderHandle, uniform_bindings: []const UniformBinding) void {
        rlgl.rlDrawRenderBatchActive();
        if (self.active_shader != shader) {
            if (self.active_shader != null) {
                rl.EndShaderMode();
                self.active_shader = null;
            }
            self.active_shader_texture_count = 0;
            if (shader) |sid| {
                if (self.shaders.getPtr(sid)) |entry| {
                    rl.BeginShaderMode(entry.shader);
                    self.active_shader = sid;
                }
            }
        } else {
            self.active_shader_texture_count = 0;
        }

        if (self.active_shader) |sid| {
            if (self.shaders.getPtr(sid)) |sh_entry| {
                const sh = sh_entry.shader;
                for (uniform_bindings) |binding| {
                    const loc = sh_entry.resolveUniformLocation(self.allocator, binding.name);
                    if (loc < 0) continue;
                    switch (binding.value) {
                        .float => |v| {
                            var val = v;
                            rl.SetShaderValue(sh, loc, @ptrCast(&val), rl.SHADER_UNIFORM_FLOAT);
                        },
                        .vec2 => |v| {
                            var val = v;
                            rl.SetShaderValue(sh, loc, @ptrCast(&val), rl.SHADER_UNIFORM_VEC2);
                        },
                        .vec3 => |v| {
                            var val = v;
                            rl.SetShaderValue(sh, loc, @ptrCast(&val), rl.SHADER_UNIFORM_VEC3);
                        },
                        .vec4 => |v| {
                            var val = v;
                            rl.SetShaderValue(sh, loc, @ptrCast(&val), rl.SHADER_UNIFORM_VEC4);
                        },
                        .int => |v| {
                            var val = v;
                            rl.SetShaderValue(sh, loc, @ptrCast(&val), rl.SHADER_UNIFORM_INT);
                        },
                        .texture => |th| {
                            if (self.textures.get(th)) |entry| {
                                rl.SetShaderValueTexture(sh, loc, entry.tex);
                                if (self.active_shader_texture_count < self.active_shader_textures.len) {
                                    self.active_shader_textures[self.active_shader_texture_count] = .{
                                        .loc = loc,
                                        .tex = entry.tex,
                                    };
                                    self.active_shader_texture_count += 1;
                                }
                            }
                        },
                    }
                }
            }
        }
    }

    fn resolveTextureId(self: *const RaylibBackend, handle: TextureHandle) c_uint {
        if (handle == self.white_tex_handle or handle == .invalid) {
            return rlgl.rlGetTextureIdDefault();
        }
        if (self.textures.get(handle)) |entry| {
            return entry.tex.id;
        }
        return rlgl.rlGetTextureIdDefault();
    }

    pub fn submitMesh(self: *RaylibBackend, verts: []const Vertex2D, indices: []const u32, texture: TextureHandle) void {
        if (indices.len < 3) return;
        std.debug.assert(indices.len % 3 == 0);

        const tex_id = self.resolveTextureId(texture);

        var offset: usize = 0;
        while (offset < indices.len) {
            const remaining = indices.len - offset;
            const chunk = @min(remaining, max_chunk_verts);

            _ = rlgl.rlCheckRenderBatchLimit(@intCast(chunk));
            if (self.active_shader) |sid| {
                if (self.active_shader_texture_count > 0) {
                    if (self.shaders.get(sid)) |sh_entry| {
                        for (self.active_shader_textures[0..self.active_shader_texture_count]) |bound| {
                            rl.SetShaderValueTexture(sh_entry.shader, bound.loc, bound.tex);
                        }
                    }
                }
            }
            rlgl.rlSetTexture(tex_id);
            rlgl.rlBegin(rlgl.RL_TRIANGLES);
            for (indices[offset .. offset + chunk]) |idx| {
                const v = verts[idx];
                rlgl.rlColor4ub(v.color.r, v.color.g, v.color.b, v.color.a);
                rlgl.rlTexCoord2f(v.u, v.v);
                rlgl.rlVertex2f(v.x, v.y);
            }
            rlgl.rlEnd();

            offset += chunk;
        }
    }
};

comptime {
    zrend.verifyBackend(RaylibBackend);
}

test "RaylibBackend satisfies zrend comptime backend contract and declares full capabilities" {
    try std.testing.expect(RaylibBackend.capabilities.render_targets);
    try std.testing.expect(RaylibBackend.capabilities.shaders);
    try std.testing.expect(RaylibBackend.capabilities.target_origin_bottom_left);
    try std.testing.expectEqual(@as(usize, 0), RaylibBackend.max_chunk_verts % 3);

    var backend = RaylibBackend.init(std.testing.allocator);
    defer backend.deinit();
    try std.testing.expect(backend.whiteTexture().isValid());
}

test "UniformLocCache caches resolved and missing uniform locations with zero leaks" {
    const allocator = std.testing.allocator;
    const MockResolver = struct {
        calls: usize = 0,
        fn resolve(self: *@This(), name: [:0]const u8) c_int {
            self.calls += 1;
            if (std.mem.eql(u8, name, "u_time")) return 3;
            if (std.mem.eql(u8, name, "u_strength")) return 7;
            return -1;
        }
    };

    var resolver: MockResolver = .{};
    var cache: UniformLocCache = .{};
    defer cache.deinit(allocator);

    try std.testing.expectEqual(@as(c_int, 3), cache.getOrResolve(allocator, "u_time", &resolver, MockResolver.resolve));
    try std.testing.expectEqual(@as(c_int, 3), cache.getOrResolve(allocator, "u_time", &resolver, MockResolver.resolve));
    try std.testing.expectEqual(@as(usize, 1), resolver.calls);

    try std.testing.expectEqual(@as(c_int, 7), cache.getOrResolve(allocator, "u_strength", &resolver, MockResolver.resolve));
    try std.testing.expectEqual(@as(c_int, -1), cache.getOrResolve(allocator, "u_missing", &resolver, MockResolver.resolve));
    try std.testing.expectEqual(@as(c_int, -1), cache.getOrResolve(allocator, "u_missing", &resolver, MockResolver.resolve));
    try std.testing.expectEqual(@as(usize, 3), resolver.calls);
}
