const std = @import("std");
const types = @import("types.zig");
const font_mod = @import("font.zig");
const batch_mod = @import("batch.zig");
const backend_mod = @import("backend.zig");

pub const Color = types.Color;
pub const UvRect = types.UvRect;
pub const TextureHandle = types.TextureHandle;
pub const TargetHandle = types.TargetHandle;
pub const ShaderHandle = types.ShaderHandle;
pub const UniformBinding = types.UniformBinding;
pub const FontAtlas = font_mod.FontAtlas;
pub const SortedBatch = batch_mod.SortedBatch;
pub const OrderedBatch = batch_mod.OrderedBatch;
pub const FlushStats = batch_mod.FlushStats;

/// Per-pass CPU timing and geometry breakdown recorded automatically by `Pipeline.renderFrame`.
pub const PassMetrics = struct {
    name: []const u8 = "",
    target: []const u8 = "",
    /// CPU time (ms) spent inside `Pass.run(...)` (projection, tessellation, batching).
    build_ms: f32 = 0.0,
    /// CPU time (ms) spent flushing batches (`SortedBatch.flush` / `OrderedBatch.flush` -> `submitMesh`).
    flush_ms: f32 = 0.0,
    /// CPU time (ms) spent in `beginPass` + `endPass` (FBO bind/unbind, clear, final backend flush).
    pass_io_ms: f32 = 0.0,
    /// Total CPU time (ms) for this pass (`beginPass` through `endPass`).
    total_ms: f32 = 0.0,
    /// Total vertices emitted into batches during this pass.
    vertices: u32 = 0,
    /// Total triangles submitted during this pass (`indices / 3`).
    triangles: u32 = 0,
    /// Number of `backend.submitMesh` calls issued during this pass.
    draw_calls: u32 = 0,
};

/// Fixed-size per-frame telemetry container owned by `Pipeline` (zero steady-state allocations).
pub fn FrameMetrics(comptime pass_count: usize) type {
    return struct {
        passes: [pass_count]PassMetrics = @splat(.{}),
        /// Total CPU time (ms) across all passes in `renderFrame` (excluding swap wait).
        total_ms: f32 = 0.0,

        pub fn slice(self: *const @This()) []const PassMetrics {
            return &self.passes;
        }

        pub fn totalTriangles(self: *const @This()) u32 {
            var total: u32 = 0;
            for (self.passes) |p| total += p.triangles;
            return total;
        }

        pub fn totalVertices(self: *const @This()) u32 {
            var total: u32 = 0;
            for (self.passes) |p| total += p.vertices;
            return total;
        }

        pub fn totalDrawCalls(self: *const @This()) u32 {
            var total: u32 = 0;
            for (self.passes) |p| total += p.draw_calls;
            return total;
        }
    };
}

fn shortPassTypeName(comptime full: []const u8) []const u8 {
    const end = std.mem.indexOfScalar(u8, full, '(') orelse full.len;
    const prefix = full[0..end];
    if (std.mem.lastIndexOfScalar(u8, prefix, '.')) |dot| {
        return prefix[dot + 1 ..];
    }
    return prefix;
}

fn resolvePassName(comptime Pass: type) []const u8 {
    if (@hasDecl(Pass, "pass_name")) {
        return Pass.pass_name;
    }
    return shortPassTypeName(@typeName(Pass));
}

fn elapsedMs(start_s: f64, end_s: f64) f32 {
    return @floatCast(@max(0.0, (end_s - start_s) * 1000.0));
}

pub const LoadOp = enum {
    clear,
    load,
};

pub const WriteTargetOpts = struct {
    load: LoadOp = .load,
    clear_color: Color = Color.black,
};

pub const ParamKind = enum {
    write_target,
    read_target,
    use_atlas,
    use_font,
    use_shader,
};

fn comptimeTagName(comptime id: anytype) []const u8 {
    return switch (@typeInfo(@TypeOf(id))) {
        .enum_literal, .@"enum" => @tagName(id),
        else => @compileError("zrend: expected an enum literal or schema ID, got " ++ @typeName(@TypeOf(id))),
    };
}

/// Declares that a pass writes to `target_id` (e.g., `.swapchain` or an offscreen target).
pub fn WriteTarget(comptime target_id: anytype, comptime opts: WriteTargetOpts) type {
    const name = comptime comptimeTagName(target_id);
    return struct {
        pub const zrend_param_kind: ParamKind = .write_target;
        pub const zrend_target_name: []const u8 = name;
        pub const zrend_load: LoadOp = opts.load;
        pub const zrend_clear_color: Color = opts.clear_color;

        handle: ?TargetHandle,
        width: u32,
        height: u32,
    };
}

/// Declares that a pass reads a previously written offscreen render target as a sampled texture.
pub fn ReadTarget(comptime target_id: anytype) type {
    const name = comptime comptimeTagName(target_id);
    return struct {
        pub const zrend_param_kind: ParamKind = .read_target;
        pub const zrend_target_name: []const u8 = name;

        handle: TargetHandle,
        texture: TextureHandle,
        width: u32,
        height: u32,
        /// Backend-normalized UVs for sampling this offscreen target upright.
        uv: UvRect,
    };
}

/// Declares that a pass samples a texture atlas defined in the schema.
pub fn UseAtlas(comptime atlas_id: anytype) type {
    const name = comptime comptimeTagName(atlas_id);
    return struct {
        pub const zrend_param_kind: ParamKind = .use_atlas;
        pub const zrend_atlas_name: []const u8 = name;

        handle: TextureHandle,
    };
}

/// Declares that a pass renders text with a `FontAtlas` defined in the schema.
pub fn UseFont(comptime font_id: anytype) type {
    const name = comptime comptimeTagName(font_id);
    return struct {
        pub const zrend_param_kind: ParamKind = .use_font;
        pub const zrend_font_name: []const u8 = name;

        atlas: *const FontAtlas,
    };
}

