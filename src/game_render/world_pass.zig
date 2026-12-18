//! Playfield render pass translating a read-only `RenderSnapshot` into `zrend.SortedBatch`.
//!
//! Renders the warped gravity grid, sniper rail, single previous ghost trail, procedural
//! black hole gravity wells, static & moving destructible blocks with HP visuals, multiple
//! pulsing targets, difficulty-scaled preview arc, sniper turret with pre-set power gauge,
//! and active projectile into minimal sorted mesh batches.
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
    pub const sniper_rail: u16 = 20;
    pub const ghost_trails: u16 = 30;
    pub const gravity_wells: u16 = 40;
    pub const blocks: u16 = 45;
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
/// inside Clay's `playfield_slot`, with optional screen-space shake offset.
pub fn fitPlayfield(slot: Rect, shake_offset: [2]f32) ViewportTransform {
    return ViewportTransform.fitBox(slot, types.WORLD_WIDTH, types.WORLD_HEIGHT)
        .withOffset(shake_offset[0], shake_offset[1]);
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

    // Clip to playfield slot so subtle screen shake never spills over HUD bars.
    batch.setScissor(slot);
    defer batch.setScissor(null);

    const arena_rect = vp.drawRect();
    try batch.drawRect(Layer.arena_bg, arena_rect, Color.rgb(9, 13, 26));

    try drawWarpedGrid(vp, snap, batch);
    try drawSniperRail(vp, batch);
    try drawGhostTrails(vp, snap, batch);
    try drawGravityWells(vp, snap, display_time, black_hole_shader, batch);
    try drawBlocks(vp, snap, batch);
    try drawTargets(vp, snap, batch);
    try drawPreviewArc(vp, snap, batch);
    try drawSniper(vp, snap, batch);
    try drawActiveProjectile(vp, snap, batch);

    // Outer boundary frame reminding the player edges do not bounce.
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

fn drawSniperRail(vp: ViewportTransform, batch: *SortedBatch) !void {
    const top = vp.toScreen(.{ .x = types.SNIPER_RAIL_X, .y = types.SNIPER_MIN_Y });
    const bot = vp.toScreen(.{ .x = types.SNIPER_RAIL_X, .y = types.SNIPER_MAX_Y });
    try batch.drawLine(Layer.sniper_rail, top, bot, @max(@as(f32, 2.0), vp.scaleLen(3.0)), Color.rgba(46, 86, 138, 180));

    const cap_half = vp.scaleLen(10.0);
    const cap_col = Color.rgba(88, 156, 228, 220);
    try batch.drawLine(Layer.sniper_rail, .{ .x = top.x - cap_half, .y = top.y }, .{ .x = top.x + cap_half, .y = top.y }, 2.0, cap_col);
    try batch.drawLine(Layer.sniper_rail, .{ .x = bot.x - cap_half, .y = bot.y }, .{ .x = bot.x + cap_half, .y = bot.y }, 2.0, cap_col);
}

fn wellSeed(run_seed: u64, stage_index: u32, well_index: usize) f32 {
    var h: u64 = run_seed ^
        (@as(u64, stage_index) *% 0x9E37_79B9_7F4A_7C15) ^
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

    defer black_hole_shader.unbind(batch) catch {};

    for (wells, 0..) |w, idx| {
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
            .u_seed = wellSeed(snap.run_seed, snap.stage_index, idx),
            .u_moving = if (w.is_moving) 1.0 else 0.0,
        });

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

        // Color reflects armored indestructible state (max_hp == 0) or remaining HP and damage.
        const fill_col: Color = if (b.max_hp == 0)
            Color.rgba(68, 78, 96, 240)
        else if (b.hp >= 3)
            Color.rgba(60, 88, 152, 235)
        else if (b.hp == 2)
            Color.rgba(52, 118, 138, 235)
        else if (b.max_hp > 1)
            Color.rgba(196, 86, 56, 235) // damaged down to 1 HP
        else
            Color.rgba(148, 98, 52, 230); // fragile 1 HP block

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

        // Moving blocks get a subtle inner halo frame to telegraph motion.
        if (b.is_moving) {
            const inset = @max(@as(f32, 2.5), vp.scaleLen(3.2));
            if (w > inset * 2.0 + 2.0 and h > inset * 2.0 + 2.0) {
                try batch.drawRectOutline(
                    Layer.blocks,
                    .{
                        .x = rect.x + inset,
                        .y = rect.y + inset,
                        .width = rect.width - inset * 2.0,
                        .height = rect.height - inset * 2.0,
                    },
                    @max(@as(f32, 1.0), vp.scaleLen(1.2)),
                    Color.rgba(164, 246, 255, 155),
                );
            }
        }

        // Draw HP pips aligned along the block's major axis.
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
    for (ghosts, 0..) |*trail, idx| {
        const pts = trail.slice();
        if (pts.len < 2) continue;

        const recency = @as(f32, @floatFromInt(idx + 1)) / @as(f32, @floatFromInt(ghosts.len));
        const base_alpha: f32 = if (snap.difficulty == .master) 45.0 else 42.0 + recency * 58.0;
        const col = Color.rgba(152, 186, 232, @intFromFloat(base_alpha));

        var i: usize = 1;
        while (i < pts.len) : (i += 1) {
            try batch.drawLine(Layer.ghost_trails, vp.toScreen(vecToWorld(pts[i - 1])), vp.toScreen(vecToWorld(pts[i])), line_w, col);
        }
    }
}

