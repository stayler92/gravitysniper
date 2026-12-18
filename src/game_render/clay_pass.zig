//! Raylib-free Clay UI render pass translating `[]const clay.RenderCommand` into `zrend.OrderedBatch`.
//!
//! Preserves Clay's exact painter's order and scissor stack, renders text through pure-Zig
//! `zrend.FontAtlas` glyph quads, and supports custom animated/atlas sprites via `UiCustomPayload`.
const std = @import("std");
const clay = @import("clay");
const zrend = @import("zrend");
const ui_fonts = @import("../ui/fonts.zig");
const ui_shell = @import("../ui/shell.zig");
const ui_theme = @import("../ui/theme.zig");
const ui_perf = @import("../ui/perf.zig");
const ui_widgets = @import("../ui/widgets.zig");

pub const Color = zrend.Color;
pub const Rect = zrend.Rect;
pub const CornerRadius = zrend.CornerRadius;
pub const BorderWidth = zrend.BorderWidth;
pub const OrderedBatch = zrend.OrderedBatch;
pub const TextureHandle = zrend.TextureHandle;

pub fn toColor(c: clay.Color) Color {
    return .{
        .r = @intFromFloat(std.math.clamp(@round(c.r), 0.0, 255.0)),
        .g = @intFromFloat(std.math.clamp(@round(c.g), 0.0, 255.0)),
        .b = @intFromFloat(std.math.clamp(@round(c.b), 0.0, 255.0)),
        .a = @intFromFloat(std.math.clamp(@round(c.a), 0.0, 255.0)),
    };
}

pub fn toRect(bb: clay.BoundingBox) Rect {
    return .{
        .x = bb.x,
        .y = bb.y,
        .width = bb.width,
        .height = bb.height,
    };
}

fn toCornerRadius(cr: clay.CornerRadius) CornerRadius {
    return .{
        .top_left = cr.top_left,
        .top_right = cr.top_right,
        .bottom_left = cr.bottom_left,
        .bottom_right = cr.bottom_right,
    };
}

/// Emits every Clay render command in strict painter's order into `batch`, resolving
/// semantic `UiSpriteId` payloads against `Schema.clipDesc(...)`.
pub fn drawClayCommands(
    comptime Schema: type,
    commands: []const clay.RenderCommand,
    fonts: *const ui_fonts.FontSet,
    vfx_atlas: TextureHandle,
    batch: *OrderedBatch,
) !void {
    for (commands) |*cmd| {
        const rect = toRect(cmd.bounding_box);
        switch (cmd.payload()) {
            .none => {},
            .rectangle => |data| {
                const col = toColor(data.background_color);
                if (col.a == 0) continue;
                const cr = toCornerRadius(data.corner_radius);
                if (cr.isZero()) {
                    try batch.drawRect(rect, col);
                } else {
                    try batch.drawRoundedRect(rect, cr, col);
                }
            },
            .border => |data| {
                const col = toColor(data.color);
                if (col.a == 0) continue;
                const bw: BorderWidth = .{
                    .left = @floatFromInt(data.width.left),
                    .right = @floatFromInt(data.width.right),
                    .top = @floatFromInt(data.width.top),
                    .bottom = @floatFromInt(data.width.bottom),
                };
                try batch.drawRoundedBorder(rect, bw, toCornerRadius(data.corner_radius), col);
            },
            .text => |data| {
                const slice = data.slice();
                if (slice.len == 0) continue;
                const col = toColor(data.text_color);
                if (col.a == 0) continue;
                const atlas = fonts.pick(data.font_id, data.font_size);
                try batch.drawText(
                    atlas,
                    slice,
                    .{ .x = rect.x, .y = rect.y },
                    @floatFromInt(data.font_size),
                    @floatFromInt(data.letter_spacing),
                    col,
                );
            },
            .image => |data| {
                const raw = data.image_data orelse continue;
                const tex_ptr: *const TextureHandle = @ptrCast(@alignCast(raw));
                const tint = if (data.background_color.a > 0) toColor(data.background_color) else Color.white;
                try batch.drawSprite(rect, tex_ptr.*, .full, tint, 0.0, .{ 0.5, 0.5 });
            },
            .custom => |data| {
                const raw = data.custom_data orelse continue;
                const payload: *const ui_shell.UiCustomPayload = @ptrCast(@alignCast(raw));
                switch (payload.*) {
                    .sprite => |sp| {
                        switch (sp.id) {
                            .title_emblem => {
                                const uv = Schema.clipDesc(.ui_badge).sample(sp.anim_time);
                                try batch.drawSprite(rect, vfx_atlas, uv, sp.tint, sp.rotation_rad, .{ 0.5, 0.5 });
                            },
                        }
                    },
                    .perf_graph => |pg| {
                        try drawPerfGraph(batch, rect, toColor(data.background_color), toCornerRadius(data.corner_radius), pg.metrics, pg.ceiling_ms);
                    },
                    .perf_phase_bar => |pb| {
                        try drawPerfPhaseBar(batch, rect, toColor(data.background_color), toCornerRadius(data.corner_radius), pb.sim_ms, pb.vfx_ms, pb.ui_ms, pb.render_ms);
                    },
                    .slider => |sl| {
                        try drawSlider(batch, rect, sl.ratio, sl.default_ratio, toColor(sl.accent), sl.hovered, sl.dragging);
                    },
                }
            },
            .scissor_start => {
                try batch.pushScissor(rect);
            },
            .scissor_end => {
                batch.popScissor();
            },
        }
    }
}

