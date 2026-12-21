//! Playfield render pass translating a read-only `RenderSnapshot` into `zrend.SortedBatch`.
//!
//! Renders the warped spacetime grid (inward black hole funnels + outward white hole domes),
//! left-boundary starting range & fixed tee marker, single previous ghost trail,
//! accelerator/decelerator speed zones, black & white holes, flat angled reflectors,
//! paired wormhole portals, solid walls, pulsing goals, straight gravity-free aim ray,
//! fixed-tee turret with power gauge, and active projectile with warp-clean trail.
const std = @import("std");
const gravity_sniper = @import("gravity_sniper");
const zrend = @import("zrend");
const grid = @import("grid.zig");

const types = gravity_sniper.types;
const physics = gravity_sniper.physics;
const RenderSnapshot = gravity_sniper.RenderSnapshot;

pub const Color = zrend.Color;
pub const Rect = zrend.Rect;
pub const WorldPos = zrend.WorldPos;
pub const ScreenPos = zrend.ScreenPos;
pub const ViewportTransform = zrend.ViewportTransform;
pub const SortedBatch = zrend.SortedBatch;

pub const clear_color = Color.rgb(6, 9, 20);

/// Typed per-well shader uniforms for Gravity Sniper's procedural GLSL black hole wells.
pub const BlackHoleUniforms = struct {
    u_time: f32,
    u_strength: f32,
    u_seed: f32,
    u_moving: f32,
};

/// Half-extent of each black hole's shader quad in `core_radius` units.
/// Must match `QUAD_RADIUS_MULT` in `assets/shaders/black_hole.fs`.
pub const BLACK_HOLE_QUAD_RADIUS_MULT: f32 = 3.0;

