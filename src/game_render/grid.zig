//! Pure-Zig warped gravity grid projection and depth shading math.
//! Migrated from `src/platform/world_renderer.zig` onto `zrend.WorldPos` and `zrend.Color`.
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

/// Computes a grid vertex's additive gravitational sink depth and overhead 3D perspective
/// projection onto the `1200 x 720` playfield plane using runtime `params`.
pub fn projectGridVertex(p: WorldPos, wells: []const WellView, params: types.GravityParams) GridSample {
    const taper = edgeTaper(p);
    if (wells.len == 0 or taper <= 0.0) {
        return .{ .pos = p, .depth = 0.0 };
    }

    const field_scale = params.fieldScale();
    const grid_soft = params.softening_radius * 3.0;
    const grid_soft_sq = grid_soft * grid_soft;

    var raw_intensity: f32 = 0.0;
    var pinch_x: f32 = 0.0;
    var pinch_y: f32 = 0.0;

    for (wells) |w| {
        const dx = w.pos.x - p.x;
        const dy = w.pos.y - p.y;
        const r2 = dx * dx + dy * dy;
        const contrib = (w.mass * field_scale) / (r2 + grid_soft_sq);
        raw_intensity += contrib;

        // Modest, anti-fold radial membrane pinch toward each well.
        const pull_frac = GRID_MAX_PINCH_FRAC * (contrib / (contrib + GRID_PINCH_KNEE)) * taper;
        pinch_x += dx * pull_frac;
        pinch_y += dy * pull_frac;
    }

    const depth = taper * GRID_MAX_SINK_DEPTH * (raw_intensity / (raw_intensity + GRID_DEPTH_KNEE));

    // Clamp pinched point inside arena before perspective projection so vertices never escape bounds.
    const pulled_x = std.math.clamp(p.x + pinch_x, 0.0, types.WORLD_WIDTH);
    const pulled_y = std.math.clamp(p.y + pinch_y, 0.0, types.WORLD_HEIGHT);

    // Overhead perspective camera centered above the playfield at `(cx, cy, GRID_CAMERA_HEIGHT)`.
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

/// Multi-stop depth-level color ramp: calm dim navy on flat space progressing through
/// cool steel-blue and electric indigo to luminous violet in deep gravity funnels.
pub fn gridDepthColor(depth: f32) Color {
    const flat_col = Color.rgba(22, 32, 58, 135);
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
    try testing.expectEqual(@as(f32, 320.0), sample.pos.x);
    try testing.expectEqual(@as(f32, 240.0), sample.pos.y);
}

test "projectGridVertex - heavier mass sinks deeper and deflects further than lighter mass" {
    const light = [_]WellView{.{ .pos = .{ .x = 400.0, .y = 360.0 }, .core_radius = 24.0, .mass = 1600.0 }};
    const heavy = [_]WellView{.{ .pos = .{ .x = 400.0, .y = 360.0 }, .core_radius = 24.0, .mass = 4200.0 }};
    const probe: WorldPos = .{ .x = 360.0, .y = 320.0 };

    const s_light = projectGridVertex(probe, &light, types.GravityParams.defaults);
    const s_heavy = projectGridVertex(probe, &heavy, types.GravityParams.defaults);

    try testing.expect(s_light.depth > 0.0);
    try testing.expect(s_heavy.depth > s_light.depth * 1.4);
    try testing.expect(worldDist(s_heavy.pos, probe) > worldDist(s_light.pos, probe));
}

test "projectGridVertex - overlapping wells combine additively into shared valley and saddle" {
    const w1 = WellView{ .pos = .{ .x = 500.0, .y = 360.0 }, .core_radius = 24.0, .mass = 3000.0 };
    const w2 = WellView{ .pos = .{ .x = 700.0, .y = 360.0 }, .core_radius = 24.0, .mass = 3000.0 };
    const midpoint: WorldPos = .{ .x = 600.0, .y = 360.0 };

    const single_mid = projectGridVertex(midpoint, &.{w1}, types.GravityParams.defaults);
    const combined_mid = projectGridVertex(midpoint, &.{ w1, w2 }, types.GravityParams.defaults);
    const at_well = projectGridVertex(.{ .x = w1.pos.x, .y = w1.pos.y }, &.{ w1, w2 }, types.GravityParams.defaults);

    try testing.expect(combined_mid.depth > single_mid.depth);
    try testing.expect(at_well.depth > combined_mid.depth);
}

test "projectGridVertex - border vertices remain pinned and interior points stay within arena bounds" {
    const wells = [_]WellView{
        .{ .pos = .{ .x = 240.0, .y = 90.0 }, .core_radius = 36.0, .mass = 4200.0 },
        .{ .pos = .{ .x = 940.0, .y = 630.0 }, .core_radius = 36.0, .mass = 4200.0 },
        .{ .pos = .{ .x = 600.0, .y = 360.0 }, .core_radius = 32.0, .mass = 4000.0 },
    };

    const borders = [_]WorldPos{
        .{ .x = 0.0, .y = 0.0 },
        .{ .x = 0.0, .y = 360.0 },
        .{ .x = types.WORLD_WIDTH, .y = 360.0 },
        .{ .x = 600.0, .y = 0.0 },
        .{ .x = 600.0, .y = types.WORLD_HEIGHT },
    };
    for (borders) |b| {
        const s = projectGridVertex(b, &wells, types.GravityParams.defaults);
        try testing.expectEqual(@as(f32, 0.0), s.depth);
        try testing.expectEqual(b.x, s.pos.x);
        try testing.expectEqual(b.y, s.pos.y);
    }

    var y: f32 = 0.0;
    while (y <= types.WORLD_HEIGHT) : (y += GRID_SAMPLE_STEP) {
        var x: f32 = 0.0;
        while (x <= types.WORLD_WIDTH) : (x += GRID_SAMPLE_STEP) {
            const s = projectGridVertex(.{ .x = x, .y = y }, &wells, types.GravityParams.defaults);
            try testing.expect(s.depth >= 0.0);
            try testing.expect(s.pos.x >= 0.0 and s.pos.x <= types.WORLD_WIDTH);
            try testing.expect(s.pos.y >= 0.0 and s.pos.y <= types.WORLD_HEIGHT);
        }
    }
}

test "projectGridVertex - responds monotonically to gravity_g, mass_scale, and softening_radius with default parity" {
    const wells = [_]WellView{.{ .pos = .{ .x = 600.0, .y = 360.0 }, .core_radius = 24.0, .mass = 2400.0 }};
    const probe: WorldPos = .{ .x = 560.0, .y = 330.0 };

    const s_def = projectGridVertex(probe, &wells, types.GravityParams.defaults);
    // Default softening_radius (20.0) * 3.0 == 60.0 -> 3600.0 == GRID_SOFTENING_SQ
    try testing.expectApproxEqAbs(GRID_SOFTENING_SQ, (types.GravityParams.defaults.softening_radius * 3.0) * (types.GravityParams.defaults.softening_radius * 3.0), 1e-4);

    // Higher gravity_g increases sink depth and deflection monotonically.
    const s_low_g = projectGridVertex(probe, &wells, .{ .gravity_g = types.GRAVITY_G * 0.5 });
    const s_high_g = projectGridVertex(probe, &wells, .{ .gravity_g = types.GRAVITY_G * 2.0 });
    try testing.expect(s_low_g.depth < s_def.depth and s_def.depth < s_high_g.depth);
    try testing.expect(worldDist(s_low_g.pos, probe) < worldDist(s_def.pos, probe));
    try testing.expect(worldDist(s_def.pos, probe) < worldDist(s_high_g.pos, probe));

    // Higher mass_scale increases sink depth monotonically.
    const s_low_m = projectGridVertex(probe, &wells, .{ .mass_scale = 0.5 });
    const s_high_m = projectGridVertex(probe, &wells, .{ .mass_scale = 2.0 });
    try testing.expect(s_low_m.depth < s_def.depth and s_def.depth < s_high_m.depth);

    // Smaller softening_radius sharpens/deepens the funnel; larger softens/shallows it.
    const s_tight_soft = projectGridVertex(probe, &wells, .{ .softening_radius = 8.0 });
    const s_wide_soft = projectGridVertex(probe, &wells, .{ .softening_radius = 60.0 });
    try testing.expect(s_tight_soft.depth > s_def.depth and s_def.depth > s_wide_soft.depth);
}

test "gridDepthColor - brightness and alpha rise monotonically across depth levels" {
    const c_flat = gridDepthColor(0.0);
    const c_mild = gridDepthColor(GRID_COLOR_REF_DEPTH * 0.35);
    const c_mid = gridDepthColor(GRID_COLOR_REF_DEPTH * 0.70);
    const c_deep = gridDepthColor(GRID_COLOR_REF_DEPTH);

    try testing.expect(c_mild.a > c_flat.a);
    try testing.expect(c_mid.a > c_mild.a);
    try testing.expect(c_deep.a > c_mid.a);
    try testing.expect(c_deep.r > c_mid.r and c_mid.r > c_mild.r and c_mild.r > c_flat.r);
}
