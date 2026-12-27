//! Signed gravity bends the quiet grid toward or away from each well.
const std = @import("std");
const gravity_sniper = @import("gravity_sniper");
const zrend = @import("zrend");
const style = @import("style.zig");

const types = gravity_sniper.types;
const RenderSnapshot = gravity_sniper.RenderSnapshot;
const WellView = gravity_sniper.snapshot.WellView;

pub const Color = zrend.Color;
pub const WorldPos = zrend.WorldPos;
pub const ViewportTransform = zrend.ViewportTransform;

/// Warped grid geometry and shading parameters (world space).
pub const GRID_LINE_STEP: f32 = 40.0;
pub const GRID_EDGE_MARGIN: f32 = 72.0;
pub const GRID_MAX_SINK_DEPTH: f32 = 340.0;
pub const GRID_DEPTH_KNEE: f32 = 0.72;
pub const GRID_COLOR_REF_DEPTH: f32 = 210.0;
pub const GRID_MAX_PINCH_FRAC: f32 = 0.95;
pub const GRID_PINCH_KNEE: f32 = 0.39;

/// Typed uniforms for `assets/shaders/warped_grid.fs`.
pub const WarpedGridUniforms = struct {
    u_world_size: [2]f32,
    u_grid_step: f32,
    u_cols: i32,
    u_rows: i32,
    u_major_stride: i32,
    u_line_width_px: f32,
    u_softening_sq: f32,
    u_well_count: i32,
    /// Per-well packed `(world_x, world_y, mass * field_scale, 0.0)`.
    u_wells: [types.MAX_WELLS][4]f32,
    u_flat_minor: [4]f32,
    u_flat_major: [4]f32,
    u_bh_mild: [4]f32,
    u_bh_mid: [4]f32,
    u_bh_deep: [4]f32,
    u_wh_mild: [4]f32,
    u_wh_mid: [4]f32,
    u_wh_peak: [4]f32,
};

fn colorToVec4(c: Color) [4]f32 {
    return .{
        @as(f32, @floatFromInt(c.r)) / 255.0,
        @as(f32, @floatFromInt(c.g)) / 255.0,
        @as(f32, @floatFromInt(c.b)) / 255.0,
        @as(f32, @floatFromInt(c.a)) / 255.0,
    };
}

/// Packs active wells, runtime `GravityParams`, viewport line width, and `GridStyle`
/// palette into `WarpedGridUniforms` for `assets/shaders/warped_grid.fs`.
pub fn buildWarpedGridUniforms(
    snap: *const RenderSnapshot,
    vp: ViewportTransform,
    st: *const style.RenderStyle,
) WarpedGridUniforms {
    const gs = &st.grid;
    const field_scale = snap.gravity.fieldScale();
    const grid_soft = snap.gravity.softening_radius * 3.0;
    const wells = snap.wellSlice();
    const count: usize = @min(wells.len, types.MAX_WELLS);

    var packed_wells: [types.MAX_WELLS][4]f32 = @splat(.{ 0.0, 0.0, 0.0, 0.0 });
    for (wells[0..count], 0..) |w, i| {
        packed_wells[i] = .{ w.pos.x, w.pos.y, w.mass * field_scale, 0.0 };
    }

    return .{
        .u_world_size = .{ types.WORLD_WIDTH, types.WORLD_HEIGHT },
        .u_grid_step = GRID_LINE_STEP,
        .u_cols = @intFromFloat(types.WORLD_WIDTH / GRID_LINE_STEP),
        .u_rows = @intFromFloat(types.WORLD_HEIGHT / GRID_LINE_STEP),
        .u_major_stride = @intCast(@max(gs.major_stride, 1)),
        .u_line_width_px = @max(1.0, vp.scaleLen(gs.line_width)),
        .u_softening_sq = grid_soft * grid_soft,
        .u_well_count = @intCast(count),
        .u_wells = packed_wells,
        .u_flat_minor = colorToVec4(gs.flat_minor),
        .u_flat_major = colorToVec4(gs.flat_major),
        .u_bh_mild = colorToVec4(gs.bh_mild),
        .u_bh_mid = colorToVec4(gs.bh_mid),
        .u_bh_deep = colorToVec4(gs.bh_deep),
        .u_wh_mild = colorToVec4(gs.wh_mild),
        .u_wh_mid = colorToVec4(gs.wh_mid),
        .u_wh_peak = colorToVec4(gs.wh_peak),
    };
}

pub const GridSample = struct {
    pos: WorldPos,
    /// Positive = Black Hole funnel sink; Negative = White Hole dome elevation.
    depth: f32,
};

