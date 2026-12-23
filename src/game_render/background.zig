//! Parallax starfield camera state and GPU gravitational lensing uniform builders.
//!
//! Keeps all background depth tracking, per-hole starfield seeding, and world-to-FBO-UV
//! well projection pure-Zig and backend-agnostic so `RaylibBackend` (bottom-left FBO
//! origin) and `zrend.NullBackend` (top-left origin) stay mathematically identical.
const std = @import("std");
const gravity_sniper = @import("gravity_sniper");
const zrend = @import("zrend");
const style_mod = @import("style.zig");

const types = gravity_sniper.types;
const RenderSnapshot = gravity_sniper.RenderSnapshot;

pub const Rect = zrend.Rect;
pub const UvRect = zrend.UvRect;
pub const ViewportTransform = zrend.ViewportTransform;
pub const RenderStyle = style_mod.RenderStyle;

/// Reference well mass used to normalize per-well gravitational lensing strength (`~1.0` for standard wells).
pub const LENS_REF_WELL_MASS: f32 = 2400.0;

/// Typed uniforms for `assets/shaders/starfield.fs`.
pub const StarfieldUniforms = struct {
    u_time: f32,
    u_resolution: [2]f32,
    u_aspect: f32,
    u_seed: f32,
    u_parallax: [2]f32,
    u_drift: [2]f32,
    u_star_brightness: f32,
    u_nebula_strength: f32,
};

/// Typed uniforms for `assets/shaders/gravity_lens.fs`.
pub const GravityLensUniforms = struct {
    u_well_count: i32,
    u_arena_uv: [4]f32,
    u_aspect: f32,
    u_time: f32,
    u_softening_uv: f32,
    u_lens_strength: f32,
    u_chromatic_strength: f32,
    u_einstein_glow: f32,
    /// Per-well packed parameters: `(uv_x, uv_y, core_radius_y_uv, signed_strength)`.
    u_wells: [types.MAX_WELLS][4]f32,
};

/// Renderer-owned smooth focal parallax tracker stepped by real display `frame_dt`.
///
/// Tracks the active projectile while a shot is in flight (giving tactile background depth
/// as the shot arcs across the playfield) and smoothly glides to the sniper's aim direction
/// and power when aiming.
pub const ParallaxState = struct {
    focal_offset: [2]f32 = .{ 0.0, 0.0 },
    initialized: bool = false,

    pub fn reset(self: *ParallaxState) void {
        self.focal_offset = .{ 0.0, 0.0 };
        self.initialized = false;
    }

    pub fn targetOffset(snap: *const RenderSnapshot, st: *const style_mod.StarfieldStyle) [2]f32 {
        const cx = types.WORLD_WIDTH * 0.5;
        const cy = types.WORLD_HEIGHT * 0.5;
        if (snap.projectile.active) {
            const nx = (snap.projectile.pos.x - cx) / types.WORLD_HEIGHT;
            const ny = (snap.projectile.pos.y - cy) / types.WORLD_HEIGHT;
            return .{
                nx * st.projectile_parallax_scale,
                ny * st.projectile_parallax_scale,
            };
        }
        if (snap.sniper.present) {
            const aim = snap.sniper.aim_angle;
            const pwr = 0.35 + 0.65 * std.math.clamp(snap.sniper.power, 0.0, 1.0);
            const tee_ny = (snap.sniper.tee_y - cy) / types.WORLD_HEIGHT;
            return .{
                @cos(aim) * pwr * st.aim_parallax_scale,
                (@sin(aim) * pwr + tee_ny * 0.35) * st.aim_parallax_scale,
            };
        }
        return .{ 0.0, 0.0 };
    }

    pub fn update(self: *ParallaxState, snap: *const RenderSnapshot, dt: f32, st: *const style_mod.StarfieldStyle) void {
        const target = targetOffset(snap, st);
        if (!self.initialized or dt <= 0.0) {
            self.focal_offset = target;
            self.initialized = true;
            return;
        }
        const alpha = 1.0 - @exp(-@max(st.parallax_damping, 0.1) * dt);
        self.focal_offset[0] += (target[0] - self.focal_offset[0]) * alpha;
        self.focal_offset[1] += (target[1] - self.focal_offset[1]) * alpha;
    }
};

