const std = @import("std");
const types = @import("types.zig");

pub const Color = types.Color;
pub const Rect = types.Rect;
pub const UvRect = types.UvRect;
pub const ScreenPos = types.ScreenPos;
pub const CornerRadius = types.CornerRadius;
pub const BorderWidth = types.BorderWidth;
pub const Vertex2D = types.Vertex2D;

const white_u: f32 = 0.5;
const white_v: f32 = 0.5;

fn autoCircleSegments(radius: f32) u32 {
    if (radius <= 2.0) return 10;
    const raw: u32 = @intFromFloat(@ceil(radius * 0.75));
    return std.math.clamp(raw, 12, 64);
}

fn autoCornerSegments(radius: f32) u32 {
    if (radius <= 1.0) return 2;
    const raw: u32 = @intFromFloat(@ceil(radius * 0.5));
    return std.math.clamp(raw, 4, 16);
}

/// Push an axis-aligned textured quad (CCW in screen Y-down coordinates: TL, BL, BR, TR).
pub fn pushTexturedQuad(
    allocator: std.mem.Allocator,
    verts: *std.ArrayListUnmanaged(Vertex2D),
    indices: *std.ArrayListUnmanaged(u32),
    dest: Rect,
    uv: UvRect,
    color: Color,
) !void {
    if (dest.isEmpty() or color.a == 0) return;

    const base: u32 = @intCast(verts.items.len);
    try verts.appendSlice(allocator, &.{
        .{ .x = dest.x, .y = dest.y, .u = uv.u0, .v = uv.v0, .color = color },
        .{ .x = dest.x, .y = dest.bottom(), .u = uv.u0, .v = uv.v1, .color = color },
        .{ .x = dest.right(), .y = dest.bottom(), .u = uv.u1, .v = uv.v1, .color = color },
        .{ .x = dest.right(), .y = dest.y, .u = uv.u1, .v = uv.v0, .color = color },
    });
    try indices.appendSlice(allocator, &.{
        base + 0, base + 1, base + 2,
        base + 0, base + 2, base + 3,
    });
}

/// Push a sprite quad with optional rotation around a normalized pivot (`0.5, 0.5` = center).
pub fn pushSpriteQuad(
    allocator: std.mem.Allocator,
    verts: *std.ArrayListUnmanaged(Vertex2D),
    indices: *std.ArrayListUnmanaged(u32),
    dest: Rect,
    uv: UvRect,
    tint: Color,
    rotation_rad: f32,
    pivot_norm: [2]f32,
) !void {
    if (dest.isEmpty() or tint.a == 0) return;
    if (rotation_rad == 0.0) {
        return pushTexturedQuad(allocator, verts, indices, dest, uv, tint);
    }

    const px = dest.x + dest.width * pivot_norm[0];
    const py = dest.y + dest.height * pivot_norm[1];
    const c = @cos(rotation_rad);
    const s = @sin(rotation_rad);

    const corners = [4][2]f32{
        .{ dest.x - px, dest.y - py },
        .{ dest.x - px, dest.bottom() - py },
        .{ dest.right() - px, dest.bottom() - py },
        .{ dest.right() - px, dest.y - py },
    };
    const uvs = [4][2]f32{
        .{ uv.u0, uv.v0 },
        .{ uv.u0, uv.v1 },
        .{ uv.u1, uv.v1 },
        .{ uv.u1, uv.v0 },
    };

    const base: u32 = @intCast(verts.items.len);
    var out: [4]Vertex2D = undefined;
    for (0..4) |i| {
        const lx = corners[i][0];
        const ly = corners[i][1];
        out[i] = .{
            .x = px + lx * c - ly * s,
            .y = py + lx * s + ly * c,
            .u = uvs[i][0],
            .v = uvs[i][1],
            .color = tint,
        };
    }
    try verts.appendSlice(allocator, &out);
    try indices.appendSlice(allocator, &.{
        base + 0, base + 1, base + 2,
        base + 0, base + 2, base + 3,
    });
}

/// Push a solid untextured filled rectangle (expects `whiteTexture()`).
pub fn pushRect(
    allocator: std.mem.Allocator,
    verts: *std.ArrayListUnmanaged(Vertex2D),
    indices: *std.ArrayListUnmanaged(u32),
    rect: Rect,
    color: Color,
) !void {
    return pushTexturedQuad(allocator, verts, indices, rect, UvRect.solid(white_u, white_v), color);
}

