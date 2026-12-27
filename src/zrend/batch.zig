const std = @import("std");
const types = @import("types.zig");
const tess = @import("tess.zig");
const font = @import("font.zig");

pub const Color = types.Color;
pub const Rect = types.Rect;
pub const UvRect = types.UvRect;
pub const ScreenPos = types.ScreenPos;
pub const CornerRadius = types.CornerRadius;
pub const BorderWidth = types.BorderWidth;
pub const BlendMode = types.BlendMode;
pub const TextureHandle = types.TextureHandle;
pub const ShaderHandle = types.ShaderHandle;
pub const Vertex2D = types.Vertex2D;
pub const UniformBinding = types.UniformBinding;
pub const FontAtlas = font.FontAtlas;

/// Geometry and submission counts recorded by `SortedBatch.flush` / `OrderedBatch.flush`.
pub const FlushStats = struct {
    vertices: u32 = 0,
    triangles: u32 = 0,
    draw_calls: u32 = 0,
};

fn optRectEql(a: ?Rect, b: ?Rect) bool {
    if (a) |ra| {
        if (b) |rb| return ra.eql(rb);
        return false;
    }
    return b == null;
}

/// Packs `(layer: u16, sub_order: u16, blend: u4, shader: u12, texture: u16)` into a 64-bit sort key.
pub fn packSortKey(
    layer: u16,
    sub_order: u16,
    blend: BlendMode,
    shader: ?ShaderHandle,
    texture: TextureHandle,
) u64 {
    const shader_bits: u64 = if (shader) |s| (@as(u64, @backingInt(s)) & 0xFFF) else 0;
    const tex_bits: u64 = @as(u64, @backingInt(texture)) & 0xFFFF;
    const blend_bits: u64 = @backingInt(blend);
    return (@as(u64, layer) << 48) |
        (@as(u64, sub_order) << 32) |
        (blend_bits << 28) |
        (shader_bits << 16) |
        tex_bits;
}

const MaterialState = struct {
    texture: TextureHandle,
    shader: ?ShaderHandle = null,
    uniform_start: u32 = 0,
    uniform_len: u16 = 0,
    blend: BlendMode = .alpha,
    scissor: ?Rect = null,

    fn eql(a: MaterialState, b: MaterialState) bool {
        return a.blend == b.blend and
            a.shader == b.shader and
            a.uniform_start == b.uniform_start and
            a.uniform_len == b.uniform_len and
            a.texture == b.texture and
            optRectEql(a.scissor, b.scissor);
    }
};

const PassStateTracker = struct {
    blend: BlendMode = .alpha,
    shader: ?ShaderHandle = null,
    uniform_start: u32 = 0,
    uniform_len: u16 = 0,
    scissor: ?Rect = null,

    fn apply(self: *PassStateTracker, backend: anytype, mat: MaterialState, uniforms: []const UniformBinding) void {
        if (mat.blend != self.blend) {
            backend.setBlendMode(mat.blend);
            self.blend = mat.blend;
        }
        if (mat.shader != self.shader or
            mat.uniform_start != self.uniform_start or
            mat.uniform_len != self.uniform_len)
        {
            const u_slice: []const UniformBinding = if (mat.shader != null and mat.uniform_len > 0)
                uniforms[mat.uniform_start .. mat.uniform_start + mat.uniform_len]
            else
                &.{};
            backend.setShader(mat.shader, u_slice);
            self.shader = mat.shader;
            self.uniform_start = mat.uniform_start;
            self.uniform_len = mat.uniform_len;
        }
        if (!optRectEql(mat.scissor, self.scissor)) {
            backend.setScissor(mat.scissor);
            self.scissor = mat.scissor;
        }
    }

    fn restoreDefaults(self: *const PassStateTracker, backend: anytype) void {
        if (self.scissor != null) backend.setScissor(null);
        if (self.shader != null) backend.setShader(null, &.{});
        if (self.blend != .alpha) backend.setBlendMode(.alpha);
    }
};

