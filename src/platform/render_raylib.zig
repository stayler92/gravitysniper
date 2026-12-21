//! Thin Raylib 6.2 / `rlgl` execution backend implementing the `zrend` GPU contract.
//!
//! All 2D geometry tessellation, sorting, and glyph quad layout happen in pure Zig
//! inside `zrend`. This backend executes only low-level frame, render-target, texture,
//! shader, scissor, blend, and indexed mesh operations.
const std = @import("std");
const assets = @import("assets");
const zrend = @import("zrend");
const c = @import("c.zig");
const ui_display = @import("../ui/display.zig");
const ui_fonts = @import("../ui/fonts.zig");
const ui_theme = @import("../ui/theme.zig");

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

pub const TraceLogSink = *const fn (level: []const u8, message: []const u8) void;

const TraceLogFn = @typeInfo(@typeInfo(rl.TraceLogCallback).optional.child).pointer.child;
const VaListArg = @typeInfo(TraceLogFn).@"fn".param_types[2].?;
extern "c" fn vsnprintf(buf: [*]u8, size: usize, fmt: [*:0]const u8, ap: VaListArg) c_int;

var active_trace_sink: ?TraceLogSink = null;

/// Installs or clears a Zig callback receiving Raylib C `TraceLog` messages so
/// headless/JSONL debug sessions never leak Raylib diagnostics onto `stdout`.
pub fn setTraceLogSink(sink: ?TraceLogSink) void {
    active_trace_sink = sink;
    if (sink != null) {
        rl.SetTraceLogCallback(raylibTraceCallback);
    } else {
        rl.SetTraceLogCallback(null);
    }
}

fn raylibTraceCallback(log_level: c_int, text: [*c]const u8, args: VaListArg) callconv(.c) void {
    const sink = active_trace_sink orelse return;
    if (text == null) return;
    const level: []const u8 = switch (log_level) {
        rl.LOG_TRACE => "trace",
        rl.LOG_DEBUG => "debug",
        rl.LOG_INFO => "info",
        rl.LOG_WARNING => "warn",
        rl.LOG_ERROR => "err",
        rl.LOG_FATAL => "fatal",
        else => "info",
    };
    var buf: [1024]u8 = undefined;
    const n = vsnprintf(&buf, buf.len, text, args);
    if (n <= 0) return;
    const len: usize = @min(@as(usize, @intCast(n)), buf.len - 1);
    const trimmed = std.mem.trimEnd(u8, buf[0..len], "\r\n");
    if (trimmed.len > 0) sink(level, trimmed);
}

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

const rl_ui_codepoints: [ui_fonts.ui_codepoints.len]c_int = blk: {
    var out: [ui_fonts.ui_codepoints.len]c_int = undefined;
    for (ui_fonts.ui_codepoints, 0..) |cp, i| {
        out[i] = @intCast(cp);
    }
    break :blk out;
};

/// Rasterizes embedded TTF bytes at `pixel_size` using Raylib's stb_truetype loader,
/// copies every glyph's UV rect and metrics into a pure-Zig `zrend.FontAtlas`,
/// registers the GPU atlas texture on `backend`, and immediately frees CPU glyph data.
pub fn loadFontAtlasFromTtf(
    allocator: std.mem.Allocator,
    backend: *RaylibBackend,
    ttf_bytes: []const u8,
    pixel_size: u16,
) !zrend.FontAtlas {
    const f = rl.LoadFontFromMemory(
        ".ttf",
        ttf_bytes.ptr,
        @intCast(ttf_bytes.len),
        @intCast(pixel_size),
        @constCast(&rl_ui_codepoints),
        @intCast(rl_ui_codepoints.len),
    );
    if (!rl.IsFontValid(f) or f.texture.id == 0) {
        return error.FontLoadFailed;
    }
    // Always free CPU-side glyph buffers once copied into `zrend.FontAtlas`.
    defer {
        rl.UnloadFontData(f.glyphs, f.glyphCount);
        rl.MemFree(f.recs);
    }

    rl.SetTextureFilter(f.texture, rl.TEXTURE_FILTER_BILINEAR);

    const tex_w: f32 = @floatFromInt(@max(f.texture.width, 1));
    const tex_h: f32 = @floatFromInt(@max(f.texture.height, 1));
    const pad: f32 = @floatFromInt(f.glyphPadding);
    const glyph_count: usize = @intCast(@max(f.glyphCount, 0));

    const metrics = try allocator.alloc(zrend.GlyphMetric, glyph_count);
    defer allocator.free(metrics);

    for (0..glyph_count) |i| {
        const g = f.glyphs[i];
        const rec = f.recs[i];
        const cp_raw = g.value;
        const cp: u21 = if (cp_raw >= 0 and cp_raw <= 0x10FFFF) @intCast(cp_raw) else '?';
        const is_whitespace = (cp == ' ' or cp == 0x00A0 or cp == '\t');
        const adv: f32 = if (g.advanceX != 0)
            @floatFromInt(g.advanceX)
        else
            rec.width + @as(f32, @floatFromInt(g.offsetX));

        if (is_whitespace) {
            metrics[i] = .{
                .codepoint = cp,
                .uv = .{},
                .width = 0.0,
                .height = 0.0,
                .offset_x = 0.0,
                .offset_y = 0.0,
                .advance_x = adv,
                .present = true,
            };
        } else {
            const sx = rec.x - pad;
            const sy = rec.y - pad;
            const sw = rec.width + 2.0 * pad;
            const sh = rec.height + 2.0 * pad;
            metrics[i] = .{
                .codepoint = cp,
                .uv = .{
                    .u0 = sx / tex_w,
                    .v0 = sy / tex_h,
                    .u1 = (sx + sw) / tex_w,
                    .v1 = (sy + sh) / tex_h,
                },
                .width = sw,
                .height = sh,
                .offset_x = @as(f32, @floatFromInt(g.offsetX)) - pad,
                .offset_y = @as(f32, @floatFromInt(g.offsetY)) - pad,
                .advance_x = adv,
                .present = true,
            };
        }
    }

    const tex_handle = try backend.registerTexture(f.texture, true);
    errdefer backend.destroyTexture(tex_handle);

    const base_size: f32 = @floatFromInt(@max(f.baseSize, 1));
    return zrend.FontAtlas.init(allocator, tex_handle, base_size, base_size, metrics);
}

