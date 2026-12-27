//! Gravity Sniper's `zrend` rendering integration: `GameRenderSchema`, `FrameCtx`,
//! and `GamePipeline(Backend)` composing `WorldPass`, `VfxPass`, GPU bloom passes
//! (`BloomExtractPass`, `BloomBlurHPass`, `BloomBlurVPass`), `PresentPass`, and `ClayUiPass`.
const std = @import("std");
const clay = @import("clay");
const gravity_sniper = @import("gravity_sniper");
const zrend = @import("zrend");
const ui_display = @import("../ui/display.zig");
const ui_fonts = @import("../ui/fonts.zig");
const ui_hud = @import("../ui/screens/hud.zig");

pub const style = @import("style.zig");
pub const grid = @import("grid.zig");
pub const background = @import("background.zig");
pub const world_pass = @import("world_pass.zig");
pub const wormhole = @import("wormhole.zig");
pub const vfx = @import("vfx.zig");
pub const vfx_atlas = @import("vfx_atlas.zig");
pub const clay_pass = @import("clay_pass.zig");
pub const editor_overlay = @import("editor_overlay.zig");

pub const RenderStyle = style.RenderStyle;
pub const VfxState = vfx.VfxState;
pub const ProceduralAtlas = vfx_atlas.ProceduralAtlas;
pub const EditorRenderOverlay = editor_overlay.EditorRenderOverlay;

/// Read-only per-frame context passed to all passes in `GamePipeline`.
pub const FrameCtx = struct {
    snapshot: *const gravity_sniper.RenderSnapshot,
    /// Physical swapchain slot reserved by Clay for the playfield (`playfield_box * ui_scale`).
    playfield_slot: ?zrend.Rect,
    /// Uniform logical-to-physical UI scale applied by `ClayUiPass` (`1.0` = 100%).
    ui_scale: f32 = 1.0,
    shake_offset: [2]f32 = .{ 0.0, 0.0 },
    display_time: f32 = 0.0,
    clay_commands: []const clay.RenderCommand,
    fonts: *const ui_fonts.FontSet,
    vfx: *const VfxState,
    /// Visual style / color palette preset (defaults to Tidal Arcs).
    style: *const RenderStyle = &style.tidal_arcs,
    /// Optional Level Editor camera transform, gizmo primitives, and live pinned trajectory.
    editor_overlay: ?*const EditorRenderOverlay = null,
};

/// Typed uniforms for `assets/shaders/bloom_extract.fs`.
pub const BloomExtractUniforms = struct {
    u_texel_size: [2]f32,
    u_threshold: f32,
    u_soft_knee: f32,
    u_gain: f32,
};

/// Typed uniforms for `assets/shaders/bloom_blur.fs` (separable H / V Gaussian pass).
pub const BloomBlurUniforms = struct {
    u_texel_step: [2]f32,
};

/// Typed uniforms for `assets/shaders/present.fs` (bloom composite + grid-glass polish).
pub const PresentUniforms = struct {
    u_bloom_tex: zrend.TextureHandle,
    u_resolution: [2]f32,
    u_bloom_strength: f32,
    u_scanline_strength: f32,
    u_vignette_strength: f32,
};

/// Declarative compile-time render schema for Gravity Sniper.
pub const GameRenderSchema = zrend.Schema(.{
    .targets = .{
        .scene_raw = zrend.TargetDesc{ .sizing = .dynamic, .filter = .linear },
        .scene = zrend.TargetDesc{ .sizing = .dynamic, .filter = .linear },
        .bloom_a = zrend.TargetDesc{ .sizing = .dynamic, .filter = .linear },
        .bloom_b = zrend.TargetDesc{ .sizing = .dynamic, .filter = .linear },
    },
    .atlases = .{
        .vfx = zrend.AtlasDesc{ .filter = .linear },
    },
    .clips = .{
        .muzzle_flash = .{
            .atlas = .vfx,
            .desc = vfx_atlas.muzzle_flash_clip,
        },
        .impact_burst = .{
            .atlas = .vfx,
            .desc = vfx_atlas.impact_burst_clip,
        },
        .ui_badge = .{
            .atlas = .vfx,
            .desc = vfx_atlas.ui_badge_clip,
        },
    },
    .shaders = .{
        .starfield = .{ .Uniforms = background.StarfieldUniforms },
        .warped_grid = .{ .Uniforms = grid.WarpedGridUniforms },
        .gravity_lens = .{ .Uniforms = background.GravityLensUniforms },
        .black_hole = .{ .Uniforms = world_pass.WellUniforms },
        .bloom_extract = .{ .Uniforms = BloomExtractUniforms },
        .bloom_blur = .{ .Uniforms = BloomBlurUniforms },
        .present = .{ .Uniforms = PresentUniforms },
    },
});

/// Total number of render passes executed per frame by `GamePipeline`.
pub const PIPELINE_PASS_COUNT: u32 = 9;

pub const ShaderId = GameRenderSchema.ShaderId;

