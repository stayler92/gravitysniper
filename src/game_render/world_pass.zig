//! Playfield render pass translating a read-only `RenderSnapshot` into `zrend.SortedBatch`
//! with a cohesive Tron: Legacy ("The Grid") neon-on-obsidian visual language.
//!
//! Renders the warped spacetime grid (major/minor lines + intersection nodes, CLU orange-red
//! black hole funnels + crystalline ice-cyan/white white hole domes), double-line neon arena
//! perimeter with corner brackets, electric cyan tee rail & turret, holographic ghost trace,
//! vector chevron speed zones, cybernetic wormhole pairs, procedural digital singularity black
//! holes, light-barrier mirror reflectors, translucent dark-glass monolith blocks, concentric
//! emerald lock-on goals, solar gold aim ray, and multi-layered light-ribbon projectile trail.
const std = @import("std");
const gravity_sniper = @import("gravity_sniper");
const zrend = @import("zrend");
const grid = @import("grid.zig");
const background = @import("background.zig");
const style_mod = @import("style.zig");
const editor_overlay = @import("editor_overlay.zig");

const types = gravity_sniper.types;
const physics = gravity_sniper.physics;
const RenderSnapshot = gravity_sniper.RenderSnapshot;

pub const Color = zrend.Color;
pub const Rect = zrend.Rect;
pub const WorldPos = zrend.WorldPos;
pub const ScreenPos = zrend.ScreenPos;
pub const ViewportTransform = zrend.ViewportTransform;
pub const SortedBatch = zrend.SortedBatch;
pub const RenderStyle = style_mod.RenderStyle;

pub const clear_color = style_mod.tron.clear_color;

/// Typed per-well shader uniforms for Gravity Sniper's procedural GLSL black hole wells.
pub const BlackHoleUniforms = struct {
    u_time: f32,
    u_strength: f32,
    u_seed: f32,
    u_moving: f32,
    /// 3D overhead-camera parallax shift of the deep singularity floor in `core_radius` units.
    u_tilt: [2]f32,
};

/// Half-extent of each black hole's shader quad in `core_radius` units.
/// Must match `QUAD_RADIUS_MULT` in `assets/shaders/black_hole.fs`.
pub const BLACK_HOLE_QUAD_RADIUS_MULT: f32 = 3.8;

/// Explicit back-to-front draw layers for `WorldPass`.
pub const Layer = struct {
    pub const arena_bg: u16 = 0;
    pub const warped_grid: u16 = 10;
    pub const warped_grid_major: u16 = 12;
    pub const speed_zones: u16 = 15;
    pub const sniper_rail: u16 = 20;
    pub const ghost_trails: u16 = 30;
    pub const wormholes: u16 = 35;
    pub const gravity_wells: u16 = 40;
    pub const blocks: u16 = 45;
    pub const reflectors: u16 = 48;
    pub const target: u16 = 50;
    pub const preview_arc: u16 = 60;
    pub const sniper: u16 = 70;
    pub const projectile: u16 = 80;
    pub const arena_border: u16 = 90;
};

fn vecToWorld(v: types.Vec2) WorldPos {
    return .{ .x = v.x, .y = v.y };
}

/// Computes the uniform aspect-preserving viewport transform for the `1200 x 720` playfield
/// inside `slot`, scaling screen-shake proportionally so shake amplitude stays resolution-independent.
pub fn fitPlayfield(slot: Rect, shake_offset: [2]f32) ViewportTransform {
    const base = ViewportTransform.fitBox(slot, types.WORLD_WIDTH, types.WORLD_HEIGHT);
    return base.withOffset(shake_offset[0] * base.scale, shake_offset[1] * base.scale);
}

/// Resolves the active playfield `ViewportTransform`, honoring the editor camera when
/// an editor overlay is active and falling back to aspect-preserving `fitPlayfield`.
pub fn resolvePlayfieldViewport(
    slot: Rect,
    shake_offset: [2]f32,
    maybe_editor_overlay: ?*const editor_overlay.EditorRenderOverlay,
) ViewportTransform {
    if (maybe_editor_overlay) |ov| {
        return editor_overlay.cameraViewport(ov, slot);
    }
    return fitPlayfield(slot, shake_offset);
}

/// Cohesive per-frame rendering options shared by `drawSceneRaw` and `drawWellOverlay`.
pub const DrawWorldOpts = struct {
    slot: Rect,
    shake_offset: [2]f32 = .{ 0.0, 0.0 },
    display_time: f32 = 0.0,
    style: *const RenderStyle = &style_mod.tron,
    editor_overlay: ?*const editor_overlay.EditorRenderOverlay = null,
    /// Ratio of `.scene` pixels to physical playfield pixels (`render_scale`) for screen-space editor gizmos.
    editor_pixel_scale: f32 = 1.0,
};

/// Emits all pre-lensing playfield visuals (parallax starfield backdrop, warped grid,
/// obstacles, aim ray, sniper, and active projectile + trail) into `batch` so
/// `GravityLensPass` can optically bend both the background stars and grazing bullets.
pub fn drawSceneRaw(
    snap: *const RenderSnapshot,
    starfield_shader: anytype,
    opts: DrawWorldOpts,
    batch: *SortedBatch,
) !void {
    const slot = opts.slot;
    if (slot.width <= 2.0 or slot.height <= 2.0) return;
    const vp = resolvePlayfieldViewport(slot, opts.shake_offset, opts.editor_overlay);
    const st = opts.style;

    batch.setScissor(slot);
    defer batch.setScissor(null);

    const arena_rect = vp.drawRect();
    try starfield_shader.bind(batch, background.buildStarfieldUniforms(snap, arena_rect, opts.shake_offset, opts.display_time, st));
    try batch.drawSprite(
        Layer.arena_bg,
        arena_rect,
        batch.white_texture,
        .full,
        Color.white,
        0.0,
        .{ 0.5, 0.5 },
    );
    try starfield_shader.unbind(batch);

    try drawWarpedGrid(vp, snap, st, batch);
    try drawSpeedZones(vp, snap, opts.display_time, st, batch);
    try drawTeeBoundary(vp, snap, st, batch);
    try drawGhostTrails(vp, snap, st, batch);
    try drawWormholes(vp, snap, opts.display_time, st, batch);
    try drawBlocks(vp, snap, st, batch);
    try drawReflectors(vp, snap, st, batch);
    try drawTargets(vp, snap, opts.display_time, st, batch);
    try drawAimRay(vp, snap, st, batch);
    try drawSniper(vp, snap, st, batch);
    try drawActiveProjectile(vp, snap, st, batch);
}