/// Declares that a pass uses a schema shader and enforces its exact typed `Uniforms` struct.
pub fn UseShader(comptime SchemaType: type, comptime shader_id: SchemaType.ShaderId) type {
    const Uniforms = SchemaType.ShaderUniforms(shader_id);
    return struct {
        pub const zrend_param_kind: ParamKind = .use_shader;
        pub const zrend_schema = SchemaType;
        pub const zrend_shader_name: []const u8 = @tagName(shader_id);
        pub const UniformsType = Uniforms;

        handle: ShaderHandle,

        /// Bind this shader along with a strictly typed `Uniforms` value on a `SortedBatch` or `OrderedBatch`.
        pub fn bind(self: @This(), batch_ptr: anytype, uniforms: Uniforms) !void {
            var buf: [backend_mod.uniformFieldCount(Uniforms)]UniformBinding = undefined;
            const bindings = backend_mod.encodeUniforms(Uniforms, uniforms, &buf);
            try batch_ptr.setShader(self.handle, bindings);
        }

        /// Unbind the active shader on a batch.
        pub fn unbind(_: @This(), batch_ptr: anytype) !void {
            try batch_ptr.setShader(null, &.{});
        }
    };
}

fn hasParamKind(comptime T: type) bool {
    const info = @typeInfo(T);
    if (info != .@"struct") return false;
    return @hasDecl(T, "zrend_param_kind");
}

fn resolveEnumId(comptime EnumType: type, comptime name: []const u8, comptime context: []const u8) EnumType {
    if (!@hasField(EnumType, name)) {
        @compileError("zrend.Pipeline: unknown resource '." ++ name ++ "' in " ++ context);
    }
    return @field(EnumType, name);
}