fn appendShaderUniforms(
    allocator: std.mem.Allocator,
    uniforms: *std.ArrayListUnmanaged(UniformBinding),
    shader_out: *?ShaderHandle,
    uniform_start_out: *u32,
    uniform_len_out: *u16,
    shader: ?ShaderHandle,
    bindings: []const UniformBinding,
) !void {
    shader_out.* = shader;
    if (shader != null and bindings.len > 0) {
        const start: u32 = @intCast(uniforms.items.len);
        try uniforms.appendSlice(allocator, bindings);
        uniform_start_out.* = start;
        uniform_len_out.* = @intCast(bindings.len);
    } else {
        uniform_start_out.* = 0;
        uniform_len_out.* = 0;
    }
}

const DrawItem = struct {
    sort_key: u64,
    seq: u32,
    first_index: u32,
    index_count: u32,
    material: MaterialState,
};

/// World-space / general 2D batcher that sorts draw items by
/// `(layer, sub_order, blend, shader, texture)` and coalesces compatible runs.
///
/// Backed by grow-once `ArrayListUnmanaged` arenas cleared retaining capacity each frame
/// for zero steady-state allocations.
pub const SortedBatch = struct {
    allocator: std.mem.Allocator,
    verts: std.ArrayListUnmanaged(Vertex2D) = .empty,
    raw_indices: std.ArrayListUnmanaged(u32) = .empty,
    sorted_indices: std.ArrayListUnmanaged(u32) = .empty,
    items: std.ArrayListUnmanaged(DrawItem) = .empty,
    uniforms: std.ArrayListUnmanaged(UniformBinding) = .empty,

    white_texture: TextureHandle = .invalid,
    blend: BlendMode = .alpha,
    shader: ?ShaderHandle = null,
    uniform_start: u32 = 0,
    uniform_len: u16 = 0,
    scissor: ?Rect = null,
    sub_order: u16 = 0,
    next_seq: u32 = 0,
    last_flush_stats: FlushStats = .{},

    pub const InitOptions = struct {
        initial_verts: usize = 4096,
        initial_indices: usize = 8192,
        initial_items: usize = 512,
        initial_uniforms: usize = 64,
    };

    pub fn init(allocator: std.mem.Allocator, opts: InitOptions) !SortedBatch {
        var self: SortedBatch = .{ .allocator = allocator };
        errdefer self.deinit();
        try self.verts.ensureTotalCapacity(allocator, opts.initial_verts);
        try self.raw_indices.ensureTotalCapacity(allocator, opts.initial_indices);
        try self.sorted_indices.ensureTotalCapacity(allocator, opts.initial_indices);
        try self.items.ensureTotalCapacity(allocator, opts.initial_items);
        try self.uniforms.ensureTotalCapacity(allocator, opts.initial_uniforms);
        return self;
    }

    pub fn deinit(self: *SortedBatch) void {
        self.verts.deinit(self.allocator);
        self.raw_indices.deinit(self.allocator);
        self.sorted_indices.deinit(self.allocator);
        self.items.deinit(self.allocator);
        self.uniforms.deinit(self.allocator);
    }

    /// Reset per-frame arenas while retaining heap capacity.
    pub fn reset(self: *SortedBatch, white_texture: TextureHandle) void {
        self.verts.clearRetainingCapacity();
        self.raw_indices.clearRetainingCapacity();
        self.sorted_indices.clearRetainingCapacity();
        self.items.clearRetainingCapacity();
        self.uniforms.clearRetainingCapacity();
        self.white_texture = white_texture;
        self.blend = .alpha;
        self.shader = null;
        self.uniform_start = 0;
        self.uniform_len = 0;
        self.scissor = null;
        self.sub_order = 0;
        self.next_seq = 0;
        self.last_flush_stats = .{};
    }

    pub fn setBlendMode(self: *SortedBatch, mode: BlendMode) void {
        self.blend = mode;
    }

    pub fn setSubOrder(self: *SortedBatch, sub_order: u16) void {
        self.sub_order = sub_order;
    }

    pub fn setScissor(self: *SortedBatch, rect: ?Rect) void {
        self.scissor = rect;
    }

    pub fn setShader(self: *SortedBatch, shader: ?ShaderHandle, bindings: []const UniformBinding) !void {
        try appendShaderUniforms(
            self.allocator,
            &self.uniforms,
            &self.shader,
            &self.uniform_start,
            &self.uniform_len,
            shader,
            bindings,
        );
    }

    fn recordItem(self: *SortedBatch, layer: u16, texture: TextureHandle, start_idx: usize) !void {
        const added = self.raw_indices.items.len - start_idx;
        if (added == 0) return;

        // Fast-path coalesce with the immediately previous item if identical sort key & material.
        const key = packSortKey(layer, self.sub_order, self.blend, self.shader, texture);
        const mat: MaterialState = .{
            .texture = texture,
            .shader = self.shader,
            .uniform_start = self.uniform_start,
            .uniform_len = self.uniform_len,
            .blend = self.blend,
            .scissor = self.scissor,
        };
        if (self.items.items.len > 0) {
            const last = &self.items.items[self.items.items.len - 1];
            if (last.sort_key == key and
                last.first_index + last.index_count == @as(u32, @intCast(start_idx)) and
                last.material.eql(mat))
            {
                last.index_count += @intCast(added);
                return;
            }
        }

        try self.items.append(self.allocator, .{
            .sort_key = key,
            .seq = self.next_seq,
            .first_index = @intCast(start_idx),
            .index_count = @intCast(added),
            .material = mat,
        });
        self.next_seq += 1;
    }

    pub fn drawRect(self: *SortedBatch, layer: u16, rect: Rect, color: Color) !void {
        const start = self.raw_indices.items.len;
        try tess.pushRect(self.allocator, &self.verts, &self.raw_indices, rect, color);
        try self.recordItem(layer, self.white_texture, start);
    }

    pub fn drawRectOutline(self: *SortedBatch, layer: u16, rect: Rect, thickness: f32, color: Color) !void {
        const start = self.raw_indices.items.len;
        try tess.pushRectOutline(self.allocator, &self.verts, &self.raw_indices, rect, thickness, color);
        try self.recordItem(layer, self.white_texture, start);
    }

    pub fn drawRoundedRect(self: *SortedBatch, layer: u16, rect: Rect, radius: CornerRadius, color: Color) !void {
        const start = self.raw_indices.items.len;
        try tess.pushRoundedRect(self.allocator, &self.verts, &self.raw_indices, rect, radius, color);
        try self.recordItem(layer, self.white_texture, start);
    }

    pub fn drawRoundedBorder(
        self: *SortedBatch,
        layer: u16,
        rect: Rect,
        width: BorderWidth,
        radius: CornerRadius,
        color: Color,
    ) !void {
        const start = self.raw_indices.items.len;
        try tess.pushRoundedBorder(self.allocator, &self.verts, &self.raw_indices, rect, width, radius, color);
        try self.recordItem(layer, self.white_texture, start);
    }

    pub fn drawLine(self: *SortedBatch, layer: u16, a: ScreenPos, b: ScreenPos, thickness: f32, color: Color) !void {
        const start = self.raw_indices.items.len;
        try tess.pushLine(self.allocator, &self.verts, &self.raw_indices, a, b, thickness, color);
        try self.recordItem(layer, self.white_texture, start);
    }

    pub fn drawLineGradient(
        self: *SortedBatch,
        layer: u16,
        a: ScreenPos,
        b: ScreenPos,
        thickness: f32,
        color_a: Color,
        color_b: Color,
    ) !void {
        const start = self.raw_indices.items.len;
        try tess.pushLineGradient(self.allocator, &self.verts, &self.raw_indices, a, b, thickness, color_a, color_b);
        try self.recordItem(layer, self.white_texture, start);
    }

    pub fn drawCircle(self: *SortedBatch, layer: u16, center: ScreenPos, radius: f32, color: Color, segments: u32) !void {
        const start = self.raw_indices.items.len;
        try tess.pushCircle(self.allocator, &self.verts, &self.raw_indices, center, radius, color, segments);
        try self.recordItem(layer, self.white_texture, start);
    }

    pub fn drawCircleOutline(
        self: *SortedBatch,
        layer: u16,
        center: ScreenPos,
        radius: f32,
        thickness: f32,
        color: Color,
        segments: u32,
    ) !void {
        const start = self.raw_indices.items.len;
        try tess.pushCircleOutline(self.allocator, &self.verts, &self.raw_indices, center, radius, thickness, color, segments);
        try self.recordItem(layer, self.white_texture, start);
    }

    pub fn drawRing(
        self: *SortedBatch,
        layer: u16,
        center: ScreenPos,
        inner_radius: f32,
        outer_radius: f32,
        start_angle: f32,
        end_angle: f32,
        segments: u32,
        color: Color,
    ) !void {
        const start = self.raw_indices.items.len;
        try tess.pushRing(self.allocator, &self.verts, &self.raw_indices, center, inner_radius, outer_radius, start_angle, end_angle, segments, color);
        try self.recordItem(layer, self.white_texture, start);
    }

    pub fn drawSprite(
        self: *SortedBatch,
        layer: u16,
        dest: Rect,
        texture: TextureHandle,
        uv: UvRect,
        tint: Color,
        rotation_rad: f32,
        pivot_norm: [2]f32,
    ) !void {
        const start = self.raw_indices.items.len;
        try tess.pushSpriteQuad(self.allocator, &self.verts, &self.raw_indices, dest, uv, tint, rotation_rad, pivot_norm);
        try self.recordItem(layer, texture, start);
    }

    pub fn drawText(
        self: *SortedBatch,
        layer: u16,
        atlas: *const FontAtlas,
        text: []const u8,
        pos: ScreenPos,
        font_size: f32,
        letter_spacing: f32,
        color: Color,
    ) !void {
        const start = self.raw_indices.items.len;
        _ = try atlas.emitQuads(self.allocator, &self.verts, &self.raw_indices, text, pos, font_size, letter_spacing, color);
        try self.recordItem(layer, atlas.texture, start);
    }

    /// Sort items by `(sort_key, seq)`, coalesce adjacent compatible runs, and submit to `backend`.
    pub fn flush(self: *SortedBatch, backend: anytype) !void {
        self.last_flush_stats = .{};
        if (self.items.items.len == 0) return;

        std.mem.sort(DrawItem, self.items.items, {}, struct {
            fn lessThan(_: void, a: DrawItem, b: DrawItem) bool {
                if (a.sort_key != b.sort_key) return a.sort_key < b.sort_key;
                return a.seq < b.seq;
            }
        }.lessThan);

        self.sorted_indices.clearRetainingCapacity();
        try self.sorted_indices.ensureTotalCapacity(self.allocator, self.raw_indices.items.len);

        var tracker: PassStateTracker = .{};
        var stats: FlushStats = .{ .vertices = @intCast(self.verts.items.len) };

        var i: usize = 0;
        while (i < self.items.items.len) {
            const first = self.items.items[i];
            const run_start = self.sorted_indices.items.len;

            var j = i;
            while (j < self.items.items.len and first.material.eql(self.items.items[j].material)) : (j += 1) {
                const it = self.items.items[j];
                const src = self.raw_indices.items[it.first_index .. it.first_index + it.index_count];
                self.sorted_indices.appendSliceAssumeCapacity(src);
            }

            tracker.apply(backend, first.material, self.uniforms.items);

            const run_slice = self.sorted_indices.items[run_start..];
            if (run_slice.len > 0) {
                backend.submitMesh(self.verts.items, run_slice, first.material.texture);
                stats.draw_calls += 1;
                stats.triangles += @intCast(run_slice.len / 3);
            }
            i = j;
        }

        tracker.restoreDefaults(backend);
        self.last_flush_stats = stats;
    }
};