/// Emits post-lensing sharp playfield overlays: Black Hole singularities & White Hole domes
/// at their exact physical collision radii, the crisp unwarped neon arena perimeter frame,
/// and optional Level Editor gizmos/overlays.
pub fn drawWellOverlay(
    snap: *const RenderSnapshot,
    black_hole_shader: anytype,
    opts: DrawWorldOpts,
    batch: *SortedBatch,
) !void {
    const slot = opts.slot;
    if (slot.width <= 2.0 or slot.height <= 2.0) return;
    const vp = resolvePlayfieldViewport(slot, opts.shake_offset, opts.editor_overlay);
    const st = opts.style;

    batch.setScissor(slot);
    defer batch.setScissor(null);

    const arena_rect = vp.drawRect();
    try drawGravityWells(vp, snap, opts.display_time, black_hole_shader, st, batch);
    try drawArenaPerimeter(vp, arena_rect, st, batch);

    if (opts.editor_overlay) |ov| {
        try editor_overlay.drawEditorOverlay(vp, ov, opts.editor_pixel_scale, batch);
    }
}
fn drawArenaPerimeter(vp: ViewportTransform, arena_rect: Rect, st: *const RenderStyle, batch: *SortedBatch) !void {
    const outer_w = @max(@as(f32, 1.5), vp.scaleLen(2.0));
    const glow_w = @max(@as(f32, 4.0), vp.scaleLen(5.0));
    const inset = vp.scaleLen(5.5);
    const inner_w = @max(@as(f32, 1.0), vp.scaleLen(1.0));

    // Soft outer glow + primary crisp electric cyan frame + inner circuit hairline.
    try batch.drawRectOutline(Layer.arena_border, arena_rect, glow_w, st.border_glow);
    try batch.drawRectOutline(Layer.arena_border, arena_rect, outer_w, st.border_outer);

    if (arena_rect.width > inset * 4.0 and arena_rect.height > inset * 4.0) {
        const inner_rect: Rect = .{
            .x = arena_rect.x + inset,
            .y = arena_rect.y + inset,
            .width = arena_rect.width - inset * 2.0,
            .height = arena_rect.height - inset * 2.0,
        };
        try batch.drawRectOutline(Layer.arena_border, inner_rect, inner_w, st.border_inner);
    }

    // Razor-sharp L-shaped corner bracket ticks (white-hot cyan, inset flush inside arena_rect).
    const tick_len = vp.scaleLen(20.0);
    const tick_w = @max(@as(f32, 2.0), vp.scaleLen(2.6));
    const half_tw = tick_w * 0.5;
    const x0 = arena_rect.x + half_tw;
    const y0 = arena_rect.y + half_tw;
    const x1 = arena_rect.right() - half_tw;
    const y1 = arena_rect.bottom() - half_tw;

    // Top-left
    try batch.drawLine(Layer.arena_border, .{ .x = x0, .y = y0 }, .{ .x = x0 + tick_len, .y = y0 }, tick_w, st.border_bracket);
    try batch.drawLine(Layer.arena_border, .{ .x = x0, .y = y0 }, .{ .x = x0, .y = y0 + tick_len }, tick_w, st.border_bracket);
    // Top-right
    try batch.drawLine(Layer.arena_border, .{ .x = x1 - tick_len, .y = y0 }, .{ .x = x1, .y = y0 }, tick_w, st.border_bracket);
    try batch.drawLine(Layer.arena_border, .{ .x = x1, .y = y0 }, .{ .x = x1, .y = y0 + tick_len }, tick_w, st.border_bracket);
    // Bottom-left
    try batch.drawLine(Layer.arena_border, .{ .x = x0, .y = y1 }, .{ .x = x0 + tick_len, .y = y1 }, tick_w, st.border_bracket);
    try batch.drawLine(Layer.arena_border, .{ .x = x0, .y = y1 - tick_len }, .{ .x = x0, .y = y1 }, tick_w, st.border_bracket);
    // Bottom-right
    try batch.drawLine(Layer.arena_border, .{ .x = x1 - tick_len, .y = y1 }, .{ .x = x1, .y = y1 }, tick_w, st.border_bracket);
    try batch.drawLine(Layer.arena_border, .{ .x = x1, .y = y1 - tick_len }, .{ .x = x1, .y = y1 }, tick_w, st.border_bracket);

    // Subtle midpoint calibration ticks on each edge.
    const mid_x = (x0 + x1) * 0.5;
    const mid_y = (y0 + y1) * 0.5;
    const notch = vp.scaleLen(7.0);
    try batch.drawLine(Layer.arena_border, .{ .x = mid_x, .y = y0 }, .{ .x = mid_x, .y = y0 + notch }, inner_w * 1.4, st.border_outer);
    try batch.drawLine(Layer.arena_border, .{ .x = mid_x, .y = y1 - notch }, .{ .x = mid_x, .y = y1 }, inner_w * 1.4, st.border_outer);
    try batch.drawLine(Layer.arena_border, .{ .x = x0, .y = mid_y }, .{ .x = x0 + notch, .y = mid_y }, inner_w * 1.4, st.border_outer);
    try batch.drawLine(Layer.arena_border, .{ .x = x1 - notch, .y = mid_y }, .{ .x = x1, .y = mid_y }, inner_w * 1.4, st.border_outer);
}

fn drawWarpedGrid(vp: ViewportTransform, snap: *const RenderSnapshot, st: *const RenderStyle, batch: *SortedBatch) !void {
    const gs = &st.grid;
    const wells = snap.wellSlice();
    const cols: usize = @intFromFloat(types.WORLD_WIDTH / grid.GRID_LINE_STEP);
    const rows: usize = @intFromFloat(types.WORLD_HEIGHT / grid.GRID_LINE_STEP);
    const samples_x: usize = @intFromFloat(types.WORLD_WIDTH / grid.GRID_SAMPLE_STEP);
    const samples_y: usize = @intFromFloat(types.WORLD_HEIGHT / grid.GRID_SAMPLE_STEP);
    const stride = @max(gs.major_stride, 1);

    const minor_w = @max(@as(f32, 0.9), vp.scaleLen(gs.minor_line_width));
    const major_w = @max(@as(f32, 1.35), vp.scaleLen(gs.major_line_width));

    for (1..cols) |ci| {
        const is_major = (ci % stride == 0);
        const layer = if (is_major) Layer.warped_grid_major else Layer.warped_grid;
        const line_w = if (is_major) major_w else minor_w;
        const gx = @as(f32, @floatFromInt(ci)) * grid.GRID_LINE_STEP;
        var prev = grid.projectGridVertex(.{ .x = gx, .y = 0.0 }, wells, snap.gravity);
        var prev_screen = vp.toScreen(prev.pos);

        for (1..samples_y + 1) |sy| {
            const gy = @min(@as(f32, @floatFromInt(sy)) * grid.GRID_SAMPLE_STEP, types.WORLD_HEIGHT);
            const curr = grid.projectGridVertex(.{ .x = gx, .y = gy }, wells, snap.gravity);
            const curr_screen = vp.toScreen(curr.pos);
            const col = grid.gridDepthColorStyled((prev.depth + curr.depth) * 0.5, is_major, gs);
            try batch.drawLine(layer, prev_screen, curr_screen, line_w, col);
            prev = curr;
            prev_screen = curr_screen;
        }
    }

    for (1..rows) |ri| {
        const is_major = (ri % stride == 0);
        const layer = if (is_major) Layer.warped_grid_major else Layer.warped_grid;
        const line_w = if (is_major) major_w else minor_w;
        const gy = @as(f32, @floatFromInt(ri)) * grid.GRID_LINE_STEP;
        var prev = grid.projectGridVertex(.{ .x = 0.0, .y = gy }, wells, snap.gravity);
        var prev_screen = vp.toScreen(prev.pos);

        for (1..samples_x + 1) |sx| {
            const gx = @min(@as(f32, @floatFromInt(sx)) * grid.GRID_SAMPLE_STEP, types.WORLD_WIDTH);
            const curr = grid.projectGridVertex(.{ .x = gx, .y = gy }, wells, snap.gravity);
            const curr_screen = vp.toScreen(curr.pos);
            const col = grid.gridDepthColorStyled((prev.depth + curr.depth) * 0.5, is_major, gs);
            try batch.drawLine(layer, prev_screen, curr_screen, line_w, col);
            prev = curr;
            prev_screen = curr_screen;
        }
    }

    // Luminous micro-nodes at major grid sector intersections.
    const node_r = @max(@as(f32, 1.8), vp.scaleLen(gs.node_size));
    var ci: usize = stride;
    while (ci < cols) : (ci += stride) {
        const gx = @as(f32, @floatFromInt(ci)) * grid.GRID_LINE_STEP;
        var ri: usize = stride;
        while (ri < rows) : (ri += stride) {
            const gy = @as(f32, @floatFromInt(ri)) * grid.GRID_LINE_STEP;
            const sample = grid.projectGridVertex(.{ .x = gx, .y = gy }, wells, snap.gravity);
            const node_col = grid.gridNodeColor(sample.depth, gs);
            try batch.drawCircle(Layer.warped_grid_major, vp.toScreen(sample.pos), node_r, node_col, 4);
        }
    }
}

fn drawChevron(
    batch: *SortedBatch,
    layer: u16,
    tip: ScreenPos,
    dir_x: f32,
    size: f32,
    thick: f32,
    col: Color,
) !void {
    const back_x = tip.x - dir_x * size;
    try batch.drawLine(layer, .{ .x = back_x, .y = tip.y - size * 0.85 }, tip, thick, col);
    try batch.drawLine(layer, .{ .x = back_x, .y = tip.y + size * 0.85 }, tip, thick, col);
}