/// Default batch geometry capacities shared across desktop, `--debug-io`, and headless tests.
pub const DEFAULT_SORTED_BATCH: zrend.SortedBatch.InitOptions = .{
    .initial_verts = 16384,
    .initial_indices = 32768,
    .initial_items = 4096,
};
pub const DEFAULT_ORDERED_BATCH: zrend.OrderedBatch.InitOptions = .{
    .initial_verts = 4096,
    .initial_indices = 8192,
    .initial_runs = 512,
};

/// Empty placeholder shader sources for headless `zrend.NullBackend` pipelines and tests.
pub fn headlessShaders() GameRenderSchema.ShadersInit {
    return .{
        .starfield = .{},
        .warped_grid = .{},
        .gravity_lens = .{},
        .black_hole = .{},
        .bloom_extract = .{},
        .bloom_blur = .{},
        .present = .{},
    };
}

/// Runtime-dispatched shader reload forwarding a runtime `ShaderId` to the comptime-checked
/// `pipeline.reloadShader` API.
pub fn reloadShaderById(
    pipeline: anytype,
    backend: anytype,
    id: ShaderId,
    fragment_src: [:0]const u8,
) !void {
    switch (id) {
        inline else => |comptime_id| {
            try pipeline.reloadShader(backend, comptime_id, .{ .fragment_src = fragment_src });
        },
    }
}

/// Initializes a `GamePipeline(Backend)` with the procedural VFX atlas, standard batch
/// capacities, shader sources, and synchronized offscreen `.scene` + bloom render targets.
pub fn initGamePipeline(
    comptime Backend: type,
    allocator: std.mem.Allocator,
    backend: *Backend,
    atlas: *const ProceduralAtlas,
    width: u32,
    height: u32,
    shaders: GameRenderSchema.ShadersInit,
) !GamePipeline(Backend) {
    const w = @max(width, 1);
    const h = @max(height, 1);
    var pipeline = try GamePipeline(Backend).init(allocator, backend, .{
        .initial_width = w,
        .initial_height = h,
        .atlases = .{ .vfx = atlas.textureDesc() },
        .shaders = shaders,
    }, .{
        .sorted = DEFAULT_SORTED_BATCH,
        .ordered = DEFAULT_ORDERED_BATCH,
    });
    errdefer pipeline.deinit(backend);
    try resizeSceneTargets(&pipeline, backend, w, h);
    return pipeline;
}

/// Resizes `.scene_raw` and `.scene` to `(width, height)` and keeps half-resolution bloom
/// ping-pong targets (`.bloom_a`, `.bloom_b`) synchronized across dynamic `RenderScale` changes.
pub fn resizeSceneTargets(pipeline: anytype, backend: anytype, width: u32, height: u32) !void {
    const w = @max(width, 1);
    const h = @max(height, 1);
    const bw = @max(w / 2, 1);
    const bh = @max(h / 2, 1);
    try pipeline.resizeTarget(backend, .scene_raw, w, h);
    try pipeline.resizeTarget(backend, .scene, w, h);
    try pipeline.resizeTarget(backend, .bloom_a, bw, bh);
    try pipeline.resizeTarget(backend, .bloom_b, bw, bh);
}

/// Refract only the sky and grid. Gameplay and contact effects follow this pass.
pub fn GravityLensPass(comptime FrameCtxType: type, comptime SchemaType: type) type {
    return struct {
        pub const pass_name = "GravityLens";
        pub fn run(
            ctx: *const FrameCtxType,
            scene_in: zrend.ReadTarget(.scene_raw),
            out: zrend.WriteTarget(.scene, .{ .load = .clear, .clear_color = world_pass.clear_color }),
            lens_shader: zrend.UseShader(SchemaType, .gravity_lens),
            batch: *zrend.OrderedBatch,
        ) !void {
            const dest: zrend.Rect = .{
                .x = 0.0,
                .y = 0.0,
                .width = @floatFromInt(@max(out.width, 1)),
                .height = @floatFromInt(@max(out.height, 1)),
            };
            const scene_rect: zrend.Rect = .{
                .x = 0.0,
                .y = 0.0,
                .width = @floatFromInt(@max(scene_in.width, 1)),
                .height = @floatFromInt(@max(scene_in.height, 1)),
            };
            const vp = world_pass.resolvePlayfieldViewport(scene_rect, ctx.shake_offset, ctx.editor_overlay);
            const uniforms = background.buildGravityLensUniforms(
                ctx.snapshot,
                vp,
                scene_in.width,
                scene_in.height,
                scene_in.uv,
                ctx.display_time,
                ctx.style,
            );
            try lens_shader.bind(batch, uniforms);
            try batch.drawSprite(dest, scene_in.texture, scene_in.uv, zrend.Color.white, 0.0, .{ 0.5, 0.5 });
            try lens_shader.unbind(batch);
        }
    };
}

