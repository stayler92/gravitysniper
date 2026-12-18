const std = @import("std");

/// RGBA8 color used across tessellation, batches, and GPU backends.
pub const Color = extern struct {
    r: u8,
    g: u8,
    b: u8,
    a: u8 = 255,

    pub const white: Color = .{ .r = 255, .g = 255, .b = 255, .a = 255 };
    pub const black: Color = .{ .r = 0, .g = 0, .b = 0, .a = 255 };
    pub const transparent: Color = .{ .r = 0, .g = 0, .b = 0, .a = 0 };

    pub fn rgb(r: u8, g: u8, b: u8) Color {
        return .{ .r = r, .g = g, .b = b, .a = 255 };
    }

    pub fn rgba(r: u8, g: u8, b: u8, a: u8) Color {
        return .{ .r = r, .g = g, .b = b, .a = a };
    }

    pub fn withAlpha(self: Color, a: u8) Color {
        return .{ .r = self.r, .g = self.g, .b = self.b, .a = a };
    }

    pub fn mulAlpha(self: Color, factor: f32) Color {
        const clamped = std.math.clamp(factor, 0.0, 1.0);
        const scaled = @as(f32, @floatFromInt(self.a)) * clamped;
        return .{
            .r = self.r,
            .g = self.g,
            .b = self.b,
            .a = @intFromFloat(std.math.clamp(@round(scaled), 0.0, 255.0)),
        };
    }

    pub fn lerp(a: Color, b: Color, t: f32) Color {
        const k = std.math.clamp(t, 0.0, 1.0);
        return .{
            .r = lerpChannel(a.r, b.r, k),
            .g = lerpChannel(a.g, b.g, k),
            .b = lerpChannel(a.b, b.b, k),
            .a = lerpChannel(a.a, b.a, k),
        };
    }

    fn lerpChannel(a: u8, b: u8, t: f32) u8 {
        const fa: f32 = @floatFromInt(a);
        const fb: f32 = @floatFromInt(b);
        return @intFromFloat(std.math.clamp(@round(fa + (fb - fa) * t), 0.0, 255.0));
    }

    pub fn eql(self: Color, other: Color) bool {
        return self.r == other.r and self.g == other.g and self.b == other.b and self.a == other.a;
    }
};

/// Axis-aligned rectangle in screen or logical pixel coordinates.
pub const Rect = struct {
    x: f32,
    y: f32,
    width: f32,
    height: f32,

    pub fn right(self: Rect) f32 {
        return self.x + self.width;
    }

    pub fn bottom(self: Rect) f32 {
        return self.y + self.height;
    }

    pub fn isEmpty(self: Rect) bool {
        return self.width <= 0.0 or self.height <= 0.0;
    }

    /// Returns the intersection of two rectangles, or an empty rectangle if disjoint.
    pub fn intersect(self: Rect, other: Rect) Rect {
        const x0 = @max(self.x, other.x);
        const y0 = @max(self.y, other.y);
        const x1 = @min(self.right(), other.right());
        const y1 = @min(self.bottom(), other.bottom());
        return .{
            .x = x0,
            .y = y0,
            .width = @max(0.0, x1 - x0),
            .height = @max(0.0, y1 - y0),
        };
    }

    pub fn eql(self: Rect, other: Rect) bool {
        return self.x == other.x and self.y == other.y and self.width == other.width and self.height == other.height;
    }
};

/// Normalized texture sub-rectangle in `[0, 1] x [0, 1]` UV coordinates.
pub const UvRect = struct {
    u0: f32 = 0.0,
    v0: f32 = 0.0,
    u1: f32 = 1.0,
    v1: f32 = 1.0,

    pub const full: UvRect = .{};

    pub fn solid(u: f32, v: f32) UvRect {
        return .{ .u0 = u, .v0 = v, .u1 = u, .v1 = v };
    }
};

/// Logical world-space 2D coordinate (distinct from `ScreenPos` to prevent space mix-ups).
pub const WorldPos = struct {
    x: f32,
    y: f32,

    pub fn init(x: f32, y: f32) WorldPos {
        return .{ .x = x, .y = y };
    }
};