fn drawSpeedZones(
    vp: ViewportTransform,
    snap: *const RenderSnapshot,
    display_time: f32,
    st: *const RenderStyle,
    batch: *SortedBatch,
) !void {
    const zones = snap.speedZoneSlice();
    if (zones.len == 0) return;

    const pulse = 0.5 + 0.5 * @sin(display_time * 3.8);
    const ring_t = @mod(display_time * 0.82, 1.0);
    const ring_t2 = @mod(ring_t + 0.5, 1.0);
    const rim_w = @max(@as(f32, 1.6), vp.scaleLen(2.2));
    const inner_w = @max(@as(f32, 1.1), vp.scaleLen(1.5));

    for (zones) |z| {
        const is_accel = (z.kind == .accelerator);
        const fill_col = if (is_accel) st.accel_fill else st.decel_fill;
        const rim_col = if (is_accel) st.accel_rim else st.decel_rim;
        const inner_col = if (is_accel) st.accel_inner else st.decel_inner;

        switch (z.shape) {
            .circle => |rad| {
                const c = vp.toScreen(vecToWorld(z.pos));
                const r = vp.scaleLen(rad);
                try batch.drawCircle(Layer.speed_zones, c, r, fill_col, 32);
                try batch.drawCircleOutline(Layer.speed_zones, c, r, rim_w, rim_col, 32);
                try batch.drawCircleOutline(Layer.speed_zones, c, r * 0.91, inner_w * 0.85, rim_col.mulAlpha(0.32), 32);

                // Dual animated pulse conduit rings (expanding outward for accel, contracting inward for decel).
                for ([_]f32{ ring_t, ring_t2 }) |rt| {
                    const frac = if (is_accel) (0.20 + rt * 0.76) else (0.96 - rt * 0.76);
                    const fade = @sin(rt * std.math.pi);
                    try batch.drawCircleOutline(Layer.speed_zones, c, r * frac, inner_w, inner_col.mulAlpha(fade * 0.9), 28);
                }

                // Vector chevron conduit glyphs in center.
                const ch_sz = vp.scaleLen(9.5) * (0.94 + 0.06 * pulse);
                const ch_thick = @max(@as(f32, 1.8), vp.scaleLen(2.2));
                if (is_accel) {
                    const shift = vp.scaleLen(6.5);
                    try drawChevron(batch, Layer.speed_zones, .{ .x = c.x - shift * 0.2, .y = c.y }, 1.0, ch_sz, ch_thick, rim_col);
                    try drawChevron(batch, Layer.speed_zones, .{ .x = c.x + shift * 1.1, .y = c.y }, 1.0, ch_sz, ch_thick, inner_col);
                } else {
                    // Braking inward chevron brackets (> <)
                    const gap = vp.scaleLen(4.5);
                    try drawChevron(batch, Layer.speed_zones, .{ .x = c.x - gap, .y = c.y }, 1.0, ch_sz * 0.85, ch_thick, rim_col);
                    try drawChevron(batch, Layer.speed_zones, .{ .x = c.x + gap, .y = c.y }, -1.0, ch_sz * 0.85, ch_thick, rim_col);
                }
            },
            .rect => |he| {
                const tl = vp.toScreen(.{ .x = z.pos.x - he.x, .y = z.pos.y - he.y });
                const rect: Rect = .{
                    .x = tl.x,
                    .y = tl.y,
                    .width = vp.scaleLen(he.x * 2.0),
                    .height = vp.scaleLen(he.y * 2.0),
                };
                try batch.drawRect(Layer.speed_zones, rect, fill_col);
                try batch.drawRectOutline(Layer.speed_zones, rect, rim_w, rim_col);

                const inset = vp.scaleLen(5.0);
                if (rect.width > inset * 3.0 and rect.height > inset * 3.0) {
                    try batch.drawRectOutline(Layer.speed_zones, .{
                        .x = rect.x + inset,
                        .y = rect.y + inset,
                        .width = rect.width - inset * 2.0,
                        .height = rect.height - inset * 2.0,
                    }, inner_w * 0.8, inner_col.mulAlpha(0.55));
                }

                const c: ScreenPos = .{ .x = rect.x + rect.width * 0.5, .y = rect.y + rect.height * 0.5 };
                const ch_sz = @min(vp.scaleLen(9.0), @min(rect.width, rect.height) * 0.25);
                const ch_thick = @max(@as(f32, 1.6), vp.scaleLen(2.0));
                if (is_accel) {
                    try drawChevron(batch, Layer.speed_zones, .{ .x = c.x - ch_sz * 0.2, .y = c.y }, 1.0, ch_sz, ch_thick, rim_col);
                    try drawChevron(batch, Layer.speed_zones, .{ .x = c.x + ch_sz * 0.85, .y = c.y }, 1.0, ch_sz, ch_thick, inner_col);
                } else {
                    try drawChevron(batch, Layer.speed_zones, .{ .x = c.x - ch_sz * 0.35, .y = c.y }, 1.0, ch_sz * 0.85, ch_thick, rim_col);
                    try drawChevron(batch, Layer.speed_zones, .{ .x = c.x + ch_sz * 0.35, .y = c.y }, -1.0, ch_sz * 0.85, ch_thick, rim_col);
                }
            },
        }
    }
}

fn drawTeeBoundary(vp: ViewportTransform, snap: *const RenderSnapshot, st: *const RenderStyle, batch: *SortedBatch) !void {
    const top = vp.toScreen(.{ .x = types.SNIPER_RAIL_X, .y = types.SNIPER_MIN_Y });
    const bot = vp.toScreen(.{ .x = types.SNIPER_RAIL_X, .y = types.SNIPER_MAX_Y });
    const rail_w = @max(@as(f32, 1.4), vp.scaleLen(1.8));
    try batch.drawLine(Layer.sniper_rail, top, bot, rail_w, st.rail_line);

    // Subtle calibration notches along the tee rail.
    const notch_half = vp.scaleLen(4.5);
    var ny: f32 = types.SNIPER_MIN_Y + 60.0;
    while (ny < types.SNIPER_MAX_Y - 10.0) : (ny += 60.0) {
        const p = vp.toScreen(.{ .x = types.SNIPER_RAIL_X, .y = ny });
        try batch.drawLine(
            Layer.sniper_rail,
            .{ .x = p.x - notch_half, .y = p.y },
            .{ .x = p.x + notch_half, .y = p.y },
            1.0,
            st.rail_line.mulAlpha(0.75),
        );
    }

    const cap_half = vp.scaleLen(10.0);
    const cap_w = @max(@as(f32, 1.6), vp.scaleLen(2.0));
    try batch.drawLine(Layer.sniper_rail, .{ .x = top.x - cap_half, .y = top.y }, .{ .x = top.x + cap_half, .y = top.y }, cap_w, st.rail_cap);
    try batch.drawLine(Layer.sniper_rail, .{ .x = bot.x - cap_half, .y = bot.y }, .{ .x = bot.x + cap_half, .y = bot.y }, cap_w, st.rail_cap);

    // Fixed holographic double-ring tee pad around the locked launch location.
    if (snap.sniper.present) {
        const tee = vp.toScreen(.{ .x = types.SNIPER_RAIL_X, .y = snap.sniper.tee_y });
        const pad_r = vp.scaleLen(22.0);
        try batch.drawCircleOutline(Layer.sniper_rail, tee, pad_r, @max(@as(f32, 1.5), vp.scaleLen(1.9)), st.tee_pad_outer, 28);
        try batch.drawCircleOutline(Layer.sniper_rail, tee, pad_r * 0.78, @max(@as(f32, 1.0), vp.scaleLen(1.1)), st.tee_pad_inner, 24);
        const tick_in = pad_r + vp.scaleLen(2.0);
        const tick_out = pad_r + vp.scaleLen(7.0);
        const tw = @max(@as(f32, 1.2), vp.scaleLen(1.5));
        try batch.drawLine(Layer.sniper_rail, .{ .x = tee.x - tick_out, .y = tee.y }, .{ .x = tee.x - tick_in, .y = tee.y }, tw, st.rail_cap);
        try batch.drawLine(Layer.sniper_rail, .{ .x = tee.x + tick_in, .y = tee.y }, .{ .x = tee.x + tick_out, .y = tee.y }, tw, st.rail_cap);
        try batch.drawLine(Layer.sniper_rail, .{ .x = tee.x, .y = tee.y - tick_out }, .{ .x = tee.x, .y = tee.y - tick_in }, tw, st.rail_cap);
        try batch.drawLine(Layer.sniper_rail, .{ .x = tee.x, .y = tee.y + tick_in }, .{ .x = tee.x, .y = tee.y + tick_out }, tw, st.rail_cap);
    }
}