/// Pass 5: Downsamples `.scene` into half-res `.bloom_a` and extracts emissive neon highlights.
pub fn BloomExtractPass(comptime FrameCtxType: type, comptime SchemaType: type) type {
    return struct {
        pub const pass_name = "BloomExtract";
        pub fn run(
            ctx: *const FrameCtxType,
            scene_in: zrend.ReadTarget(.scene),
            out: zrend.WriteTarget(.bloom_a, .{ .load = .clear, .clear_color = zrend.Color.black }),
            extract_shader: zrend.UseShader(SchemaType, .bloom_extract),
            batch: *zrend.OrderedBatch,
        ) !void {
            const post = ctx.style.post;
            const sw: f32 = @floatFromInt(@max(scene_in.width, 1));
            const sh: f32 = @floatFromInt(@max(scene_in.height, 1));
            const dest: zrend.Rect = .{
                .x = 0.0,
                .y = 0.0,
                .width = @floatFromInt(@max(out.width, 1)),
                .height = @floatFromInt(@max(out.height, 1)),
            };
            try extract_shader.bind(batch, .{
                .u_texel_size = .{ 1.0 / sw, 1.0 / sh },
                .u_threshold = post.bloom_threshold,
                .u_soft_knee = post.bloom_soft_knee,
                .u_gain = post.bloom_extract_gain,
            });
            try batch.drawSprite(dest, scene_in.texture, scene_in.uv, zrend.Color.white, 0.0, .{ 0.5, 0.5 });
            try extract_shader.unbind(batch);
        }
    };
}

pub const BlurAxis = enum { horizontal, vertical };

/// Passes 6 & 7: Separable Gaussian blur pass parameterized over source/destination targets and axis.
pub fn BloomBlurPass(
    comptime SchemaType: type,
    comptime in_target: @EnumLiteral(),
    comptime out_target: @EnumLiteral(),
    comptime axis: BlurAxis,
) type {
    return struct {
        pub const pass_name: []const u8 = switch (axis) {
            .horizontal => "BloomBlurH",
            .vertical => "BloomBlurV",
        };
        pub fn run(
            bloom_in: zrend.ReadTarget(in_target),
            out: zrend.WriteTarget(out_target, .{ .load = .clear, .clear_color = zrend.Color.black }),
            blur_shader: zrend.UseShader(SchemaType, .bloom_blur),
            batch: *zrend.OrderedBatch,
        ) !void {
            const step: [2]f32 = switch (axis) {
                .horizontal => .{ 1.0 / @as(f32, @floatFromInt(@max(bloom_in.width, 1))), 0.0 },
                .vertical => .{ 0.0, 1.0 / @as(f32, @floatFromInt(@max(bloom_in.height, 1))) },
            };
            const dest: zrend.Rect = .{
                .x = 0.0,
                .y = 0.0,
                .width = @floatFromInt(@max(out.width, 1)),
                .height = @floatFromInt(@max(out.height, 1)),
            };
            try blur_shader.bind(batch, .{ .u_texel_step = step });
            try batch.drawSprite(dest, bloom_in.texture, bloom_in.uv, zrend.Color.white, 0.0, .{ 0.5, 0.5 });
            try blur_shader.unbind(batch);
        }
    };
}

/// Pass 8: Comptime-typed presentation pass compositing `.scene` + blurred `.bloom_a`
/// into the physical swapchain `playfield_slot` with subtle grid-glass scanline & vignette polish.
pub fn PresentPass(comptime FrameCtxType: type, comptime SchemaType: type) type {
    return struct {
        pub const pass_name = "Present";
        pub fn run(
            ctx: *const FrameCtxType,
            scene_in: zrend.ReadTarget(.scene),
            bloom_in: zrend.ReadTarget(.bloom_a),
            _: zrend.WriteTarget(.swapchain, .{ .load = .clear, .clear_color = style.tidal_arcs.clear_color }),
            present_shader: zrend.UseShader(SchemaType, .present),
            batch: *zrend.OrderedBatch,
        ) !void {
            const slot = ctx.playfield_slot orelse return;
            if (slot.width <= 1.0 or slot.height <= 1.0) return;

            const vp = zrend.ViewportTransform.fitBox(
                slot,
                @floatFromInt(@max(scene_in.width, 1)),
                @floatFromInt(@max(scene_in.height, 1)),
            );
            const draw_rect = vp.drawRect();
            const post = ctx.style.post;

            try batch.pushScissor(slot);
            defer batch.popScissor();

            try present_shader.bind(batch, .{
                .u_bloom_tex = bloom_in.texture,
                .u_resolution = .{ @max(draw_rect.width, 1.0), @max(draw_rect.height, 1.0) },
                .u_bloom_strength = post.bloom_strength,
                .u_scanline_strength = post.scanline_strength,
                .u_vignette_strength = post.vignette_strength,
            });
            try batch.drawSprite(
                draw_rect,
                scene_in.texture,
                scene_in.uv,
                zrend.Color.white,
                0.0,
                .{ 0.5, 0.5 },
            );
            try present_shader.unbind(batch);
        }
    };
}