const OrderedRun = struct {
    first_index: u32,
    index_count: u32,
    material: MaterialState,
};

/// Painter-ordered 2D batcher for UI and overlays.
///
/// Preserves exact submission order across overlapping primitives and scissor boundaries
/// while coalescing consecutive items sharing `(blend, shader, uniforms, texture, scissor)`.
pub const OrderedBatch = struct {
    allocator: std.mem.Allocator,
    verts: std.ArrayListUnmanaged(Vertex2D) = .empty,
    indices: std.ArrayListUnmanaged(u32) = .empty,
    runs: std.ArrayListUnmanaged(OrderedRun) = .empty,
    uniforms: std.ArrayListUnmanaged(UniformBinding) = .empty,
    scissor_stack: std.ArrayListUnmanaged(Rect) = .empty,

    white_texture: TextureHandle = .invalid,
    blend: BlendMode = .alpha,
    shader: ?ShaderHandle = null,
    uniform_start: u32 = 0,
    uniform_len: u16 = 0,
    last_flush_stats: FlushStats = .{},

    pub const InitOptions = struct {
        initial_verts: usize = 2048,
        initial_indices: usize = 4096,
        initial_runs: usize = 256,
        initial_uniforms: usize = 64,
    };

    pub fn init(allocator: std.mem.Allocator, opts: InitOptions) !OrderedBatch {
        var self: OrderedBatch = .{ .allocator = allocator };
        errdefer self.deinit();
        try self.verts.ensureTotalCapacity(allocator, opts.initial_verts);
        try self.indices.ensureTotalCapacity(allocator, opts.initial_indices);
        try self.runs.ensureTotalCapacity(allocator, opts.initial_runs);
        try self.uniforms.ensureTotalCapacity(allocator, opts.initial_uniforms);
        try self.scissor_stack.ensureTotalCapacity(allocator, 16);
        return self;
    }

    pub fn deinit(self: *OrderedBatch) void {
        self.verts.deinit(self.allocator);
        self.indices.deinit(self.allocator);
        self.runs.deinit(self.allocator);
        self.uniforms.deinit(self.allocator);
        self.scissor_stack.deinit(self.allocator);
    }

    pub fn reset(self: *OrderedBatch, white_texture: TextureHandle) void {
        self.verts.clearRetainingCapacity();
        self.indices.clearRetainingCapacity();
        self.runs.clearRetainingCapacity();
        self.uniforms.clearRetainingCapacity();
        self.scissor_stack.clearRetainingCapacity();
        self.white_texture = white_texture;
        self.blend = .alpha;
        self.shader = null;
        self.uniform_start = 0;
        self.uniform_len = 0;
        self.last_flush_stats = .{};
    }

    pub fn setBlendMode(self: *OrderedBatch, mode: BlendMode) void {
        self.blend = mode;
    }

    pub fn setShader(self: *OrderedBatch, shader: ?ShaderHandle, bindings: []const UniformBinding) !void {
        try appendShaderUniforms(
            self.allocator,
            &self.uniforms,
            &self.shader,
            &self.uniform_start,
            &self.uniform_len,
            shader,
            bindings,
        );
    }

    pub fn pushScissor(self: *OrderedBatch, rect: Rect) !void {
        const effective = if (self.scissor_stack.items.len > 0)
            self.scissor_stack.items[self.scissor_stack.items.len - 1].intersect(rect)
        else
            rect;
        try self.scissor_stack.append(self.allocator, effective);
    }

    pub fn popScissor(self: *OrderedBatch) void {
        std.debug.assert(self.scissor_stack.items.len > 0);
        if (self.scissor_stack.items.len > 0) {
            _ = self.scissor_stack.pop();
        }
    }

    pub fn currentScissor(self: *const OrderedBatch) ?Rect {
        if (self.scissor_stack.items.len == 0) return null;
        return self.scissor_stack.items[self.scissor_stack.items.len - 1];
    }

    pub fn scissorDepth(self: *const OrderedBatch) usize {
        return self.scissor_stack.items.len;
    }

    fn recordRun(self: *OrderedBatch, texture: TextureHandle, start_idx: usize) !void {
        const added = self.indices.items.len - start_idx;
        if (added == 0) return;

        const mat: MaterialState = .{
            .texture = texture,
            .shader = self.shader,
            .uniform_start = self.uniform_start,
            .uniform_len = self.uniform_len,
            .blend = self.blend,
            .scissor = self.currentScissor(),
        };
        if (self.runs.items.len > 0) {
            const last = &self.runs.items[self.runs.items.len - 1];
            if (last.material.eql(mat)) {
                last.index_count += @intCast(added);
                return;
            }
        }

        try self.runs.append(self.allocator, .{
            .first_index = @intCast(start_idx),
            .index_count = @intCast(added),
            .material = mat,
        });
    }

    pub fn drawRect(self: *OrderedBatch, rect: Rect, color: Color) !void {
        const start = self.indices.items.len;
        try tess.pushRect(self.allocator, &self.verts, &self.indices, rect, color);
        try self.recordRun(self.white_texture, start);
    }

    pub fn drawRectOutline(self: *OrderedBatch, rect: Rect, thickness: f32, color: Color) !void {
        const start = self.indices.items.len;
        try tess.pushRectOutline(self.allocator, &self.verts, &self.indices, rect, thickness, color);
        try self.recordRun(self.white_texture, start);
    }

    pub fn drawRoundedRect(self: *OrderedBatch, rect: Rect, radius: CornerRadius, color: Color) !void {
        const start = self.indices.items.len;
        try tess.pushRoundedRect(self.allocator, &self.verts, &self.indices, rect, radius, color);
        try self.recordRun(self.white_texture, start);
    }

    pub fn drawRoundedBorder(
        self: *OrderedBatch,
        rect: Rect,
        width: BorderWidth,
        radius: CornerRadius,
        color: Color,
    ) !void {
        const start = self.indices.items.len;
        try tess.pushRoundedBorder(self.allocator, &self.verts, &self.indices, rect, width, radius, color);
        try self.recordRun(self.white_texture, start);
    }

    pub fn drawLine(self: *OrderedBatch, a: ScreenPos, b: ScreenPos, thickness: f32, color: Color) !void {
        const start = self.indices.items.len;
        try tess.pushLine(self.allocator, &self.verts, &self.indices, a, b, thickness, color);
        try self.recordRun(self.white_texture, start);
    }

    pub fn drawLineGradient(
        self: *OrderedBatch,
        a: ScreenPos,
        b: ScreenPos,
        thickness: f32,
        color_a: Color,
        color_b: Color,
    ) !void {
        const start = self.indices.items.len;
        try tess.pushLineGradient(self.allocator, &self.verts, &self.indices, a, b, thickness, color_a, color_b);
        try self.recordRun(self.white_texture, start);
    }

    pub fn drawTriangle(self: *OrderedBatch, a: ScreenPos, b: ScreenPos, c: ScreenPos, color: Color) !void {
        const start = self.indices.items.len;
        try tess.pushTriangle(self.allocator, &self.verts, &self.indices, a, b, c, color);
        try self.recordRun(self.white_texture, start);
    }

    pub fn drawCircle(self: *OrderedBatch, center: ScreenPos, radius: f32, color: Color, segments: u32) !void {
        const start = self.indices.items.len;
        try tess.pushCircle(self.allocator, &self.verts, &self.indices, center, radius, color, segments);
        try self.recordRun(self.white_texture, start);
    }

    pub fn drawCircleOutline(
        self: *OrderedBatch,
        center: ScreenPos,
        radius: f32,
        thickness: f32,
        color: Color,
        segments: u32,
    ) !void {
        const start = self.indices.items.len;
        try tess.pushCircleOutline(self.allocator, &self.verts, &self.indices, center, radius, thickness, color, segments);
        try self.recordRun(self.white_texture, start);
    }

    pub fn drawRing(
        self: *OrderedBatch,
        center: ScreenPos,
        inner_radius: f32,
        outer_radius: f32,
        start_angle: f32,
        end_angle: f32,
        segments: u32,
        color: Color,
    ) !void {
        const start = self.indices.items.len;
        try tess.pushRing(self.allocator, &self.verts, &self.indices, center, inner_radius, outer_radius, start_angle, end_angle, segments, color);
        try self.recordRun(self.white_texture, start);
    }

    pub fn drawSprite(
        self: *OrderedBatch,
        dest: Rect,
        texture: TextureHandle,
        uv: UvRect,
        tint: Color,
        rotation_rad: f32,
        pivot_norm: [2]f32,
    ) !void {
        const start = self.indices.items.len;
        try tess.pushSpriteQuad(self.allocator, &self.verts, &self.indices, dest, uv, tint, rotation_rad, pivot_norm);
        try self.recordRun(texture, start);
    }

    pub fn drawText(
        self: *OrderedBatch,
        atlas: *const FontAtlas,
        text: []const u8,
        pos: ScreenPos,
        font_size: f32,
        letter_spacing: f32,
        color: Color,
    ) !void {
        const start = self.indices.items.len;
        _ = try atlas.emitQuads(self.allocator, &self.verts, &self.indices, text, pos, font_size, letter_spacing, color);
        try self.recordRun(atlas.texture, start);
    }

    /// Submit all painter-ordered runs to `backend` in exact submission order.
    pub fn flush(self: *OrderedBatch, backend: anytype) void {
        std.debug.assert(self.scissor_stack.items.len == 0);
        self.last_flush_stats = .{};
        if (self.runs.items.len == 0) return;

        var tracker: PassStateTracker = .{};
        var stats: FlushStats = .{ .vertices = @intCast(self.verts.items.len) };

        for (self.runs.items) |run| {
            tracker.apply(backend, run.material, self.uniforms.items);
            const slice = self.indices.items[run.first_index .. run.first_index + run.index_count];
            if (slice.len > 0) {
                backend.submitMesh(self.verts.items, slice, run.material.texture);
                stats.draw_calls += 1;
                stats.triangles += @intCast(slice.len / 3);
            }
        }

        tracker.restoreDefaults(backend);
        self.last_flush_stats = stats;
    }
};