fn drawWormholes(
    vp: ViewportTransform,
    snap: *const RenderSnapshot,
    display_time: f32,
    st: *const RenderStyle,
    batch: *SortedBatch,
) !void {
    const pairs = snap.wormholeSlice();
    if (pairs.len == 0) return;

    const tau = std.math.pi * 2.0;

    for (pairs) |wh| {
        const col = st.wormholeColor(wh.pair_id);
        const pa = vp.toScreen(vecToWorld(wh.pos_a));
        const pb = vp.toScreen(vecToWorld(wh.pos_b));
        const r = vp.scaleLen(wh.radius);

        // Pulsing holographic tether beam + traveling energy nodes linking paired gates.
        try batch.drawLine(Layer.wormholes, pa, pb, @max(@as(f32, 1.0), vp.scaleLen(1.2)), col.mulAlpha(0.24));
        const pulse_count: usize = 3;
        for (0..pulse_count) |pi| {
            const offset = @as(f32, @floatFromInt(pi)) / @as(f32, @floatFromInt(pulse_count));
            const t = @mod(display_time * 0.45 + offset, 1.0);
            const px = pa.x + (pb.x - pa.x) * t;
            const py = pa.y + (pb.y - pa.y) * t;
            const fade = @sin(t * std.math.pi);
            try batch.drawCircle(Layer.wormholes, .{ .x = px, .y = py }, @max(@as(f32, 2.2), vp.scaleLen(2.8)), col.mulAlpha(0.75 * fade), 4);
        }

        const spin_cw = @mod(display_time * 2.4, tau);
        const spin_ccw = -@mod(display_time * 1.75, tau);
        const ring_w = @max(@as(f32, 2.0), vp.scaleLen(3.2));

        for ([_]ScreenPos{ pa, pb }) |c| {
            // Outer neon halo + obsidian portal void + sharp outer gate ring.
            try batch.drawCircle(Layer.wormholes, c, r * 1.32, col.mulAlpha(0.18), 28);
            try batch.drawCircle(Layer.wormholes, c, r * 0.84, st.wormhole_core, 28);
            try batch.drawRing(Layer.wormholes, c, @max(0.0, r - ring_w), r, 0.0, tau, 32, col);

            // Outer counter-rotating segmented arcs (pair hue).
            try batch.drawRing(Layer.wormholes, c, r * 1.07, r * 1.16, spin_cw, spin_cw + 1.55, 14, col.mulAlpha(0.85));
            try batch.drawRing(Layer.wormholes, c, r * 1.07, r * 1.16, spin_cw + std.math.pi, spin_cw + std.math.pi + 1.55, 14, col.mulAlpha(0.85));

            // Inner counter-rotating white-hot holographic arcs.
            try batch.drawRing(Layer.wormholes, c, @max(0.0, r * 0.56), r * 0.72, spin_ccw, spin_ccw + 1.75, 14, st.wormhole_hot);
            try batch.drawRing(Layer.wormholes, c, @max(0.0, r * 0.56), r * 0.72, spin_ccw + std.math.pi, spin_ccw + std.math.pi + 1.75, 14, st.wormhole_hot.mulAlpha(0.72));

            // Center singularity seed diamond.
            try batch.drawCircle(Layer.wormholes, c, @max(@as(f32, 2.5), r * 0.16), st.wormhole_hot, 4);
        }
    }
}

fn wellSeed(hole_index: u32, well_index: usize) f32 {
    var h: u64 = (@as(u64, hole_index) *% 0x9E37_79B9_7F4A_7C15) ^
        (@as(u64, well_index) *% 0xBF58_476D_1CE4_E5B9);
    h ^= h >> 30;
    h *%= 0x94D0_49BB_1331_11EB;
    h ^= h >> 31;
    const phase_frac: f32 = @as(f32, @floatFromInt(h & 0xFFFF)) / 65536.0;
    const spin_half: f32 = if (((well_index ^ @as(usize, @truncate(h >> 16))) & 1) == 1) 0.5 else 0.0;
    return spin_half + phase_frac * 0.5;
}

/// Computes the 3D overhead-camera parallax shift (in `core_radius` units) of a black hole's
/// deep singularity pinpoint toward the arena center, matching `grid.zig`'s centered camera.
/// Smoothly bounded so the distant floor stays framed inside the event horizon even near walls.
pub fn wellParallaxTilt(well_pos: types.Vec2, strength: f32) [2]f32 {
    const cx = types.WORLD_WIDTH * 0.5;
    const cy = types.WORLD_HEIGHT * 0.5;
    const ref_span = types.WORLD_HEIGHT * 0.5;
    const nx = (cx - well_pos.x) / ref_span;
    const ny = (cy - well_pos.y) / ref_span;
    const dist = @sqrt(nx * nx + ny * ny);
    if (dist <= 1e-5) return .{ 0.0, 0.0 };

    const s = std.math.clamp(strength, 0.0, 1.0);
    const max_tilt: f32 = 0.72 + 0.12 * s;
    const gain: f32 = 1.15 + 0.35 * s;
    const dg = dist * gain;
    const mag = max_tilt * (dg / (1.0 + dg));
    return .{ (nx / dist) * mag, (ny / dist) * mag };
}

fn drawGravityWells(
    vp: ViewportTransform,
    snap: *const RenderSnapshot,
    display_time: f32,
    black_hole_shader: anytype,
    st: *const RenderStyle,
    batch: *SortedBatch,
) !void {
    const wells = snap.wellSlice();
    if (wells.len == 0) return;

    const tau = std.math.pi * 2.0;

    // 1. Draw repulsive White Holes: crystalline ice-cyan/white energy domes with octagonal facet cage.
    for (wells) |w| {
        if (!w.isWhiteHole()) continue;
        const c = vp.toScreen(vecToWorld(w.pos));
        const core_r = vp.scaleLen(w.core_radius);
        const pulse = 1.0 + 0.055 * @sin(display_time * 4.5);
        const rot = @mod(display_time * 0.65, tau);

        // Radiant ice-cyan outer dome aura
        try batch.drawCircle(Layer.gravity_wells, c, core_r * 2.15 * pulse, st.white_hole_outer_glow, 32);
        try batch.drawCircle(Layer.gravity_wells, c, core_r * 1.48, st.white_hole_mid_glow, 28);

        // Rotating crystalline octagonal energy cage around the dome
        try batch.drawRing(Layer.gravity_wells, c, core_r * 1.38, core_r * 1.48, rot, rot + tau, 8, st.white_hole_ring.mulAlpha(0.72));

        // Crystalline core & razor-sharp cyan perimeter ring at exact core_radius
        try batch.drawCircle(Layer.gravity_wells, c, core_r, st.white_hole_core, 28);
        try batch.drawRing(Layer.gravity_wells, c, @max(0.0, core_r - vp.scaleLen(3.0)), core_r + vp.scaleLen(1.4), 0.0, tau, 28, st.white_hole_ring);

        // Brilliant white inner diamond facet + 4 outward repulsion ticks
        try batch.drawCircle(Layer.gravity_wells, c, core_r * 0.52, st.white_hole_hot, 4);
        const tick_push = vp.scaleLen(4.0) * @mod(display_time * 0.9, 1.0);
        const tick_w = @max(@as(f32, 1.4), vp.scaleLen(1.8));
        for (0..4) |ti| {
            const ang = rot + @as(f32, @floatFromInt(ti)) * (std.math.pi * 0.5);
            const ca = @cos(ang);
            const sa = @sin(ang);
            const r0 = core_r * 1.12 + tick_push;
            const r1 = core_r * 1.56 + tick_push;
            try batch.drawLine(
                Layer.gravity_wells,
                .{ .x = c.x + ca * r0, .y = c.y + sa * r0 },
                .{ .x = c.x + ca * r1, .y = c.y + sa * r1 },
                tick_w,
                st.white_hole_hot.mulAlpha(0.85),
            );
        }
    }

    // 2. Draw attractive Black Holes with the procedural Tron digital singularity shader.
    var bound_any = false;
    defer if (bound_any) black_hole_shader.unbind(batch) catch {};

    for (wells, 0..) |w, idx| {
        if (w.isWhiteHole()) continue;
        const c = vp.toScreen(vecToWorld(w.pos));
        const core_r = vp.scaleLen(w.core_radius);
        const half_extent = core_r * BLACK_HOLE_QUAD_RADIUS_MULT;
        const dest: Rect = .{
            .x = c.x - half_extent,
            .y = c.y - half_extent,
            .width = half_extent * 2.0,
            .height = half_extent * 2.0,
        };

        const effective_mass = w.mass * snap.gravity.fieldScale();
        const strength_t = std.math.clamp((effective_mass - 1500.0) / 2800.0, 0.0, 1.0);
        try black_hole_shader.bind(batch, .{
            .u_time = display_time,
            .u_strength = strength_t,
            .u_seed = wellSeed(snap.hole_index, idx),
            .u_moving = if (w.is_moving) 1.0 else 0.0,
            .u_tilt = wellParallaxTilt(w.pos, strength_t),
        });
        bound_any = true;

        try batch.drawSprite(
            Layer.gravity_wells,
            dest,
            batch.white_texture,
            .full,
            Color.white,
            0.0,
            .{ 0.5, 0.5 },
        );
    }
}