/// Comptime-verified Gravity Sniper render pipeline generic over any `zrend` backend
/// (`RaylibBackend` in production, `zrend.NullBackend` in headless tests).
pub fn GamePipeline(comptime Backend: type) type {
    return zrend.Pipeline(
        GameRenderSchema,
        Backend,
        FrameCtx,
        .{
            world_pass.BackdropPass(FrameCtx, GameRenderSchema),
            GravityLensPass(FrameCtx, GameRenderSchema),
            world_pass.WorldPass(FrameCtx, GameRenderSchema),
            vfx.VfxPass(FrameCtx),
            BloomExtractPass(FrameCtx, GameRenderSchema),
            BloomBlurPass(GameRenderSchema, .bloom_a, .bloom_b, .horizontal),
            BloomBlurPass(GameRenderSchema, .bloom_b, .bloom_a, .vertical),
            PresentPass(FrameCtx, GameRenderSchema),
            clay_pass.ClayUiPass(FrameCtx, GameRenderSchema),
        },
    );
}

pub fn toZrendRect(opt_box: ?clay.BoundingBox) ?zrend.Rect {
    const bb = opt_box orelse return null;
    return .{
        .x = bb.x,
        .y = bb.y,
        .width = bb.width,
        .height = bb.height,
    };
}

/// Resolves the physical swapchain rectangle reserved for the playfield, falling back to
/// the scaled top/bottom HUD inset when Clay has not yet emitted a `playfield_slot` box.
pub fn resolvePlayfieldSlot(
    opt_box_physical: ?clay.BoundingBox,
    surface_w: u32,
    surface_h: u32,
    ui_scale: f32,
) zrend.Rect {
    if (toZrendRect(opt_box_physical)) |rect| return rect;
    const screen_w: f32 = @floatFromInt(@max(surface_w, 1));
    const screen_h: f32 = @floatFromInt(@max(surface_h, 1));
    const s: f32 = if (std.math.isFinite(ui_scale) and ui_scale > 1e-3) ui_scale else 1.0;
    return .{
        .x = 0,
        .y = ui_hud.TOP_BAR_HEIGHT * s,
        .width = screen_w,
        .height = @max(@as(f32, 1.0), screen_h - (ui_hud.TOP_BAR_HEIGHT + ui_hud.BOTTOM_BAR_HEIGHT) * s),
    };
}

/// Unified per-frame render submission shared by interactive play (`main.zig`) and `--debug-io`.
pub const RenderSubmission = struct {
    surface_width: u32,
    surface_height: u32,
    ui_scale: f32 = 1.0,
    render_scale: ui_display.RenderScale = .p100,
    playfield_box_physical: ?clay.BoundingBox,
    snapshot: *const gravity_sniper.RenderSnapshot,
    clay_commands: []const clay.RenderCommand,
    fonts: *const ui_fonts.FontSet,
    vfx: *const VfxState,
    style: *const RenderStyle = &style.tidal_arcs,
    editor_overlay: ?*const EditorRenderOverlay = null,
};

/// Resolves the physical playfield slot, resizes the dynamic offscreen `.scene` + bloom targets
/// according to `sub.render_scale`, builds `FrameCtx`, and executes the 9-pass `GamePipeline`.
pub fn renderGameFrame(pipeline: anytype, backend: anytype, sub: RenderSubmission) !void {
    const surf_w = @max(sub.surface_width, 1);
    const surf_h = @max(sub.surface_height, 1);
    const playfield_slot = resolvePlayfieldSlot(sub.playfield_box_physical, surf_w, surf_h, sub.ui_scale);
    const scene_res = sub.render_scale.resolve(
        @intFromFloat(@max(1.0, @round(playfield_slot.width))),
        @intFromFloat(@max(1.0, @round(playfield_slot.height))),
    );
    try resizeSceneTargets(pipeline, backend, scene_res.width, scene_res.height);

    const frame_ctx: FrameCtx = .{
        .snapshot = sub.snapshot,
        .playfield_slot = playfield_slot,
        .ui_scale = sub.ui_scale,
        .shake_offset = sub.vfx.shakeOffset(),
        .display_time = sub.vfx.elapsed_time,
        .clay_commands = sub.clay_commands,
        .fonts = sub.fonts,
        .vfx = sub.vfx,
        .style = sub.style,
        .editor_overlay = sub.editor_overlay,
    };
    try pipeline.renderFrame(backend, surf_w, surf_h, &frame_ctx);
}

// ====================================================================
// HEADLESS FULL-PIPELINE RENDER TESTS
// ====================================================================

const testing = std.testing;