/// Deterministic per-hole starfield seed so each Cosmic Golf stage sits in its own star sector.
pub fn starfieldSeed(hole_index: u32) f32 {
    var h: u64 = (@as(u64, hole_index) +% 1) *% 0x9E37_79B9_7F4A_7C15;
    h ^= h >> 30;
    h *%= 0xBF58_476D_1CE4_E5B9;
    h ^= h >> 27;
    return @as(f32, @floatFromInt(h & 0xFFFF)) / 65536.0 * 10.0;
}

/// Builds typed `StarfieldUniforms` for `WorldPass` from snapshot, arena pixel dimensions,
/// parallax state, and style.
pub fn buildStarfieldUniforms(
    snap: *const RenderSnapshot,
    arena_rect: Rect,
    parallax_offset: [2]f32,
    shake_offset: [2]f32,
    display_time: f32,
    st: *const RenderStyle,
) StarfieldUniforms {
    const sf = &st.starfield;
    return .{
        .u_time = display_time,
        .u_resolution = .{ @max(arena_rect.width, 1.0), @max(arena_rect.height, 1.0) },
        .u_aspect = types.WORLD_WIDTH / types.WORLD_HEIGHT,
        .u_seed = starfieldSeed(snap.hole_index),
        .u_parallax = .{
            parallax_offset[0] + shake_offset[0] * sf.shake_parallax_scale,
            parallax_offset[1] + shake_offset[1] * sf.shake_parallax_scale,
        },
        .u_drift = .{
            display_time * sf.drift_velocity[0],
            display_time * sf.drift_velocity[1],
        },
        .u_star_brightness = sf.star_brightness,
        .u_nebula_strength = sf.nebula_strength,
    };
}

/// Converts a screen pixel coordinate inside `scene_rect` into exact sampled texture UV
/// respecting the backend's `scene_uv` vertical orientation (`target_origin_bottom_left`).
pub fn screenToTargetUv(pos: zrend.ScreenPos, scene_w: f32, scene_h: f32, scene_uv: UvRect) [2]f32 {
    const nx = pos.x / @max(scene_w, 1.0);
    const ny = pos.y / @max(scene_h, 1.0);
    return .{
        scene_uv.u0 + (scene_uv.u1 - scene_uv.u0) * nx,
        scene_uv.v0 + (scene_uv.v1 - scene_uv.v0) * ny,
    };
}

/// Builds typed `GravityLensUniforms` for `GravityLensPass` from the active snapshot wells,
/// runtime `GravityParams`, and offscreen target geometry.
pub fn buildGravityLensUniforms(
    snap: *const RenderSnapshot,
    scene_w: u32,
    scene_h: u32,
    scene_uv: UvRect,
    shake_offset: [2]f32,
    display_time: f32,
    st: *const RenderStyle,
) GravityLensUniforms {
    const sw: f32 = @floatFromInt(@max(scene_w, 1));
    const sh: f32 = @floatFromInt(@max(scene_h, 1));
    const scene_rect: Rect = .{ .x = 0.0, .y = 0.0, .width = sw, .height = sh };
    const base_vp = ViewportTransform.fitBox(scene_rect, types.WORLD_WIDTH, types.WORLD_HEIGHT);
    const vp = base_vp.withOffset(shake_offset[0] * base_vp.scale, shake_offset[1] * base_vp.scale);

    const arena_rect = vp.drawRect();
    const uv_tl = screenToTargetUv(.{ .x = arena_rect.x, .y = arena_rect.y }, sw, sh, scene_uv);
    const uv_br = screenToTargetUv(.{ .x = arena_rect.right(), .y = arena_rect.bottom() }, sw, sh, scene_uv);

    const min_u = @min(uv_tl[0], uv_br[0]);
    const max_u = @max(uv_tl[0], uv_br[0]);
    const min_v = @min(uv_tl[1], uv_br[1]);
    const max_v = @max(uv_tl[1], uv_br[1]);

    const field_scale = snap.gravity.fieldScale();
    const wells = snap.wellSlice();
    const count: usize = @min(wells.len, types.MAX_WELLS);

    var packed_wells: [types.MAX_WELLS][4]f32 = @splat(.{ 0.0, 0.0, 0.0, 0.0 });
    for (wells[0..count], 0..) |w, i| {
        const s = vp.toScreen(.{ .x = w.pos.x, .y = w.pos.y });
        const uv_pos = screenToTargetUv(s, sw, sh, scene_uv);
        const core_uv_y = vp.scaleLen(w.core_radius) / sh;
        const signed_strength = (w.mass * field_scale) / LENS_REF_WELL_MASS;
        packed_wells[i] = .{ uv_pos[0], uv_pos[1], core_uv_y, signed_strength };
    }

    return .{
        .u_well_count = @intCast(count),
        .u_arena_uv = .{ min_u, min_v, max_u, max_v },
        .u_aspect = sw / sh,
        .u_time = display_time,
        .u_softening_uv = vp.scaleLen(snap.gravity.softening_radius) / sh,
        .u_lens_strength = st.lens.strength,
        .u_chromatic_strength = st.lens.chromatic_strength,
        .u_einstein_glow = st.lens.einstein_glow,
        .u_wells = packed_wells,
    };
}