fn drawReflectors(vp: ViewportTransform, snap: *const RenderSnapshot, st: *const RenderStyle, batch: *SortedBatch) !void {
    const reflectors = snap.reflectorSlice();
    if (reflectors.len == 0) return;

    for (reflectors) |ref| {
        const dx = @cos(ref.angle) * ref.half_length;
        const dy = @sin(ref.angle) * ref.half_length;
        const p0 = vp.toScreen(.{ .x = ref.pos.x - dx, .y = ref.pos.y - dy });
        const p1 = vp.toScreen(.{ .x = ref.pos.x + dx, .y = ref.pos.y + dy });
        const thick = @max(@as(f32, 3.6), vp.scaleLen(ref.thickness * 2.0));

        // Wide cyan light-barrier aura + razor-sharp electric cyan bevel + blazing white-hot mirror core.
        try batch.drawLine(Layer.reflectors, p0, p1, thick + vp.scaleLen(6.5), st.reflector_aura);
        try batch.drawLine(Layer.reflectors, p0, p1, thick + vp.scaleLen(1.6), st.reflector_bevel);
        try batch.drawLine(Layer.reflectors, p0, p1, @max(@as(f32, 2.0), thick * 0.56), st.reflector_core);

        // Crisp geometric diamond emitter pylons at both ends.
        const cap_r = @max(@as(f32, 4.0), thick * 0.72);
        try batch.drawCircle(Layer.reflectors, p0, cap_r, st.reflector_bevel, 4);
        try batch.drawCircle(Layer.reflectors, p0, cap_r * 0.52, st.reflector_cap, 4);
        try batch.drawCircle(Layer.reflectors, p1, cap_r, st.reflector_bevel, 4);
        try batch.drawCircle(Layer.reflectors, p1, cap_r * 0.52, st.reflector_cap, 4);
    }
}

fn drawBlocks(vp: ViewportTransform, snap: *const RenderSnapshot, st: *const RenderStyle, batch: *SortedBatch) !void {
    const blocks = snap.blockSlice();
    if (blocks.len == 0) return;

    const border_w = @max(@as(f32, 1.6), vp.scaleLen(2.1));
    const detail_w = @max(@as(f32, 1.0), vp.scaleLen(1.1));

    for (blocks) |b| {
        const tl = vp.toScreen(.{
            .x = b.pos.x - b.half_extents.x,
            .y = b.pos.y - b.half_extents.y,
        });
        const w = vp.scaleLen(b.half_extents.x * 2.0);
        const h = vp.scaleLen(b.half_extents.y * 2.0);
        const rect: Rect = .{ .x = tl.x, .y = tl.y, .width = w, .height = h };

        const fill_col: Color = if (b.max_hp == 0)
            st.block_solid_fill
        else if (b.hp >= 3)
            st.block_hp3_fill
        else if (b.hp == 2)
            st.block_hp2_fill
        else if (b.max_hp > 1)
            st.block_hp1_damaged_fill
        else
            st.block_hp1_single_fill;

        const border_col: Color = if (b.max_hp == 0)
            st.block_solid_border
        else if (b.hp >= 3)
            st.block_hp3_border
        else if (b.hp == 2)
            st.block_hp2_border
        else if (b.max_hp > 1)
            st.block_hp1_damaged_border
        else
            st.block_hp1_single_border;

        // Translucent dark-glass monolith + glowing neon circuit frame.
        try batch.drawRect(Layer.blocks, rect, fill_col);
        try batch.drawRectOutline(Layer.blocks, rect, border_w, border_col);

        // Inner glass circuit hairline inset.
        const inset = vp.scaleLen(4.0);
        if (w > inset * 3.0 and h > inset * 3.0) {
            const inner: Rect = .{
                .x = rect.x + inset,
                .y = rect.y + inset,
                .width = w - inset * 2.0,
                .height = h - inset * 2.0,
            };
            try batch.drawRectOutline(Layer.blocks, inner, detail_w, border_col.mulAlpha(0.32));

            // Indestructible obsidian-steel walls carry crisp diagonal circuit struts;
            // destructible glass monoliths carry subtle horizontal/vertical scan ribs.
            if (b.max_hp == 0) {
                try batch.drawLine(
                    Layer.blocks,
                    .{ .x = inner.x, .y = inner.y },
                    .{ .x = inner.right(), .y = inner.bottom() },
                    detail_w,
                    st.block_solid_detail,
                );
                try batch.drawLine(
                    Layer.blocks,
                    .{ .x = inner.right(), .y = inner.y },
                    .{ .x = inner.x, .y = inner.bottom() },
                    detail_w,
                    st.block_solid_detail,
                );
            } else {
                const scan_col = border_col.mulAlpha(0.22);
                const cy1 = inner.y + inner.height * 0.28;
                const cy2 = inner.y + inner.height * 0.72;
                try batch.drawLine(Layer.blocks, .{ .x = inner.x, .y = cy1 }, .{ .x = inner.right(), .y = cy1 }, detail_w, scan_col);
                try batch.drawLine(Layer.blocks, .{ .x = inner.x, .y = cy2 }, .{ .x = inner.right(), .y = cy2 }, detail_w, scan_col);
            }
        }

        // Moving block indicator: crisp electric cyan exterior corner brackets so motion
        // reads immediately without obscuring the block's HP tier color.
        if (b.is_moving) {
            const pad = vp.scaleLen(3.5);
            const blen = @min(vp.scaleLen(8.5), @min(w, h) * 0.35);
            const bw = @max(@as(f32, 1.6), vp.scaleLen(2.0));
            const x0 = rect.x - pad;
            const y0 = rect.y - pad;
            const x1 = rect.right() + pad;
            const y1 = rect.bottom() + pad;
            try batch.drawLine(Layer.blocks, .{ .x = x0, .y = y0 }, .{ .x = x0 + blen, .y = y0 }, bw, st.block_moving_accent);
            try batch.drawLine(Layer.blocks, .{ .x = x0, .y = y0 }, .{ .x = x0, .y = y0 + blen }, bw, st.block_moving_accent);
            try batch.drawLine(Layer.blocks, .{ .x = x1 - blen, .y = y0 }, .{ .x = x1, .y = y0 }, bw, st.block_moving_accent);
            try batch.drawLine(Layer.blocks, .{ .x = x1, .y = y0 }, .{ .x = x1, .y = y0 + blen }, bw, st.block_moving_accent);
            try batch.drawLine(Layer.blocks, .{ .x = x0, .y = y1 }, .{ .x = x0 + blen, .y = y1 }, bw, st.block_moving_accent);
            try batch.drawLine(Layer.blocks, .{ .x = x0, .y = y1 - blen }, .{ .x = x0, .y = y1 }, bw, st.block_moving_accent);
            try batch.drawLine(Layer.blocks, .{ .x = x1 - blen, .y = y1 }, .{ .x = x1, .y = y1 }, bw, st.block_moving_accent);
            try batch.drawLine(Layer.blocks, .{ .x = x1, .y = y1 - blen }, .{ .x = x1, .y = y1 }, bw, st.block_moving_accent);
        }

        // Crisp diamond HP indicators for destructible monoliths (strictly omitted for solid walls).
        const max_pips: usize = @min(@as(usize, b.max_hp), 4);
        if (max_pips > 0) {
            const pip_r = @max(@as(f32, 2.6), @min(vp.scaleLen(4.2), @min(w, h) * 0.22));
            const horizontal = w >= h;
            const span = (if (horizontal) w else h) * 0.54;
            const cx = rect.x + w * 0.5;
            const cy = rect.y + h * 0.5;

            for (0..max_pips) |i| {
                const frac: f32 = if (max_pips == 1)
                    0.0
                else
                    (@as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(max_pips - 1))) - 0.5;
                const px = if (horizontal) cx + frac * span else cx;
                const py = if (horizontal) cy else cy + frac * span;
                const alive = i < b.hp;
                // Outer crisp diamond frame + bright lit core (or dark recessed core when depleted).
                try batch.drawCircle(Layer.blocks, .{ .x = px, .y = py }, pip_r, if (alive) border_col else st.block_pip_empty, 4);
                try batch.drawCircle(Layer.blocks, .{ .x = px, .y = py }, pip_r * 0.56, if (alive) st.block_pip_alive else border_col.mulAlpha(0.32), 4);
            }
        }
    }
}