/// Comptime-verified render pipeline inspecting each pass's `pub fn run(...)` signature,
/// validating render target ordering, feedback loops, backend capabilities, and typed uniforms,
/// and executing passes over reusable zero-steady-state-allocation arenas.
pub fn Pipeline(
    comptime SchemaType: type,
    comptime Backend: type,
    comptime FrameCtx: type,
    comptime passes: anytype,
) type {
    comptime {
        if (!@hasDecl(SchemaType, "is_zrend_schema")) {
            @compileError("zrend.Pipeline: first argument must be a zrend.Schema type");
        }
        backend_mod.verifyBackend(Backend);

        const passes_info = @typeInfo(@TypeOf(passes));
        if (passes_info != .@"struct" or !passes_info.@"struct".is_tuple) {
            @compileError("zrend.Pipeline: passes must be a tuple of pass types, e.g. `.{ WorldPass, UiPass }`");
        }
        if (passes_info.@"struct".field_names.len == 0) {
            @compileError("zrend.Pipeline: passes tuple must contain at least one pass");
        }

        var written_targets: [SchemaType.offscreen_target_count]bool = @splat(false);

        for (passes) |Pass| {
            if (@TypeOf(Pass) != type) {
                @compileError("zrend.Pipeline: each entry in passes tuple must be a type");
            }
            if (!@hasDecl(Pass, "run")) {
                @compileError("zrend.Pipeline: pass " ++ @typeName(Pass) ++ " is missing `pub fn run(...)`");
            }
            const run_info = @typeInfo(@TypeOf(Pass.run));
            if (run_info != .@"fn") {
                @compileError("zrend.Pipeline: " ++ @typeName(Pass) ++ ".run must be a function");
            }

            var write_target: ?SchemaType.TargetId = null;
            var write_count: usize = 0;

            // First pass over parameters: validate types and find WriteTarget.
            for (run_info.@"fn".param_types) |opt_pt| {
                const P = opt_pt orelse @compileError("zrend.Pipeline: generic/anytype parameters are not allowed in " ++ @typeName(Pass) ++ ".run");

                if (P == FrameCtx or P == *const FrameCtx or P == *FrameCtx or P == *SortedBatch or P == *OrderedBatch) {
                    continue;
                }

                if (!hasParamKind(P)) {
                    @compileError("zrend.Pipeline: unrecognized parameter type " ++ @typeName(P) ++ " in " ++ @typeName(Pass) ++ ".run");
                }

                switch (P.zrend_param_kind) {
                    .write_target => {
                        const tid = resolveEnumId(SchemaType.TargetId, P.zrend_target_name, @typeName(Pass) ++ " WriteTarget");
                        write_target = tid;
                        write_count += 1;
                        if (tid != .swapchain and !Backend.capabilities.render_targets) {
                            @compileError("zrend.Pipeline: pass " ++ @typeName(Pass) ++ " writes offscreen target '." ++ @tagName(tid) ++
                                "' but backend " ++ @typeName(Backend) ++ " does not support `capabilities.render_targets`");
                        }
                    },
                    .read_target => {
                        const tid = resolveEnumId(SchemaType.TargetId, P.zrend_target_name, @typeName(Pass) ++ " ReadTarget");
                        if (tid == .swapchain) {
                            @compileError("zrend.Pipeline: pass " ++ @typeName(Pass) ++ " cannot ReadTarget(.swapchain)");
                        }
                        if (!Backend.capabilities.render_targets) {
                            @compileError("zrend.Pipeline: pass " ++ @typeName(Pass) ++ " reads offscreen target '." ++ @tagName(tid) ++
                                "' but backend " ++ @typeName(Backend) ++ " does not support `capabilities.render_targets`");
                        }
                    },
                    .use_atlas => {
                        _ = resolveEnumId(SchemaType.AtlasId, P.zrend_atlas_name, @typeName(Pass) ++ " UseAtlas");
                    },
                    .use_font => {
                        _ = resolveEnumId(SchemaType.FontId, P.zrend_font_name, @typeName(Pass) ++ " UseFont");
                    },
                    .use_shader => {
                        if (P.zrend_schema != SchemaType) {
                            @compileError("zrend.Pipeline: pass " ++ @typeName(Pass) ++ " UseShader references a different Schema type");
                        }
                        _ = resolveEnumId(SchemaType.ShaderId, P.zrend_shader_name, @typeName(Pass) ++ " UseShader");
                        if (!Backend.capabilities.shaders) {
                            @compileError("zrend.Pipeline: pass " ++ @typeName(Pass) ++ " uses shader '." ++ P.zrend_shader_name ++
                                "' but backend " ++ @typeName(Backend) ++ " does not support `capabilities.shaders`");
                        }
                    },
                }
            }

            if (write_count == 0) {
                @compileError("zrend.Pipeline: pass " ++ @typeName(Pass) ++ " must declare exactly one `zrend.WriteTarget(...)` parameter");
            }
            if (write_count > 1) {
                @compileError("zrend.Pipeline: pass " ++ @typeName(Pass) ++ " declares multiple `zrend.WriteTarget(...)` parameters");
            }

            const wt = write_target.?;

            // Second pass: validate ReadTarget DAG & feedback loops against WriteTarget.
            for (run_info.@"fn".param_types) |opt_pt| {
                const P = opt_pt.?;
                if (!hasParamKind(P)) continue;
                if (P.zrend_param_kind == .read_target) {
                    const rt = resolveEnumId(SchemaType.TargetId, P.zrend_target_name, @typeName(Pass) ++ " ReadTarget");
                    if (rt == wt) {
                        @compileError("zrend.Pipeline: read/write feedback loop on target '." ++ @tagName(rt) ++ "' in pass " ++ @typeName(Pass));
                    }
                    const idx = SchemaType.offscreenTargetIndex(rt);
                    if (!written_targets[idx]) {
                        @compileError("zrend.Pipeline: pass " ++ @typeName(Pass) ++ " reads uninitialized target '." ++ @tagName(rt) ++
                            "' (no earlier pass writes to it)");
                    }
                }
            }

            if (wt != .swapchain) {
                written_targets[SchemaType.offscreenTargetIndex(wt)] = true;
            }
        }
    }

    const pass_count: usize = @typeInfo(@TypeOf(passes)).@"struct".field_names.len;

    return struct {
        const Self = @This();

        pub const Schema = SchemaType;
        pub const BackendType = Backend;
        pub const num_passes: usize = pass_count;
        pub const Metrics = FrameMetrics(pass_count);

        pub const InitOptions = struct {
            sorted: SortedBatch.InitOptions = .{},
            ordered: OrderedBatch.InitOptions = .{},
        };

        allocator: std.mem.Allocator,
        resources: SchemaType.Resources,
        sorted_batch: SortedBatch,
        ordered_batch: OrderedBatch,
        last_frame_metrics: Metrics = .{},

        pub fn init(
            allocator: std.mem.Allocator,
            backend: *Backend,
            init_desc: SchemaType.InitDesc,
            opts: InitOptions,
        ) !Self {
            var resources = try SchemaType.Resources.init(allocator, backend, init_desc);
            errdefer resources.deinit(allocator, backend);

            var sorted_batch = try SortedBatch.init(allocator, opts.sorted);
            errdefer sorted_batch.deinit();

            const ordered_batch = try OrderedBatch.init(allocator, opts.ordered);

            return .{
                .allocator = allocator,
                .resources = resources,
                .sorted_batch = sorted_batch,
                .ordered_batch = ordered_batch,
            };
        }

        pub fn deinit(self: *Self, backend: *Backend) void {
            self.ordered_batch.deinit();
            self.sorted_batch.deinit();
            self.resources.deinit(self.allocator, backend);
        }

        /// Atomically recompiles schema shader `id` and swaps it into the pipeline only on success.
        pub fn reloadShader(
            self: *Self,
            backend: *Backend,
            comptime id: SchemaType.ShaderId,
            src: backend_mod.ShaderSource,
        ) !void {
            try self.resources.reloadShader(backend, id, src);
        }

        /// Explicitly resizes a `.dynamic` offscreen target at runtime (no-op when unchanged).
        pub fn resizeTarget(
            self: *Self,
            backend: *Backend,
            comptime id: SchemaType.TargetId,
            width: u32,
            height: u32,
        ) !void {
            try self.resources.resizeTarget(backend, id, width, height);
        }

        pub fn targetSize(self: *const Self, comptime id: SchemaType.TargetId) [2]u32 {
            return self.resources.targetSize(id);
        }

        pub fn lastFrameMetrics(self: *const Self) *const Metrics {
            return &self.last_frame_metrics;
        }

        fn nowSeconds(backend: *const Backend) f64 {
            if (comptime @hasDecl(Backend, "nowSeconds")) {
                return backend.nowSeconds();
            }
            return 0.0;
        }

        /// Execute every declared render pass in order for a single frame.
        pub fn renderFrame(
            self: *Self,
            backend: *Backend,
            frame_width: u32,
            frame_height: u32,
            frame_ctx: anytype,
        ) !void {
            const w = @max(frame_width, 1);
            const h = @max(frame_height, 1);

            const t_frame_start = nowSeconds(backend);
            backend.beginFrame(w, h);
            defer backend.endFrame();

            try self.resources.resizeViewportTargets(backend, w, h);

            inline for (passes, 0..) |Pass, pass_idx| {
                self.last_frame_metrics.passes[pass_idx] = try self.executePass(Pass, backend, w, h, frame_ctx);
            }
            self.last_frame_metrics.total_ms = elapsedMs(t_frame_start, nowSeconds(backend));
        }

        fn passWriteInfo(comptime Pass: type) struct {
            target_id: SchemaType.TargetId,
            load: LoadOp,
            clear_color: Color,
            uses_sorted: bool,
            uses_ordered: bool,
        } {
            const run_info = @typeInfo(@TypeOf(Pass.run)).@"fn";
            var target_id: SchemaType.TargetId = .swapchain;
            var load: LoadOp = .load;
            var clear_color: Color = Color.black;
            var uses_sorted = false;
            var uses_ordered = false;

            inline for (run_info.param_types) |opt_pt| {
                const P = opt_pt.?;
                if (P == *SortedBatch) uses_sorted = true;
                if (P == *OrderedBatch) uses_ordered = true;
                if (hasParamKind(P) and P.zrend_param_kind == .write_target) {
                    target_id = @field(SchemaType.TargetId, P.zrend_target_name);
                    load = P.zrend_load;
                    clear_color = P.zrend_clear_color;
                }
            }
            return .{
                .target_id = target_id,
                .load = load,
                .clear_color = clear_color,
                .uses_sorted = uses_sorted,
                .uses_ordered = uses_ordered,
            };
        }

        fn coerceFrameCtx(comptime Expected: type, ctx: anytype) Expected {
            const Actual = @TypeOf(ctx);
            if (Expected == Actual) return ctx;
            if (Expected == *const FrameCtx and Actual == *FrameCtx) return ctx;
            if (Expected == FrameCtx and (Actual == *const FrameCtx or Actual == *FrameCtx)) return ctx.*;
            if (Expected == *const FrameCtx and Actual == FrameCtx) return &ctx;
            @compileError("zrend.Pipeline.renderFrame: cannot pass " ++ @typeName(Actual) ++ " to pass expecting " ++ @typeName(Expected));
        }

        fn executePass(
            self: *Self,
            comptime Pass: type,
            backend: *Backend,
            frame_w: u32,
            frame_h: u32,
            frame_ctx: anytype,
        ) !PassMetrics {
            const pinfo = comptime passWriteInfo(Pass);
            const target_handle = self.resources.target(pinfo.target_id);
            const clear_col: ?Color = if (pinfo.load == .clear) pinfo.clear_color else null;

            const white = backend.whiteTexture();
            if (pinfo.uses_sorted) self.sorted_batch.reset(white);
            if (pinfo.uses_ordered) self.ordered_batch.reset(white);

            const t0 = nowSeconds(backend);
            backend.beginPass(target_handle, clear_col);
            var pass_ended = false;
            errdefer if (!pass_ended) backend.endPass();
            const t1 = nowSeconds(backend);

            const run_info = @typeInfo(@TypeOf(Pass.run)).@"fn";
            var args: std.meta.ArgsTuple(@TypeOf(Pass.run)) = undefined;

            inline for (run_info.param_types, 0..) |opt_pt, idx| {
                const P = opt_pt.?;
                if (P == FrameCtx or P == *const FrameCtx or P == *FrameCtx) {
                    args[idx] = coerceFrameCtx(P, frame_ctx);
                } else if (P == *SortedBatch) {
                    args[idx] = &self.sorted_batch;
                } else if (P == *OrderedBatch) {
                    args[idx] = &self.ordered_batch;
                } else switch (P.zrend_param_kind) {
                    .write_target => {
                        const tid = comptime @field(SchemaType.TargetId, P.zrend_target_name);
                        const dims = if (tid == .swapchain)
                            [2]u32{ frame_w, frame_h }
                        else
                            self.resources.target_sizes[SchemaType.offscreenTargetIndex(tid)];
                        args[idx] = .{
                            .handle = target_handle,
                            .width = dims[0],
                            .height = dims[1],
                        };
                    },
                    .read_target => {
                        const tid = comptime @field(SchemaType.TargetId, P.zrend_target_name);
                        const th = self.resources.target(tid).?;
                        const dims = self.resources.target_sizes[SchemaType.offscreenTargetIndex(tid)];
                        const uv: UvRect = if (comptime Backend.capabilities.target_origin_bottom_left)
                            .{ .u0 = 0.0, .v0 = 1.0, .u1 = 1.0, .v1 = 0.0 }
                        else
                            UvRect.full;
                        args[idx] = .{
                            .handle = th,
                            .texture = backend.targetTexture(th),
                            .width = dims[0],
                            .height = dims[1],
                            .uv = uv,
                        };
                    },
                    .use_atlas => {
                        const aid = comptime @field(SchemaType.AtlasId, P.zrend_atlas_name);
                        args[idx] = .{ .handle = self.resources.atlas(aid) };
                    },
                    .use_font => {
                        const fid = comptime @field(SchemaType.FontId, P.zrend_font_name);
                        args[idx] = .{ .atlas = self.resources.font(fid) };
                    },
                    .use_shader => {
                        const sid = comptime @field(SchemaType.ShaderId, P.zrend_shader_name);
                        args[idx] = .{ .handle = self.resources.shader(sid) };
                    },
                }
            }

            const Ret = run_info.return_type.?;
            if (@typeInfo(Ret) == .error_union) {
                try @call(.auto, Pass.run, args);
            } else {
                @call(.auto, Pass.run, args);
            }
            const t2 = nowSeconds(backend);

            var vertices: u32 = 0;
            var triangles: u32 = 0;
            var draw_calls: u32 = 0;
            if (pinfo.uses_sorted) {
                try self.sorted_batch.flush(backend);
                vertices += self.sorted_batch.last_flush_stats.vertices;
                triangles += self.sorted_batch.last_flush_stats.triangles;
                draw_calls += self.sorted_batch.last_flush_stats.draw_calls;
            }
            if (pinfo.uses_ordered) {
                self.ordered_batch.flush(backend);
                vertices += self.ordered_batch.last_flush_stats.vertices;
                triangles += self.ordered_batch.last_flush_stats.triangles;
                draw_calls += self.ordered_batch.last_flush_stats.draw_calls;
            }
            const t3 = nowSeconds(backend);

            backend.endPass();
            pass_ended = true;
            const t4 = nowSeconds(backend);

            return .{
                .name = comptime resolvePassName(Pass),
                .target = comptime @tagName(pinfo.target_id),
                .build_ms = elapsedMs(t1, t2),
                .flush_ms = elapsedMs(t2, t3),
                .pass_io_ms = elapsedMs(t0, t1) + elapsedMs(t3, t4),
                .total_ms = elapsedMs(t0, t4),
                .vertices = vertices,
                .triangles = triangles,
                .draw_calls = draw_calls,
            };
        }
    };
}