fn drawPerfGraph(
    batch: *OrderedBatch,
    rect: Rect,
    bg_color: Color,
    corner_radius: CornerRadius,
    metrics: *const ui_perf.PerfMetrics,
    ceiling_ms: f32,
) !void {
    if (rect.width <= 2.0 or rect.height <= 2.0) return;

    if (bg_color.a > 0) {
        if (corner_radius.isZero()) {
            try batch.drawRect(rect, bg_color);
        } else {
            try batch.drawRoundedRect(rect, corner_radius, bg_color);
        }
    }

    const inner: Rect = .{
        .x = rect.x + 1.0,
        .y = rect.y + 1.0,
        .width = @max(1.0, rect.width - 2.0),
        .height = @max(1.0, rect.height - 2.0),
    };
    try batch.pushScissor(inner);
    defer batch.popScissor();

    const ceil = @max(ceiling_ms, 1.0);

    // Subtle horizontal grid lines (25%, 50%, 75%)
    const grid_col = Color.rgba(56, 84, 138, 70);
    inline for ([_]f32{ 0.25, 0.5, 0.75 }) |frac| {
        const gy = inner.y + inner.height * frac;
        try batch.drawLine(.{ .x = inner.x, .y = gy }, .{ .x = inner.x + inner.width, .y = gy }, 1.0, grid_col);
    }

    // 60 FPS (16.67 ms) reference line when it falls visibly inside the chart range.
    if (ceil > 17.5) {
        const y60 = inner.y + inner.height * (1.0 - (16.667 / ceil));
        try batch.drawLine(
            .{ .x = inner.x, .y = y60 },
            .{ .x = inner.x + inner.width, .y = y60 },
            1.0,
            Color.rgba(86, 246, 164, 110),
        );
    }

    const count = metrics.count;
    if (count == 0) return;

    const capacity_f: f32 = @floatFromInt(ui_perf.HISTORY_LEN);
    const step_x = inner.width / capacity_f;
    const bar_w = @max(1.0, step_x - 0.5);
    const start_slot = ui_perf.HISTORY_LEN - count;

    var prev_x: f32 = 0.0;
    var prev_y: f32 = 0.0;

    for (0..count) |i| {
        const sample = metrics.sampleAt(i);
        const slot_f: f32 = @floatFromInt(start_slot + i);
        const bx = inner.x + slot_f * step_x;

        const norm_frame = std.math.clamp(sample.frame_ms / ceil, 0.0, 1.0);
        const bar_h = @max(1.0, norm_frame * inner.height);
        const top_y = inner.y + inner.height - bar_h;

        // Color-code frame bar by shared budget tier.
        const base_col: Color = switch (ui_perf.frameBudgetTier(sample.frame_ms)) {
            .good => toColor(ui_theme.colors.accent_cyan),
            .warn => toColor(ui_theme.colors.accent_gold),
            .slow => toColor(ui_theme.colors.accent_coral),
        };

        const fill_col: Color = .{ .r = base_col.r, .g = base_col.g, .b = base_col.b, .a = 64 };
        try batch.drawRect(.{ .x = bx, .y = top_y, .width = bar_w, .height = bar_h }, fill_col);

        // Overlay active CPU work height at the bottom so CPU time vs VSync wait is visible.
        const cpu_ms = sample.cpuTotalMs();
        if (cpu_ms > 0.01) {
            const norm_cpu = std.math.clamp(cpu_ms / ceil, 0.0, 1.0);
            const cpu_h = @max(1.0, norm_cpu * inner.height);
            try batch.drawRect(
                .{ .x = bx, .y = inner.y + inner.height - cpu_h, .width = bar_w, .height = cpu_h },
                Color.rgba(92, 222, 255, 130),
            );
        }

        const cx = bx + bar_w * 0.5;
        if (i > 0) {
            try batch.drawLine(.{ .x = prev_x, .y = prev_y }, .{ .x = cx, .y = top_y }, 1.5, base_col);
        }
        prev_x = cx;
        prev_y = top_y;
    }
}