/// Explicit back-to-front draw layers for `WorldPass`.
pub const Layer = struct {
    pub const arena_bg: u16 = 0;
    pub const warped_grid: u16 = 10;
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

/// Emits all playfield visuals for `snap` into `batch`.
pub fn drawWorld(
    snap: *const RenderSnapshot,
    slot: Rect,
    shake_offset: [2]f32,
    display_time: f32,
    black_hole_shader: anytype,
    batch: *SortedBatch,
) !void {
    if (slot.width <= 2.0 or slot.height <= 2.0) return;
    const vp = fitPlayfield(slot, shake_offset);

    batch.setScissor(slot);
    defer batch.setScissor(null);

    const arena_rect = vp.drawRect();
    try batch.drawRect(Layer.arena_bg, arena_rect, Color.rgb(9, 13, 26));

    try drawWarpedGrid(vp, snap, batch);
    try drawSpeedZones(vp, snap, display_time, batch);
    try drawTeeBoundary(vp, snap, batch);
    try drawGhostTrails(vp, snap, batch);
    try drawWormholes(vp, snap, display_time, batch);
    try drawGravityWells(vp, snap, display_time, black_hole_shader, batch);
    try drawBlocks(vp, snap, batch);
    try drawReflectors(vp, snap, batch);
    try drawTargets(vp, snap, batch);
    try drawAimRay(vp, snap, batch);
    try drawSniper(vp, snap, batch);
    try drawActiveProjectile(vp, snap, batch);

    try batch.drawRectOutline(
        Layer.arena_border,
        arena_rect,
        @max(@as(f32, 1.5), vp.scaleLen(2.0)),
        Color.rgba(52, 94, 158, 210),
    );
}

fn drawWarpedGrid(vp: ViewportTransform, snap: *const RenderSnapshot, batch: *SortedBatch) !void {
    const wells = snap.wellSlice();
    const cols: usize = @intFromFloat(types.WORLD_WIDTH / grid.GRID_LINE_STEP);
    const rows: usize = @intFromFloat(types.WORLD_HEIGHT / grid.GRID_LINE_STEP);
    const samples_x: usize = @intFromFloat(types.WORLD_WIDTH / grid.GRID_SAMPLE_STEP);
    const samples_y: usize = @intFromFloat(types.WORLD_HEIGHT / grid.GRID_SAMPLE_STEP);
    const line_w = @max(@as(f32, 1.0), vp.scaleLen(1.15));

    for (1..cols) |ci| {
        const gx = @as(f32, @floatFromInt(ci)) * grid.GRID_LINE_STEP;
        var prev = grid.projectGridVertex(.{ .x = gx, .y = 0.0 }, wells, snap.gravity);
        var prev_screen = vp.toScreen(prev.pos);

        for (1..samples_y + 1) |sy| {
            const gy = @min(@as(f32, @floatFromInt(sy)) * grid.GRID_SAMPLE_STEP, types.WORLD_HEIGHT);
            const curr = grid.projectGridVertex(.{ .x = gx, .y = gy }, wells, snap.gravity);
            const curr_screen = vp.toScreen(curr.pos);
            const col = grid.gridDepthColor((prev.depth + curr.depth) * 0.5);
            try batch.drawLine(Layer.warped_grid, prev_screen, curr_screen, line_w, col);
            prev = curr;
            prev_screen = curr_screen;
        }
    }

    for (1..rows) |ri| {
        const gy = @as(f32, @floatFromInt(ri)) * grid.GRID_LINE_STEP;
        var prev = grid.projectGridVertex(.{ .x = 0.0, .y = gy }, wells, snap.gravity);
        var prev_screen = vp.toScreen(prev.pos);

        for (1..samples_x + 1) |sx| {
            const gx = @min(@as(f32, @floatFromInt(sx)) * grid.GRID_SAMPLE_STEP, types.WORLD_WIDTH);
            const curr = grid.projectGridVertex(.{ .x = gx, .y = gy }, wells, snap.gravity);
            const curr_screen = vp.toScreen(curr.pos);
            const col = grid.gridDepthColor((prev.depth + curr.depth) * 0.5);
            try batch.drawLine(Layer.warped_grid, prev_screen, curr_screen, line_w, col);
            prev = curr;
            prev_screen = curr_screen;
        }
    }
}

fn drawSpeedZones(vp: ViewportTransform, snap: *const RenderSnapshot, display_time: f32, batch: *SortedBatch) !void {
    const zones = snap.speedZoneSlice();
    if (zones.len == 0) return;

    const tau = std.math.pi * 2.0;
    const pulse = 0.5 + 0.5 * @sin(display_time * 3.5);

    for (zones) |z| {
        const is_accel = (z.kind == .accelerator);
        const fill_col = if (is_accel) Color.rgba(34, 214, 168, 42) else Color.rgba(232, 134, 52, 46);
        const rim_col = if (is_accel) Color.rgba(78, 248, 200, 175) else Color.rgba(255, 168, 86, 175);
        const inner_col = if (is_accel) Color.rgba(110, 255, 224, 110) else Color.rgba(255, 194, 118, 110);

        switch (z.shape) {
            .circle => |rad| {
                const c = vp.toScreen(vecToWorld(z.pos));
                const r = vp.scaleLen(rad);
                try batch.drawCircle(Layer.speed_zones, c, r, fill_col, 32);
                try batch.drawCircleOutline(Layer.speed_zones, c, r, @max(@as(f32, 1.5), vp.scaleLen(2.0)), rim_col, 32);

                // Expanding ring for accelerator, contracting ring for decelerator.
                const ring_t = @mod(display_time * 0.75, 1.0);
                const anim_frac = if (is_accel) (0.25 + ring_t * 0.70) else (0.95 - ring_t * 0.70);
                try batch.drawCircleOutline(Layer.speed_zones, c, r * anim_frac, @max(@as(f32, 1.0), vp.scaleLen(1.5)), inner_col, 24);

                // Subtle center glyph: '+' / chevron-like speed cue for accel, '-' for decel.
                const g = vp.scaleLen(10.0) * (0.92 + 0.08 * pulse);
                try batch.drawLine(Layer.speed_zones, .{ .x = c.x - g, .y = c.y }, .{ .x = c.x + g, .y = c.y }, 2.0, rim_col);
                if (is_accel) {
                    try batch.drawLine(Layer.speed_zones, .{ .x = c.x, .y = c.y - g }, .{ .x = c.x, .y = c.y + g }, 2.0, rim_col);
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
                try batch.drawRectOutline(Layer.speed_zones, rect, @max(@as(f32, 1.5), vp.scaleLen(2.0)), rim_col);
            },
        }
        _ = tau;
    }
}

fn drawTeeBoundary(vp: ViewportTransform, snap: *const RenderSnapshot, batch: *SortedBatch) !void {
    // Subtle left starting boundary range indicator.
    const top = vp.toScreen(.{ .x = types.SNIPER_RAIL_X, .y = types.SNIPER_MIN_Y });
    const bot = vp.toScreen(.{ .x = types.SNIPER_RAIL_X, .y = types.SNIPER_MAX_Y });
    try batch.drawLine(Layer.sniper_rail, top, bot, @max(@as(f32, 1.5), vp.scaleLen(2.0)), Color.rgba(40, 74, 118, 125));

    const cap_half = vp.scaleLen(8.0);
    const cap_col = Color.rgba(76, 138, 206, 165);
    try batch.drawLine(Layer.sniper_rail, .{ .x = top.x - cap_half, .y = top.y }, .{ .x = top.x + cap_half, .y = top.y }, 1.5, cap_col);
    try batch.drawLine(Layer.sniper_rail, .{ .x = bot.x - cap_half, .y = bot.y }, .{ .x = bot.x + cap_half, .y = bot.y }, 1.5, cap_col);

    // Fixed tee pad marker around the locked launch location.
    if (snap.sniper.present) {
        const tee = vp.toScreen(.{ .x = types.SNIPER_RAIL_X, .y = snap.sniper.tee_y });
        const pad_r = vp.scaleLen(21.0);
        try batch.drawCircleOutline(Layer.sniper_rail, tee, pad_r, @max(@as(f32, 1.5), vp.scaleLen(2.0)), Color.rgba(96, 212, 255, 160), 24);
    }
}

fn wormholeColor(pair_id: u8) Color {
    return switch (pair_id % 4) {
        0 => Color.rgb(64, 212, 255),
        1 => Color.rgb(255, 148, 66),
        2 => Color.rgb(184, 118, 255),
        else => Color.rgb(104, 246, 178),
    };
}

fn drawWormholes(vp: ViewportTransform, snap: *const RenderSnapshot, display_time: f32, batch: *SortedBatch) !void {
    const pairs = snap.wormholeSlice();
    if (pairs.len == 0) return;

    const tau = std.math.pi * 2.0;

    for (pairs) |wh| {
        const col = wormholeColor(wh.pair_id);
        const pa = vp.toScreen(vecToWorld(wh.pos_a));
        const pb = vp.toScreen(vecToWorld(wh.pos_b));
        const r = vp.scaleLen(wh.radius);

        // Faint tether line hinting which two portals are linked.
        try batch.drawLine(Layer.wormholes, pa, pb, @max(@as(f32, 1.0), vp.scaleLen(1.2)), col.mulAlpha(0.22));

        const spin = @mod(display_time * 2.2, tau);
        for ([_]ScreenPos{ pa, pb }) |c| {
            try batch.drawCircle(Layer.wormholes, c, r * 1.18, col.mulAlpha(0.18), 24);
            try batch.drawCircle(Layer.wormholes, c, r * 0.72, Color.rgba(10, 14, 34, 235), 24);
            try batch.drawRing(Layer.wormholes, c, @max(0.0, r - vp.scaleLen(3.5)), r, 0.0, tau, 28, col);
            // Rotating arc segment to telegraph active portal vortex.
            try batch.drawRing(Layer.wormholes, c, @max(0.0, r * 0.62), r * 0.78, spin, spin + 2.2, 16, Color.rgba(240, 250, 255, 220));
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

fn drawGravityWells(
    vp: ViewportTransform,
    snap: *const RenderSnapshot,
    display_time: f32,
    black_hole_shader: anytype,
    batch: *SortedBatch,
) !void {
    const wells = snap.wellSlice();
    if (wells.len == 0) return;

    const tau = std.math.pi * 2.0;

    // 1. Draw repulsive White Holes (untextured luminous repulsive core + radiating halo).
    for (wells) |w| {
        if (!w.isWhiteHole()) continue;
        const c = vp.toScreen(vecToWorld(w.pos));
        const core_r = vp.scaleLen(w.core_radius);
        const pulse = 1.0 + 0.06 * @sin(display_time * 4.5);

        try batch.drawCircle(Layer.gravity_wells, c, core_r * 2.1 * pulse, Color.rgba(104, 232, 255, 34), 32);
        try batch.drawCircle(Layer.gravity_wells, c, core_r * 1.45, Color.rgba(168, 244, 255, 68), 28);
        try batch.drawCircle(Layer.gravity_wells, c, core_r, Color.rgba(232, 250, 255, 245), 28);
        try batch.drawRing(Layer.gravity_wells, c, @max(0.0, core_r - vp.scaleLen(3.0)), core_r + vp.scaleLen(1.5), 0.0, tau, 28, Color.rgb(112, 234, 255));
        try batch.drawCircle(Layer.gravity_wells, c, core_r * 0.42, Color.rgb(255, 255, 255), 16);
    }

    // 2. Draw attractive Black Holes with the procedural black_hole shader.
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

fn drawReflectors(vp: ViewportTransform, snap: *const RenderSnapshot, batch: *SortedBatch) !void {
    const reflectors = snap.reflectorSlice();
    if (reflectors.len == 0) return;

    for (reflectors) |ref| {
        const dx = @cos(ref.angle) * ref.half_length;
        const dy = @sin(ref.angle) * ref.half_length;
        const p0 = vp.toScreen(.{ .x = ref.pos.x - dx, .y = ref.pos.y - dy });
        const p1 = vp.toScreen(.{ .x = ref.pos.x + dx, .y = ref.pos.y + dy });
        const thick = @max(@as(f32, 3.5), vp.scaleLen(ref.thickness * 2.0));

        // Outer metallic glow + bright mirror core + end caps.
        try batch.drawLine(Layer.reflectors, p0, p1, thick + vp.scaleLen(4.0), Color.rgba(116, 228, 255, 95));
        try batch.drawLine(Layer.reflectors, p0, p1, thick, Color.rgb(228, 246, 255));
        try batch.drawCircle(Layer.reflectors, p0, thick * 0.55, Color.rgb(120, 232, 255), 12);
        try batch.drawCircle(Layer.reflectors, p1, thick * 0.55, Color.rgb(120, 232, 255), 12);
    }
}

fn drawBlocks(vp: ViewportTransform, snap: *const RenderSnapshot, batch: *SortedBatch) !void {
    const blocks = snap.blockSlice();
    if (blocks.len == 0) return;

    const border_w = @max(@as(f32, 1.5), vp.scaleLen(2.0));

    for (blocks) |b| {
        const tl = vp.toScreen(.{
            .x = b.pos.x - b.half_extents.x,
            .y = b.pos.y - b.half_extents.y,
        });
        const w = vp.scaleLen(b.half_extents.x * 2.0);
        const h = vp.scaleLen(b.half_extents.y * 2.0);
        const rect: Rect = .{ .x = tl.x, .y = tl.y, .width = w, .height = h };

        const fill_col: Color = if (b.max_hp == 0)
            Color.rgba(68, 78, 96, 240)
        else if (b.hp >= 3)
            Color.rgba(60, 88, 152, 235)
        else if (b.hp == 2)
            Color.rgba(52, 118, 138, 235)
        else if (b.max_hp > 1)
            Color.rgba(196, 86, 56, 235)
        else
            Color.rgba(148, 98, 52, 230);

        const border_col: Color = if (b.is_moving)
            Color.rgba(120, 236, 255, 245)
        else if (b.max_hp == 0)
            Color.rgba(176, 194, 218, 240)
        else if (b.hp >= 3)
            Color.rgba(144, 188, 255, 235)
        else if (b.hp == 2)
            Color.rgba(116, 224, 236, 230)
        else
            Color.rgba(255, 184, 102, 235);

        try batch.drawRect(Layer.blocks, rect, fill_col);
        try batch.drawRectOutline(Layer.blocks, rect, border_w, border_col);

        const max_pips: usize = @min(@as(usize, b.max_hp), 4);
        if (max_pips > 0) {
            const pip_r = @max(@as(f32, 2.0), @min(vp.scaleLen(3.0), @min(w, h) * 0.16));
            const horizontal = w >= h;
            const span = (if (horizontal) w else h) * 0.52;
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
                const pip_col = if (alive)
                    Color.rgba(248, 252, 255, 235)
                else
                    Color.rgba(22, 28, 44, 190);
                try batch.drawCircle(Layer.blocks, .{ .x = px, .y = py }, pip_r, pip_col, 10);
            }
        }
    }
}

fn drawTargets(vp: ViewportTransform, snap: *const RenderSnapshot, batch: *SortedBatch) !void {
    const targets = snap.targetSlice();
    if (targets.len == 0) return;

    const tau = std.math.pi * 2.0;
    const pulse = 1.0 + 0.08 * @sin(snap.stage_time * 5.0);

    for (targets) |tgt| {
        const c = vp.toScreen(vecToWorld(tgt.pos));
        const r = vp.scaleLen(tgt.radius);

        try batch.drawCircle(Layer.target, c, r * 1.25 * pulse, Color.rgba(54, 242, 158, 36), 32);
        try batch.drawCircle(Layer.target, c, r, Color.rgba(20, 62, 48, 235), 32);
        try batch.drawRing(Layer.target, c, @max(0.0, r - vp.scaleLen(3.5)), r, 0.0, tau, 32, Color.rgb(72, 248, 166));
        try batch.drawRing(Layer.target, c, @max(0.0, r * 0.52 - vp.scaleLen(2.5)), r * 0.52, 0.0, tau, 24, Color.rgba(240, 255, 246, 230));
        try batch.drawCircle(Layer.target, c, @max(@as(f32, 2.5), r * 0.2), Color.rgb(255, 94, 112), 16);
    }
}

fn drawGhostTrails(vp: ViewportTransform, snap: *const RenderSnapshot, batch: *SortedBatch) !void {
    const ghosts = snap.ghostSlice();
    if (ghosts.len == 0) return;

    const line_w = @max(@as(f32, 1.0), vp.scaleLen(1.6));
    const col = Color.rgba(152, 186, 232, 82);

    for (ghosts) |*trail| {
        const pts = trail.slice();
        const breaks = trail.breakSlice();
        if (pts.len < 2) continue;

        var i: usize = 1;
        while (i < pts.len) : (i += 1) {
            if (breaks[i]) continue;
            try batch.drawLine(Layer.ghost_trails, vp.toScreen(vecToWorld(pts[i - 1])), vp.toScreen(vecToWorld(pts[i])), line_w, col);
        }
    }
}

/// Draws the universal straight, gravity-free, power-scaled aim ray.
fn drawAimRay(vp: ViewportTransform, snap: *const RenderSnapshot, batch: *SortedBatch) !void {
    const pts = snap.previewSlice();
    if (pts.len < 2) return;

    const p0 = vp.toScreen(vecToWorld(pts[0]));
    const p1 = vp.toScreen(vecToWorld(pts[1]));
    const col = Color.rgba(255, 214, 102, 205);
    const line_w = @max(@as(f32, 2.0), vp.scaleLen(2.5));

    // Render straight dashed laser segments along the gravity-free ray.
    const segments: usize = 8;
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
        try batch.drawLine(Layer.preview_arc, a, b, line_w, col.mulAlpha(fade));
    }
    try batch.drawCircle(Layer.preview_arc, p1, @max(@as(f32, 2.5), vp.scaleLen(3.2)), col.mulAlpha(0.7), 12);
}

fn drawSniper(vp: ViewportTransform, snap: *const RenderSnapshot, batch: *SortedBatch) !void {
    if (!snap.sniper.present) return;
    const tau = std.math.pi * 2.0;

    const body_pos = vp.toScreen(vecToWorld(snap.sniper.pos));
    const muzzle_world = physics.muzzlePosition(snap.sniper.pos, snap.sniper.aim_angle);
    const muzzle_pos = vp.toScreen(vecToWorld(muzzle_world));

    const accent = Color.rgb(82, 214, 255);

    try batch.drawLine(Layer.sniper, body_pos, muzzle_pos, @max(@as(f32, 3.5), vp.scaleLen(6.0)), Color.rgb(216, 230, 250));
    try batch.drawCircle(Layer.sniper, muzzle_pos, @max(@as(f32, 2.5), vp.scaleLen(3.5)), accent, 12);

    const r = vp.scaleLen(14.0);
    try batch.drawCircle(Layer.sniper, body_pos, r, Color.rgb(24, 36, 62), 24);
    try batch.drawRing(Layer.sniper, body_pos, @max(0.0, r - vp.scaleLen(3.0)), r, 0.0, tau, 24, accent);
    try batch.drawCircle(Layer.sniper, body_pos, r * 0.35, accent, 16);

    const power = std.math.clamp(snap.sniper.power, 0.0, 1.0);
    const bar_w = vp.scaleLen(44.0);
    const bar_h = @max(@as(f32, 4.0), vp.scaleLen(6.0));
    const bar_x = body_pos.x - bar_w * 0.5;
    const bar_y = body_pos.y + r + vp.scaleLen(8.0);
    try batch.drawRect(Layer.sniper, .{ .x = bar_x, .y = bar_y, .width = bar_w, .height = bar_h }, Color.rgba(18, 26, 46, 225));
    try batch.drawRect(Layer.sniper, .{ .x = bar_x, .y = bar_y, .width = bar_w * power, .height = bar_h }, Color.rgb(255, 212, 92));
    try batch.drawRectOutline(Layer.sniper, .{ .x = bar_x, .y = bar_y, .width = bar_w, .height = bar_h }, 1.0, Color.rgba(96, 160, 228, 170));
}

fn drawActiveProjectile(vp: ViewportTransform, snap: *const RenderSnapshot, batch: *SortedBatch) !void {
    if (!snap.projectile.active) return;

    const trail = snap.active_trail.slice();
    const breaks = snap.active_trail.breakSlice();
    if (trail.len >= 2) {
        var i: usize = 1;
        while (i < trail.len) : (i += 1) {
            if (breaks[i]) continue;
            const frac = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(trail.len));
            const alpha: u8 = @intFromFloat(std.math.clamp(40.0 + frac * 200.0, 40.0, 240.0));
            try batch.drawLine(
                Layer.projectile,
                vp.toScreen(vecToWorld(trail[i - 1])),
                vp.toScreen(vecToWorld(trail[i])),
                @max(@as(f32, 1.5), vp.scaleLen(1.5 + frac * 2.5)),
                Color.rgba(255, 232, 128, alpha),
            );
        }
    }

    const p = vp.toScreen(vecToWorld(snap.projectile.pos));
    try batch.drawCircle(Layer.projectile, p, @max(@as(f32, 6.0), vp.scaleLen(9.5)), Color.rgba(255, 204, 82, 80), 20);
    try batch.drawCircle(Layer.projectile, p, @max(@as(f32, 3.5), vp.scaleLen(5.0)), Color.rgb(255, 248, 210), 16);
}

/// Comptime-typed pass constructor parameterized by the application's `FrameCtx` and `SchemaType`.
/// Renders the entire Cosmic Golf playfield into the offscreen `.scene` render target.
pub fn WorldPass(comptime FrameCtx: type, comptime SchemaType: type) type {
    return struct {
        pub fn run(
            ctx: *const FrameCtx,
            out: zrend.WriteTarget(.scene, .{ .load = .clear, .clear_color = clear_color }),
            black_hole: zrend.UseShader(SchemaType, .black_hole),
            batch: *SortedBatch,
        ) !void {
            const scene_rect: Rect = .{
                .x = 0.0,
                .y = 0.0,
                .width = @floatFromInt(@max(out.width, 1)),
                .height = @floatFromInt(@max(out.height, 1)),
            };
            try drawWorld(ctx.snapshot, scene_rect, ctx.shake_offset, ctx.display_time, black_hole, batch);
        }
    };
}

test "WorldPass renders Hole 10 with all six obstacle types in minimal sorted batches" {
    const allocator = std.testing.allocator;
    const TestSchema = zrend.Schema(.{
        .shaders = .{
            .black_hole = .{ .Uniforms = BlackHoleUniforms },
        },
    });
    const BlackHoleBinding = zrend.UseShader(TestSchema, .black_hole);

    var nb = zrend.NullBackend.init(allocator);
    defer nb.deinit();

    const bh_handle = try nb.createShader(.{});
    defer nb.destroyShader(bh_handle);
    const bh_shader: BlackHoleBinding = .{ .handle = bh_handle };

    var game = try gravity_sniper.Game.init(allocator, .{});
    defer game.deinit();
    try game.startPractice(10);

    var batch = try SortedBatch.init(allocator, .{});
    defer batch.deinit();

    const snap = game.renderSnapshot();
    try std.testing.expectEqual(@as(usize, 2), snap.wellSlice().len); // 1 Black Hole + 1 White Hole
    try std.testing.expectEqual(@as(usize, 1), snap.reflectorSlice().len);
    try std.testing.expectEqual(@as(usize, 2), snap.speedZoneSlice().len);
    try std.testing.expectEqual(@as(usize, 1), snap.wormholeSlice().len);

    nb.beginFrame(1280, 720);
    nb.beginPass(null, clear_color);
    batch.reset(nb.whiteTexture());
    try drawWorld(snap, .{ .x = 0, .y = 48, .width = 1280, .height = 636 }, .{ 0, 0 }, 1.25, bh_shader, &batch);
    try batch.flush(&nb);
    nb.endPass();
    nb.endFrame();

    // 1 black hole shader batch + pre/post untextured batches = 3 total batches!
    try std.testing.expectEqual(@as(u32, 3), nb.stats.batch_count);
    try std.testing.expectEqual(@as(u32, 4), nb.stats.uniform_uploads);
    try std.testing.expect(nb.stats.triangle_count > 4000);
    try std.testing.expectEqual(@as(u32, 0), nb.unbalanced_scissor_passes);
    try std.testing.expectEqual(@as(u32, 0), nb.invalid_handle_uses);
    _ = grid;
}

test "WorldPass renders indestructible solid block (max_hp == 0) without HP pip circles" {
    const allocator = std.testing.allocator;
    const TestSchema = zrend.Schema(.{
        .shaders = .{
            .black_hole = .{ .Uniforms = BlackHoleUniforms },
        },
    });
    const BlackHoleBinding = zrend.UseShader(TestSchema, .black_hole);

    var nb = zrend.NullBackend.init(allocator);
    defer nb.deinit();
    const bh_handle = try nb.createShader(.{});
    defer nb.destroyShader(bh_handle);
    const bh_shader: BlackHoleBinding = .{ .handle = bh_handle };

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
    try drawWorld(&snap_solid, slot, .{ 0, 0 }, 0.0, bh_shader, &batch);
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
    try drawWorld(&snap_hp2, slot, .{ 0, 0 }, 0.0, bh_shader, &batch);
    try batch.flush(&nb);
    nb.endPass();
    nb.endFrame();
    const hp2_tris = nb.stats.triangle_count;

    try std.testing.expectEqual(solid_tris + 20, hp2_tris);
}