test "Pipeline executes multi-pass graph with offscreen target resize, shader uniforms, and UI font" {
    const schema_mod = @import("schema.zig");
    const NullBackend = @import("null_backend.zig").NullBackend;
    const allocator = std.testing.allocator;

    const CompositeUniforms = struct {
        u_time: f32,
        u_exposure: f32,
    };

    const TestSchema = schema_mod.Schema(.{
        .targets = .{
            .scene = backend_mod.TargetDesc{ .sizing = .viewport },
        },
        .atlases = .{
            .sprites = schema_mod.AtlasDesc{},
        },
        .fonts = .{
            .hud = schema_mod.FontDesc{ .owns_texture = true },
        },
        .shaders = .{
            .post = .{ .Uniforms = CompositeUniforms },
        },
    });

    const FrameCtx = struct {
        time: f32,
        label: []const u8,
    };

    const ScenePass = struct {
        pub fn run(
            _: *const FrameCtx,
            _: WriteTarget(.scene, .{ .load = .clear, .clear_color = Color.black }),
            atlas: UseAtlas(.sprites),
            batch: *SortedBatch,
        ) !void {
            try batch.drawCircle(10, .{ .x = 100, .y = 100 }, 24.0, Color.white, 16);
            try batch.drawSprite(20, .{ .x = 40, .y = 40, .width = 32, .height = 32 }, atlas.handle, .full, Color.white, 0.0, .{ 0.5, 0.5 });
        }
    };

    const CompositePass = struct {
        pub fn run(
            ctx: *const FrameCtx,
            scene_in: ReadTarget(.scene),
            out: WriteTarget(.swapchain, .{ .load = .clear, .clear_color = Color.black }),
            shader: UseShader(TestSchema, .post),
            batch: *OrderedBatch,
        ) !void {
            try shader.bind(batch, .{ .u_time = ctx.time, .u_exposure = 1.25 });
            try batch.drawSprite(
                .{ .x = 0, .y = 0, .width = @floatFromInt(out.width), .height = @floatFromInt(out.height) },
                scene_in.texture,
                .full,
                Color.white,
                0.0,
                .{ 0.5, 0.5 },
            );
            try shader.unbind(batch);
        }
    };

    const UiPass = struct {
        pub fn run(
            ctx: *const FrameCtx,
            _: WriteTarget(.swapchain, .{ .load = .load }),
            hud_font: UseFont(.hud),
            batch: *OrderedBatch,
        ) !void {
            try batch.pushScissor(.{ .x = 0, .y = 0, .width = 300, .height = 60 });
            try batch.drawText(hud_font.atlas, ctx.label, .{ .x = 12, .y = 12 }, 16.0, 0.0, Color.white);
            batch.popScissor();
        }
    };

    const TestPipeline = Pipeline(TestSchema, NullBackend, FrameCtx, .{ ScenePass, CompositePass, UiPass });

    var nb = NullBackend.init(allocator);
    defer nb.deinit();

    const font_tex = try nb.createTexture(.{ .width = 64, .height = 64, .pixels = &.{} });
    const font_atlas = try FontAtlas.initMonospace(allocator, font_tex, 16.0, 8.0);

    var pipe = try TestPipeline.init(allocator, &nb, .{
        .initial_width = 800,
        .initial_height = 600,
        .atlases = .{ .sprites = .{ .width = 64, .height = 64, .pixels = &.{} } },
        .fonts = .{ .hud = font_atlas },
        .shaders = .{ .post = .{} },
    }, .{});
    defer {
        pipe.deinit(&nb);
        std.debug.assert(!nb.hasLeaks());
    }

    const ctx: FrameCtx = .{ .time = 2.5, .label = "SCORE 100" };
    // Frame 1 at initial dimensions (0 resizes)
    try pipe.renderFrame(&nb, 800, 600, &ctx);
    try std.testing.expectEqual(@as(u32, 3), nb.stats.pass_count);
    try std.testing.expectEqual(@as(u32, 0), nb.stats.target_resizes);
    try std.testing.expectEqual(@as(u32, 2), nb.stats.uniform_uploads);
    try std.testing.expect(nb.stats.triangle_count > 10);
    try std.testing.expectEqual(@as(u32, 0), nb.invalid_handle_uses);
    try std.testing.expectEqual(@as(u32, 0), nb.unbalanced_scissor_passes);

    // Frame 2 at resized dimensions -> automatic viewport target resize
    try pipe.renderFrame(&nb, 1280, 720, &ctx);
    try std.testing.expectEqual(@as(u32, 1), nb.stats.target_resizes);
    try std.testing.expectEqual(@as([2]u32, .{ 1280, 720 }), nb.targetDimensions(pipe.resources.target(.scene).?).?);
}