/// Push an inset rectangular outline of uniform `thickness`.
pub fn pushRectOutline(
    allocator: std.mem.Allocator,
    verts: *std.ArrayListUnmanaged(Vertex2D),
    indices: *std.ArrayListUnmanaged(u32),
    rect: Rect,
    thickness: f32,
    color: Color,
) !void {
    if (rect.isEmpty() or thickness <= 0.0 or color.a == 0) return;
    const t = @min(thickness, @min(rect.width, rect.height) * 0.5);
    // Top & bottom spans full width; left & right span inner height.
    try pushRect(allocator, verts, indices, .{ .x = rect.x, .y = rect.y, .width = rect.width, .height = t }, color);
    try pushRect(allocator, verts, indices, .{ .x = rect.x, .y = rect.bottom() - t, .width = rect.width, .height = t }, color);
    const inner_h = rect.height - 2.0 * t;
    if (inner_h > 0.0) {
        try pushRect(allocator, verts, indices, .{ .x = rect.x, .y = rect.y + t, .width = t, .height = inner_h }, color);
        try pushRect(allocator, verts, indices, .{ .x = rect.right() - t, .y = rect.y + t, .width = t, .height = inner_h }, color);
    }
}

/// Push a filled rounded rectangle with independent per-corner radii.
pub fn pushRoundedRect(
    allocator: std.mem.Allocator,
    verts: *std.ArrayListUnmanaged(Vertex2D),
    indices: *std.ArrayListUnmanaged(u32),
    rect: Rect,
    radius: CornerRadius,
    color: Color,
) !void {
    if (rect.isEmpty() or color.a == 0) return;
    if (radius.isZero()) {
        return pushRect(allocator, verts, indices, rect, color);
    }

    const max_r = @min(rect.width, rect.height) * 0.5;
    const r_tl = std.math.clamp(radius.top_left, 0.0, max_r);
    const r_tr = std.math.clamp(radius.top_right, 0.0, max_r);
    const r_br = std.math.clamp(radius.bottom_right, 0.0, max_r);
    const r_bl = std.math.clamp(radius.bottom_left, 0.0, max_r);

    const center_idx: u32 = @intCast(verts.items.len);
    try verts.append(allocator, .{
        .x = rect.x + rect.width * 0.5,
        .y = rect.y + rect.height * 0.5,
        .u = white_u,
        .v = white_v,
        .color = color,
    });

    const first_perim: u32 = @intCast(verts.items.len);
    const pi = std.math.pi;
    const half_pi = pi * 0.5;

    // Walk perimeter CCW in screen Y-down:
    // Top-left (1.5*pi -> pi), Bottom-left (pi -> 0.5*pi),
    // Bottom-right (0.5*pi -> 0), Top-right (2*pi -> 1.5*pi).
    const CornerArc = struct { cx: f32, cy: f32, r: f32, a0: f32, a1: f32 };
    const corners = [4]CornerArc{
        .{ .cx = rect.x + r_tl, .cy = rect.y + r_tl, .r = r_tl, .a0 = 1.5 * pi, .a1 = pi },
        .{ .cx = rect.x + r_bl, .cy = rect.bottom() - r_bl, .r = r_bl, .a0 = pi, .a1 = half_pi },
        .{ .cx = rect.right() - r_br, .cy = rect.bottom() - r_br, .r = r_br, .a0 = half_pi, .a1 = 0.0 },
        .{ .cx = rect.right() - r_tr, .cy = rect.y + r_tr, .r = r_tr, .a0 = 2.0 * pi, .a1 = 1.5 * pi },
    };

    for (corners) |c| {
        if (c.r <= 0.0) {
            try verts.append(allocator, .{
                .x = c.cx,
                .y = c.cy,
                .u = white_u,
                .v = white_v,
                .color = color,
            });
        } else {
            const segs = autoCornerSegments(c.r);
            for (0..segs + 1) |i| {
                const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(segs));
                const angle = c.a0 + (c.a1 - c.a0) * t;
                try verts.append(allocator, .{
                    .x = c.cx + @cos(angle) * c.r,
                    .y = c.cy + @sin(angle) * c.r,
                    .u = white_u,
                    .v = white_v,
                    .color = color,
                });
            }
        }
    }

    const perim_count: u32 = @intCast(verts.items.len - first_perim);
    for (0..perim_count) |i| {
        const cur = first_perim + @as(u32, @intCast(i));
        const nxt = first_perim + @as(u32, @intCast((i + 1) % perim_count));
        try indices.appendSlice(allocator, &.{ center_idx, cur, nxt });
    }
}