fn smoothstep(edge0: f32, edge1: f32, x: f32) f32 {
    const t = std.math.clamp((x - edge0) / (edge1 - edge0), 0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
}

/// Smoothly tapers grid displacement to `0.0` at the outer arena edges and `1.0` inside
/// `GRID_EDGE_MARGIN` so grid lines stay pinned flush to the playfield border.
pub fn edgeTaper(p: WorldPos) f32 {
    const tx = smoothstep(0.0, GRID_EDGE_MARGIN, @min(p.x, types.WORLD_WIDTH - p.x));
    const ty = smoothstep(0.0, GRID_EDGE_MARGIN, @min(p.y, types.WORLD_HEIGHT - p.y));
    return tx * ty;
}

/// Computes a grid vertex's signed spacetime warp depth and radial
/// projection onto the `1200 x 720` playfield plane using runtime `params`.
pub fn projectGridVertex(p: WorldPos, wells: []const WellView, params: types.GravityParams) GridSample {
    const taper = edgeTaper(p);
    if (wells.len == 0 or taper <= 0.0) {
        return .{ .pos = p, .depth = 0.0 };
    }

    const field_scale = params.fieldScale();
    const grid_soft = params.softening_radius * 3.0;
    const grid_soft_sq = grid_soft * grid_soft;

    var signed_intensity: f32 = 0.0;
    var pinch_x: f32 = 0.0;
    var pinch_y: f32 = 0.0;

    for (wells) |w| {
        const dx = w.pos.x - p.x;
        const dy = w.pos.y - p.y;
        const r2 = dx * dx + dy * dy;
        const mag = (@abs(w.mass) * field_scale) / (r2 + grid_soft_sq);
        const sign: f32 = if (w.mass < 0.0) -1.0 else 1.0;
        signed_intensity += sign * mag;

        // Positive mass pinches inward toward the well; negative mass pushes gently outward.
        const range = 1.0 - smoothstep(100.0, 320.0, @sqrt(r2));
        const pull_frac = GRID_MAX_PINCH_FRAC * (mag / (mag + GRID_PINCH_KNEE)) * taper * range * sign;
        pinch_x += dx * pull_frac;
        pinch_y += dy * pull_frac;
    }

    const abs_i = @abs(signed_intensity);
    const depth_sign: f32 = if (signed_intensity < 0.0) -1.0 else 1.0;
    const depth = depth_sign * taper * GRID_MAX_SINK_DEPTH * (abs_i / (abs_i + GRID_DEPTH_KNEE));

    const pulled_x = std.math.clamp(p.x + pinch_x, 0.0, types.WORLD_WIDTH);
    const pulled_y = std.math.clamp(p.y + pinch_y, 0.0, types.WORLD_HEIGHT);

    return .{
        .pos = .{ .x = pulled_x, .y = pulled_y },
        .depth = depth,
    };
}

/// Slight warm or cool tint near a well. Keep the field behind the shot.
pub fn gridDepthColorStyled(depth: f32, is_major: bool, gs: *const style.GridStyle) Color {
    const flat_col = if (is_major) gs.flat_major else gs.flat_minor;
    const alpha_scale: f32 = if (is_major) 1.0 else 0.78;

    if (depth < 0.0) {
        const t = std.math.clamp((-depth) / GRID_COLOR_REF_DEPTH, 0.0, 1.0);
        const col = if (t < 0.34)
            Color.lerp(flat_col, gs.wh_mild, t / 0.34)
        else if (t < 0.70)
            Color.lerp(gs.wh_mild, gs.wh_mid, (t - 0.34) / 0.36)
        else
            Color.lerp(gs.wh_mid, gs.wh_peak, (t - 0.70) / 0.30);
        return if (is_major) col else col.mulAlpha(alpha_scale + 0.22 * t);
    }

    const t = std.math.clamp(depth / GRID_COLOR_REF_DEPTH, 0.0, 1.0);
    const col = if (t < 0.34)
        Color.lerp(flat_col, gs.bh_mild, t / 0.34)
    else if (t < 0.70)
        Color.lerp(gs.bh_mild, gs.bh_mid, (t - 0.34) / 0.36)
    else
        Color.lerp(gs.bh_mid, gs.bh_deep, (t - 0.70) / 0.30);
    return if (is_major) col else col.mulAlpha(alpha_scale + 0.22 * t);
}

/// Default major-line depth color helper.
pub fn gridDepthColor(depth: f32) Color {
    return gridDepthColorStyled(depth, true, &style.tidal_arcs.grid);
}

fn worldDist(a: WorldPos, b: WorldPos) f32 {
    const dx = a.x - b.x;
    const dy = a.y - b.y;
    return @sqrt(dx * dx + dy * dy);
}

const testing = std.testing;

test "projectGridVertex - zero wells leaves vertices unwarped" {
    const sample = projectGridVertex(.{ .x = 320.0, .y = 240.0 }, &.{}, types.GravityParams.defaults);
    try testing.expectEqual(@as(f32, 0.0), sample.depth);
    try testing.expectApproxEqAbs(@as(f32, 320.0), sample.pos.x, 1e-4);
    try testing.expectApproxEqAbs(@as(f32, 240.0), sample.pos.y, 1e-4);
}

test "projectGridVertex - black holes sink inward while white holes dome outward" {
    const p: WorldPos = .{ .x = 500.0, .y = 360.0 };
    const well_pos: WorldPos = .{ .x = 600.0, .y = 360.0 };

    const bh = [_]WellView{.{ .pos = .{ .x = well_pos.x, .y = well_pos.y }, .core_radius = 24.0, .mass = 2400.0 }};
    const wh = [_]WellView{.{ .pos = .{ .x = well_pos.x, .y = well_pos.y }, .core_radius = 24.0, .mass = -2400.0 }};

    const bh_sample = projectGridVertex(p, &bh, types.GravityParams.defaults);
    const wh_sample = projectGridVertex(p, &wh, types.GravityParams.defaults);

    try testing.expect(bh_sample.depth > 0.0);
    try testing.expect(wh_sample.depth < 0.0);
    try testing.expectApproxEqAbs(bh_sample.depth, -wh_sample.depth, 1e-3);

    // Black hole pinches vertex closer to the well center; white hole pushes it away.
    try testing.expect(worldDist(bh_sample.pos, well_pos) < worldDist(p, well_pos));
    try testing.expect(worldDist(wh_sample.pos, well_pos) > worldDist(p, well_pos));

    // Monotonic response to GravityParams.
    const hyper_bh = projectGridVertex(p, &bh, types.GravityParams.hyper);
    const classic_bh = projectGridVertex(p, &bh, types.GravityParams.classic);
    try testing.expect(hyper_bh.depth > bh_sample.depth);
    try testing.expect(classic_bh.depth < bh_sample.depth);
}

test "gridDepthColorStyled distinguishes major/minor hierarchy and warm vs cool polarity" {
    const gs = &style.tidal_arcs.grid;
    const flat_minor = gridDepthColorStyled(0.0, false, gs);
    const flat_major = gridDepthColorStyled(0.0, true, gs);
    try testing.expect(flat_major.b > flat_minor.b);
    try testing.expect(flat_major.a > flat_minor.a);

    const bh_deep = gridDepthColorStyled(220.0, true, gs);
    const wh_peak = gridDepthColorStyled(-220.0, true, gs);
    try testing.expect(bh_deep.r > bh_deep.b);
    try testing.expect(wh_peak.b > wh_peak.r and wh_peak.g > wh_peak.r);
}

test "buildWarpedGridUniforms packs wells, polarity, GravityParams scaling, and GridStyle colors" {
    var snap: RenderSnapshot = .{};
    snap.wells[0] = .{ .pos = .{ .x = 400.0, .y = 200.0 }, .core_radius = 24.0, .mass = 2400.0 };
    snap.wells[1] = .{ .pos = .{ .x = 800.0, .y = 500.0 }, .core_radius = 24.0, .mass = -1800.0 };
    snap.well_count = 2;

    const vp = ViewportTransform.fitBox(.{ .x = 0, .y = 0, .width = 1200, .height = 720 }, types.WORLD_WIDTH, types.WORLD_HEIGHT);
    const u_def = buildWarpedGridUniforms(&snap, vp, &style.tidal_arcs);
    try testing.expectEqual(@as(i32, 2), u_def.u_well_count);
    try testing.expectEqual(@as(i32, 30), u_def.u_cols);
    try testing.expectEqual(@as(i32, 18), u_def.u_rows);
    try testing.expectEqual(@as(i32, 3), u_def.u_major_stride);
    try testing.expectApproxEqAbs(@as(f32, 1.0), u_def.u_line_width_px, 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 400.0), u_def.u_wells[0][0], 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 200.0), u_def.u_wells[0][1], 1e-5);
    try testing.expect(u_def.u_wells[0][2] > 0.0);
    try testing.expect(u_def.u_wells[1][2] < 0.0);

    // GravityParams presets scale effective well mass monotonically (classic < defaults < hyper).
    snap.gravity = types.GravityParams.classic;
    const u_classic = buildWarpedGridUniforms(&snap, vp, &style.tidal_arcs);
    snap.gravity = types.GravityParams.hyper;
    const u_hyper = buildWarpedGridUniforms(&snap, vp, &style.tidal_arcs);
    try testing.expect(u_classic.u_wells[0][2] < u_def.u_wells[0][2]);
    try testing.expect(u_hyper.u_wells[0][2] > u_def.u_wells[0][2]);
    try testing.expect(u_hyper.u_wells[1][2] < u_def.u_wells[1][2]);

    // Scaled viewport scales line width proportionally.
    const vp_2x = ViewportTransform.fitBox(.{ .x = 0, .y = 0, .width = 2400, .height = 1440 }, types.WORLD_WIDTH, types.WORLD_HEIGHT);
    const u_2x = buildWarpedGridUniforms(&snap, vp_2x, &style.tidal_arcs);
    try testing.expectApproxEqAbs(@as(f32, 2.0), u_2x.u_line_width_px, 1e-5);
}
