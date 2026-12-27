//! Shot-local geometry. +X follows the barrel, flight, or force direction.
const zrend = @import("zrend");
const Vec2 = @import("gravity_sniper").types.Vec2;
const Color = zrend.Color;
const Frame = @This();

batch: *zrend.SortedBatch,
layer: u16,
origin: zrend.ScreenPos,
angle: f32,
scale: f32,
axis: Vec2,

pub fn init(batch: *zrend.SortedBatch, layer: u16, vp: zrend.ViewportTransform, center: Vec2, angle: f32) Frame {
    return .{
        .batch = batch,
        .layer = layer,
        .origin = vp.toScreen(.{ .x = center.x, .y = center.y }),
        .angle = angle,
        .scale = vp.scale,
        .axis = Vec2.fromAngle(angle, vp.scale),
    };
}

pub fn point(f: Frame, x: f32, y: f32) zrend.ScreenPos {
    return .{
        .x = f.origin.x + f.axis.x * x - f.axis.y * y,
        .y = f.origin.y + f.axis.y * x + f.axis.x * y,
    };
}

pub fn oriented(f: Frame, angle: f32) Frame {
    var rotated = f;
    rotated.angle = angle;
    rotated.axis = Vec2.fromAngle(angle, f.scale);
    return rotated;
}

pub fn shift(f: Frame, x: f32, y: f32) Frame {
    var moved = f;
    moved.origin = f.point(x, y);
    return moved;
}

pub fn disk(f: Frame, radius: f32, color: Color) !void {
    try f.batch.drawCircle(f.layer, f.origin, f.scale * radius, color, if (radius >= 10) 40 else 24);
}

pub fn arc(f: Frame, radius: f32, a: f32, b: f32, width: f32, color: Color) !void {
    try f.batch.drawRing(f.layer, f.origin, (radius - width / 2) * f.scale, (radius + width / 2) * f.scale, f.angle + @min(a, b), f.angle + @max(a, b), 0, color);
}

pub fn line(f: Frame, x: f32, y: f32, end_x: f32, end_y: f32, width: f32, color: Color) !void {
    try f.batch.drawLine(f.layer, f.point(x, y), f.point(end_x, end_y), width * f.scale, color);
}

pub fn gradient(f: Frame, a: Vec2, b: Vec2, width: f32, start: Color, end: Color) !void {
    try f.batch.drawLineGradient(f.layer, f.point(a.x, a.y), f.point(b.x, b.y), width * f.scale, start, end);
}