test "Pipeline.reloadShader swaps atomically on success and preserves active shader on failure" {
    const NullBackend = @import("null_backend.zig").NullBackend;
    const schema_mod = @import("schema.zig");
    const allocator = std.testing.allocator;

    const TestUniforms = struct {
        u_time: f32,
    };

    const TestSchema = schema_mod.Schema(.{
        .shaders = .{
            .post = .{ .Uniforms = TestUniforms },
        },
    });

    const FrameCtx = struct {
        time: f32,
    };

    const ShadePass = struct {
        pub fn run(
            ctx: *const FrameCtx,
            _: WriteTarget(.swapchain, .{ .load = .clear, .clear_color = Color.black }),
            shader: UseShader(TestSchema, .post),
            batch: *OrderedBatch,
        ) !void {
            try shader.bind(batch, .{ .u_time = ctx.time });
            try batch.drawRect(.{ .x = 0, .y = 0, .width = 64, .height = 64 }, Color.white);
            try shader.unbind(batch);
        }
    };

    const TestPipeline = Pipeline(TestSchema, NullBackend, FrameCtx, .{ShadePass});

    var nb = NullBackend.init(allocator);
    defer nb.deinit();

    var pipe = try TestPipeline.init(allocator, &nb, .{
        .initial_width = 320,
        .initial_height = 240,
        .shaders = .{ .post = .{} },
    }, .{});
    defer {
        pipe.deinit(&nb);
        std.debug.assert(!nb.hasLeaks());
    }

    const original_handle = pipe.resources.shader(.post);
    try std.testing.expect(original_handle.isValid());
    try std.testing.expectEqual(@as(usize, 1), nb.shaders.count());

    // 1. Failure during reload must preserve the original active handle with zero leaks.
    nb.fail_next_shader_create = true;
    try std.testing.expectError(
        error.ShaderCreationFailed,
        pipe.reloadShader(&nb, .post, .{ .fragment_src = "invalid glsl" }),
    );
    try std.testing.expectEqual(original_handle, pipe.resources.shader(.post));
    try std.testing.expectEqual(@as(usize, 1), nb.shaders.count());

    const ctx: FrameCtx = .{ .time = 1.0 };
    try pipe.renderFrame(&nb, 320, 240, &ctx);
    try std.testing.expectEqual(@as(u32, 0), nb.invalid_handle_uses);

    // 2. Successful reload swaps to a new handle and destroys the old handle cleanly.
    try pipe.reloadShader(&nb, .post, .{ .fragment_src = "// valid" });
    const reloaded_handle = pipe.resources.shader(.post);
    try std.testing.expect(reloaded_handle.isValid());
    try std.testing.expect(reloaded_handle != original_handle);
    try std.testing.expectEqual(@as(usize, 1), nb.shaders.count());

    try pipe.renderFrame(&nb, 320, 240, &ctx);
    try std.testing.expectEqual(@as(u32, 0), nb.invalid_handle_uses);
    try std.testing.expectEqual(@as(u32, 1), nb.stats.uniform_uploads);
}