fn drawPerfPhaseBar(
    batch: *OrderedBatch,
    rect: Rect,
    bg_color: Color,
    corner_radius: CornerRadius,
    sim_ms: f32,
    vfx_ms: f32,
    ui_ms: f32,
    render_ms: f32,
) !void {
    if (rect.width <= 1.0 or rect.height <= 1.0) return;

    if (bg_color.a > 0) {
        if (corner_radius.isZero()) {
            try batch.drawRect(rect, bg_color);
        } else {
            try batch.drawRoundedRect(rect, corner_radius, bg_color);
        }
    }

    const total = sim_ms + vfx_ms + ui_ms + render_ms;
    if (total <= 0.0001) return;

    try batch.pushScissor(rect);
    defer batch.popScissor();

    const segments = [_]struct { ms: f32, col: Color }{
        .{ .ms = sim_ms, .col = toColor(ui_theme.colors.perf_sim) },
        .{ .ms = vfx_ms, .col = toColor(ui_theme.colors.perf_vfx) },
        .{ .ms = ui_ms, .col = toColor(ui_theme.colors.perf_ui) },
        .{ .ms = render_ms, .col = toColor(ui_theme.colors.perf_render) },
    };

    var cursor_x = rect.x;
    const right_edge = rect.x + rect.width;
    for (segments, 0..) |seg, idx| {
        if (seg.ms <= 0.0001) continue;
        const w = if (idx == segments.len - 1)
            @max(0.0, right_edge - cursor_x)
        else
            @min(right_edge - cursor_x, rect.width * (seg.ms / total));
        if (w > 0.0) {
            try batch.drawRect(.{ .x = cursor_x, .y = rect.y, .width = w, .height = rect.height }, seg.col);
            cursor_x += w;
        }
    }
}

fn drawSlider(
    batch: *OrderedBatch,
    rect: Rect,
    ratio: f32,
    default_ratio: f32,
    accent: Color,
    hovered: bool,
    dragging: bool,
) !void {
    if (rect.width <= ui_widgets.SLIDER_MIN_WIDTH or rect.height <= 4.0) return;

    const pad_x = ui_widgets.SLIDER_PAD_X;
    const track_x = rect.x + pad_x;
    const track_w = @max(1.0, rect.width - pad_x * 2.0);
    const track_h: f32 = 6.0;
    const cy = rect.y + rect.height * 0.5;
    const track_y = cy - track_h * 0.5;
    const track_rect: Rect = .{ .x = track_x, .y = track_y, .width = track_w, .height = track_h };
    const track_r = CornerRadius.uniform(3.0);

    // Base track + subtle border
    try batch.drawRoundedRect(track_rect, track_r, toColor(ui_theme.colors.perf_graph_bg));
    try batch.drawRoundedBorder(
        track_rect,
        BorderWidth.uniform(1.0),
        track_r,
        if (dragging or hovered) toColor(ui_theme.colors.border_accent) else toColor(ui_theme.colors.border_subtle),
    );

    // Default value tick mark
    const def_t = std.math.clamp(default_ratio, 0.0, 1.0);
    const def_x = track_x + track_w * def_t;
    try batch.drawLine(
        .{ .x = def_x, .y = track_y - 3.0 },
        .{ .x = def_x, .y = track_y + track_h + 3.0 },
        1.25,
        Color.rgba(148, 168, 204, 120),
    );

    // Active filled portion
    const t = std.math.clamp(ratio, 0.0, 1.0);
    const knob_x = track_x + track_w * t;
    const fill_w = knob_x - track_x;
    if (fill_w > 1.0) {
        const fill_col: Color = .{
            .r = accent.r,
            .g = accent.g,
            .b = accent.b,
            .a = if (dragging) 255 else if (hovered) 235 else 210,
        };
        try batch.drawRoundedRect(
            .{ .x = track_x, .y = track_y, .width = fill_w, .height = track_h },
            track_r,
            fill_col,
        );
    }

    // Hover/drag halo around thumb
    if (dragging or hovered) {
        const halo_r: f32 = if (dragging) 10.5 else 9.0;
        const halo_a: u8 = if (dragging) 85 else 50;
        try batch.drawCircle(
            .{ .x = knob_x, .y = cy },
            halo_r,
            .{ .r = accent.r, .g = accent.g, .b = accent.b, .a = halo_a },
            20,
        );
    }

    // Crisp circular thumb knob
    const knob_r: f32 = if (dragging) 6.5 else 6.0;
    try batch.drawCircle(.{ .x = knob_x, .y = cy }, knob_r, toColor(ui_theme.colors.text_primary), 20);
    try batch.drawRing(.{ .x = knob_x, .y = cy }, knob_r - 1.5, knob_r + 0.5, 0.0, std.math.tau, 20, accent);
}