/// Rasterizes Gravity Sniper's embedded Open Sans Regular & Semibold fonts across
/// every size in `theme.font_sizes` scaled by `raster_scale` into a pure-Zig `FontSet`.
/// Must be called after `InitWindow`.
pub fn loadFontSet(allocator: std.mem.Allocator, backend: *RaylibBackend, raster_scale: f32) !ui_fonts.FontSet {
    const safe_scale = if (std.math.isFinite(raster_scale) and raster_scale >= 0.5) raster_scale else 1.0;
    const sources = [ui_theme.font_weight_count][]const u8{
        assets.open_sans_regular,
        assets.open_sans_semibold,
    };

    var set: ui_fonts.FontSet = .{ .raster_scale = safe_scale, .initialized = false };
    var built: usize = 0;
    errdefer {
        var idx: usize = 0;
        for (&set.atlases) |*row| {
            for (row) |*atlas| {
                if (idx < built) {
                    if (atlas.texture.isValid()) backend.destroyTexture(atlas.texture);
                    atlas.deinit(allocator);
                }
                idx += 1;
            }
        }
    }

    for (sources, 0..) |ttf_bytes, w| {
        for (ui_theme.font_sizes, 0..) |size, s| {
            const phys_px = ui_display.scaledFontPixelSize(size, safe_scale);
            set.atlases[w][s] = try loadFontAtlasFromTtf(allocator, backend, ttf_bytes, phys_px);
            built += 1;
        }
    }
    set.initialized = true;
    return set;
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

test "FontSet extraction helpers cover size selection, scaling, and full UI codepoint table" {
    try std.testing.expectEqual(@as(usize, ui_fonts.ui_codepoints.len), rl_ui_codepoints.len);
    try std.testing.expectEqual(@as(usize, 0), ui_fonts.pickSizeIndex(&ui_theme.font_sizes, 13));
    try std.testing.expectEqual(@as(usize, 1), ui_fonts.pickSizeIndex(&ui_theme.font_sizes, 15));
    try std.testing.expectEqual(@as(usize, 3), ui_fonts.pickSizeIndex(&ui_theme.font_sizes, 64));
    try std.testing.expectEqual(@as(u16, 20), ui_display.scaledFontPixelSize(13, 1.5));
    try std.testing.expectEqual(@as(u16, 75), ui_display.scaledFontPixelSize(30, 2.5));
}

test "setTraceLogSink intercepts formatted Raylib TraceLog calls without touching stdout" {
    const Capture = struct {
        var last_level: [16]u8 = undefined;
        var last_level_len: usize = 0;
        var last_msg: [256]u8 = undefined;
        var last_msg_len: usize = 0;

        fn onLog(level: []const u8, msg: []const u8) void {
            last_level_len = @min(level.len, last_level.len);
            @memcpy(last_level[0..last_level_len], level[0..last_level_len]);
            last_msg_len = @min(msg.len, last_msg.len);
            @memcpy(last_msg[0..last_msg_len], msg[0..last_msg_len]);
        }
    };

    setTraceLogSink(Capture.onLog);
    defer setTraceLogSink(null);

    rl.TraceLog(rl.LOG_WARNING, "shader err line=%d", @as(c_int, 17));
    try std.testing.expectEqualStrings("warn", Capture.last_level[0..Capture.last_level_len]);
    try std.testing.expectEqualStrings("shader err line=17", Capture.last_msg[0..Capture.last_msg_len]);
}