test "Pipeline resizes .dynamic targets explicitly and normalizes ReadTarget.uv by backend origin" {
    const NullBackend = @import("null_backend.zig").NullBackend;
    const schema_mod = @import("schema.zig");
    const allocator = std.testing.allocator;

    // Mock backend wrapping NullBackend with `target_origin_bottom_left = true` (OpenGL/Raylib style).
    const BottomLeftBackend = struct {
        pub const capabilities: backend_mod.BackendCapabilities = .{
            .render_targets = true,
            .shaders = true,
            .target_origin_bottom_left = true,
        };
        inner: NullBackend,

        pub fn init(alloc: std.mem.Allocator) @This() {
            return .{ .inner = NullBackend.init(alloc) };
        }
        pub fn deinit(self: *@This()) void {
            self.inner.deinit();
        }
        pub fn whiteTexture(self: *const @This()) TextureHandle {
            return self.inner.whiteTexture();
        }
        pub fn createTexture(self: *@This(), desc: backend_mod.TextureDesc) !TextureHandle {
            return self.inner.createTexture(desc);
        }
        pub fn destroyTexture(self: *@This(), h: TextureHandle) void {
            self.inner.destroyTexture(h);
        }
        pub fn createTarget(self: *@This(), desc: backend_mod.TargetDesc, w: u32, h: u32) !TargetHandle {
            return self.inner.createTarget(desc, w, h);
        }
        pub fn resizeTarget(self: *@This(), h: TargetHandle, w: u32, height: u32) !void {
            return self.inner.resizeTarget(h, w, height);
        }
        pub fn destroyTarget(self: *@This(), h: TargetHandle) void {
            self.inner.destroyTarget(h);
        }
        pub fn targetTexture(self: *const @This(), h: TargetHandle) TextureHandle {
            return self.inner.targetTexture(h);
        }
        pub fn createShader(self: *@This(), src: backend_mod.ShaderSource) !ShaderHandle {
            return self.inner.createShader(src);
        }
        pub fn destroyShader(self: *@This(), h: ShaderHandle) void {
            self.inner.destroyShader(h);
        }
        pub fn beginFrame(self: *@This(), w: u32, h: u32) void {
            self.inner.beginFrame(w, h);
        }
        pub fn endFrame(self: *@This()) void {
            self.inner.endFrame();
        }
        pub fn beginPass(self: *@This(), t: ?TargetHandle, c: ?Color) void {
            self.inner.beginPass(t, c);
        }
        pub fn endPass(self: *@This()) void {
            self.inner.endPass();
        }
        pub fn setScissor(self: *@This(), r: ?types.Rect) void {
            self.inner.setScissor(r);
        }
        pub fn setBlendMode(self: *@This(), m: types.BlendMode) void {
            self.inner.setBlendMode(m);
        }
        pub fn setShader(self: *@This(), s: ?ShaderHandle, u: []const UniformBinding) void {
            self.inner.setShader(s, u);
        }
        pub fn submitMesh(self: *@This(), v: []const types.Vertex2D, idx: []const u32, t: TextureHandle) void {
            self.inner.submitMesh(v, idx, t);
        }
    };

    const DynSchema = schema_mod.Schema(.{
        .targets = .{
            .scene = backend_mod.TargetDesc{ .sizing = .dynamic, .filter = .linear },
        },
    });

    const Observed = struct {
        write_w: u32 = 0,
        write_h: u32 = 0,
        read_w: u32 = 0,
        read_h: u32 = 0,
        read_uv: UvRect = .{},
    };

    const DrawPass = struct {
        pub fn run(
            obs: *Observed,
            out: WriteTarget(.scene, .{ .load = .clear, .clear_color = Color.black }),
            batch: *SortedBatch,
        ) !void {
            obs.write_w = out.width;
            obs.write_h = out.height;
            try batch.drawRect(0, .{ .x = 0, .y = 0, .width = @floatFromInt(out.width), .height = @floatFromInt(out.height) }, Color.white);
        }
    };

    const PresentPass = struct {
        pub fn run(
            obs: *Observed,
            scene_in: ReadTarget(.scene),
            out: WriteTarget(.swapchain, .{ .load = .clear, .clear_color = Color.black }),
            batch: *OrderedBatch,
        ) !void {
            obs.read_w = scene_in.width;
            obs.read_h = scene_in.height;
            obs.read_uv = scene_in.uv;
            try batch.drawSprite(
                .{ .x = 0, .y = 0, .width = @floatFromInt(out.width), .height = @floatFromInt(out.height) },
                scene_in.texture,
                scene_in.uv,
                Color.white,
                0.0,
                .{ 0.5, 0.5 },
            );
        }
    };

    // 1. Top-left origin backend (`NullBackend`) + dynamic target resizing.
    {
        const TopLeftPipe = Pipeline(DynSchema, NullBackend, Observed, .{ DrawPass, PresentPass });
        var nb = NullBackend.init(allocator);
        defer nb.deinit();

        var pipe = try TopLeftPipe.init(allocator, &nb, .{
            .initial_width = 1280,
            .initial_height = 720,
        }, .{});
        defer {
            pipe.deinit(&nb);
            std.debug.assert(!nb.hasLeaks());
        }

        var obs: Observed = .{};
        try pipe.renderFrame(&nb, 1920, 1080, &obs);
        // Dynamic target stays at 1280x720 even though swapchain is 1920x1080.
        try std.testing.expectEqual(@as(u32, 1280), obs.write_w);
        try std.testing.expectEqual(@as(u32, 720), obs.write_h);
        try std.testing.expectEqual(@as(u32, 1280), obs.read_w);
        try std.testing.expectEqual(@as(u32, 720), obs.read_h);
        try std.testing.expectEqual(UvRect.full, obs.read_uv);
        try std.testing.expectEqual(@as(u32, 0), nb.total_resizes);

        // No-op resize when dimensions match.
        try pipe.resizeTarget(&nb, .scene, 1280, 720);
        try std.testing.expectEqual(@as(u32, 0), nb.total_resizes);

        // Explicit resize updates target dimensions cleanly.
        try pipe.resizeTarget(&nb, .scene, 2560, 1440);
        try std.testing.expectEqual(@as(u32, 1), nb.total_resizes);
        try std.testing.expectEqual(@as([2]u32, .{ 2560, 1440 }), pipe.targetSize(.scene));

        try pipe.renderFrame(&nb, 1920, 1080, &obs);
        try std.testing.expectEqual(@as(u32, 2560), obs.write_w);
        try std.testing.expectEqual(@as(u32, 1440), obs.write_h);
        try std.testing.expectEqual(@as(u32, 2560), obs.read_w);
        try std.testing.expectEqual(@as(u32, 1440), obs.read_h);
    }

    // 2. Bottom-left origin backend (`target_origin_bottom_left = true`) supplies flipped V UVs.
    {
        const BottomLeftPipe = Pipeline(DynSchema, BottomLeftBackend, Observed, .{ DrawPass, PresentPass });
        var bl = BottomLeftBackend.init(allocator);
        defer bl.deinit();

        var pipe = try BottomLeftPipe.init(allocator, &bl, .{
            .initial_width = 800,
            .initial_height = 600,
        }, .{});
        defer {
            pipe.deinit(&bl);
            std.debug.assert(!bl.inner.hasLeaks());
        }

        var obs: Observed = .{};
        try pipe.renderFrame(&bl, 800, 600, &obs);
        try std.testing.expectApproxEqAbs(@as(f32, 0.0), obs.read_uv.u0, 1e-6);
        try std.testing.expectApproxEqAbs(@as(f32, 1.0), obs.read_uv.v0, 1e-6);
        try std.testing.expectApproxEqAbs(@as(f32, 1.0), obs.read_uv.u1, 1e-6);
        try std.testing.expectApproxEqAbs(@as(f32, 0.0), obs.read_uv.v1, 1e-6);
    }
}