/// Push a rounded border supporting per-side widths and per-corner radii (matches Clay borders).
pub fn pushRoundedBorder(
    allocator: std.mem.Allocator,
    verts: *std.ArrayListUnmanaged(Vertex2D),
    indices: *std.ArrayListUnmanaged(u32),
    rect: Rect,
    width: BorderWidth,
    radius: CornerRadius,
    color: Color,
) !void {
    if (rect.isEmpty() or width.isZero() or color.a == 0) return;

    const max_r = @min(rect.width, rect.height) * 0.5;
    const r_tl = std.math.clamp(radius.top_left, 0.0, max_r);
    const r_tr = std.math.clamp(radius.top_right, 0.0, max_r);
    const r_br = std.math.clamp(radius.bottom_right, 0.0, max_r);
    const r_bl = std.math.clamp(radius.bottom_left, 0.0, max_r);

    const bw_l = std.math.clamp(width.left, 0.0, rect.width);
    const bw_r = std.math.clamp(width.right, 0.0, rect.width);
    const bw_t = std.math.clamp(width.top, 0.0, rect.height);
    const bw_b = std.math.clamp(width.bottom, 0.0, rect.height);

    // Straight edges spanning between corner radii (or corner widths when radius == 0).
    if (bw_t > 0.0) {
        const x0 = rect.x + r_tl;
        const x1 = rect.right() - r_tr;
        if (x1 > x0) {
            try pushRect(allocator, verts, indices, .{ .x = x0, .y = rect.y, .width = x1 - x0, .height = bw_t }, color);
        }
    }
    if (bw_b > 0.0) {
        const x0 = rect.x + r_bl;
        const x1 = rect.right() - r_br;
        if (x1 > x0) {
            try pushRect(allocator, verts, indices, .{ .x = x0, .y = rect.bottom() - bw_b, .width = x1 - x0, .height = bw_b }, color);
        }
    }
    if (bw_l > 0.0) {
        const y0 = rect.y + @max(r_tl, bw_t);
        const y1 = rect.bottom() - @max(r_bl, bw_b);
        if (y1 > y0) {
            try pushRect(allocator, verts, indices, .{ .x = rect.x, .y = y0, .width = bw_l, .height = y1 - y0 }, color);
        }
    }
    if (bw_r > 0.0) {
        const y0 = rect.y + @max(r_tr, bw_t);
        const y1 = rect.bottom() - @max(r_br, bw_b);
        if (y1 > y0) {
            try pushRect(allocator, verts, indices, .{ .x = rect.right() - bw_r, .y = y0, .width = bw_r, .height = y1 - y0 }, color);
        }
    }

    // Rounded corners (elliptical inner cutout when horizontal/vertical widths differ).
    const pi = std.math.pi;
    const half_pi = pi * 0.5;
    try pushCornerBorderArc(allocator, verts, indices, rect.x + r_tl, rect.y + r_tl, r_tl, bw_l, bw_t, pi, 1.5 * pi, color);
    try pushCornerBorderArc(allocator, verts, indices, rect.right() - r_tr, rect.y + r_tr, r_tr, bw_r, bw_t, 1.5 * pi, 2.0 * pi, color);
    try pushCornerBorderArc(allocator, verts, indices, rect.right() - r_br, rect.bottom() - r_br, r_br, bw_r, bw_b, 0.0, half_pi, color);
    try pushCornerBorderArc(allocator, verts, indices, rect.x + r_bl, rect.bottom() - r_bl, r_bl, bw_l, bw_b, half_pi, pi, color);
}

fn pushCornerBorderArc(
    allocator: std.mem.Allocator,
    verts: *std.ArrayListUnmanaged(Vertex2D),
    indices: *std.ArrayListUnmanaged(u32),
    cx: f32,
    cy: f32,
    r_out: f32,
    bw_horiz: f32,
    bw_vert: f32,
    a0: f32,
    a1: f32,
    color: Color,
) !void {
    if (r_out <= 0.0 or (bw_horiz <= 0.0 and bw_vert <= 0.0)) return;
    const rx_in = @max(0.0, r_out - bw_horiz);
    const ry_in = @max(0.0, r_out - bw_vert);
    const segs = autoCornerSegments(r_out);
    const base: u32 = @intCast(verts.items.len);

    for (0..segs + 1) |i| {
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(segs));
        const angle = a0 + (a1 - a0) * t;
        const ca = @cos(angle);
        const sa = @sin(angle);
        try verts.appendSlice(allocator, &.{
            .{ .x = cx + ca * r_out, .y = cy + sa * r_out, .u = white_u, .v = white_v, .color = color },
            .{ .x = cx + ca * rx_in, .y = cy + sa * ry_in, .u = white_u, .v = white_v, .color = color },
        });
    }

    for (0..segs) |i| {
        const out0 = base + @as(u32, @intCast(i * 2));
        const in0 = out0 + 1;
        const out1 = out0 + 2;
        const in1 = out0 + 3;
        try indices.appendSlice(allocator, &.{ out0, in0, out1, in0, in1, out1 });
    }
}