/// Screen-space 2D pixel coordinate (distinct from `WorldPos`).
pub const ScreenPos = struct {
    x: f32,
    y: f32,

    pub fn init(x: f32, y: f32) ScreenPos {
        return .{ .x = x, .y = y };
    }

    pub fn add(self: ScreenPos, dx: f32, dy: f32) ScreenPos {
        return .{ .x = self.x + dx, .y = self.y + dy };
    }
};

pub const Dimensions = struct {
    width: f32,
    height: f32,
};

pub const CornerRadius = struct {
    top_left: f32 = 0.0,
    top_right: f32 = 0.0,
    bottom_left: f32 = 0.0,
    bottom_right: f32 = 0.0,

    pub const zero: CornerRadius = .{};

    pub fn uniform(r: f32) CornerRadius {
        return .{
            .top_left = r,
            .top_right = r,
            .bottom_left = r,
            .bottom_right = r,
        };
    }

    pub fn isZero(self: CornerRadius) bool {
        return self.top_left <= 0.0 and self.top_right <= 0.0 and self.bottom_left <= 0.0 and self.bottom_right <= 0.0;
    }
};

pub const BorderWidth = struct {
    left: f32 = 0.0,
    right: f32 = 0.0,
    top: f32 = 0.0,
    bottom: f32 = 0.0,

    pub const zero: BorderWidth = .{};

    pub fn uniform(w: f32) BorderWidth {
        return .{ .left = w, .right = w, .top = w, .bottom = w };
    }

    pub fn isZero(self: BorderWidth) bool {
        return self.left <= 0.0 and self.right <= 0.0 and self.top <= 0.0 and self.bottom <= 0.0;
    }
};

pub const BlendMode = enum(u4) {
    alpha = 0,
    additive = 1,
    premultiplied = 2,
};

pub const TextureHandle = enum(u32) {
    invalid = 0,
    _,

    pub fn isValid(self: TextureHandle) bool {
        return self != .invalid;
    }
};

pub const TargetHandle = enum(u32) {
    invalid = 0,
    _,

    pub fn isValid(self: TargetHandle) bool {
        return self != .invalid;
    }
};

pub const ShaderHandle = enum(u32) {
    invalid = 0,
    _,

    pub fn isValid(self: ShaderHandle) bool {
        return self != .invalid;
    }
};

/// Single universal 2D vertex format emitted by the pure-Zig tessellator.
pub const Vertex2D = extern struct {
    x: f32,
    y: f32,
    u: f32,
    v: f32,
    color: Color,
};

/// Typed uniform scalar/vector/texture value passed to backends via `setShader`.
pub const UniformValue = union(enum) {
    float: f32,
    vec2: [2]f32,
    vec3: [3]f32,
    vec4: [4]f32,
    int: i32,
    texture: TextureHandle,
};

/// Named shader uniform binding generated from a schema shader's typed `Uniforms` struct.
pub const UniformBinding = struct {
    name: [:0]const u8,
    value: UniformValue,
};

test "Color helpers and Rect intersection" {
    const a = Color.rgba(0, 100, 200, 100);
    const b = Color.rgba(100, 200, 100, 200);
    const mid = Color.lerp(a, b, 0.5);
    try std.testing.expectEqual(@as(u8, 50), mid.r);
    try std.testing.expectEqual(@as(u8, 150), mid.g);
    try std.testing.expectEqual(@as(u8, 150), mid.b);
    try std.testing.expectEqual(@as(u8, 150), mid.a);

    const r1: Rect = .{ .x = 10, .y = 20, .width = 100, .height = 50 };
    const r2: Rect = .{ .x = 50, .y = 0, .width = 100, .height = 40 };
    const inter = r1.intersect(r2);
    try std.testing.expectEqual(Rect{ .x = 50, .y = 20, .width = 60, .height = 20 }, inter);

    const disjoint = r1.intersect(.{ .x = 200, .y = 200, .width = 10, .height = 10 });
    try std.testing.expect(disjoint.isEmpty());
}