const MockSubmit = struct {
    texture: TextureHandle,
    first_vertex_color: Color,
    index_count: usize,
    scissor: ?Rect,
};

const MockBackend = struct {
    submits: [32]MockSubmit = undefined,
    submit_count: usize = 0,
    scissor: ?Rect = null,
    scissor_changes: usize = 0,
    blend: BlendMode = .alpha,

    pub fn setScissor(self: *MockBackend, rect: ?Rect) void {
        self.scissor = rect;
        self.scissor_changes += 1;
    }

    pub fn setBlendMode(self: *MockBackend, mode: BlendMode) void {
        self.blend = mode;
    }

    pub fn setShader(self: *MockBackend, _: ?ShaderHandle, _: []const UniformBinding) void {
        _ = self;
    }

    pub fn submitMesh(self: *MockBackend, verts: []const Vertex2D, indices: []const u32, texture: TextureHandle) void {
        if (self.submit_count < self.submits.len) {
            self.submits[self.submit_count] = .{
                .texture = texture,
                .first_vertex_color = verts[indices[0]].color,
                .index_count = indices.len,
                .scissor = self.scissor,
            };
        }
        self.submit_count += 1;
    }
};

test "SortedBatch sorts by layer and coalesces hundreds of untextured primitives into 1 batch" {
    const allocator = std.testing.allocator;
    const white: TextureHandle = @fromBackingInt(@intCast(1));

    var batch = try SortedBatch.init(allocator, .{});
    defer batch.deinit();

    batch.reset(white);
    const layer20_col = Color.rgb(255, 0, 0);
    const layer5_col = Color.rgb(0, 255, 0);

    // Submit layer 20 before layer 5, plus 200 lines on layer 10.
    try batch.drawRect(20, .{ .x = 0, .y = 0, .width = 10, .height = 10 }, layer20_col);
    for (0..200) |i| {
        const x: f32 = @floatFromInt(i);
        try batch.drawLine(10, .{ .x = x, .y = 0 }, .{ .x = x, .y = 100 }, 1.0, Color.white);
    }
    try batch.drawRect(5, .{ .x = 0, .y = 0, .width = 10, .height = 10 }, layer5_col);

    var mock: MockBackend = .{};
    try batch.flush(&mock);

    // All three layers share the exact same material (white texture, alpha blend, no shader/scissor)
    // so after sorting layer 5 -> layer 10 -> layer 20, they coalesce into 1 single submission!
    try std.testing.expectEqual(@as(usize, 1), mock.submit_count);
    // And the very first emitted triangle belongs to layer 5 (green)!
    try std.testing.expect(mock.submits[0].first_vertex_color.eql(layer5_col));
    try std.testing.expectEqual(@as(usize, (200 + 2) * 6), mock.submits[0].index_count);
}