/// Push a thick line segment between `a` and `b` as a single quad.
pub fn pushLine(
    allocator: std.mem.Allocator,
    verts: *std.ArrayListUnmanaged(Vertex2D),
    indices: *std.ArrayListUnmanaged(u32),
    a: ScreenPos,
    b: ScreenPos,
    thickness: f32,
    color: Color,
) !void {
    return pushLineGradient(allocator, verts, indices, a, b, thickness, color, color);
}

/// Push a thick line segment with distinct start and end vertex colors.
pub fn pushLineGradient(
    allocator: std.mem.Allocator,
    verts: *std.ArrayListUnmanaged(Vertex2D),
    indices: *std.ArrayListUnmanaged(u32),
    a: ScreenPos,
    b: ScreenPos,
    thickness: f32,
    color_a: Color,
    color_b: Color,
) !void {
    if (thickness <= 0.0 or (color_a.a == 0 and color_b.a == 0)) return;
    const dx = b.x - a.x;
    const dy = b.y - a.y;
    const len_sq = dx * dx + dy * dy;
    if (len_sq <= 1e-8) return;

    const inv_len = 1.0 / @sqrt(len_sq);
    const half_t = thickness * 0.5;
    const nx = -dy * inv_len * half_t;
    const ny = dx * inv_len * half_t;

    const base: u32 = @intCast(verts.items.len);
    try verts.appendSlice(allocator, &.{
        .{ .x = a.x - nx, .y = a.y - ny, .u = white_u, .v = white_v, .color = color_a },
        .{ .x = a.x + nx, .y = a.y + ny, .u = white_u, .v = white_v, .color = color_a },
        .{ .x = b.x + nx, .y = b.y + ny, .u = white_u, .v = white_v, .color = color_b },
        .{ .x = b.x - nx, .y = b.y - ny, .u = white_u, .v = white_v, .color = color_b },
    });
    try indices.appendSlice(allocator, &.{
        base + 0, base + 1, base + 2,
        base + 0, base + 2, base + 3,
    });
}

/// Push a filled triangle. Corners may be given in either winding order.
pub fn pushTriangle(
    allocator: std.mem.Allocator,
    verts: *std.ArrayListUnmanaged(Vertex2D),
    indices: *std.ArrayListUnmanaged(u32),
    a: ScreenPos,
    b: ScreenPos,
    c: ScreenPos,
    color: Color,
) !void {
    const cross = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);
    if (@abs(cross) <= 1e-6 or color.a == 0) return;
    // Match the quad winding (counterclockwise on a Y-down screen) so back-face culling keeps it.
    const second = if (cross < 0.0) b else c;
    const third = if (cross < 0.0) c else b;

    const base: u32 = @intCast(verts.items.len);
    for ([_]ScreenPos{ a, second, third }) |p| {
        try verts.append(allocator, .{ .x = p.x, .y = p.y, .u = white_u, .v = white_v, .color = color });
    }
    try indices.appendSlice(allocator, &.{ base + 0, base + 1, base + 2 });
}