fn drawTargets(
    vp: ViewportTransform,
    snap: *const RenderSnapshot,
    display_time: f32,
    st: *const RenderStyle,
    batch: *SortedBatch,
) !void {
    const targets = snap.targetSlice();
    if (targets.len == 0) return;

    const tau = std.math.pi * 2.0;
    const pulse = 1.0 + 0.07 * @sin(display_time * 4.8);
    const spin = @mod(display_time * 1.4, tau);

    for (targets) |tgt| {
        const c = vp.toScreen(vecToWorld(tgt.pos));
        const r = vp.scaleLen(tgt.radius);

        // Pulsing emerald holographic aura + deep dark emerald-obsidian core.
        try batch.drawCircle(Layer.target, c, r * 1.38 * pulse, st.goal_aura, 32);
        try batch.drawCircle(Layer.target, c, r, st.goal_fill, 32);

        // Razor-sharp outer neon emerald ring.
        try batch.drawRing(Layer.target, c, @max(0.0, r - vp.scaleLen(3.2)), r, 0.0, tau, 32, st.goal_primary);

        // 4 rotating holographic lock-on bracket arcs.
        for (0..4) |ai| {
            const a0 = spin + @as(f32, @floatFromInt(ai)) * (std.math.pi * 0.5);
            try batch.drawRing(Layer.target, c, @max(0.0, r * 0.66), r * 0.77, a0, a0 + 0.92, 10, st.goal_primary.mulAlpha(0.92));
        }

        // Precision white-mint inner ring + glowing diamond bullseye.
        try batch.drawRing(Layer.target, c, @max(0.0, r * 0.40 - vp.scaleLen(2.0)), r * 0.40, 0.0, tau, 24, st.goal_hot);
        try batch.drawCircle(Layer.target, c, @max(@as(f32, 3.0), r * 0.21), st.goal_hot, 4);

        // 4 cardinal holographic lock ticks extending outside the target perimeter.
        const t0 = r + vp.scaleLen(2.0);
        const t1 = r + vp.scaleLen(8.0);
        const tw = @max(@as(f32, 1.5), vp.scaleLen(1.9));
        try batch.drawLine(Layer.target, .{ .x = c.x - t1, .y = c.y }, .{ .x = c.x - t0, .y = c.y }, tw, st.goal_primary);
        try batch.drawLine(Layer.target, .{ .x = c.x + t0, .y = c.y }, .{ .x = c.x + t1, .y = c.y }, tw, st.goal_primary);
        try batch.drawLine(Layer.target, .{ .x = c.x, .y = c.y - t1 }, .{ .x = c.x, .y = c.y - t0 }, tw, st.goal_primary);
        try batch.drawLine(Layer.target, .{ .x = c.x, .y = c.y + t0 }, .{ .x = c.x, .y = c.y + t1 }, tw, st.goal_primary);
    }
}

fn drawGhostTrails(vp: ViewportTransform, snap: *const RenderSnapshot, st: *const RenderStyle, batch: *SortedBatch) !void {
    const ghosts = snap.ghostSlice();
    if (ghosts.len == 0) return;

    const line_w = @max(@as(f32, 1.0), vp.scaleLen(1.4));
    const node_r = @max(@as(f32, 1.6), vp.scaleLen(2.0));

    for (ghosts) |*trail| {
        const pts = trail.slice();
        const breaks = trail.breakSlice();
        if (pts.len < 2) continue;

        var i: usize = 1;
        while (i < pts.len) : (i += 1) {
            if (breaks[i]) continue;
            const p_prev = vp.toScreen(vecToWorld(pts[i - 1]));
            const p_curr = vp.toScreen(vecToWorld(pts[i]));
            try batch.drawLine(Layer.ghost_trails, p_prev, p_curr, line_w, st.ghost_line);
            if (i % 10 == 0) {
                try batch.drawCircle(Layer.ghost_trails, p_curr, node_r, st.ghost_node, 4);
            }
        }
    }
}

/// Draws the universal straight, gravity-free, power-scaled aim ray in blazing Solar Amber-Gold.
fn drawAimRay(vp: ViewportTransform, snap: *const RenderSnapshot, st: *const RenderStyle, batch: *SortedBatch) !void {
    const pts = snap.previewSlice();
    if (pts.len < 2) return;

    const p0 = vp.toScreen(vecToWorld(pts[0]));
    const p1 = vp.toScreen(vecToWorld(pts[1]));
    const aura_w = @max(@as(f32, 4.0), vp.scaleLen(5.5));
    const core_w = @max(@as(f32, 1.8), vp.scaleLen(2.3));
    const hot_w = @max(@as(f32, 1.0), vp.scaleLen(1.1));

    const segments: usize = 9;
    var i: usize = 0;
    while (i < segments) : (i += 1) {
        const t0 = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(segments));
        const t1 = (@as(f32, @floatFromInt(i)) + 0.62) / @as(f32, @floatFromInt(segments));
        const a: ScreenPos = .{
            .x = p0.x + (p1.x - p0.x) * t0,
            .y = p0.y + (p1.y - p0.y) * t0,
        };
        const b: ScreenPos = .{
            .x = p0.x + (p1.x - p0.x) * t1,
            .y = p0.y + (p1.y - p0.y) * t1,
        };
        const fade = 1.0 - 0.55 * t0;
        try batch.drawLine(Layer.preview_arc, a, b, aura_w, st.kinetic_aura.mulAlpha(fade * 0.65));
        try batch.drawLine(Layer.preview_arc, a, b, core_w, st.kinetic_primary.mulAlpha(fade));
        try batch.drawLine(Layer.preview_arc, a, b, hot_w, st.kinetic_hot.mulAlpha(fade * 0.78));
    }

    // Crisp diamond reticle at the aim ray terminus.
    const tip_r = @max(@as(f32, 3.2), vp.scaleLen(4.2));
    try batch.drawCircle(Layer.preview_arc, p1, tip_r, st.kinetic_primary.mulAlpha(0.88), 4);
    try batch.drawCircle(Layer.preview_arc, p1, tip_r * 0.48, st.kinetic_hot, 4);
}