test "OrderedBatch preserves strict painter order and scissor stack" {
    const allocator = std.testing.allocator;
    const white: TextureHandle = @fromBackingInt(@intCast(1));
    const font_tex: TextureHandle = @fromBackingInt(@intCast(2));

    var atlas = try FontAtlas.initMonospace(allocator, font_tex, 16.0, 8.0);
    defer atlas.deinit(allocator);

    var batch = try OrderedBatch.init(allocator, .{});
    defer batch.deinit();

    batch.reset(white);
    const bg_col = Color.rgb(10, 20, 30);
    const fg_col = Color.rgb(200, 210, 220);

    try batch.drawRect(.{ .x = 0, .y = 0, .width = 200, .height = 100 }, bg_col);
    try batch.pushScissor(.{ .x = 10, .y = 10, .width = 100, .height = 80 });
    try batch.pushScissor(.{ .x = 50, .y = 20, .width = 100, .height = 40 });
    try batch.drawText(&atlas, "HI", .{ .x = 55, .y = 25 }, 16.0, 0.0, Color.white);
    try batch.drawRect(.{ .x = 55, .y = 40, .width = 20, .height = 10 }, fg_col);
    batch.popScissor();
    batch.popScissor();

    var mock: MockBackend = .{};
    batch.flush(&mock);

    // Expect 3 distinct runs in exact submission order:
    // 1. unclipped bg rect (white)
    // 2. intersected-scissor text (font_tex)
    // 3. intersected-scissor fg rect (white)
    try std.testing.expectEqual(@as(usize, 3), mock.submit_count);
    try std.testing.expect(mock.submits[0].scissor == null);
    try std.testing.expectEqual(white, mock.submits[0].texture);

    const expected_clip: Rect = .{ .x = 50, .y = 20, .width = 60, .height = 40 };
    try std.testing.expectEqual(font_tex, mock.submits[1].texture);
    try std.testing.expect(mock.submits[1].scissor != null);
    try std.testing.expect(mock.submits[1].scissor.?.eql(expected_clip));

    try std.testing.expectEqual(white, mock.submits[2].texture);
    try std.testing.expect(mock.submits[2].scissor.?.eql(expected_clip));
    // Scissor restored to null after flush
    try std.testing.expect(mock.scissor == null);
}

