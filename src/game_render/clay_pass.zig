//! Raylib-free Clay UI render pass translating `[]const clay.RenderCommand` into `zrend.OrderedBatch`.
//!
//! Preserves Clay's exact painter's order and scissor stack, renders text through pure-Zig
//! `zrend.FontAtlas` glyph quads, and supports custom animated/atlas sprites via `UiCustomPayload`.
const std = @import("std");
const clay = @import("clay");
const zrend = @import("zrend");
const ui_contract = @import("../ui/contract.zig");
const ui_fonts = @import("../ui/fonts.zig");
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

pub fn toRectScaled(bb: clay.BoundingBox, scale: f32) Rect {
    return .{
        .x = bb.x * scale,
        .y = bb.y * scale,
        .width = bb.width * scale,
        .height = bb.height * scale,
    };
}

fn toCornerRadiusScaled(cr: clay.CornerRadius, scale: f32) CornerRadius {
    return .{
        .top_left = cr.top_left * scale,
        .top_right = cr.top_right * scale,
        .bottom_left = cr.bottom_left * scale,
        .bottom_right = cr.bottom_right * scale,
    };
}

fn drawMaybeRoundedRect(batch: *OrderedBatch, rect: Rect, corner_radius: CornerRadius, col: Color) !void {
    if (col.a == 0) return;
    if (corner_radius.isZero()) {
        try batch.drawRect(rect, col);
    } else {
        try batch.drawRoundedRect(rect, corner_radius, col);
    }
}