fn drawPreviewArc(vp: ViewportTransform, snap: *const RenderSnapshot, batch: *SortedBatch) !void {
    const pts = snap.previewSlice();
    if (pts.len < 2) return;

    const base_col: Color = switch (snap.difficulty) {
        .cadet => switch (snap.preview_outcome) {
            .hit_target => Color.rgba(86, 252, 168, 215),
            .block_destroyed => Color.rgba(255, 204, 86, 210),
            .hit_block => Color.rgba(244, 152, 76, 205),
            .hit_well => Color.rgba(255, 110, 122, 190),
            .hit_solid => Color.rgba(186, 206, 228, 210),
            else => Color.rgba(100, 216, 255, 195),
        },
        .sniper => Color.rgba(100, 216, 255, 180),
        .master => Color.rgba(255, 214, 102, 195),
        .blind => return,
    };

    if (snap.difficulty == .master) {
        try batch.drawLine(
            Layer.preview_arc,
            vp.toScreen(vecToWorld(pts[0])),
            vp.toScreen(vecToWorld(pts[1])),
            @max(@as(f32, 2.0), vp.scaleLen(2.6)),
            base_col,
        );
        return;
    }

    const line_w = @max(@as(f32, 1.5), vp.scaleLen(2.2));
    for (pts, 0..) |pt, i| {
        if (i == 0) continue;
        if (i % 2 == 1) {
            const fade = 1.0 - 0.55 * (@as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(pts.len)));
            const seg_col = base_col.mulAlpha(fade);
            try batch.drawLine(Layer.preview_arc, vp.toScreen(vecToWorld(pts[i - 1])), vp.toScreen(vecToWorld(pt)), line_w, seg_col);
        }
    }

    if (snap.difficulty == .cadet and (snap.preview_outcome == .hit_target or
        snap.preview_outcome == .hit_block or
        snap.preview_outcome == .block_destroyed or
        snap.preview_outcome == .hit_well or
        snap.preview_outcome == .hit_solid))
    {
        const end_pt = vp.toScreen(vecToWorld(pts[pts.len - 1]));
        try batch.drawCircleOutline(
            Layer.preview_arc,
            end_pt,
            @max(@as(f32, 4.0), vp.scaleLen(6.5)),
            @max(@as(f32, 1.5), vp.scaleLen(1.8)),
            base_col,
            20,
        );
    }
}

fn drawSniper(vp: ViewportTransform, snap: *const RenderSnapshot, batch: *SortedBatch) !void {
    if (!snap.sniper.present) return;
    const tau = std.math.pi * 2.0;

    const body_pos = vp.toScreen(vecToWorld(snap.sniper.pos));
    const muzzle_world = physics.muzzlePosition(snap.sniper.pos, snap.sniper.aim_angle);
    const muzzle_pos = vp.toScreen(vecToWorld(muzzle_world));

    const accent = Color.rgb(82, 214, 255);

    // Barrel
    try batch.drawLine(Layer.sniper, body_pos, muzzle_pos, @max(@as(f32, 3.5), vp.scaleLen(6.0)), Color.rgb(216, 230, 250));
    try batch.drawCircle(Layer.sniper, muzzle_pos, @max(@as(f32, 2.5), vp.scaleLen(3.5)), accent, 12);

    // Turret chassis
    const r = vp.scaleLen(14.0);
    try batch.drawCircle(Layer.sniper, body_pos, r, Color.rgb(24, 36, 62), 24);
    try batch.drawRing(Layer.sniper, body_pos, @max(0.0, r - vp.scaleLen(3.0)), r, 0.0, tau, 24, accent);
    try batch.drawCircle(Layer.sniper, body_pos, r * 0.35, accent, 16);

    // On-sniper pre-set power gauge bar right below the turret.
    const power = std.math.clamp(snap.sniper.power, 0.0, 1.0);
    const bar_w = vp.scaleLen(44.0);
    const bar_h = @max(@as(f32, 4.0), vp.scaleLen(6.0));
    const bar_x = body_pos.x - bar_w * 0.5;
    const bar_y = body_pos.y + r + vp.scaleLen(8.0);
    try batch.drawRect(Layer.sniper, .{ .x = bar_x, .y = bar_y, .width = bar_w, .height = bar_h }, Color.rgba(18, 26, 46, 225));
    try batch.drawRect(
        Layer.sniper,
        .{ .x = bar_x, .y = bar_y, .width = bar_w * power, .height = bar_h },
        Color.rgb(255, 212, 92),
    );
    try batch.drawRectOutline(
        Layer.sniper,
        .{ .x = bar_x, .y = bar_y, .width = bar_w, .height = bar_h },
        1.0,
        Color.rgba(96, 160, 228, 170),
    );
}

