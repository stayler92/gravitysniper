//! 2D editor viewport camera with cursor-centered zoom, pan, fit-to-bounds,
//! and configurable grid snapping.
const std = @import("std");
const format = @import("../format/root.zig");

pub const Vec2 = format.Vec2;
pub const Bounds = format.Bounds;

pub const ViewportRect = struct {
    x: f32 = 0.0,
    y: f32 = 0.0,
    w: f32 = 1200.0,
    h: f32 = 720.0,

    pub fn contains(self: ViewportRect, screen_pos: Vec2) bool {
        return screen_pos.x >= self.x and screen_pos.x <= self.x + self.w and
            screen_pos.y >= self.y and screen_pos.y <= self.y + self.h;
    }

    pub fn center(self: ViewportRect) Vec2 {
        return .{
            .x = self.x + self.w * 0.5,
            .y = self.y + self.h * 0.5,
        };
    }
};

pub const Camera = struct {
    pub const MIN_ZOOM: f32 = 0.25;
    pub const MAX_ZOOM: f32 = 8.0;

    center: Vec2 = .{ .x = 600.0, .y = 360.0 },
    zoom: f32 = 1.0,
    grid_visible: bool = true,
    grid_snap: bool = true,
    grid_spacing: f32 = 20.0,

    pub fn initForBounds(bounds: Bounds) Camera {
        var cam: Camera = .{};
        cam.fitToBounds(bounds);
        return cam;
    }

    pub fn fitToBounds(self: *Camera, bounds: Bounds) void {
        self.center = .{
            .x = bounds.width * 0.5,
            .y = bounds.height * 0.5,
        };
        self.zoom = 1.0;
    }

    pub fn baseScale(viewport: ViewportRect, bounds: Bounds) f32 {
        if (viewport.w <= 1e-4 or viewport.h <= 1e-4 or bounds.width <= 1e-4 or bounds.height <= 1e-4) {
            return 1.0;
        }
        return @min(viewport.w / bounds.width, viewport.h / bounds.height);
    }

    pub fn effectiveScale(self: Camera, viewport: ViewportRect, bounds: Bounds) f32 {
        return baseScale(viewport, bounds) * self.zoom;
    }

    pub fn worldToScreen(self: Camera, world: Vec2, viewport: ViewportRect, bounds: Bounds) Vec2 {
        const s = self.effectiveScale(viewport, bounds);
        const vc = viewport.center();
        return .{
            .x = vc.x + (world.x - self.center.x) * s,
            .y = vc.y + (world.y - self.center.y) * s,
        };
    }

    pub fn screenToWorld(self: Camera, screen: Vec2, viewport: ViewportRect, bounds: Bounds) Vec2 {
        const s = self.effectiveScale(viewport, bounds);
        const vc = viewport.center();
        return .{
            .x = self.center.x + (screen.x - vc.x) / s,
            .y = self.center.y + (screen.y - vc.y) / s,
        };
    }

    /// Screen pixel position of world coordinate `(0, 0)` — matches a renderer's
    /// `ViewportTransform` origin `(offset_x, offset_y)` when combined with `effectiveScale`.
    pub fn worldOriginScreen(self: Camera, viewport: ViewportRect, bounds: Bounds) Vec2 {
        return self.worldToScreen(.{ .x = 0.0, .y = 0.0 }, viewport, bounds);
    }

    /// Zooms by `factor` (> 1 zooms in, < 1 zooms out) while keeping the world point
    /// under `screen_pos` stationary.
    pub fn zoomAt(self: *Camera, screen_pos: Vec2, factor: f32, viewport: ViewportRect, bounds: Bounds) void {
        if (!std.math.isFinite(factor) or factor <= 0.0) return;
        const world_before = self.screenToWorld(screen_pos, viewport, bounds);
        self.zoom = std.math.clamp(self.zoom * factor, MIN_ZOOM, MAX_ZOOM);
        const world_after = self.screenToWorld(screen_pos, viewport, bounds);
        self.center = self.center.add(world_before.sub(world_after));
    }

    /// Pans the camera by a drag delta measured in screen pixels.
    pub fn panScreenDelta(self: *Camera, screen_delta: Vec2, viewport: ViewportRect, bounds: Bounds) void {
        const s = self.effectiveScale(viewport, bounds);
        if (s <= 1e-6) return;
        self.center = self.center.sub(screen_delta.scale(1.0 / s));
    }

    /// Snaps `world_pos` to multiples of `grid_spacing` when `grid_snap` is active
    /// and `bypass` (e.g., holding Alt) is false.
    pub fn snapWorld(self: Camera, world_pos: Vec2, bypass: bool) Vec2 {
        if (!self.grid_snap or bypass or self.grid_spacing <= 1e-4) return world_pos;
        const step = self.grid_spacing;
        return .{
            .x = @round(world_pos.x / step) * step,
            .y = @round(world_pos.y / step) * step,
        };
    }

    pub fn snapScalar(self: Camera, value: f32, bypass: bool) f32 {
        if (!self.grid_snap or bypass or self.grid_spacing <= 1e-4) return value;
        const step = self.grid_spacing;
        return @round(value / step) * step;
    }
};

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