test "SortedBatch and OrderedBatch perform zero steady-state heap allocations after warmup" {
    const white: TextureHandle = @fromBackingInt(@intCast(1));

    var sorted = try SortedBatch.init(std.testing.allocator, .{
        .initial_verts = 512,
        .initial_indices = 1024,
        .initial_items = 64,
    });
    defer sorted.deinit();

    var ordered = try OrderedBatch.init(std.testing.allocator, .{
        .initial_verts = 512,
        .initial_indices = 1024,
        .initial_runs = 64,
    });
    defer ordered.deinit();

    var mock: MockBackend = .{};

    // Warmup frame with real allocator
    sorted.reset(white);
    for (0..32) |i| {
        const f: f32 = @floatFromInt(i);
        try sorted.drawLine(1, .{ .x = f, .y = 0 }, .{ .x = f, .y = 10 }, 2.0, Color.white);
    }
    try sorted.flush(&mock);

    ordered.reset(white);
    try ordered.drawRect(.{ .x = 0, .y = 0, .width = 50, .height = 50 }, Color.white);
    try ordered.pushScissor(.{ .x = 5, .y = 5, .width = 20, .height = 20 });
    try ordered.drawRect(.{ .x = 6, .y = 6, .width = 10, .height = 10 }, Color.white);
    ordered.popScissor();
    ordered.flush(&mock);

    // Swap allocators to a failing allocator (0 allowed allocations) and render steady-state frames.
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
    const saved_sorted_alloc = sorted.allocator;
    const saved_ordered_alloc = ordered.allocator;
    sorted.allocator = failing.allocator();
    ordered.allocator = failing.allocator();
    defer {
        sorted.allocator = saved_sorted_alloc;
        ordered.allocator = saved_ordered_alloc;
    }

    for (0..3) |_| {
        sorted.reset(white);
        for (0..32) |i| {
            const f: f32 = @floatFromInt(i);
            try sorted.drawLine(1, .{ .x = f, .y = 0 }, .{ .x = f, .y = 10 }, 2.0, Color.white);
        }
        try sorted.flush(&mock);

        ordered.reset(white);
        try ordered.drawRect(.{ .x = 0, .y = 0, .width = 50, .height = 50 }, Color.white);
        try ordered.pushScissor(.{ .x = 5, .y = 5, .width = 20, .height = 20 });
        try ordered.drawRect(.{ .x = 6, .y = 6, .width = 10, .height = 10 }, Color.white);
        ordered.popScissor();
        ordered.flush(&mock);
    }
    try std.testing.expectEqual(@as(usize, 0), failing.alloc_index);
}