/// Emits every Clay render command in strict painter's order into `batch`, scaling all
/// logical Clay coordinates, radii, borders, scissors, typography, and custom widgets
/// uniformly by `ui_scale` into physical render-surface pixels.
pub fn drawClayCommands(
    comptime Schema: type,
    commands: []const clay.RenderCommand,
    fonts: *const ui_fonts.FontSet,
    vfx_atlas: TextureHandle,
    ui_scale: f32,
    batch: *OrderedBatch,
) !void {
    const s: f32 = if (std.math.isFinite(ui_scale) and ui_scale > 1e-3) ui_scale else 1.0;

    for (commands) |*cmd| {
        const rect = toRectScaled(cmd.bounding_box, s);
        switch (cmd.payload()) {
            .none => {},
            .rectangle => |data| {
                try drawMaybeRoundedRect(batch, rect, toCornerRadiusScaled(data.corner_radius, s), toColor(data.background_color));
            },
            .border => |data| {
                const col = toColor(data.color);
                if (col.a == 0) continue;
                const bw: BorderWidth = .{
                    .left = @as(f32, @floatFromInt(data.width.left)) * s,
                    .right = @as(f32, @floatFromInt(data.width.right)) * s,
                    .top = @as(f32, @floatFromInt(data.width.top)) * s,
                    .bottom = @as(f32, @floatFromInt(data.width.bottom)) * s,
                };
                try batch.drawRoundedBorder(rect, bw, toCornerRadiusScaled(data.corner_radius, s), col);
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
                    @as(f32, @floatFromInt(data.font_size)) * s,
                    @as(f32, @floatFromInt(data.letter_spacing)) * s,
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
                const payload: *const ui_contract.UiCustomPayload = @ptrCast(@alignCast(raw));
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
                        try drawPerfGraph(batch, rect, toColor(data.background_color), toCornerRadiusScaled(data.corner_radius, s), pg.metrics, pg.ceiling_ms, s);
                    },
                    .perf_phase_bar => |pb| {
                        try drawPerfPhaseBar(batch, rect, toColor(data.background_color), toCornerRadiusScaled(data.corner_radius, s), pb.sim_ms, pb.vfx_ms, pb.ui_ms, pb.render_ms, s);
                    },
                    .slider => |sl| {
                        try drawSlider(batch, rect, sl.ratio, sl.default_ratio, toColor(sl.accent), sl.hovered, sl.dragging, sl.enabled, s);
                    },
                    .icon => |ic| {
                        try drawIcon(batch, rect, ic.id, toColor(ic.tint));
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
    ui_scale: f32,
) !void {
    const pad = 1.0 * ui_scale;
    if (rect.width <= pad * 2.0 or rect.height <= pad * 2.0) return;

    try drawMaybeRoundedRect(batch, rect, corner_radius, bg_color);

    const inner: Rect = .{
        .x = rect.x + pad,
        .y = rect.y + pad,
        .width = @max(1.0, rect.width - pad * 2.0),
        .height = @max(1.0, rect.height - pad * 2.0),
    };
    try batch.pushScissor(inner);
    defer batch.popScissor();

    const ceil = @max(ceiling_ms, 1.0);
    const thin_line = @max(@as(f32, 1.0), 1.0 * ui_scale);
    const curve_line = @max(@as(f32, 1.5), 1.5 * ui_scale);

    // Subtle Tron oscilloscope grid lines (horizontal 25%/50%/75% + vertical quarter divisions)
    const grid_col = toColor(ui_theme.colors.border_accent).mulAlpha(0.24);
    inline for ([_]f32{ 0.25, 0.5, 0.75 }) |frac| {
        const gy = inner.y + inner.height * frac;
        try batch.drawLine(.{ .x = inner.x, .y = gy }, .{ .x = inner.x + inner.width, .y = gy }, thin_line, grid_col);
        const gx = inner.x + inner.width * frac;
        try batch.drawLine(.{ .x = gx, .y = inner.y }, .{ .x = gx, .y = inner.y + inner.height }, thin_line, grid_col.mulAlpha(0.65));
    }

    // 60 FPS (16.67 ms) reference line in neon emerald when inside chart range.
    if (ceil > 17.5) {
        const y60 = inner.y + inner.height * (1.0 - (16.667 / ceil));
        try batch.drawLine(
            .{ .x = inner.x, .y = y60 },
            .{ .x = inner.x + inner.width, .y = y60 },
            thin_line,
            toColor(ui_theme.colors.accent_green).mulAlpha(0.51),
        );
    }

    const count = metrics.count;
    if (count == 0) return;

    const capacity_f: f32 = @floatFromInt(ui_perf.HISTORY_LEN);
    const step_x = inner.width / capacity_f;
    const bar_w = @max(1.0, step_x - 0.5 * ui_scale);
    const start_slot = ui_perf.HISTORY_LEN - count;

    var prev_x: f32 = 0.0;
    var prev_y: f32 = 0.0;
    var last_col: Color = toColor(ui_theme.colors.accent_cyan);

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
        last_col = base_col;

        const fill_col: Color = .{ .r = base_col.r, .g = base_col.g, .b = base_col.b, .a = 48 };
        try batch.drawRect(.{ .x = bx, .y = top_y, .width = bar_w, .height = bar_h }, fill_col);

        // Overlay active CPU work height at the bottom so CPU time vs VSync wait is visible.
        const cpu_ms = sample.cpuTotalMs();
        if (cpu_ms > 0.01) {
            const norm_cpu = std.math.clamp(cpu_ms / ceil, 0.0, 1.0);
            const cpu_h = @max(1.0, norm_cpu * inner.height);
            try batch.drawRect(
                .{ .x = bx, .y = inner.y + inner.height - cpu_h, .width = bar_w, .height = cpu_h },
                toColor(ui_theme.colors.accent_cyan).mulAlpha(0.54),
            );
        }

        const cx = bx + bar_w * 0.5;
        if (i > 0) {
            try batch.drawLine(.{ .x = prev_x, .y = prev_y }, .{ .x = cx, .y = top_y }, curve_line, base_col);
        }
        prev_x = cx;
        prev_y = top_y;
    }

    // Crisp glowing telemetry head diamond on the latest oscilloscope sample.
    try batch.drawCircle(.{ .x = prev_x, .y = prev_y }, 2.6 * ui_scale, last_col, 4);
    try batch.drawCircle(.{ .x = prev_x, .y = prev_y }, 1.3 * ui_scale, toColor(ui_theme.colors.text_primary), 4);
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
    ui_scale: f32,
) !void {
    if (rect.width <= 1.0 or rect.height <= 1.0) return;

    try drawMaybeRoundedRect(batch, rect, corner_radius, bg_color);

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

    const div_w = @max(@as(f32, 1.0), 1.0 * ui_scale);
    var cursor_x = rect.x;
    const right_edge = rect.x + rect.width;
    var emitted: usize = 0;
    for (segments, 0..) |seg, idx| {
        if (seg.ms <= 0.0001) continue;
        const w = if (idx == segments.len - 1)
            @max(0.0, right_edge - cursor_x)
        else
            @min(right_edge - cursor_x, rect.width * (seg.ms / total));
        if (w > 0.0) {
            if (emitted > 0) {
                try batch.drawRect(.{ .x = cursor_x, .y = rect.y, .width = div_w, .height = rect.height }, bg_color);
            }
            const seg_x = if (emitted > 0) cursor_x + div_w else cursor_x;
            const seg_w = @max(0.0, w - (if (emitted > 0) div_w else 0.0));
            if (seg_w > 0.0) {
                try batch.drawRect(.{ .x = seg_x, .y = rect.y, .width = seg_w, .height = rect.height }, seg.col);
            }
            cursor_x += w;
            emitted += 1;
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
    enabled: bool,
    ui_scale: f32,
) !void {
    const s = ui_scale;
    if (rect.width <= ui_widgets.SLIDER_MIN_WIDTH * s or rect.height <= 4.0 * s) return;

    const pad_x = ui_widgets.SLIDER_PAD_X * s;
    const track_x = rect.x + pad_x;
    const track_w = @max(1.0, rect.width - pad_x * 2.0);
    const track_h: f32 = 6.0 * s;
    const cy = rect.y + rect.height * 0.5;
    const track_y = cy - track_h * 0.5;
    const track_rect: Rect = .{ .x = track_x, .y = track_y, .width = track_w, .height = track_h };

    // Sharp recessed ENCOM calibration rail + crisp neon border
    try batch.drawRect(track_rect, toColor(ui_theme.colors.perf_graph_bg));
    try batch.drawRectOutline(
        track_rect,
        @max(@as(f32, 1.0), 1.0 * s),
        if (dragging or hovered) toColor(ui_theme.colors.border_accent) else toColor(ui_theme.colors.border_subtle),
    );

    // Subtle quarter calibration graduation ticks along the rail
    const grad_col = toColor(ui_theme.colors.border_accent).mulAlpha(0.32);
    inline for ([_]f32{ 0.25, 0.5, 0.75 }) |g_t| {
        const gx = track_x + track_w * g_t;
        try batch.drawLine(.{ .x = gx, .y = track_y - 2.0 * s }, .{ .x = gx, .y = track_y }, 1.0 * s, grad_col);
        try batch.drawLine(.{ .x = gx, .y = track_y + track_h }, .{ .x = gx, .y = track_y + track_h + 2.0 * s }, 1.0 * s, grad_col);
    }

    // Default value reticle tick mark
    const def_t = std.math.clamp(default_ratio, 0.0, 1.0);
    const def_x = track_x + track_w * def_t;
    try batch.drawLine(
        .{ .x = def_x, .y = track_y - 3.5 * s },
        .{ .x = def_x, .y = track_y + track_h + 3.5 * s },
        1.4 * s,
        toColor(ui_theme.colors.text_primary).mulAlpha(0.53),
    );

    // Active neon calibration bar fill + razor top highlight
    const t = std.math.clamp(ratio, 0.0, 1.0);
    const knob_x = track_x + track_w * t;
    const fill_w = knob_x - track_x;
    if (fill_w > 1.0) {
        const fill_col: Color = .{
            .r = accent.r,
            .g = accent.g,
            .b = accent.b,
            .a = if (dragging) 255 else if (hovered) 240 else 215,
        };
        try batch.drawRect(.{ .x = track_x, .y = track_y, .width = fill_w, .height = track_h }, fill_col);
        if (enabled) try batch.drawRect(
            .{ .x = track_x, .y = track_y, .width = fill_w, .height = @max(@as(f32, 1.0), 1.5 * s) },
            toColor(ui_theme.colors.text_primary).mulAlpha(if (dragging) 0.75 else 0.51),
        );
    }

    // Hover/drag geometric diamond aura around calibration cursor
    if (dragging or hovered) {
        const halo_r: f32 = (if (dragging) @as(f32, 11.0) else @as(f32, 9.5)) * s;
        const halo_a: u8 = if (dragging) 95 else 55;
        try batch.drawCircle(
            .{ .x = knob_x, .y = cy },
            halo_r,
            .{ .r = accent.r, .g = accent.g, .b = accent.b, .a = halo_a },
            4,
        );
    }

    // Precision geometric diamond calibration cursor (obsidian core + glowing neon frame + white core pip)
    const knob_r: f32 = (if (dragging) @as(f32, 7.2) else @as(f32, 6.4)) * s;
    try batch.drawCircle(.{ .x = knob_x, .y = cy }, knob_r, accent, 4);
    try batch.drawCircle(.{ .x = knob_x, .y = cy }, knob_r * 0.62, toColor(ui_theme.colors.perf_graph_bg), 4);
    if (enabled) try batch.drawCircle(.{ .x = knob_x, .y = cy }, knob_r * 0.34, toColor(ui_theme.colors.text_primary), 4);
}

/// Icons are authored on a square grid this many units wide.
const ICON_GRID: f32 = 16.0;

/// Draws icon geometry given in grid units. Straight edges snap to whole physical pixels.
const IconPen = struct {
    batch: *OrderedBatch,
    x: f32,
    y: f32,
    unit: f32,
    stroke: f32,
    color: Color,

    fn init(batch: *OrderedBatch, rect: Rect, color: Color) IconPen {
        const size = @min(rect.width, rect.height);
        const unit = size / ICON_GRID;
        return .{
            .batch = batch,
            .x = @round(rect.x + (rect.width - size) * 0.5),
            .y = @round(rect.y + (rect.height - size) * 0.5),
            .unit = unit,
            .stroke = @max(1.0, @round(1.25 * unit)),
            .color = color,
        };
    }

    fn point(self: IconPen, x: f32, y: f32) zrend.ScreenPos {
        return .{ .x = self.x + x * self.unit, .y = self.y + y * self.unit };
    }

    fn box(self: IconPen, x0: f32, y0: f32, x1: f32, y1: f32) Rect {
        const left = @round(x0 * self.unit);
        const top = @round(y0 * self.unit);
        return .{
            .x = self.x + left,
            .y = self.y + top,
            .width = @max(1.0, @round(x1 * self.unit) - left),
            .height = @max(1.0, @round(y1 * self.unit) - top),
        };
    }

    fn fill(self: IconPen, x0: f32, y0: f32, x1: f32, y1: f32) !void {
        try self.batch.drawRect(self.box(x0, y0, x1, y1), self.color);
    }

    fn frame(self: IconPen, x0: f32, y0: f32, x1: f32, y1: f32) !void {
        try self.batch.drawRectOutline(self.box(x0, y0, x1, y1), self.stroke, self.color);
    }

    fn hline(self: IconPen, x0: f32, x1: f32, y: f32) !void {
        var r = self.box(x0, y, x1, y);
        r.height = self.stroke;
        try self.batch.drawRect(r, self.color);
    }

    fn vline(self: IconPen, x: f32, y0: f32, y1: f32) !void {
        var r = self.box(x, y0, x, y1);
        r.width = self.stroke;
        try self.batch.drawRect(r, self.color);
    }

    fn line(self: IconPen, x0: f32, y0: f32, x1: f32, y1: f32) !void {
        try self.batch.drawLine(self.point(x0, y0), self.point(x1, y1), self.stroke, self.color);
    }

    fn triangle(self: IconPen, a: [2]f32, b: [2]f32, c: [2]f32) !void {
        try self.batch.drawTriangle(self.point(a[0], a[1]), self.point(b[0], b[1]), self.point(c[0], c[1]), self.color);
    }

    fn arc(self: IconPen, cx: f32, cy: f32, inner: f32, outer: f32, start: f32, end: f32) !void {
        try self.batch.drawRing(self.point(cx, cy), inner * self.unit, outer * self.unit, start, end, 0, self.color);
    }
};

/// Draws a semantic icon centered in `rect`, under the current scissor.
fn drawIcon(batch: *OrderedBatch, rect: Rect, id: ui_contract.UiIconId, tint: Color) !void {
    if (tint.a == 0 or rect.width < 1.0 or rect.height < 1.0) return;
    const pen = IconPen.init(batch, rect, tint);
    switch (id) {
        .play => try pen.triangle(.{ 4, 2.5 }, .{ 4, 13.5 }, .{ 13.5, 8 }),
        .pause => {
            try pen.fill(4, 3, 7, 13);
            try pen.fill(9, 3, 12, 13);
        },
        .reset_time => {
            try pen.fill(3, 3, 5, 13);
            try pen.triangle(.{ 13, 3 }, .{ 13, 13 }, .{ 5.5, 8 });
        },
        .chevron_right => {
            try pen.line(6, 3.5, 10.5, 8);
            try pen.line(10.5, 8, 6, 12.5);
        },
        .chevron_down => {
            try pen.line(3.5, 6, 8, 10.5);
            try pen.line(8, 10.5, 12.5, 6);
        },
        .explorer => {
            try pen.frame(5, 1, 14, 11);
            try pen.vline(2, 4, 15);
            try pen.hline(2, 11, 14);
        },
        .build => {
            try pen.fill(2, 2, 7, 7);
            try pen.fill(2, 9, 7, 14);
            try pen.fill(9, 9, 14, 14);
            try pen.fill(11, 2, 12, 7);
            try pen.fill(9, 4, 14, 5);
        },
        .sidebar_left => {
            try pen.frame(1, 2, 15, 14);
            try pen.fill(1, 2, 6, 14);
        },
        .sidebar_right => {
            try pen.frame(1, 2, 15, 14);
            try pen.fill(10, 2, 15, 14);
        },
        .grid => {
            try pen.frame(1, 1, 15, 15);
            for ([_]f32{ 5, 10 }) |at| {
                try pen.vline(at, 1, 15);
                try pen.hline(1, 15, at);
            }
        },
        .snap => {
            for ([_]f32{ 2, 11 }) |x| {
                try pen.fill(x, 1, x + 3, 3.5);
                try pen.fill(x, 4.5, x + 3, 9);
            }
            try pen.arc(8, 9, 3, 6, 0.0, std.math.pi);
        },
        .fit => {
            for ([_]f32{ 1, 14 }) |edge| {
                const inner: f32 = if (edge < 8) 1 else 11;
                try pen.hline(1, 5, edge);
                try pen.hline(11, 15, edge);
                try pen.vline(1, inner, inner + 4);
                try pen.vline(14, inner, inner + 4);
            }
            try pen.fill(6, 6, 10, 10);
        },
        .file => {
            try pen.vline(3, 1, 15);
            try pen.hline(3, 10, 1);
            try pen.hline(3, 13, 14);
            try pen.vline(12, 4, 15);
            try pen.vline(9, 1, 5);
            try pen.hline(9, 13, 4);
            try pen.line(9.5, 1.5, 12.5, 4.5);
        },
        .folder => {
            try pen.fill(1, 2, 7, 5);
            try pen.frame(1, 4, 15, 14);
        },
        .folder_open => {
            try pen.fill(1, 2, 7, 5);
            try pen.vline(1, 4, 14);
            try pen.hline(1, 12, 4);
            try pen.hline(4, 15, 7);
            try pen.hline(1, 12, 13);
            try pen.line(1.5, 13.5, 4.5, 7.5);
            try pen.line(12, 13.5, 14.5, 7.5);
        },
        .folder_plus => {
            try pen.fill(1, 2, 7, 5);
            try pen.frame(1, 4, 15, 14);
            try pen.fill(7.2, 6.2, 8.8, 12.2);
            try pen.fill(5.0, 8.4, 11.0, 10.0);
        },
        .plus => {
            try pen.fill(7, 2, 9, 14);
            try pen.fill(2, 7, 14, 9);
        },
        .refresh => {
            const tip = std.math.pi * 1.6;
            try pen.arc(8, 8, 4.5, 6, 0.0, tip);
            try pen.triangle(.{ 9, 0.5 }, .{ 9, 5.8 }, .{ 13, 3.4 });
        },
        .collapse_all => {
            try pen.frame(4, 1, 15, 12);
            try pen.vline(1, 4, 15);
            try pen.hline(1, 12, 14);
            try pen.hline(7, 12, 6);
        },
    }
}

/// Comptime-typed Clay UI render pass parameterized by `FrameCtx` and `Schema`.
pub fn ClayUiPass(comptime FrameCtx: type, comptime Schema: type) type {
    return struct {
        pub const pass_name = "ClayUi";
        pub fn run(
            ctx: *const FrameCtx,
            _: zrend.WriteTarget(.swapchain, .{ .load = .load }),
            atlas: zrend.UseAtlas(.vfx),
            batch: *OrderedBatch,
        ) !void {
            try drawClayCommands(Schema, ctx.clay_commands, ctx.fonts, atlas.handle, ctx.ui_scale, batch);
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

    var font_set = try ui_fonts.FontSet.initMonospace(allocator, font_tex, 1.0);
    defer font_set.deinit(allocator, null);
    ui_fonts.setActiveFonts(&font_set);
    defer ui_fonts.setActiveFonts(null);

    const ui_shell = @import("../ui/shell.zig");
    var ui = try ui_shell.UiShell.init(allocator, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    const kb = ui_shell.ActionKeyNames.defaults();
    const snap: gravity_sniper.RenderSnapshot = .{
        .phase = .idle,
    };
    const view: ui_shell.UiView = .{
        .snapshot = &snap,
        .bindings = &kb,
        .ui_time = 0.5,
        .hint_mode = .menu,
    };
    ui.beginFrame(.{ .width = 1280, .height = 800 }, .{}, 1);
    ui_shell.screens.hud.build(&ui, view);
    ui_shell.screens.title.build(&ui, view);
    ui.endFrame(view.floatingView());

    // Confirm the title screen emitted a semantic `.title_emblem` sprite payload!
    try testing.expect(ui.custom_used >= 1);
    switch (ui.custom_scratch[0]) {
        .sprite => |sp| {
            try testing.expectEqual(ui_contract.UiSpriteId.title_emblem, sp.id);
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
    try drawClayCommands(GameRenderSchema, ui.renderCommands(), &font_set, vfx_tex, 1.0, &batch);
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

    var font_set = try ui_fonts.FontSet.initMonospace(allocator, font_tex, 1.0);
    defer font_set.deinit(allocator, null);
    ui_fonts.setActiveFonts(&font_set);
    defer ui_fonts.setActiveFonts(null);

    const ui_shell = @import("../ui/shell.zig");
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
    pm.recordRenderPasses(&.{
        .{ .name = "Backdrop", .target = "scene_raw", .build_ms = 0.45, .flush_ms = 0.30, .pass_io_ms = 0.05, .total_ms = 0.80, .vertices = 13764, .triangles = 6882, .draw_calls = 2 },
        .{ .name = "World", .target = "scene", .build_ms = 0.12, .flush_ms = 0.08, .pass_io_ms = 0.04, .total_ms = 0.24, .vertices = 1200, .triangles = 600, .draw_calls = 5 },
        .{ .name = "ClayUi", .target = "swapchain", .build_ms = 0.03, .flush_ms = 0.02, .pass_io_ms = 0.01, .total_ms = 0.06, .vertices = 400, .triangles = 200, .draw_calls = 4 },
    });

    const kb = ui_shell.ActionKeyNames.defaults();
    const snap: gravity_sniper.RenderSnapshot = .{
        .phase = .playing,
    };
    const view: ui_shell.UiView = .{
        .snapshot = &snap,
        .bindings = &kb,
        .fps = 120,
        .perf_metrics = &pm,
    };
    ui.beginFrame(.{ .width = 1280, .height = 800 }, .{}, 2);
    ui_shell.screens.hud.build(&ui, view);
    ui.endFrame(view.floatingView());

    // Perf window emits 2 custom payloads: live frame-time graph + stacked CPU phase bar.
    try testing.expectEqual(@as(usize, 2), ui.custom_used);

    const GameRenderSchema = @import("root.zig").GameRenderSchema;
    var batch = try OrderedBatch.init(allocator, .{});
    defer batch.deinit();

    nb.beginFrame(1280, 800);
    nb.beginPass(null, Color.black);
    batch.reset(nb.whiteTexture());
    try drawClayCommands(GameRenderSchema, ui.renderCommands(), &font_set, vfx_tex, 1.0, &batch);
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

    var font_set = try ui_fonts.FontSet.initMonospace(allocator, font_tex, 1.0);
    defer font_set.deinit(allocator, null);
    ui_fonts.setActiveFonts(&font_set);
    defer ui_fonts.setActiveFonts(null);

    const ui_shell = @import("../ui/shell.zig");
    var ui = try ui_shell.UiShell.init(allocator, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    const kb = ui_shell.ActionKeyNames.defaults();
    const snap: gravity_sniper.RenderSnapshot = .{
        .phase = .playing,
    };
    const view: ui_shell.UiView = .{
        .snapshot = &snap,
        .bindings = &kb,
        .show_gravity_window = true,
    };
    ui.beginFrame(.{ .width = 1280, .height = 800 }, .{}, 2);
    ui_shell.screens.hud.build(&ui, view);
    ui.endFrame(view.floatingView());

    // Gravity pop-out emits 5 custom `.slider` payloads.
    try testing.expectEqual(@as(usize, 5), ui.custom_used);

    const GameRenderSchema = @import("root.zig").GameRenderSchema;
    var batch = try OrderedBatch.init(allocator, .{});
    defer batch.deinit();

    nb.beginFrame(1280, 800);
    nb.beginPass(null, Color.black);
    batch.reset(nb.whiteTexture());
    try drawClayCommands(GameRenderSchema, ui.renderCommands(), &font_set, vfx_tex, 1.0, &batch);
    batch.flush(&nb);
    nb.endPass();
    nb.endFrame();

    try testing.expect(nb.stats.batch_count > 0);
    try testing.expect(nb.stats.triangle_count > 300);
    try testing.expectEqual(@as(u32, 0), nb.stats.current_scissor_depth);
    try testing.expectEqual(@as(u32, 0), nb.unbalanced_scissor_passes);
    try testing.expectEqual(@as(u32, 0), nb.invalid_handle_uses);
}

test "every icon stays inside its scaled bounds, under the current scissor and in painter order" {
    const allocator = testing.allocator;
    const white: TextureHandle = @fromBackingInt(@intCast(1));
    var batch = try OrderedBatch.init(allocator, .{});
    defer batch.deinit();

    // A fractional logical position, as produced by centering inside a button.
    const bb: clay.BoundingBox = .{ .x = 21.5, .y = 9.25, .width = 16.0, .height = 16.0 };
    const tint = Color.rgb(12, 200, 250);
    const backdrop = Color.rgb(1, 2, 3);
    for ([_]f32{ 1.0, 1.25, 1.5, 2.0, 2.5 }) |scale| {
        const rect = toRectScaled(bb, scale);
        const clip: Rect = .{ .x = rect.x, .y = rect.y, .width = rect.width * 0.5, .height = rect.height };
        for (std.enums.values(ui_contract.UiIconId)) |id| {
            batch.reset(white);
            try batch.drawRect(rect, backdrop);
            try batch.pushScissor(clip);
            try drawIcon(&batch, rect, id, tint);
            batch.popScissor();

            // The backdrop keeps its own unclipped run and every icon vertex follows it.
            try testing.expectEqual(@as(usize, 2), batch.runs.items.len);
            try testing.expect(batch.runs.items[0].material.scissor == null);
            try testing.expect(batch.runs.items[1].material.scissor.?.eql(clip));
            try testing.expectEqual(white, batch.runs.items[1].material.texture);
            for (batch.verts.items[4..]) |v| {
                try testing.expect(v.x >= rect.x - 0.5 and v.x <= rect.right() + 0.5);
                try testing.expect(v.y >= rect.y - 0.5 and v.y <= rect.bottom() + 0.5);
                try testing.expect(v.color.eql(tint));
            }
        }

        // Straight edges land on whole physical pixels at fractional scales.
        batch.reset(white);
        try drawIcon(&batch, rect, .grid, tint);
        for (batch.verts.items) |v| {
            try testing.expectEqual(@round(v.x), v.x);
            try testing.expectEqual(@round(v.y), v.y);
        }
        batch.reset(white);
        try drawIcon(&batch, rect, .grid, .{ .r = 0, .g = 0, .b = 0, .a = 0 });
        try testing.expectEqual(@as(usize, 0), batch.runs.items.len);
    }
}