// ====================================================================
// TESTS
// ====================================================================

const testing = std.testing;

test "ParallaxState tracks active projectile and damps smoothly back to sniper aim" {
    var ps: ParallaxState = .{};
    const sf = &style_mod.tron.starfield;

    var snap: RenderSnapshot = .{};
    snap.sniper = .{ .present = true, .pos = .{ .x = 72.0, .y = 360.0 }, .tee_y = 360.0, .aim_angle = 0.0, .power = 0.5 };
    ps.update(&snap, 0.016, sf);
    const aim_x = ps.focal_offset[0];
    try testing.expect(aim_x > 0.0);

    // Projectile flying far right & up shifts parallax smoothly over multiple frames.
    snap.projectile = .{ .active = true, .pos = .{ .x = 1050.0, .y = 120.0 } };
    const before_y = ps.focal_offset[1];
    ps.update(&snap, 0.05, sf);
    const mid_y = ps.focal_offset[1];
    for (0..30) |_| ps.update(&snap, 0.05, sf);
    const settled_y = ps.focal_offset[1];

    try testing.expect(mid_y < before_y);
    try testing.expect(settled_y < mid_y);
    try testing.expect(ps.focal_offset[0] > aim_x);
}

test "buildGravityLensUniforms respects target UV origin, GravityParams scaling, and BH/WH polarity" {
    var snap: RenderSnapshot = .{};
    snap.wells[0] = .{ .pos = .{ .x = 600.0, .y = 180.0 }, .core_radius = 24.0, .mass = 2400.0 };
    snap.wells[1] = .{ .pos = .{ .x = 600.0, .y = 540.0 }, .core_radius = 24.0, .mass = -2400.0 };
    snap.well_count = 2;

    // 1. Top-left origin (NullBackend): well 0 (y=180 -> 0.25) maps to v=0.25
    const tl = buildGravityLensUniforms(&snap, 1200, 720, UvRect.full, .{ 0.0, 0.0 }, 1.0, &style_mod.tron);
    try testing.expectEqual(@as(i32, 2), tl.u_well_count);
    try testing.expectApproxEqAbs(@as(f32, 0.5), tl.u_wells[0][0], 1e-4);
    try testing.expectApproxEqAbs(@as(f32, 0.25), tl.u_wells[0][1], 1e-4);
    try testing.expectApproxEqAbs(@as(f32, 1.0), tl.u_wells[0][3], 1e-4);
    try testing.expectApproxEqAbs(@as(f32, -1.0), tl.u_wells[1][3], 1e-4);

    // 2. Bottom-left FBO origin (Raylib/OpenGL): well 0 (y=180 -> 0.25 from top) maps to v=0.75
    const bl_uv: UvRect = .{ .u0 = 0.0, .v0 = 1.0, .u1 = 1.0, .v1 = 0.0 };
    const bl = buildGravityLensUniforms(&snap, 1200, 720, bl_uv, .{ 0.0, 0.0 }, 1.0, &style_mod.tron);
    try testing.expectApproxEqAbs(@as(f32, 0.75), bl.u_wells[0][1], 1e-4);
    try testing.expectApproxEqAbs(@as(f32, 0.25), bl.u_wells[1][1], 1e-4);

    // 3. Monotonic response to GravityParams presets (classic < defaults < hyper).
    snap.gravity = types.GravityParams.classic;
    const classic_u = buildGravityLensUniforms(&snap, 1200, 720, UvRect.full, .{ 0.0, 0.0 }, 1.0, &style_mod.tron);
    snap.gravity = types.GravityParams.hyper;
    const hyper_u = buildGravityLensUniforms(&snap, 1200, 720, UvRect.full, .{ 0.0, 0.0 }, 1.0, &style_mod.tron);
    try testing.expect(classic_u.u_wells[0][3] < tl.u_wells[0][3]);
    try testing.expect(hyper_u.u_wells[0][3] > tl.u_wells[0][3]);
    try testing.expect(hyper_u.u_wells[1][3] < tl.u_wells[1][3]);
}