fn drawSniper(vp: ViewportTransform, snap: *const RenderSnapshot, st: *const RenderStyle, batch: *SortedBatch) !void {
    if (!snap.sniper.present) return;
    const tau = std.math.pi * 2.0;

    const body_pos = vp.toScreen(vecToWorld(snap.sniper.pos));
    const muzzle_world = physics.muzzlePosition(snap.sniper.pos, snap.sniper.aim_angle);
    const muzzle_pos = vp.toScreen(vecToWorld(muzzle_world));

    // Dual-rail Tron emitter barrel with white-hot inner channel.
    const barrel_w = @max(@as(f32, 4.5), vp.scaleLen(6.8));
    try batch.drawLine(Layer.sniper, body_pos, muzzle_pos, barrel_w + vp.scaleLen(3.5), st.player_primary.mulAlpha(0.32));
    try batch.drawLine(Layer.sniper, body_pos, muzzle_pos, barrel_w, st.player_primary);
    try batch.drawLine(Layer.sniper, body_pos, muzzle_pos, @max(@as(f32, 1.8), barrel_w * 0.42), st.player_hot);

    // Blazing diamond muzzle emitter node.
    const muz_r = @max(@as(f32, 3.0), vp.scaleLen(4.2));
    try batch.drawCircle(Layer.sniper, muzzle_pos, muz_r, st.player_primary, 4);
    try batch.drawCircle(Layer.sniper, muzzle_pos, muz_r * 0.52, st.player_hot, 4);

    // Cybernetic disc-launcher turret chassis.
    const r = vp.scaleLen(14.5);
    try batch.drawCircle(Layer.sniper, body_pos, r * 1.24, st.player_primary.mulAlpha(0.22), 24);
    try batch.drawCircle(Layer.sniper, body_pos, r, st.player_chassis, 24);
    try batch.drawRing(Layer.sniper, body_pos, @max(0.0, r - vp.scaleLen(2.8)), r, 0.0, tau, 28, st.player_primary);
    try batch.drawRing(Layer.sniper, body_pos, @max(0.0, r * 0.56 - vp.scaleLen(1.2)), r * 0.56, 0.0, tau, 20, st.player_hot.mulAlpha(0.75));
    try batch.drawCircle(Layer.sniper, body_pos, r * 0.30, st.player_hot, 4);

    // Precision Tron power calibration bar beneath turret.
    const power = std.math.clamp(snap.sniper.power, 0.0, 1.0);
    const bar_w = vp.scaleLen(46.0);
    const bar_h = @max(@as(f32, 4.5), vp.scaleLen(6.0));
    const bar_x = body_pos.x - bar_w * 0.5;
    const bar_y = body_pos.y + r + vp.scaleLen(9.0);
    try batch.drawRect(Layer.sniper, .{ .x = bar_x, .y = bar_y, .width = bar_w, .height = bar_h }, st.power_bar_bg);
    if (power > 0.001) {
        const fill_w = bar_w * power;
        try batch.drawRect(Layer.sniper, .{ .x = bar_x, .y = bar_y, .width = fill_w, .height = bar_h }, st.kinetic_primary);
        try batch.drawRect(Layer.sniper, .{ .x = bar_x, .y = bar_y, .width = fill_w, .height = @max(@as(f32, 1.0), bar_h * 0.32) }, st.kinetic_hot);
    }
    try batch.drawRectOutline(Layer.sniper, .{ .x = bar_x, .y = bar_y, .width = bar_w, .height = bar_h }, 1.0, st.power_bar_border);
    // Crisp 25% / 50% / 75% calibration notches.
    inline for ([_]f32{ 0.25, 0.5, 0.75 }) |frac| {
        const nx = bar_x + bar_w * frac;
        try batch.drawLine(Layer.sniper, .{ .x = nx, .y = bar_y }, .{ .x = nx, .y = bar_y + bar_h }, 1.0, st.power_bar_bg.mulAlpha(0.7));
    }
}

fn drawActiveProjectile(vp: ViewportTransform, snap: *const RenderSnapshot, st: *const RenderStyle, batch: *SortedBatch) !void {
    if (!snap.projectile.active) return;

    const tau = std.math.pi * 2.0;

    // Multi-layered Tron Light-Ribbon trail (wide aura + golden ribbon + white-hot core),
    // breaking cleanly across wormhole teleports via `breaks[i]`.
    const trail = snap.active_trail.slice();
    const breaks = snap.active_trail.breakSlice();
    if (trail.len >= 2) {
        const len_f: f32 = @floatFromInt(trail.len);
        var i: usize = 1;
        while (i < trail.len) : (i += 1) {
            if (breaks[i]) continue;
            const frac = @as(f32, @floatFromInt(i)) / len_f;
            const p0 = vp.toScreen(vecToWorld(trail[i - 1]));
            const p1 = vp.toScreen(vecToWorld(trail[i]));

            const aura_w = @max(@as(f32, 3.0), vp.scaleLen(3.5 + frac * 5.5));
            const mid_w = @max(@as(f32, 1.6), vp.scaleLen(1.6 + frac * 2.8));
            const core_w = @max(@as(f32, 0.9), vp.scaleLen(0.8 + frac * 1.4));

            try batch.drawLine(Layer.projectile, p0, p1, aura_w, st.kinetic_aura.mulAlpha(0.18 + frac * 0.82));
            try batch.drawLine(Layer.projectile, p0, p1, mid_w, st.kinetic_primary.mulAlpha(0.22 + frac * 0.78));
            try batch.drawLine(Layer.projectile, p0, p1, core_w, st.kinetic_hot.mulAlpha(0.15 + frac * 0.85));
        }
    }

    // Active shot: glowing Tron Identity Disc / razor-bright solar energy bolt.
    const p = vp.toScreen(vecToWorld(snap.projectile.pos));
    const outer_r = @max(@as(f32, 7.5), vp.scaleLen(11.0));
    const disc_r = @max(@as(f32, 4.8), vp.scaleLen(6.6));
    const core_r = @max(@as(f32, 2.6), vp.scaleLen(3.5));

    try batch.drawCircle(Layer.projectile, p, outer_r, st.kinetic_aura.mulAlpha(0.72), 20);
    try batch.drawCircle(Layer.projectile, p, disc_r, st.player_chassis, 20);
    try batch.drawRing(Layer.projectile, p, @max(0.0, disc_r - vp.scaleLen(2.2)), disc_r, 0.0, tau, 20, st.kinetic_primary);
    try batch.drawCircle(Layer.projectile, p, core_r, st.kinetic_hot, 16);
}

/// Comptime-typed pass constructor parameterized by the application's `FrameCtx` and `SchemaType`.
/// Renders the parallax starfield, warped grid, obstacles, sniper, and active projectile into `.scene_raw`
/// so `GravityLensPass` can optically distort both the starfield and grazing projectiles.
pub fn WorldPass(comptime FrameCtx: type, comptime SchemaType: type) type {
    return struct {
        pub fn run(
            ctx: *const FrameCtx,
            out: zrend.WriteTarget(.scene_raw, .{ .load = .clear, .clear_color = clear_color }),
            starfield: zrend.UseShader(SchemaType, .starfield),
            batch: *SortedBatch,
        ) !void {
            const scene_rect: Rect = .{
                .x = 0.0,
                .y = 0.0,
                .width = @floatFromInt(@max(out.width, 1)),
                .height = @floatFromInt(@max(out.height, 1)),
            };
            try drawSceneRaw(ctx.snapshot, starfield, .{
                .slot = scene_rect,
                .shake_offset = ctx.shake_offset,
                .display_time = ctx.display_time,
                .style = ctx.style,
                .editor_overlay = ctx.editor_overlay,
            }, batch);
        }
    };
}