/// Push a filled circle as a triangle fan. Pass `segments == 0` for automatic LOD.
pub fn pushCircle(
    allocator: std.mem.Allocator,
    verts: *std.ArrayListUnmanaged(Vertex2D),
    indices: *std.ArrayListUnmanaged(u32),
    center: ScreenPos,
    radius: f32,
    color: Color,
    segments: u32,
) !void {
    if (radius <= 0.0 or color.a == 0) return;
    const segs = if (segments == 0) autoCircleSegments(radius) else @max(segments, 3);
    const center_idx: u32 = @intCast(verts.items.len);
    try verts.append(allocator, .{
        .x = center.x,
        .y = center.y,
        .u = white_u,
        .v = white_v,
        .color = color,
    });

    const first_ring: u32 = @intCast(verts.items.len);
    const step = (std.math.pi * 2.0) / @as(f32, @floatFromInt(segs));
    for (0..segs) |i| {
        const angle = -step * @as(f32, @floatFromInt(i));
        try verts.append(allocator, .{
            .x = center.x + @cos(angle) * radius,
            .y = center.y + @sin(angle) * radius,
            .u = white_u,
            .v = white_v,
            .color = color,
        });
    }

    for (0..segs) |i| {
        const cur = first_ring + @as(u32, @intCast(i));
        const nxt = first_ring + @as(u32, @intCast((i + 1) % segs));
        try indices.appendSlice(allocator, &.{ center_idx, cur, nxt });
    }
}

/// Push a circular ring outline centered at `center` with `thickness`.
pub fn pushCircleOutline(
    allocator: std.mem.Allocator,
    verts: *std.ArrayListUnmanaged(Vertex2D),
    indices: *std.ArrayListUnmanaged(u32),
    center: ScreenPos,
    radius: f32,
    thickness: f32,
    color: Color,
    segments: u32,
) !void {
    if (radius <= 0.0 or thickness <= 0.0 or color.a == 0) return;
    const half_t = thickness * 0.5;
    const inner = @max(0.0, radius - half_t);
    const outer = radius + half_t;
    return pushRing(allocator, verts, indices, center, inner, outer, 0.0, std.math.pi * 2.0, segments, color);
}

/// Push a full or partial ring arc from `start_angle` to `end_angle` (in radians).
/// Pass `segments == 0` for automatic LOD scaled by outer radius and arc span.
pub fn pushRing(
    allocator: std.mem.Allocator,
    verts: *std.ArrayListUnmanaged(Vertex2D),
    indices: *std.ArrayListUnmanaged(u32),
    center: ScreenPos,
    inner_radius: f32,
    outer_radius: f32,
    start_angle: f32,
    end_angle: f32,
    segments: u32,
    color: Color,
) !void {
    const r_in = @max(0.0, inner_radius);
    const r_out = @max(r_in, outer_radius);
    const span = end_angle - start_angle;
    if (r_out <= r_in or @abs(span) <= 1e-5 or color.a == 0) return;

    const full_segs = if (segments == 0) autoCircleSegments(r_out) else @max(segments, 3);
    const span_frac = @min(@abs(span) / (std.math.pi * 2.0), 1.0);
    const segs: u32 = if (segments == 0)
        @max(3, @as(u32, @intFromFloat(@ceil(@as(f32, @floatFromInt(full_segs)) * span_frac))))
    else
        full_segs;

    const base: u32 = @intCast(verts.items.len);
    for (0..segs + 1) |i| {
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(segs));
        const angle = start_angle + span * t;
        const ca = @cos(angle);
        const sa = @sin(angle);
        try verts.appendSlice(allocator, &.{
            .{ .x = center.x + ca * r_out, .y = center.y + sa * r_out, .u = white_u, .v = white_v, .color = color },
            .{ .x = center.x + ca * r_in, .y = center.y + sa * r_in, .u = white_u, .v = white_v, .color = color },
        });
    }

    for (0..segs) |i| {
        const out0 = base + @as(u32, @intCast(i * 2));
        const in0 = out0 + 1;
        const out1 = out0 + 2;
        const in1 = out0 + 3;
        try indices.appendSlice(allocator, &.{ out0, in0, out1, in0, in1, out1 });
    }
}

fn verifyMeshValid(verts: []const Vertex2D, indices: []const u32) !void {
    try std.testing.expect(indices.len > 0);
    try std.testing.expectEqual(@as(usize, 0), indices.len % 3);
    for (indices) |idx| {
        try std.testing.expect(idx < verts.len);
    }
}

