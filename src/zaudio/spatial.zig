//! Pure-Zig 2D audio spatialization helper mapping world coordinates to
//! stereo pan in `[-1.0, 1.0]` and distance-attenuated gain in `[0.0, 1.0]`.

const std = @import("std");

/// Evaluated 2D spatialization parameters ready for `PlayOpts` / `setVoicePan`.
pub const SpatialResult = struct {
    /// Stereo pan in `[-1.0, 1.0]` (`-1.0` = hard left, `0.0` = center, `+1.0` = hard right).
    pan: f32 = 0.0,
    /// Distance-attenuated linear gain multiplier in `[0.0, 1.0]`.
    gain: f32 = 1.0,
};

/// Game-agnostic 2D listener frame for arena, top-down, or side-view spatialization.
pub const SpatialListener = struct {
    x: f32 = 0.0,
    y: f32 = 0.0,
    /// Horizontal world distance from `x` at which pan reaches `±1.0`.
    pan_half_width: f32 = 600.0,
    /// Maximum pan magnitude in `[0.0, 1.0]` (`1.0` allows full hard left/right).
    max_pan: f32 = 1.0,
    /// Distance within which gain remains `1.0`.
    ref_distance: f32 = 400.0,
    /// Distance at or beyond which gain floors at `min_gain`.
    max_distance: f32 = 1600.0,
    /// Minimum distance-attenuated gain in `[0.0, 1.0]`.
    min_gain: f32 = 0.35,

    /// Convenience listener centered on a `[0..width] x [0..height]` 2D playfield.
    pub fn forArena(width: f32, height: f32) SpatialListener {
        const w = @max(width, 1.0);
        const h = @max(height, 1.0);
        return .{
            .x = w * 0.5,
            .y = h * 0.5,
            .pan_half_width = w * 0.5,
            .max_pan = 0.9,
            .ref_distance = w * 0.55,
            .max_distance = w * 1.4,
            .min_gain = 0.5,
        };
    }

    pub fn evaluate(self: SpatialListener, source_x: f32, source_y: f32) SpatialResult {
        const sx = if (std.math.isFinite(source_x)) source_x else self.x;
        const sy = if (std.math.isFinite(source_y)) source_y else self.y;
        const dx = sx - self.x;
        const dy = sy - self.y;

        const pan_cap = std.math.clamp(self.max_pan, 0.0, 1.0);
        const raw_pan: f32 = if (self.pan_half_width > 0.0) dx / self.pan_half_width else 0.0;
        const pan = std.math.clamp(raw_pan, -pan_cap, pan_cap);

        const dist = @sqrt(dx * dx + dy * dy);
        const floor_gain = std.math.clamp(self.min_gain, 0.0, 1.0);
        const gain: f32 = if (dist <= self.ref_distance or self.max_distance <= self.ref_distance)
            1.0
        else if (dist >= self.max_distance)
            floor_gain
        else blk: {
            const t = (dist - self.ref_distance) / (self.max_distance - self.ref_distance);
            break :blk 1.0 - t * (1.0 - floor_gain);
        };

        return .{
            .pan = pan,
            .gain = std.math.clamp(gain, 0.0, 1.0),
        };
    }
};

test "SpatialListener maps left, center, right pan with clamping and smooth distance attenuation" {
    const listener: SpatialListener = .{
        .x = 600.0,
        .y = 400.0,
        .pan_half_width = 600.0,
        .max_pan = 1.0,
        .ref_distance = 300.0,
        .max_distance = 900.0,
        .min_gain = 0.25,
    };

    const center = listener.evaluate(600.0, 400.0);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), center.pan, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), center.gain, 1e-5);

    const left_edge = listener.evaluate(0.0, 400.0);
    try std.testing.expectApproxEqAbs(@as(f32, -1.0), left_edge.pan, 1e-5);
    // dist = 600 -> halfway between ref(300) and max(900) -> gain = 0.625
    try std.testing.expectApproxEqAbs(@as(f32, 0.625), left_edge.gain, 1e-5);

    const right_edge = listener.evaluate(1200.0, 400.0);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), right_edge.pan, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.625), right_edge.gain, 1e-5);

    // Beyond edges clamps cleanly to [-1.0, 1.0] and min_gain
    const far_right = listener.evaluate(3000.0, 400.0);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), far_right.pan, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), far_right.gain, 1e-5);

    const far_left = listener.evaluate(-2000.0, 400.0);
    try std.testing.expectApproxEqAbs(@as(f32, -1.0), far_left.pan, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), far_left.gain, 1e-5);
}