/// Comptime-typed Clay UI render pass parameterized by `FrameCtx` and `Schema`.
pub fn ClayUiPass(comptime FrameCtx: type, comptime Schema: type) type {
    return struct {
        pub fn run(
            ctx: *const FrameCtx,
            _: zrend.WriteTarget(.swapchain, .{ .load = .load }),
            atlas: zrend.UseAtlas(.vfx),
            batch: *OrderedBatch,
        ) !void {
            try drawClayCommands(Schema, ctx.clay_commands, ctx.fonts, atlas.handle, batch);
        }
    };
}

const testing = std.testing;

test "ClayUiPass renders title screen cards, borders, FontAtlas text, and custom sprite in OrderedBatch" {
    const gravity_sniper = @import("gravity_sniper");

    const allocator = testing.allocator;
    var nb = zrend.NullBackend.init(allocator);
    defer nb.deinit();

    const font_tex = try nb.createTexture(.{ .width = 64, .height = 64, .pixels = &.{} });
    defer nb.destroyTexture(font_tex);
    const vfx_tex = try nb.createTexture(.{ .width = 128, .height = 128, .pixels = &.{} });
    defer nb.destroyTexture(vfx_tex);

    var font_set = try ui_fonts.FontSet.initMonospace(allocator, font_tex);
    defer font_set.deinit(allocator, null);
    ui_fonts.setActiveFonts(&font_set);
    defer ui_fonts.setActiveFonts(null);

    var ui = try ui_shell.UiShell.init(allocator, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    const kb = ui_shell.ActionKeyNames.defaults();
    const snap: gravity_sniper.RenderSnapshot = .{
        .phase = .title,
        .difficulty = .cadet,
    };
    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{}, .{
        .snapshot = &snap,
        .bindings = &kb,
        .ui_time = 0.5,
    });

    // Confirm the title screen emitted a semantic `.title_emblem` sprite payload!
    try testing.expect(ui.custom_used >= 1);
    switch (ui.custom_scratch[0]) {
        .sprite => |sp| {
            try testing.expectEqual(ui_shell.UiSpriteId.title_emblem, sp.id);
            try testing.expectApproxEqAbs(@as(f32, 0.5), sp.anim_time, 1e-6);
        },
        else => return error.UnexpectedPayload,
    }

    const GameRenderSchema = @import("root.zig").GameRenderSchema;
    var batch = try OrderedBatch.init(allocator, .{});
    defer batch.deinit();

    nb.beginFrame(1280, 800);
    nb.beginPass(null, Color.black);
    batch.reset(nb.whiteTexture());
    try drawClayCommands(GameRenderSchema, ui.renderCommands(), &font_set, vfx_tex, &batch);
    batch.flush(&nb);
    nb.endPass();
    nb.endFrame();

    try testing.expect(nb.stats.batch_count > 0);
    try testing.expect(nb.stats.triangle_count > 100);
    try testing.expectEqual(@as(u32, 0), nb.unbalanced_scissor_passes);
    try testing.expectEqual(@as(u32, 0), nb.invalid_handle_uses);
}