test "tessellation emits valid indexed meshes for all 2D primitives" {
    const allocator = std.testing.allocator;
    var verts: std.ArrayListUnmanaged(Vertex2D) = .empty;
    defer verts.deinit(allocator);
    var indices: std.ArrayListUnmanaged(u32) = .empty;
    defer indices.deinit(allocator);

    const red = Color.rgb(220, 40, 60);
    const blue = Color.rgba(40, 120, 240, 200);

    // 1. Rect
    try pushRect(allocator, &verts, &indices, .{ .x = 10, .y = 20, .width = 100, .height = 50 }, red);
    try std.testing.expectEqual(@as(usize, 4), verts.items.len);
    try std.testing.expectEqual(@as(usize, 6), indices.items.len);
    try verifyMeshValid(verts.items, indices.items);

    // 2. Rect outline
    const before_outline = indices.items.len;
    try pushRectOutline(allocator, &verts, &indices, .{ .x = 0, .y = 0, .width = 40, .height = 30 }, 2.0, blue);
    try std.testing.expectEqual(@as(usize, 24), indices.items.len - before_outline);
    try verifyMeshValid(verts.items, indices.items);

    // 3. Rounded rect
    const before_rr = indices.items.len;
    try pushRoundedRect(allocator, &verts, &indices, .{ .x = 0, .y = 0, .width = 80, .height = 40 }, CornerRadius.uniform(8.0), red);
    try std.testing.expect(indices.items.len > before_rr);
    try verifyMeshValid(verts.items, indices.items);

    // 4. Rounded border (per-side widths + per-corner radii)
    const before_rb = indices.items.len;
    try pushRoundedBorder(
        allocator,
        &verts,
        &indices,
        .{ .x = 0, .y = 0, .width = 120, .height = 60 },
        .{ .left = 2, .right = 2, .top = 3, .bottom = 1 },
        .{ .top_left = 10, .top_right = 10, .bottom_left = 4, .bottom_right = 4 },
        blue,
    );
    try std.testing.expect(indices.items.len > before_rb);
    try verifyMeshValid(verts.items, indices.items);

    // 5. Thick line
    const before_line = indices.items.len;
    try pushLine(allocator, &verts, &indices, .{ .x = 0, .y = 0 }, .{ .x = 100, .y = 50 }, 3.0, red);
    try std.testing.expectEqual(@as(usize, 6), indices.items.len - before_line);
    try verifyMeshValid(verts.items, indices.items);

    // 6. Filled circle
    const before_circle = indices.items.len;
    try pushCircle(allocator, &verts, &indices, .{ .x = 50, .y = 50 }, 20.0, blue, 16);
    try std.testing.expectEqual(@as(usize, 16 * 3), indices.items.len - before_circle);
    try verifyMeshValid(verts.items, indices.items);

    // 7. Circle outline & partial ring arc
    const before_ring = indices.items.len;
    try pushRing(allocator, &verts, &indices, .{ .x = 50, .y = 50 }, 10.0, 14.0, 0.0, std.math.pi, 12, red);
    try std.testing.expectEqual(@as(usize, 12 * 6), indices.items.len - before_ring);
    try verifyMeshValid(verts.items, indices.items);

    // 8. Rotated sprite quad preserves UV and tint
    const v_start = verts.items.len;
    const uv: UvRect = .{ .u0 = 0.25, .v0 = 0.5, .u1 = 0.5, .v1 = 0.75 };
    try pushSpriteQuad(allocator, &verts, &indices, .{ .x = 20, .y = 20, .width = 16, .height = 16 }, uv, blue, std.math.pi * 0.25, .{ 0.5, 0.5 });
    try std.testing.expectEqual(@as(usize, 4), verts.items.len - v_start);
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), verts.items[v_start].u, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), verts.items[v_start].v, 1e-6);
    try std.testing.expect(verts.items[v_start].color.eql(blue));
    try verifyMeshValid(verts.items, indices.items);

    // 9. Triangles share the quad winding for either corner order; degenerate ones vanish
    for ([_][3]ScreenPos{
        .{ .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, .{ .x = 0, .y = 10 } },
        .{ .{ .x = 0, .y = 0 }, .{ .x = 0, .y = 10 }, .{ .x = 10, .y = 0 } },
    }) |t| {
        const first = verts.items.len;
        try pushTriangle(allocator, &verts, &indices, t[0], t[1], t[2], red);
        const v = verts.items[first..];
        try std.testing.expectEqual(@as(usize, 3), v.len);
        const cross = (v[1].x - v[0].x) * (v[2].y - v[0].y) - (v[1].y - v[0].y) * (v[2].x - v[0].x);
        try std.testing.expect(cross < 0.0);
    }
    try verifyMeshValid(verts.items, indices.items);
    const before_flat = indices.items.len;
    try pushTriangle(allocator, &verts, &indices, .{ .x = 0, .y = 0 }, .{ .x = 5, .y = 5 }, .{ .x = 10, .y = 10 }, red);
    try std.testing.expectEqual(before_flat, indices.items.len);
}
