const std = @import("std");
const types = @import("types.zig");

pub const Rect = types.Rect;
pub const WorldPos = types.WorldPos;
pub const ScreenPos = types.ScreenPos;

/// Aspect-preserving uniform transform mapping logical world coordinates into
/// a centered screen-space box (letterboxed or pillarboxed inside a slot).
pub const ViewportTransform = struct {
    origin_x: f32,
    origin_y: f32,
    scale: f32,
    draw_width: f32,
    draw_height: f32,
    world_width: f32,
    world_height: f32,

    /// Fit a logical `world_w x world_h` rectangle uniformly inside `box`,
    /// preserving aspect ratio and centering the resulting draw rectangle.
    pub fn fitBox(box: Rect, world_w: f32, world_h: f32) ViewportTransform {
        const safe_w = @max(world_w, 1e-4);
        const safe_h = @max(world_h, 1e-4);
        const box_w = @max(box.width, 0.0);
        const box_h = @max(box.height, 0.0);
        const sx = box_w / safe_w;
        const sy = box_h / safe_h;
        const scale = @min(sx, sy);
        const draw_w = safe_w * scale;
        const draw_h = safe_h * scale;
        return .{
            .origin_x = box.x + (box_w - draw_w) * 0.5,
            .origin_y = box.y + (box_h - draw_h) * 0.5,
            .scale = scale,
            .draw_width = draw_w,
            .draw_height = draw_h,
            .world_width = safe_w,
            .world_height = safe_h,
        };
    }

    pub fn drawRect(self: ViewportTransform) Rect {
        return .{
            .x = self.origin_x,
            .y = self.origin_y,
            .width = self.draw_width,
            .height = self.draw_height,
        };
    }

    pub fn withOffset(self: ViewportTransform, screen_dx: f32, screen_dy: f32) ViewportTransform {
        var copy = self;
        copy.origin_x += screen_dx;
        copy.origin_y += screen_dy;
        return copy;
    }

    pub fn toScreen(self: ViewportTransform, p: WorldPos) ScreenPos {
        return .{
            .x = self.origin_x + p.x * self.scale,
            .y = self.origin_y + p.y * self.scale,
        };
    }

    pub fn toWorld(self: ViewportTransform, p: ScreenPos) WorldPos {
        const inv = if (self.scale > 1e-6) 1.0 / self.scale else 0.0;
        return .{
            .x = (p.x - self.origin_x) * inv,
            .y = (p.y - self.origin_y) * inv,
        };
    }

    pub fn scaleLen(self: ViewportTransform, world_len: f32) f32 {
        return world_len * self.scale;
    }
};

test "ViewportTransform fitBox pillarboxes wide viewports uniformly" {
    const slot: Rect = .{ .x = 20, .y = 60, .width = 1600, .height = 720 };
    const vp = ViewportTransform.fitBox(slot, 1200, 720);

    try std.testing.expectApproxEqAbs(@as(f32, 1.0), vp.scale, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 1200.0), vp.draw_width, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 720.0), vp.draw_height, 1e-5);
    // Centered horizontally: 20 + (1600 - 1200) / 2 = 220
    try std.testing.expectApproxEqAbs(@as(f32, 220.0), vp.origin_x, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 60.0), vp.origin_y, 1e-5);

    const rect = vp.drawRect();
    try std.testing.expect(rect.x >= slot.x and rect.y >= slot.y);
    try std.testing.expect(rect.right() <= slot.right() + 1e-4);
    try std.testing.expect(rect.bottom() <= slot.bottom() + 1e-4);

    const s = vp.toScreen(.{ .x = 600, .y = 360 });
    try std.testing.expectApproxEqAbs(@as(f32, 820.0), s.x, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 420.0), s.y, 1e-5);
    const w = vp.toWorld(s);
    try std.testing.expectApproxEqAbs(@as(f32, 600.0), w.x, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 360.0), w.y, 1e-4);
}

test "ViewportTransform fitBox letterboxes tall viewports uniformly" {
    const slot: Rect = .{ .x = 0, .y = 0, .width = 600, .height = 800 };
    const vp = ViewportTransform.fitBox(slot, 1200, 720);

    // Limited by width: 600 / 1200 = 0.5 -> height = 360
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), vp.scale, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 600.0), vp.draw_width, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 360.0), vp.draw_height, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), vp.origin_x, 1e-5);
    // Centered vertically: (800 - 360) / 2 = 220
    try std.testing.expectApproxEqAbs(@as(f32, 220.0), vp.origin_y, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 25.0), vp.scaleLen(50.0), 1e-5);
}
