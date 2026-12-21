//! Pure-Zig warped spacetime grid projection and depth shading math.
//! Supports both attractive Black Holes (`mass > 0`: inward pinch & funnel sink)
//! and repulsive White Holes (`mass < 0`: outward push & luminous dome elevation).
const std = @import("std");
const gravity_sniper = @import("gravity_sniper");
const zrend = @import("zrend");

const types = gravity_sniper.types;
const WellView = gravity_sniper.snapshot.WellView;

pub const Color = zrend.Color;
pub const WorldPos = zrend.WorldPos;

/// Overhead pseudo-3D warped grid geometry and shading parameters (world space).
pub const GRID_LINE_STEP: f32 = 40.0;
pub const GRID_SAMPLE_STEP: f32 = 20.0;
pub const GRID_EDGE_MARGIN: f32 = 72.0;
pub const GRID_SOFTENING_SQ: f32 = 3600.0; // 60^2 smooths funnel throats near well cores
pub const GRID_MAX_SINK_DEPTH: f32 = 300.0;
pub const GRID_DEPTH_KNEE: f32 = 0.72;
pub const GRID_CAMERA_HEIGHT: f32 = 1350.0;
pub const GRID_COLOR_REF_DEPTH: f32 = 220.0;
pub const GRID_MAX_PINCH_FRAC: f32 = 0.36;
pub const GRID_PINCH_KNEE: f32 = 0.90;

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

/// Computes a grid vertex's signed spacetime warp depth and overhead 3D perspective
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
        const pull_frac = GRID_MAX_PINCH_FRAC * (mag / (mag + GRID_PINCH_KNEE)) * taper * sign;
        pinch_x += dx * pull_frac;
        pinch_y += dy * pull_frac;
    }

    const abs_i = @abs(signed_intensity);
    const depth_sign: f32 = if (signed_intensity < 0.0) -1.0 else 1.0;
    const depth = depth_sign * taper * GRID_MAX_SINK_DEPTH * (abs_i / (abs_i + GRID_DEPTH_KNEE));

    const pulled_x = std.math.clamp(p.x + pinch_x, 0.0, types.WORLD_WIDTH);
    const pulled_y = std.math.clamp(p.y + pinch_y, 0.0, types.WORLD_HEIGHT);

    const cx = types.WORLD_WIDTH * 0.5;
    const cy = types.WORLD_HEIGHT * 0.5;
    const persp = GRID_CAMERA_HEIGHT / (GRID_CAMERA_HEIGHT + depth);

    return .{
        .pos = .{
            .x = cx + (pulled_x - cx) * persp,
            .y = cy + (pulled_y - cy) * persp,
        },
        .depth = depth,
    };
}

/// Signed depth-level color ramp:
/// - Flat space (`depth == 0`): calm dim navy
/// - Black Hole funnels (`depth > 0`): cool steel-blue -> electric indigo -> luminous violet
/// - White Hole domes (`depth < 0`): frosty teal -> bright cyan -> radiant pearl-gold
pub fn gridDepthColor(depth: f32) Color {
    const flat_col = Color.rgba(22, 32, 58, 135);
    if (depth < 0.0) {
        const mild_wh = Color.rgba(52, 152, 186, 175);
        const mid_wh = Color.rgba(104, 224, 245, 215);
        const peak_wh = Color.rgba(220, 248, 255, 240);
        const t = std.math.clamp((-depth) / GRID_COLOR_REF_DEPTH, 0.0, 1.0);
        if (t < 0.35) {
            return Color.lerp(flat_col, mild_wh, t / 0.35);
        } else if (t < 0.70) {
            return Color.lerp(mild_wh, mid_wh, (t - 0.35) / 0.35);
        } else {
            return Color.lerp(mid_wh, peak_wh, (t - 0.70) / 0.30);
        }
    }

    const mild_col = Color.rgba(48, 84, 168, 175);
    const mid_col = Color.rgba(106, 92, 232, 210);
    const deep_col = Color.rgba(168, 114, 255, 235);

    const t = std.math.clamp(depth / GRID_COLOR_REF_DEPTH, 0.0, 1.0);
    if (t < 0.35) {
        return Color.lerp(flat_col, mild_col, t / 0.35);
    } else if (t < 0.70) {
        return Color.lerp(mild_col, mid_col, (t - 0.35) / 0.35);
    } else {
        return Color.lerp(mid_col, deep_col, (t - 0.70) / 0.30);
    }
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