test "GamePipeline renders full .title, .playing, and .hole_clear frames headlessly on NullBackend" {
    const ui_shell = @import("../ui/shell.zig");
    const types = gravity_sniper.types;

    const allocator = testing.allocator;

    var nb = zrend.NullBackend.init(allocator);
    defer nb.deinit();

    var proc_atlas = try ProceduralAtlas.init(allocator);
    defer proc_atlas.deinit(allocator);

    const font_tex = try nb.createTexture(.{ .width = 64, .height = 64, .pixels = &.{} });
    defer nb.destroyTexture(font_tex);

    var font_set = try ui_fonts.FontSet.initMonospace(allocator, font_tex, 1.0);
    defer font_set.deinit(allocator, null);
    ui_fonts.setActiveFonts(&font_set);
    defer ui_fonts.setActiveFonts(null);

    var pipe = try initGamePipeline(zrend.NullBackend, allocator, &nb, &proc_atlas, 1280, 800, headlessShaders());
    defer pipe.deinit(&nb);

    var ui = try ui_shell.UiShell.init(allocator, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    var game = try gravity_sniper.Game.init(allocator, .{});
    defer game.deinit();
    var test_pack = try gravity_sniper.test_fixtures.createTestPack(allocator);
    defer test_pack.deinit(allocator);
    try game.setCoursePack(&test_pack);
    const packs = [_]gravity_sniper.CoursePack{test_pack};

    var vfx_state = VfxState.init();
    const kb = ui_shell.ActionKeyNames.defaults();

    const fixed_uniform_uploads: u32 = @intCast(
        zrend.backend.uniformFieldCount(background.StarfieldUniforms) +
            zrend.backend.uniformFieldCount(grid.WarpedGridUniforms) +
            zrend.backend.uniformFieldCount(background.GravityLensUniforms) +
            zrend.backend.uniformFieldCount(BloomExtractUniforms) +
            2 * zrend.backend.uniformFieldCount(BloomBlurUniforms) +
            zrend.backend.uniformFieldCount(PresentUniforms),
    );

    // 1. Render Title scene frame (Hole 1 backdrop + Cosmic Golf title modal).
    vfx_state.update(game.renderSnapshot(), types.FIXED_DT);
    {
        const view: ui_shell.UiView = .{
            .snapshot = game.renderSnapshot(),
            .bindings = &kb,
            .packs = &packs,
            .ui_time = vfx_state.elapsed_time,
            .hint_mode = .menu,
        };
        ui.beginFrame(.{ .width = 1280, .height = 800 }, .{}, 1);
        ui_shell.screens.hud.build(&ui, view);
        ui_shell.screens.title.build(&ui, view);
        ui.endFrame(view.floatingView());
    }
    const title_ctx: FrameCtx = .{
        .snapshot = game.renderSnapshot(),
        .playfield_slot = toZrendRect(ui.playfieldBoxPhysical()),
        .shake_offset = vfx_state.shakeOffset(),
        .display_time = vfx_state.elapsed_time,
        .clay_commands = ui.renderCommands(),
        .fonts = &font_set,
        .vfx = &vfx_state,
    };
    const title_wells: u32 = @intCast(game.renderSnapshot().well_count);
    try pipe.renderFrame(&nb, 1280, 800, &title_ctx);
    try testing.expectEqual(PIPELINE_PASS_COUNT, nb.stats.pass_count);
    try testing.expect(nb.stats.triangle_count > 500);
    const well_uniform_count: u32 = @intCast(zrend.backend.uniformFieldCount(world_pass.WellUniforms));
    try testing.expectEqual(@as(u32, well_uniform_count * title_wells + fixed_uniform_uploads), nb.stats.uniform_uploads);
    try testing.expect(nb.stats.batch_count > 0 and nb.stats.batch_count < 64);
    try testing.expectEqual(@as(u32, 0), nb.stats.current_scissor_depth);
    try testing.expectEqual(@as(u32, 0), nb.unbalanced_scissor_passes);
    try testing.expectEqual(@as(u32, 0), nb.invalid_handle_uses);

    const fm = pipe.lastFrameMetrics();
    try testing.expectEqual(@as(usize, PIPELINE_PASS_COUNT), fm.slice().len);
    const expected_names = [_][]const u8{
        "Backdrop", "GravityLens", "World", "Vfx", "BloomExtract", "BloomBlurH", "BloomBlurV", "Present", "ClayUi",
    };
    for (expected_names, fm.slice()) |name, pm| {
        try testing.expectEqualStrings(name, pm.name);
    }
    try testing.expectEqual(@as(usize, fm.totalTriangles()), nb.stats.triangle_count);
    try testing.expectEqual(fm.totalDrawCalls(), nb.stats.batch_count);
    try testing.expectEqual(@as(u32, 4), fm.passes[0].triangles); // Backdrop: starfield quad + warped_grid quad.

    // 2. Start Course Mode `.playing` with a clear shot at goal, fire immediately -> muzzle VFX + projectile!
    try game.startCourse();
    var hole: types.HoleSpec = .{
        .hole_index = 1,
        .name = gravity_sniper.types.HoleName.fromSlice("Pipeline Test"),
        .par = 2,
        .tee_y = 360.0,
        .target_count = 1,
    };
    hole.targets[0] = .{ .radius = 28.0, .motion = .{ .static = .{ .x = 900.0, .y = 360.0 } } };
    try game.loadHoleSpec(hole);
    vfx_state.update(game.renderSnapshot(), types.FIXED_DT);

    game.setInput(.{ .fire = true });
    _ = try game.stepFrame(types.FIXED_DT);
    game.setInput(.{});
    for (0..types.windupTicks(types.DEFAULT_POWER, types.FIXED_DT)) |_| _ = try game.stepFrame(types.FIXED_DT);
    vfx_state.update(game.renderSnapshot(), types.FIXED_DT);
    try testing.expect(vfx_state.activeEffectCount() > 0);

    {
        const view: ui_shell.UiView = .{
            .snapshot = game.renderSnapshot(),
            .bindings = &kb,
            .ui_time = vfx_state.elapsed_time,
            .hint_mode = .gameplay,
        };
        ui.beginFrame(.{ .width = 1280, .height = 800 }, .{}, 2);
        ui_shell.screens.hud.build(&ui, view);
        ui.endFrame(view.floatingView());
    }
    const play_ctx: FrameCtx = .{
        .snapshot = game.renderSnapshot(),
        .playfield_slot = toZrendRect(ui.playfieldBoxPhysical()),
        .shake_offset = vfx_state.shakeOffset(),
        .display_time = vfx_state.elapsed_time,
        .clay_commands = ui.renderCommands(),
        .fonts = &font_set,
        .vfx = &vfx_state,
    };
    try pipe.renderFrame(&nb, 1280, 800, &play_ctx);
    try testing.expectEqual(PIPELINE_PASS_COUNT, nb.stats.pass_count);
    try testing.expect(nb.stats.batch_count > 1 and nb.stats.batch_count < 64);
    try testing.expect(nb.stats.triangle_count > 500);
    try testing.expectEqual(@as(u32, 0), nb.unbalanced_scissor_passes);

    // 3. Advance until goal is sunk -> `.hole_clear` with live impact VFX + scorecard modal.
    for (0..180) |_| {
        _ = try game.stepFrame(types.FIXED_DT);
        vfx_state.update(game.renderSnapshot(), types.FIXED_DT);
        if (game.runState().phase == .hole_clear) break;
    }
    try testing.expectEqual(types.RunPhase.hole_clear, game.runState().phase);
    try testing.expect(vfx_state.activeEffectCount() > 0 and vfx_state.activeEffectCount() <= 6);

    {
        const view: ui_shell.UiView = .{
            .snapshot = game.renderSnapshot(),
            .bindings = &kb,
            .ui_time = vfx_state.elapsed_time,
            .hint_mode = .summary,
        };
        ui.beginFrame(.{ .width = 1280, .height = 800 }, .{}, 3);
        ui_shell.screens.hud.build(&ui, view);
        ui_shell.screens.summary.build(&ui, view);
        ui.endFrame(view.floatingView());
    }
    const clear_ctx: FrameCtx = .{
        .snapshot = game.renderSnapshot(),
        .playfield_slot = toZrendRect(ui.playfieldBoxPhysical()),
        .shake_offset = vfx_state.shakeOffset(),
        .display_time = vfx_state.elapsed_time,
        .clay_commands = ui.renderCommands(),
        .fonts = &font_set,
        .vfx = &vfx_state,
    };
    try pipe.renderFrame(&nb, 1280, 800, &clear_ctx);
    try testing.expectEqual(PIPELINE_PASS_COUNT, nb.stats.pass_count);
    try testing.expect(nb.stats.triangle_count > 500);
    try testing.expect(nb.stats.batch_count < 64);
    try testing.expectEqual(@as(u32, 0), nb.stats.current_scissor_depth);
    try testing.expectEqual(@as(u32, 0), nb.unbalanced_scissor_passes);
    try testing.expectEqual(@as(u32, 0), nb.invalid_handle_uses);
}

test "GamePipeline renders across varied swapchain sizes, decoupled .scene + bloom resolutions, and UI scales" {
    const ui_shell = @import("../ui/shell.zig");
    const allocator = testing.allocator;

    var nb = zrend.NullBackend.init(allocator);
    defer nb.deinit();

    var proc_atlas = try ProceduralAtlas.init(allocator);
    defer proc_atlas.deinit(allocator);

    const font_tex = try nb.createTexture(.{ .width = 64, .height = 64, .pixels = &.{} });
    defer nb.destroyTexture(font_tex);

    var pipe = try initGamePipeline(zrend.NullBackend, allocator, &nb, &proc_atlas, 1280, 720, headlessShaders());
    defer pipe.deinit(&nb);

    var ui = try ui_shell.UiShell.init(allocator, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    var game = try gravity_sniper.Game.init(allocator, .{});
    defer game.deinit();
    try game.startPractice(10);

    var vfx_state = VfxState.init();
    const kb = ui_shell.ActionKeyNames.defaults();

    const Case = struct {
        surf_w: u32,
        surf_h: u32,
        render_scale: ui_display.RenderScale,
        scale_preset: ui_display.UiScalePreset,
    };
    const cases = [_]Case{
        .{ .surf_w = 1280, .surf_h = 720, .render_scale = .p100, .scale_preset = .p100 },
        .{ .surf_w = 2560, .surf_h = 1440, .render_scale = .p50, .scale_preset = .p150 },
        .{ .surf_w = 3840, .surf_h = 2160, .render_scale = .p150, .scale_preset = .p250 },
    };

    for (cases) |c| {
        const cfg: ui_display.DisplayConfig = .{
            .render_scale = c.render_scale,
            .ui_scale = c.scale_preset,
        };
        const metrics = ui_display.resolveDisplayMetrics(c.surf_w, c.surf_h, 1.0, cfg);

        var font_set = try ui_fonts.FontSet.initMonospace(allocator, font_tex, metrics.effective_ui_scale);
        defer font_set.deinit(allocator, null);
        ui_fonts.setActiveFonts(&font_set);
        defer ui_fonts.setActiveFonts(null);

        {
            const view: ui_shell.UiView = .{
                .snapshot = game.renderSnapshot(),
                .bindings = &kb,
                .ui_time = 0.25,
                .show_gravity_window = true,
            };
            ui.runFrame(
                .{
                    .width = @floatFromInt(c.surf_w),
                    .height = @floatFromInt(c.surf_h),
                    .scale = metrics.effective_ui_scale,
                },
                .{},
                2,
                view.floatingView(),
                view,
                struct {
                    fn layers(u: *ui_shell.UiShell, v: ui_shell.UiView) void {
                        ui_shell.screens.hud.build(u, v);
                    }
                }.layers,
            );
        }
        try testing.expectEqual(@as(usize, 0), ui.errorCount());

        const slot = toZrendRect(ui.playfieldBoxPhysical()) orelse return error.MissingPlayfieldSlot;
        const log_slot = ui.playfieldBox() orelse return error.MissingPlayfieldSlot;
        try testing.expectApproxEqAbs(log_slot.width * metrics.effective_ui_scale, slot.width, 0.5);
        try testing.expectApproxEqAbs(log_slot.height * metrics.effective_ui_scale, slot.height, 0.5);

        const target_res = c.render_scale.resolve(
            @intFromFloat(@max(1.0, @round(slot.width))),
            @intFromFloat(@max(1.0, @round(slot.height))),
        );
        // Verify custom StarfieldStyle, GravityLensStyle, and PostStyle overrides flow cleanly.
        var custom_style = style.tidal_arcs;
        custom_style.starfield.star_brightness = 0.5;
        custom_style.lens.strength = if (c.render_scale == .p50) 0.0 else 1.4;
        custom_style.lens.chromatic_strength = 0.16;
        custom_style.post.bloom_strength = 0.45;
        custom_style.post.scanline_strength = 0.0;

        try renderGameFrame(&pipe, &nb, .{
            .surface_width = c.surf_w,
            .surface_height = c.surf_h,
            .ui_scale = metrics.effective_ui_scale,
            .render_scale = c.render_scale,
            .playfield_box_physical = ui.playfieldBoxPhysical(),
            .snapshot = game.renderSnapshot(),
            .clay_commands = ui.renderCommands(),
            .fonts = &font_set,
            .vfx = &vfx_state,
            .style = &custom_style,
        });
        try testing.expectEqual([2]u32{ target_res.width, target_res.height }, pipe.targetSize(.scene_raw));
        try testing.expectEqual([2]u32{ target_res.width, target_res.height }, pipe.targetSize(.scene));
        const expected_bloom: [2]u32 = .{ @max(target_res.width / 2, 1), @max(target_res.height / 2, 1) };
        try testing.expectEqual(expected_bloom, pipe.targetSize(.bloom_a));
        try testing.expectEqual(expected_bloom, pipe.targetSize(.bloom_b));
        try testing.expectEqual(PIPELINE_PASS_COUNT, nb.stats.pass_count);
        try testing.expect(nb.stats.triangle_count > 500);
        try testing.expectEqual(@as(u32, 0), nb.stats.current_scissor_depth);
        try testing.expectEqual(@as(u32, 0), nb.unbalanced_scissor_passes);
        try testing.expectEqual(@as(u32, 0), nb.invalid_handle_uses);
    }
}

test "GamePipeline renders 1 to 4 wormhole pairs across approach, mid-transit, and post-exit without leaks" {
    const ui_shell = @import("../ui/shell.zig");
    const types = gravity_sniper.types;
    const allocator = testing.allocator;

    var nb = zrend.NullBackend.init(allocator);
    defer nb.deinit();

    var proc_atlas = try ProceduralAtlas.init(allocator);
    defer proc_atlas.deinit(allocator);

    const font_tex = try nb.createTexture(.{ .width = 64, .height = 64, .pixels = &.{} });
    defer nb.destroyTexture(font_tex);

    var font_set = try ui_fonts.FontSet.initMonospace(allocator, font_tex, 1.0);
    defer font_set.deinit(allocator, null);
    ui_fonts.setActiveFonts(&font_set);
    defer ui_fonts.setActiveFonts(null);

    var pipe = try initGamePipeline(zrend.NullBackend, allocator, &nb, &proc_atlas, 1280, 800, headlessShaders());
    defer pipe.deinit(&nb);

    var ui = try ui_shell.UiShell.init(allocator, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    var game = try gravity_sniper.Game.init(allocator, .{});
    defer game.deinit();

    var hole: types.HoleSpec = .{
        .hole_index = 1,
        .name = types.HoleName.fromSlice("Four Pair Aperture Test"),
        .par = 2,
        .tee_y = 360.0,
        .wormhole_count = 4,
        .target_count = 1,
    };
    // Pair 0 lies along the shot path; Pairs 1..3 exercise 2-, 3-, and 4-node orbital sigils.
    hole.wormholes[0] = .{
        .pair_id = 0,
        .radius = 24.0,
        .motion_a = .{ .static = .{ .x = 280.0, .y = 360.0 } },
        .motion_b = .{ .static = .{ .x = 760.0, .y = 220.0 } },
    };
    hole.wormholes[1] = .{
        .pair_id = 1,
        .radius = 22.0,
        .motion_a = .{ .static = .{ .x = 420.0, .y = 140.0 } },
        .motion_b = .{ .static = .{ .x = 960.0, .y = 560.0 } },
    };
    hole.wormholes[2] = .{
        .pair_id = 2,
        .radius = 22.0,
        .motion_a = .{ .static = .{ .x = 520.0, .y = 560.0 } },
        .motion_b = .{ .static = .{ .x = 980.0, .y = 140.0 } },
    };
    hole.wormholes[3] = .{
        .pair_id = 3,
        .radius = 22.0,
        .motion_a = .{ .static = .{ .x = 640.0, .y = 520.0 } },
        .motion_b = .{ .static = .{ .x = 640.0, .y = 140.0 } },
    };
    hole.targets[0] = .{
        .radius = 28.0,
        .motion = .{ .static = .{ .x = 1040.0, .y = 220.0 } },
    };

    try game.startPracticeSpec(hole);
    try game.setSniperPose(.{ .aim_angle = 0.0, .power = 0.6 });

    var vfx_state = VfxState.init();
    const kb = ui_shell.ActionKeyNames.defaults();
    vfx_state.update(game.renderSnapshot(), types.FIXED_DT);

    game.setInput(.{ .fire = true });

    var rendered_approach = false;
    var rendered_transit = false;
    var rendered_post_exit = false;
    var frame_idx: u32 = 1;

    for (0..180) |_| {
        _ = try game.stepTick();
        game.setInput(.{});
        const snap = game.renderSnapshot();
        vfx_state.update(snap, types.FIXED_DT);

        const is_approach = !rendered_approach and snap.projectile.inFlight() and snap.projectile.last_warp_exit == null and snap.projectile.pos.x > 210.0;
        const is_transit = !rendered_transit and snap.projectile.wormhole_transit != null and snap.projectile.wormhole_transit.?.progress >= 0.35;
        const is_post_exit = !rendered_post_exit and snap.projectile.inFlight() and snap.projectile.last_warp_exit != null;

        if (is_approach or is_transit or is_post_exit) {
            const view: ui_shell.UiView = .{
                .snapshot = snap,
                .bindings = &kb,
                .ui_time = vfx_state.elapsed_time,
                .hint_mode = .gameplay,
            };
            ui.beginFrame(.{ .width = 1280, .height = 800 }, .{}, frame_idx);
            ui_shell.screens.hud.build(&ui, view);
            ui.endFrame(view.floatingView());
            frame_idx += 1;

            const ctx: FrameCtx = .{
                .snapshot = snap,
                .playfield_slot = toZrendRect(ui.playfieldBoxPhysical()),
                .shake_offset = vfx_state.shakeOffset(),
                .display_time = vfx_state.elapsed_time,
                .clay_commands = ui.renderCommands(),
                .fonts = &font_set,
                .vfx = &vfx_state,
            };
            try pipe.renderFrame(&nb, 1280, 800, &ctx);
            try testing.expectEqual(PIPELINE_PASS_COUNT, nb.stats.pass_count);
            try testing.expect(nb.stats.triangle_count > 500);
            try testing.expectEqual(@as(u32, 0), nb.stats.current_scissor_depth);
            try testing.expectEqual(@as(u32, 0), nb.unbalanced_scissor_passes);
            try testing.expectEqual(@as(u32, 0), nb.invalid_handle_uses);

            if (is_approach) rendered_approach = true;
            if (is_transit) rendered_transit = true;
            if (is_post_exit) rendered_post_exit = true;
        }

        if (rendered_approach and rendered_transit and rendered_post_exit) break;
    }

    try testing.expect(rendered_approach);
    try testing.expect(rendered_transit);
    try testing.expect(rendered_post_exit);
}

test {
    std.testing.refAllDecls(@This());
}