fn drawActiveProjectile(vp: ViewportTransform, snap: *const RenderSnapshot, batch: *SortedBatch) !void {
    if (!snap.projectile.active) return;

    const trail = snap.active_trail.slice();
    if (trail.len >= 2) {
        var i: usize = 1;
        while (i < trail.len) : (i += 1) {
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
pub fn WorldPass(comptime FrameCtx: type, comptime SchemaType: type) type {
    return struct {
        pub fn run(
            ctx: *const FrameCtx,
            _: zrend.WriteTarget(.swapchain, .{ .load = .clear, .clear_color = clear_color }),
            black_hole: zrend.UseShader(SchemaType, .black_hole),
            batch: *SortedBatch,
        ) !void {
            const slot = ctx.playfield_slot orelse return;
            try drawWorld(ctx.snapshot, slot, ctx.shake_offset, ctx.display_time, black_hole, batch);
        }
    };
}

test "WorldPass renders warped grid, wells, destructible blocks, multi-targets, and power gauge cleanly" {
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

    var game = try gravity_sniper.Game.init(allocator, .{ .initial_seed = 42 });
    defer game.deinit();
    try game.startRun(.cadet, 42);

    var batch = try SortedBatch.init(allocator, .{});
    defer batch.deinit();

    const snap = game.renderSnapshot();
    const well_count: u32 = @intCast(snap.wellSlice().len);
    try std.testing.expect(well_count >= 1);
    try std.testing.expect(snap.blockSlice().len >= 3);
    try std.testing.expect(snap.targetSlice().len >= 1);

    nb.beginFrame(1280, 720);
    nb.beginPass(null, clear_color);
    batch.reset(nb.whiteTexture());
    try drawWorld(snap, .{ .x = 0, .y = 48, .width = 1280, .height = 636 }, .{ 0, 0 }, 1.25, bh_shader, &batch);
    try batch.flush(&nb);
    nb.endPass();
    nb.endFrame();

    // Pre-well untextured batch (1) + 1 typed-uniform batch per well + post-well untextured batch (1).
    try std.testing.expectEqual(@as(u32, 2 + well_count), nb.stats.batch_count);
    try std.testing.expectEqual(@as(u32, 4 * well_count), nb.stats.uniform_uploads);
    try std.testing.expect(nb.stats.triangle_count > 4000);
    try std.testing.expectEqual(@as(u32, 0), nb.unbalanced_scissor_passes);
    try std.testing.expectEqual(@as(u32, 0), nb.invalid_handle_uses);

    // Zero-well stage with moving & static blocks and multiple targets collapses to a single batch.
    var zero_well: types.StageSpec = .{
        .seed = 42,
        .stage_index = 1,
        .attempt_used = 0,
        .used_fallback = false,
        .template_kind = .shutter_gate,
        .sniper_start_y = 360.0,
        .well_count = 0,
        .block_count = 2,
        .target_count = 2,
    };
    zero_well.blocks[0] = .{
        .half_extents = .{ .x = 12.0, .y = 24.0 },
        .max_hp = 3,
        .motion = .{ .static = .{ .x = 980.0, .y = 260.0 } },
    };
    zero_well.blocks[1] = .{
        .half_extents = .{ .x = 12.0, .y = 24.0 },
        .max_hp = 2,
        .motion = .{ .patrol = .{
            .origin = .{ .x = 980.0, .y = 360.0 },
            .delta = .{ .x = 0.0, .y = 40.0 },
            .freq_hz = 0.25,
            .phase = 0.0,
        } },
    };
    zero_well.targets[0] = .{ .radius = 22.0, .motion = .{ .static = .{ .x = 1060.0, .y = 320.0 } } };
    zero_well.targets[1] = .{ .radius = 22.0, .motion = .{ .static = .{ .x = 1060.0, .y = 400.0 } } };

    try game.loadStageSpec(zero_well);
    nb.beginFrame(1280, 720);
    nb.beginPass(null, clear_color);
    batch.reset(nb.whiteTexture());
    try drawWorld(game.renderSnapshot(), .{ .x = 0, .y = 48, .width = 1280, .height = 636 }, .{ 0, 0 }, 2.5, bh_shader, &batch);
    try batch.flush(&nb);
    nb.endPass();
    nb.endFrame();

    try std.testing.expectEqual(@as(u32, 1), nb.stats.batch_count);
    try std.testing.expectEqual(@as(u32, 0), nb.stats.uniform_uploads);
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

    // Snapshot with a single armored indestructible block (max_hp = 0)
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

    // Identical snapshot with a 2-HP destructible block (adds 2 x 10-segment pip circles = +20 tris)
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