test "ClayUiPass renders floating performance window graph and CPU phase bar with balanced scissors" {
    const gravity_sniper = @import("gravity_sniper");

    const allocator = testing.allocator;
    var nb = zrend.NullBackend.init(allocator);
    defer nb.deinit();

    const font_tex = try nb.createTexture(.{ .width = 64, .height = 64, .pixels = &.{} });
    defer nb.destroyTexture(font_tex);
    const vfx_tex = try nb.createTexture(.{ .width = 128, .height = 128, .pixels = &.{} });
    defer nb.destroyTexture(vfx_tex);

    var font_set = try ui_fonts.FontSet.initMonospace(allocator, font_tex);
    defer font_set.deinit(allocator, null);
    ui_fonts.setActiveFonts(&font_set);
    defer ui_fonts.setActiveFonts(null);

    var ui = try ui_shell.UiShell.init(allocator, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    var pm = ui_perf.PerfMetrics.init();
    for (0..90) |i| {
        pm.record(.{
            .frame_ms = if (i == 45) 36.0 else 8.0 + @as(f32, @floatFromInt(i % 10)) * 0.6,
            .sim_ms = 0.4,
            .vfx_ms = 0.2,
            .ui_ms = 0.35,
            .render_ms = 1.1,
        });
    }

    const kb = ui_shell.ActionKeyNames.defaults();
    const snap: gravity_sniper.RenderSnapshot = .{
        .phase = .playing,
        .difficulty = .cadet,
    };
    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{}, .{
        .snapshot = &snap,
        .bindings = &kb,
        .fps = 120,
        .perf_metrics = &pm,
    });

    // Perf window emits 2 custom payloads: live frame-time graph + stacked CPU phase bar.
    try testing.expectEqual(@as(usize, 2), ui.custom_used);

    const GameRenderSchema = @import("root.zig").GameRenderSchema;
    var batch = try OrderedBatch.init(allocator, .{});
    defer batch.deinit();

    nb.beginFrame(1280, 800);
    nb.beginPass(null, Color.black);
    batch.reset(nb.whiteTexture());
    try drawClayCommands(GameRenderSchema, ui.renderCommands(), &font_set, vfx_tex, &batch);
    batch.flush(&nb);
    nb.endPass();
    nb.endFrame();

    try testing.expect(nb.stats.batch_count > 0);
    try testing.expect(nb.stats.triangle_count > 400);
    try testing.expectEqual(@as(u32, 0), nb.stats.current_scissor_depth);
    try testing.expectEqual(@as(u32, 0), nb.unbalanced_scissor_passes);
    try testing.expectEqual(@as(u32, 0), nb.invalid_handle_uses);
}

test "ClayUiPass renders floating gravity settings window sliders cleanly" {
    const gravity_sniper = @import("gravity_sniper");

    const allocator = testing.allocator;
    var nb = zrend.NullBackend.init(allocator);
    defer nb.deinit();

    const font_tex = try nb.createTexture(.{ .width = 64, .height = 64, .pixels = &.{} });
    defer nb.destroyTexture(font_tex);
    const vfx_tex = try nb.createTexture(.{ .width = 128, .height = 128, .pixels = &.{} });
    defer nb.destroyTexture(vfx_tex);

    var font_set = try ui_fonts.FontSet.initMonospace(allocator, font_tex);
    defer font_set.deinit(allocator, null);
    ui_fonts.setActiveFonts(&font_set);
    defer ui_fonts.setActiveFonts(null);

    var ui = try ui_shell.UiShell.init(allocator, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    const kb = ui_shell.ActionKeyNames.defaults();
    const snap: gravity_sniper.RenderSnapshot = .{
        .phase = .playing,
        .difficulty = .cadet,
    };
    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{}, .{
        .snapshot = &snap,
        .bindings = &kb,
        .show_gravity_window = true,
    });

    // Gravity pop-out emits 5 custom `.slider` payloads.
    try testing.expectEqual(@as(usize, 5), ui.custom_used);

    const GameRenderSchema = @import("root.zig").GameRenderSchema;
    var batch = try OrderedBatch.init(allocator, .{});
    defer batch.deinit();

    nb.beginFrame(1280, 800);
    nb.beginPass(null, Color.black);
    batch.reset(nb.whiteTexture());
    try drawClayCommands(GameRenderSchema, ui.renderCommands(), &font_set, vfx_tex, &batch);
    batch.flush(&nb);
    nb.endPass();
    nb.endFrame();

    try testing.expect(nb.stats.batch_count > 0);
    try testing.expect(nb.stats.triangle_count > 300);
    try testing.expectEqual(@as(u32, 0), nb.stats.current_scissor_depth);
    try testing.expectEqual(@as(u32, 0), nb.unbalanced_scissor_passes);
    try testing.expectEqual(@as(u32, 0), nb.invalid_handle_uses);
}