/// Comptime-typed post-lensing overlay pass rendering Black Holes, White Holes, the crisp
/// arena perimeter frame, and optional editor gizmos onto `.scene` after `GravityLensPass`
/// so lethal event horizons, borders, and handles stay razor-sharp and hitbox-exact.
pub fn WellOverlayPass(comptime FrameCtx: type, comptime SchemaType: type) type {
    return struct {
        pub fn run(
            ctx: *const FrameCtx,
            out: zrend.WriteTarget(.scene, .{ .load = .load }),
            black_hole: zrend.UseShader(SchemaType, .black_hole),
            batch: *SortedBatch,
        ) !void {
            const scene_rect: Rect = .{
                .x = 0.0,
                .y = 0.0,
                .width = @floatFromInt(@max(out.width, 1)),
                .height = @floatFromInt(@max(out.height, 1)),
            };
            const editor_pixel_scale: f32 = if (ctx.playfield_slot) |pf|
                if (pf.width > 1.0) scene_rect.width / pf.width else 1.0
            else
                1.0;
            try drawWellOverlay(ctx.snapshot, black_hole, .{
                .slot = scene_rect,
                .shake_offset = ctx.shake_offset,
                .display_time = ctx.display_time,
                .style = ctx.style,
                .editor_overlay = ctx.editor_overlay,
                .editor_pixel_scale = editor_pixel_scale,
            }, batch);
        }
    };
}

test "WorldPass and WellOverlayPass render Hole 10 with all six obstacle types in minimal sorted batches" {
    const allocator = std.testing.allocator;
    const TestSchema = zrend.Schema(.{
        .shaders = .{
            .starfield = .{ .Uniforms = background.StarfieldUniforms },
            .black_hole = .{ .Uniforms = BlackHoleUniforms },
        },
    });
    const StarfieldBinding = zrend.UseShader(TestSchema, .starfield);
    const BlackHoleBinding = zrend.UseShader(TestSchema, .black_hole);

    var nb = zrend.NullBackend.init(allocator);
    defer nb.deinit();

    const sf_handle = try nb.createShader(.{});
    defer nb.destroyShader(sf_handle);
    const bh_handle = try nb.createShader(.{});
    defer nb.destroyShader(bh_handle);
    const sf_shader: StarfieldBinding = .{ .handle = sf_handle };
    const bh_shader: BlackHoleBinding = .{ .handle = bh_handle };

    var game = try gravity_sniper.Game.init(allocator, .{});
    defer game.deinit();
    var test_pack = try gravity_sniper.test_fixtures.createTestPack(allocator);
    defer test_pack.deinit(allocator);
    try game.setCoursePack(&test_pack);
    try game.startPractice(10);

    var batch = try SortedBatch.init(allocator, .{});
    defer batch.deinit();

    const snap = game.renderSnapshot();
    try std.testing.expectEqual(@as(usize, 2), snap.wellSlice().len); // 1 Black Hole + 1 White Hole
    try std.testing.expectEqual(@as(usize, 1), snap.reflectorSlice().len);
    try std.testing.expectEqual(@as(usize, 2), snap.speedZoneSlice().len);
    try std.testing.expectEqual(@as(usize, 1), snap.wormholeSlice().len);

    const slot: Rect = .{ .x = 0, .y = 48, .width = 1280, .height = 636 };

    nb.beginFrame(1280, 720);
    nb.beginPass(null, clear_color);
    batch.reset(nb.whiteTexture());
    try drawSceneRaw(snap, sf_shader, .{
        .slot = slot,
        .shake_offset = .{ 1.0, -0.5 },
        .display_time = 1.25,
    }, &batch);
    try batch.flush(&nb);
    nb.endPass();

    nb.beginPass(null, null);
    batch.reset(nb.whiteTexture());
    try drawWellOverlay(snap, bh_shader, .{
        .slot = slot,
        .display_time = 1.25,
    }, &batch);
    try batch.flush(&nb);
    nb.endPass();
    nb.endFrame();

    // Pass 1: starfield shader batch + untextured world batch = 2.
    // Pass 2: white hole untextured + black hole shader + arena perimeter untextured = 3 -> 5 total!
    try std.testing.expectEqual(@as(u32, 5), nb.stats.batch_count);
    const expected_uniforms: u32 = @intCast(
        zrend.backend.uniformFieldCount(background.StarfieldUniforms) +
            zrend.backend.uniformFieldCount(BlackHoleUniforms),
    );
    try std.testing.expectEqual(expected_uniforms, nb.stats.uniform_uploads);
    try std.testing.expect(nb.stats.triangle_count > 4000);
    try std.testing.expectEqual(@as(u32, 0), nb.unbalanced_scissor_passes);
    try std.testing.expectEqual(@as(u32, 0), nb.invalid_handle_uses);
    _ = grid;
}

test "WorldPass renders indestructible solid block (max_hp == 0) without HP diamond indicators" {
    const allocator = std.testing.allocator;
    const TestSchema = zrend.Schema(.{
        .shaders = .{
            .starfield = .{ .Uniforms = background.StarfieldUniforms },
        },
    });
    const StarfieldBinding = zrend.UseShader(TestSchema, .starfield);

    var nb = zrend.NullBackend.init(allocator);
    defer nb.deinit();
    const sf_handle = try nb.createShader(.{});
    defer nb.destroyShader(sf_handle);
    const sf_shader: StarfieldBinding = .{ .handle = sf_handle };

    var batch = try SortedBatch.init(allocator, .{});
    defer batch.deinit();

    const slot: Rect = .{ .x = 0, .y = 48, .width = 1280, .height = 636 };

    var snap_solid: RenderSnapshot = .{};
    snap_solid.blocks[0] = .{
        .pos = .{ .x = 600.0, .y = 360.0 },
        .half_extents = .{ .x = 14.0, .y = 32.0 },
        .hp = 0,
        .max_hp = 0,
    };
    snap_solid.block_count = 1;

    nb.beginFrame(1280, 720);
    nb.beginPass(null, clear_color);
    batch.reset(nb.whiteTexture());
    try drawSceneRaw(&snap_solid, sf_shader, .{ .slot = slot }, &batch);
    try batch.flush(&nb);
    nb.endPass();
    nb.endFrame();
    const solid_tris = nb.stats.triangle_count;

    var snap_hp2 = snap_solid;
    snap_hp2.blocks[0].hp = 2;
    snap_hp2.blocks[0].max_hp = 2;

    nb.beginFrame(1280, 720);
    nb.beginPass(null, clear_color);
    batch.reset(nb.whiteTexture());
    try drawSceneRaw(&snap_hp2, sf_shader, .{ .slot = slot }, &batch);
    try batch.flush(&nb);
    nb.endPass();
    nb.endFrame();
    const hp2_tris = nb.stats.triangle_count;

    // Each HP pip renders a 2-layer diamond (4 + 4 = 8 tris); 2 HP pips add 16 tris over solid block.
    try std.testing.expectEqual(solid_tris + 16, hp2_tris);
}

test "wellParallaxTilt points toward arena center, scales with strength, and stays bounded" {
    const center: types.Vec2 = .{ .x = types.WORLD_WIDTH * 0.5, .y = types.WORLD_HEIGHT * 0.5 };
    const zero_tilt = wellParallaxTilt(center, 0.5);
    try std.testing.expectEqual(@as(f32, 0.0), zero_tilt[0]);
    try std.testing.expectEqual(@as(f32, 0.0), zero_tilt[1]);

    // Well in upper-right quadrant tilts down-left (toward arena center: -x, +y).
    const off_well: types.Vec2 = .{ .x = 920.0, .y = 180.0 };
    const weak = wellParallaxTilt(off_well, 0.0);
    const strong = wellParallaxTilt(off_well, 1.0);
    try std.testing.expect(weak[0] < 0.0 and weak[1] > 0.0);
    try std.testing.expect(strong[0] < weak[0] and strong[1] > weak[1]);

    // Even at extreme corner coordinates, tilt stays strictly inside the monotonic shader bound (< 0.85).
    const corner = wellParallaxTilt(.{ .x = 0.0, .y = 0.0 }, 1.0);
    const corner_len = @sqrt(corner[0] * corner[0] + corner[1] * corner[1]);
    try std.testing.expect(corner[0] > 0.0 and corner[1] > 0.0);
    try std.testing.expect(corner_len < 0.85);
}