test "Camera world<->screen round-trip and fit-to-bounds alignment" {
    const bounds: Bounds = .{ .width = 1200.0, .height = 720.0 };
    const vp: ViewportRect = .{ .x = 200.0, .y = 60.0, .w = 960.0, .h = 600.0 };
    var cam = Camera.initForBounds(bounds);

    // Effective scale fits 1200x720 into 960x600 => scale = 0.8 (960x576 centered vertically)
    try testing.expectApproxEqAbs(@as(f32, 0.8), cam.effectiveScale(vp, bounds), 1e-5);
    const origin = cam.worldOriginScreen(vp, bounds);
    try testing.expectApproxEqAbs(@as(f32, 200.0), origin.x, 1e-4);
    try testing.expectApproxEqAbs(@as(f32, 72.0), origin.y, 1e-4);

    const sample_world: Vec2 = .{ .x = 580.0, .y = 290.0 };
    const screen = cam.worldToScreen(sample_world, vp, bounds);
    const back = cam.screenToWorld(screen, vp, bounds);
    try testing.expect(sample_world.approxEql(back, 1e-4));
}

test "Camera cursor-centered zoom keeps world point stationary and reset restores bounds" {
    const bounds: Bounds = .{ .width = 1200.0, .height = 720.0 };
    const vp: ViewportRect = .{ .x = 100.0, .y = 50.0, .w = 1000.0, .h = 600.0 };
    var cam = Camera.initForBounds(bounds);

    const cursor: Vec2 = .{ .x = 760.0, .y = 220.0 };
    const before = cam.screenToWorld(cursor, vp, bounds);
    cam.zoomAt(cursor, 2.0, vp, bounds);
    const after = cam.screenToWorld(cursor, vp, bounds);
    try testing.expect(before.approxEql(after, 1e-3));
    try testing.expectApproxEqAbs(@as(f32, 2.0), cam.zoom, 1e-5);

    cam.panScreenDelta(.{ .x = 50.0, .y = -30.0 }, vp, bounds);
    cam.fitToBounds(bounds);
    try testing.expectApproxEqAbs(@as(f32, 1.0), cam.zoom, 1e-5);
    try testing.expect(cam.center.approxEql(.{ .x = 600.0, .y = 360.0 }, 1e-4));
}

test "Camera grid snapping snaps to multiples and respects bypass" {
    var cam: Camera = .{ .grid_snap = true, .grid_spacing = 20.0 };
    const snapped = cam.snapWorld(.{ .x = 113.4, .y = 247.9 }, false);
    try testing.expect(snapped.approxEql(.{ .x = 120.0, .y = 240.0 }, 1e-5));

    const unsnapped = cam.snapWorld(.{ .x = 113.4, .y = 247.9 }, true);
    try testing.expect(unsnapped.approxEql(.{ .x = 113.4, .y = 247.9 }, 1e-5));

    cam.grid_snap = false;
    try testing.expect(cam.snapWorld(.{ .x = 113.4, .y = 247.9 }, false).approxEql(.{ .x = 113.4, .y = 247.9 }, 1e-5));
}