test "Pipeline records per-pass build, flush, pass_io timings and geometry counts" {
    const NullBackend = @import("null_backend.zig").NullBackend;
    const schema_mod = @import("schema.zig");
    const allocator = std.testing.allocator;

    const TimedBackend = struct {
        pub const capabilities: backend_mod.BackendCapabilities = NullBackend.capabilities;
        inner: NullBackend,
        clock_s: f64 = 10.0,

        pub fn init(alloc: std.mem.Allocator) @This() {
            return .{ .inner = NullBackend.init(alloc) };
        }
        pub fn deinit(self: *@This()) void {
            self.inner.deinit();
        }
        pub fn nowSeconds(self: *const @This()) f64 {
            return self.clock_s;
        }
        pub fn whiteTexture(self: *const @This()) TextureHandle {
            return self.inner.whiteTexture();
        }
        pub fn createTexture(self: *@This(), desc: backend_mod.TextureDesc) !TextureHandle {
            return self.inner.createTexture(desc);
        }
        pub fn destroyTexture(self: *@This(), h: TextureHandle) void {
            self.inner.destroyTexture(h);
        }
        pub fn createTarget(self: *@This(), desc: backend_mod.TargetDesc, w: u32, h: u32) !TargetHandle {
            return self.inner.createTarget(desc, w, h);
        }
        pub fn resizeTarget(self: *@This(), h: TargetHandle, w: u32, height: u32) !void {
            return self.inner.resizeTarget(h, w, height);
        }
        pub fn destroyTarget(self: *@This(), h: TargetHandle) void {
            self.inner.destroyTarget(h);
        }
        pub fn targetTexture(self: *const @This(), h: TargetHandle) TextureHandle {
            return self.inner.targetTexture(h);
        }
        pub fn createShader(self: *@This(), src: backend_mod.ShaderSource) !ShaderHandle {
            return self.inner.createShader(src);
        }
        pub fn destroyShader(self: *@This(), h: ShaderHandle) void {
            self.inner.destroyShader(h);
        }
        pub fn beginFrame(self: *@This(), w: u32, h: u32) void {
            self.inner.beginFrame(w, h);
        }
        pub fn endFrame(self: *@This()) void {
            self.inner.endFrame();
        }
        pub fn beginPass(self: *@This(), t: ?TargetHandle, c: ?Color) void {
            self.clock_s += 0.0002; // 0.2 ms beginPass
            self.inner.beginPass(t, c);
        }
        pub fn endPass(self: *@This()) void {
            self.clock_s += 0.0003; // 0.3 ms endPass
            self.inner.endPass();
        }
        pub fn setScissor(self: *@This(), r: ?types.Rect) void {
            self.inner.setScissor(r);
        }
        pub fn setBlendMode(self: *@This(), m: types.BlendMode) void {
            self.inner.setBlendMode(m);
        }
        pub fn setShader(self: *@This(), s: ?ShaderHandle, u: []const UniformBinding) void {
            self.inner.setShader(s, u);
        }
        pub fn submitMesh(self: *@This(), v: []const types.Vertex2D, idx: []const u32, t: TextureHandle) void {
            self.clock_s += 0.0010; // 1.0 ms submitMesh
            self.inner.submitMesh(v, idx, t);
        }
    };

    const TestSchema = schema_mod.Schema(.{
        .targets = .{
            .scene = backend_mod.TargetDesc{ .sizing = .viewport },
        },
    });

    const Ctx = struct {
        backend: *TimedBackend,
    };

    const WorldPass = struct {
        pub const pass_name = "World";
        pub fn run(
            ctx: *const Ctx,
            _: WriteTarget(.scene, .{ .load = .clear, .clear_color = Color.black }),
            batch: *SortedBatch,
        ) !void {
            ctx.backend.clock_s += 0.0025; // 2.5 ms build
            try batch.drawRect(0, .{ .x = 0, .y = 0, .width = 100, .height = 100 }, Color.white);
            try batch.drawRect(0, .{ .x = 10, .y = 10, .width = 20, .height = 20 }, Color.white);
        }
    };

    const PresentPass = struct {
        pub fn run(
            scene_in: ReadTarget(.scene),
            _: WriteTarget(.swapchain, .{ .load = .clear, .clear_color = Color.black }),
            batch: *OrderedBatch,
        ) !void {
            try batch.drawSprite(.{ .x = 0, .y = 0, .width = 100, .height = 100 }, scene_in.texture, scene_in.uv, Color.white, 0.0, .{ 0.5, 0.5 });
        }
    };

    const TimedPipe = Pipeline(TestSchema, TimedBackend, Ctx, .{ WorldPass, PresentPass });

    var tb = TimedBackend.init(allocator);
    defer tb.deinit();

    var pipe = try TimedPipe.init(allocator, &tb, .{
        .initial_width = 320,
        .initial_height = 240,
    }, .{});
    defer {
        pipe.deinit(&tb);
        std.debug.assert(!tb.inner.hasLeaks());
    }

    const ctx: Ctx = .{ .backend = &tb };
    try pipe.renderFrame(&tb, 320, 240, &ctx);

    const m = pipe.lastFrameMetrics();
    try std.testing.expectEqual(@as(usize, 2), m.slice().len);

    // Pass 0: World (explicit pass_name, 2 rects = 8 verts, 4 tris, 1 draw call)
    try std.testing.expectEqualStrings("World", m.passes[0].name);
    try std.testing.expectEqualStrings("scene", m.passes[0].target);
    try std.testing.expectApproxEqAbs(@as(f32, 2.5), m.passes[0].build_ms, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), m.passes[0].flush_ms, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), m.passes[0].pass_io_ms, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 4.0), m.passes[0].total_ms, 0.01);
    try std.testing.expectEqual(@as(u32, 8), m.passes[0].vertices);
    try std.testing.expectEqual(@as(u32, 4), m.passes[0].triangles);
    try std.testing.expectEqual(@as(u32, 1), m.passes[0].draw_calls);

    // Pass 1: PresentPass (auto short name, 1 sprite = 4 verts, 2 tris, 1 draw call)
    try std.testing.expectEqualStrings("PresentPass", m.passes[1].name);
    try std.testing.expectEqualStrings("swapchain", m.passes[1].target);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), m.passes[1].build_ms, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), m.passes[1].flush_ms, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), m.passes[1].pass_io_ms, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 1.5), m.passes[1].total_ms, 0.01);
    try std.testing.expectEqual(@as(u32, 4), m.passes[1].vertices);
    try std.testing.expectEqual(@as(u32, 2), m.passes[1].triangles);
    try std.testing.expectEqual(@as(u32, 1), m.passes[1].draw_calls);

    // Frame totals
    try std.testing.expectApproxEqAbs(@as(f32, 5.5), m.total_ms, 0.01);
    try std.testing.expectEqual(@as(u32, 6), m.totalTriangles());
    try std.testing.expectEqual(@as(u32, 12), m.totalVertices());
    try std.testing.expectEqual(@as(u32, 2), m.totalDrawCalls());
}
