//! Shared entity geometry: evaluated bounds, legal anchor ranges, and the constrained
//! rectangle/segment solvers used by both drawing previews and pinned resizing.
//!
//! Solvers are pure functions of press-time geometry plus the current pointer, so a
//! gesture never accumulates drift and its preview always matches what is committed.
const std = @import("std");
const format = @import("../format/root.zig");

pub const Vec2 = format.Vec2;
pub const Bounds = format.Bounds;
pub const Entity = format.Entity;
pub const EntityKindDef = format.EntityKindDef;
pub const Shape = format.Shape;

const EPS: f32 = 1e-3;
const DIR_EPS: f32 = 1e-5;

/// Rotation increment while the constrain modifier is held on segments.
pub const SEGMENT_ANGLE_STEP: f32 = std.math.pi / 4.0;
/// Start-phase increment while grid snapping is active.
pub const PHASE_ANGLE_STEP: f32 = std.math.pi / 12.0;

/// Live gesture modifiers, sampled every frame.
pub const Modifiers = struct {
    /// Ctrl: resize or draw symmetrically about the center.
    center: bool = false,
    /// Shift: square rectangles, or segment directions in 45 degree steps.
    constrain: bool = false,
    /// Alt: ignore grid snapping.
    bypass_snap: bool = false,
};

pub const Aabb = struct {
    min: Vec2,
    max: Vec2,

    /// Normalized box spanning two arbitrary opposite corners.
    pub fn fromCorners(a: Vec2, b: Vec2) Aabb {
        return .{
            .min = .{ .x = @min(a.x, b.x), .y = @min(a.y, b.y) },
            .max = .{ .x = @max(a.x, b.x), .y = @max(a.y, b.y) },
        };
    }

    fn fromCenter(c: Vec2, half: Vec2) Aabb {
        return .{ .min = c.sub(half), .max = c.add(half) };
    }

    pub fn center(self: Aabb) Vec2 {
        return self.min.add(self.max).scale(0.5);
    }

    pub fn halfSize(self: Aabb) Vec2 {
        return self.max.sub(self.min).scale(0.5);
    }

    pub fn unionWith(a: Aabb, b: Aabb) Aabb {
        return .{
            .min = .{ .x = @min(a.min.x, b.min.x), .y = @min(a.min.y, b.min.y) },
            .max = .{ .x = @max(a.max.x, b.max.x), .y = @max(a.max.y, b.max.y) },
        };
    }

    /// True when `inner` lies fully inside this box or touches its boundary.
    pub fn encloses(self: Aabb, inner: Aabb) bool {
        return inner.min.x >= self.min.x - EPS and inner.min.y >= self.min.y - EPS and
            inner.max.x <= self.max.x + EPS and inner.max.y <= self.max.y + EPS;
    }
};

/// Axis-aligned bounds of `entity`'s physical shape at `preview_time`, excluding pick
/// padding and motion paths.
pub fn entityBounds(entity: *const Entity, preview_time: f32) Aabb {
    const pos = entity.evalPos(preview_time);
    const c = @abs(@cos(entity.rot));
    const s = @abs(@sin(entity.rot));
    return Aabb.fromCenter(pos, switch (entity.shape) {
        .point => .{},
        .circle => |ci| .{ .x = ci.radius, .y = ci.radius },
        .rect => |r| .{
            .x = c * r.half_w + s * r.half_h,
            .y = s * r.half_w + c * r.half_h,
        },
        .segment => |sg| .{
            .x = c * sg.half_length + sg.thickness * 0.5,
            .y = s * sg.half_length + sg.thickness * 0.5,
        },
    });
}

/// Distance from a shape's center to its rim along the world direction `dir` (unit length).
pub fn rimDistance(shape: Shape, rot: f32, dir: Vec2) f32 {
    const half: Vec2 = switch (shape) {
        .point => return 0.0,
        .circle => |c| return c.radius,
        .rect => |r| .{ .x = r.half_w, .y = r.half_h },
        .segment => |s| .{ .x = s.half_length, .y = s.thickness * 0.5 },
    };
    const local = rotateVec(dir, -rot);
    const tx = if (@abs(local.x) > DIR_EPS) half.x / @abs(local.x) else std.math.floatMax(f32);
    const ty = if (@abs(local.y) > DIR_EPS) half.y / @abs(local.y) else std.math.floatMax(f32);
    return @min(tx, ty);
}

pub fn rotateVec(v: Vec2, angle: f32) Vec2 {
    if (@abs(angle) < 1e-6) return v;
    const c = @cos(angle);
    const s = @sin(angle);
    return .{
        .x = v.x * c - v.y * s,
        .y = v.x * s + v.y * c,
    };
}

pub fn unitVec(angle: f32) Vec2 {
    return .{ .x = @cos(angle), .y = @sin(angle) };
}

pub fn snapAngle(angle: f32, step: f32) f32 {
    return @round(angle / step) * step;
}

/// Wraps an angle into `[0, tau)`, treating a full turn as zero.
pub fn normalizeRadians(angle: f32) f32 {
    if (!std.math.isFinite(angle)) return 0.0;
    const wrapped = @mod(angle, std.math.tau);
    return if (wrapped >= std.math.tau - 1e-5) 0.0 else wrapped;
}

// ----------------------------------------------------------------------------
// Anchor Constraints
// ----------------------------------------------------------------------------

/// Clamps an anchor to the level bounds and the kind's axis lock (the lock wins).
pub fn clampAnchor(kdef: ?*const EntityKindDef, bounds: Bounds, pos: Vec2) Vec2 {
    const lock: format.AxisLock = if (kdef) |k| k.axis_lock else .none;
    var out = lock.clampPos(pos);
    out.x = std.math.clamp(out.x, 0.0, bounds.width);
    out.y = std.math.clamp(out.y, 0.0, bounds.height);
    return lock.clampPos(out);
}

/// Legal anchor positions for one entity kind. A locked axis has zero extent.
pub const AnchorRange = struct {
    min: Vec2,
    max: Vec2,

    pub fn init(kdef: ?*const EntityKindDef, bounds: Bounds) AnchorRange {
        const far = std.math.floatMax(f32);
        return .{
            .min = clampAnchor(kdef, bounds, .{ .x = -far, .y = -far }),
            .max = clampAnchor(kdef, bounds, .{ .x = far, .y = far }),
        };
    }

    pub fn clamp(self: AnchorRange, p: Vec2) Vec2 {
        return .{
            .x = std.math.clamp(p.x, self.min.x, self.max.x),
            .y = std.math.clamp(p.y, self.min.y, self.max.y),
        };
    }

    pub fn contains(self: AnchorRange, p: Vec2) bool {
        return p.x >= self.min.x - EPS and p.x <= self.max.x + EPS and
            p.y >= self.min.y - EPS and p.y <= self.max.y + EPS;
    }
};

/// Intersection of every selected anchor's permissible displacement. Locked axes stay
/// fixed without blocking other members; an axis nobody can move on yields zero.
pub const DeltaRange = struct {
    x: Interval = .{},
    y: Interval = .{},
    free_x: bool = false,
    free_y: bool = false,

    pub fn include(self: *DeltaRange, anchor: Vec2, range: AnchorRange) void {
        includeAxis(&self.x, &self.free_x, anchor.x, range.min.x, range.max.x);
        includeAxis(&self.y, &self.free_y, anchor.y, range.min.y, range.max.y);
    }

    pub fn clamp(self: DeltaRange, delta: Vec2) Vec2 {
        return .{
            .x = if (self.free_x) self.x.clamp(delta.x) else 0.0,
            .y = if (self.free_y) self.y.clamp(delta.y) else 0.0,
        };
    }

    fn includeAxis(interval: *Interval, free: *bool, anchor: f32, min: f32, max: f32) void {
        if (min == max) return;
        free.* = true;
        // Always admit zero so one out-of-range anchor cannot force the group to jump.
        interval.lo = @max(interval.lo, @min(0.0, min - anchor));
        interval.hi = @min(interval.hi, @max(0.0, max - anchor));
    }
};

const Interval = struct {
    lo: f32 = -std.math.floatMax(f32),
    hi: f32 = std.math.floatMax(f32),

    fn clamp(self: Interval, v: f32) f32 {
        return std.math.clamp(v, self.lo, self.hi);
    }

    fn contains(self: Interval, v: f32) bool {
        return v >= self.lo - EPS and v <= self.hi + EPS;
    }

    fn intersect(a: Interval, b: Interval) ?Interval {
        const out: Interval = .{ .lo = @max(a.lo, b.lo), .hi = @min(a.hi, b.hi) };
        if (out.lo > out.hi + EPS) return null;
        return .{ .lo = @min(out.lo, out.hi), .hi = out.hi };
    }

    /// Values of `t` keeping `origin + dir * t` inside `[min, max]`.
    fn alongAxis(origin: f32, dir: f32, min: f32, max: f32) ?Interval {
        if (@abs(dir) < DIR_EPS) {
            return if (origin < min - EPS or origin > max + EPS) null else .{};
        }
        const a = (min - origin) / dir;
        const b = (max - origin) / dir;
        return .{ .lo = @min(a, b), .hi = @max(a, b) };
    }

    fn alongRay(origin: Vec2, dir: Vec2, range: AnchorRange) ?Interval {
        const x = alongAxis(origin.x, dir.x, range.min.x, range.max.x) orelse return null;
        const y = alongAxis(origin.y, dir.y, range.min.y, range.max.y) orelse return null;
        return x.intersect(y);
    }
};

// ----------------------------------------------------------------------------
// Constrained Shape Solvers
// ----------------------------------------------------------------------------

/// Schema and level limits applied to one solved shape.
pub const Constraints = struct {
    kdef: ?*const EntityKindDef,
    anchors: AnchorRange,
    /// Evaluated center minus stored anchor at the captured preview time.
    motion_offset: Vec2 = .{},

    pub fn init(kdef: ?*const EntityKindDef, bounds: Bounds, motion_offset: Vec2) Constraints {
        return .{ .kdef = kdef, .anchors = .init(kdef, bounds), .motion_offset = motion_offset };
    }

    pub fn clampShape(self: Constraints, shape: Shape) Shape {
        if (self.kdef) |k| return k.clampShape(shape);
        return switch (shape) {
            .point => .point,
            .circle => |c| .{ .circle = .{ .radius = @max(4.0, c.radius) } },
            .rect => |r| .{ .rect = .{ .half_w = @max(4.0, r.half_w), .half_h = @max(4.0, r.half_h) } },
            .segment => |s| .{ .segment = .{ .half_length = @max(12.0, s.half_length), .thickness = @max(1.0, s.thickness) } },
        };
    }

    fn admits(self: Constraints, center: Vec2) bool {
        return self.anchors.contains(center.sub(self.motion_offset));
    }
};

/// Solved shape with its evaluated world center (not the stored anchor).
pub const Geometry = struct {
    center: Vec2,
    rot: f32 = 0.0,
    shape: Shape,
};

pub const RectDrag = struct {
    /// Which local sides follow the pointer: -1, 0 or +1 per axis.
    sides: Vec2,
    /// Opposite corner or edge midpoint held in place.
    pin: Vec2,
    /// Center held in place while `Modifiers.center` is active.
    center: Vec2,
    rot: f32 = 0.0,
    /// Half extents used for any axis the pointer does not control.
    half_w: f32,
    half_h: f32,
    /// Moving point, already grid snapped.
    target: Vec2,
};

/// Returns `null` when the pin, size limits and anchor range cannot all hold, so the
/// caller keeps its last valid geometry instead of moving the pin.
pub fn solveRect(drag: RectDrag, mods: Modifiers, limits: Constraints) ?Geometry {
    const sx = drag.sides.x;
    const sy = drag.sides.y;
    const origin = if (mods.center) drag.center else drag.pin;
    const local = rotateVec(drag.target.sub(origin), -drag.rot);
    const share: f32 = if (mods.center) 1.0 else 0.5;

    var half_w = if (sx != 0.0) @max(0.0, local.x * sx * share) else drag.half_w;
    var half_h = if (sy != 0.0) @max(0.0, local.y * sy * share) else drag.half_h;
    if (mods.constrain) {
        const side = if (sx == 0.0) half_h else if (sy == 0.0) half_w else @max(half_w, half_h);
        half_w = side;
        half_h = side;
    }

    // Restrict sizes so the center implied by the pin stays on a legal anchor.
    var range_w: Interval = .{};
    var range_h: Interval = .{};
    if (!mods.center) {
        const anchor = origin.sub(limits.motion_offset);
        if (mods.constrain or sx == 0.0 or sy == 0.0) {
            const along = Interval.alongRay(anchor, rotateVec(drag.sides, drag.rot), limits.anchors) orelse return null;
            if (mods.constrain or sx != 0.0) range_w = along;
            if (mods.constrain or sy != 0.0) range_h = along;
        } else if (@abs(drag.rot) < 1e-6) {
            range_w = Interval.alongAxis(anchor.x, sx, limits.anchors.min.x, limits.anchors.max.x) orelse return null;
            range_h = Interval.alongAxis(anchor.y, sy, limits.anchors.min.y, limits.anchors.max.y) orelse return null;
        }
    }

    const shape = limits.clampShape(.{ .rect = .{
        .half_w = range_w.clamp(half_w),
        .half_h = range_h.clamp(half_h),
    } });
    if (!range_w.contains(shape.rect.half_w) or !range_h.contains(shape.rect.half_h)) return null;

    const center = if (mods.center) origin else origin.add(rotateVec(.{
        .x = sx * shape.rect.half_w,
        .y = sy * shape.rect.half_h,
    }, drag.rot));
    if (!limits.admits(center)) return null;
    return .{ .center = center, .rot = drag.rot, .shape = shape };
}

pub const SegmentDrag = struct {
    /// True when the end follows the pointer, false for the start.
    moves_end: bool,
    /// Opposite endpoint held in place.
    pin: Vec2,
    /// Center held in place while `Modifiers.center` is active.
    center: Vec2,
    thickness: f32,
    /// Direction kept while both endpoints coincide.
    fallback_rot: f32,
    /// Moving endpoint, already grid snapped.
    target: Vec2,
};

/// Solves a segment's start-to-end direction and length. See `solveRect` for `null`.
pub fn solveSegment(drag: SegmentDrag, mods: Modifiers, limits: Constraints) ?Geometry {
    const origin = if (mods.center) drag.center else drag.pin;
    const sign: f32 = if (drag.moves_end) 1.0 else -1.0;
    const span = drag.target.sub(origin).scale(sign);
    const length = span.len();

    var rot = if (length > EPS) std.math.atan2(span.y, span.x) else drag.fallback_rot;
    if (mods.constrain) rot = snapAngle(rot, SEGMENT_ANGLE_STEP);
    const outward = unitVec(rot).scale(sign);

    const range: Interval = if (mods.center)
        .{}
    else
        Interval.alongRay(origin.sub(limits.motion_offset), outward, limits.anchors) orelse return null;

    const shape = limits.clampShape(.{ .segment = .{
        .half_length = range.clamp(if (mods.center) length else length * 0.5),
        .thickness = drag.thickness,
    } });
    if (!range.contains(shape.segment.half_length)) return null;

    const center = if (mods.center) origin else origin.add(outward.scale(shape.segment.half_length));
    if (!limits.admits(center)) return null;
    return .{ .center = center, .rot = rot, .shape = shape };
}

/// Shape a drag gesture draws for `kdef`, or `null` when the kind only stamps its default.
/// A circle-default kind that also allows rectangles stamps circles and draws rectangles.
pub fn drawTemplate(kdef: *const EntityKindDef) ?Shape {
    if (kdef.pair_link_role != null) return null;
    return switch (kdef.default_shape) {
        .rect => kdef.default_shape,
        .segment => if (kdef.supports_rotation) kdef.default_shape else null,
        .circle => if (kdef.allowsShape(.rect))
            .{ .rect = .{ .half_w = kdef.min_half_extent, .half_h = kdef.min_half_extent } }
        else
            null,
        .point => null,
    };
}

/// Geometry drawn from `press` to `cursor` (both already grid snapped). `heading` is the
/// raw pointer displacement, which breaks ties when snapping collapses an axis.
pub fn solveDraw(
    template: Shape,
    press: Vec2,
    cursor: Vec2,
    heading: Vec2,
    fallback_rot: ?f32,
    mods: Modifiers,
    limits: Constraints,
) ?Geometry {
    const center = limits.anchors.clamp(press);
    return switch (template) {
        .rect => |r| solveRect(.{
            .sides = .{
                .x = drawSide(cursor.x - (if (mods.center) center.x else press.x), heading.x),
                .y = drawSide(cursor.y - (if (mods.center) center.y else press.y), heading.y),
            },
            .pin = press,
            .center = center,
            .half_w = r.half_w,
            .half_h = r.half_h,
            .target = cursor,
        }, mods, limits),
        .segment => |s| solveSegment(.{
            .moves_end = true,
            .pin = press,
            .center = center,
            .thickness = s.thickness,
            .fallback_rot = fallback_rot orelse std.math.atan2(heading.y, heading.x),
            .target = cursor,
        }, mods, limits),
        .point, .circle => null,
    };
}

fn drawSide(delta: f32, heading: f32) f32 {
    const v = if (@abs(delta) > EPS) delta else heading;
    return if (v < 0.0) -1.0 else 1.0;
}

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

const world: Bounds = .{ .width = 1200.0, .height = 720.0 };

const wall_kind: EntityKindDef = .{
    .kind = "wall",
    .label = "Wall",
    .default_shape = .{ .rect = .{ .half_w = 16.0, .half_h = 100.0 } },
    .allowed_shapes = &.{.rect},
    .min_half_extent = 8.0,
    .max_half_extent = 200.0,
};

const mirror_kind: EntityKindDef = .{
    .kind = "mirror",
    .label = "Mirror",
    .default_shape = .{ .segment = .{ .half_length = 100.0, .thickness = 6.0 } },
    .allowed_shapes = &.{.segment},
    .min_half_length = 20.0,
    .max_half_length = 300.0,
    .supports_rotation = true,
};

fn testEntity(shape: Shape, pos: Vec2, rot: f32) Entity {
    return .{ .id = 1, .kind = "x", .pos = pos, .rot = rot, .shape = shape };
}

fn expectVec(expected: Vec2, actual: Vec2) !void {
    try testing.expectApproxEqAbs(expected.x, actual.x, 1e-2);
    try testing.expectApproxEqAbs(expected.y, actual.y, 1e-2);
}

test "entityBounds covers every shape at zero and nonzero preview time" {
    const at: Vec2 = .{ .x = 400.0, .y = 300.0 };

    const point = entityBounds(&testEntity(.point, at, 0.0), 0.0);
    try expectVec(at, point.min);
    try expectVec(at, point.max);

    const circle = entityBounds(&testEntity(.{ .circle = .{ .radius = 30.0 } }, at, 0.0), 0.0);
    try expectVec(.{ .x = 370.0, .y = 270.0 }, circle.min);
    try expectVec(.{ .x = 430.0, .y = 330.0 }, circle.max);

    // A quarter-turned segment is tall; half its thickness pads both axes.
    const seg = entityBounds(&testEntity(.{ .segment = .{ .half_length = 100.0, .thickness = 6.0 } }, at, std.math.pi / 2.0), 0.0);
    try expectVec(.{ .x = 397.0, .y = 197.0 }, seg.min);
    try expectVec(.{ .x = 403.0, .y = 403.0 }, seg.max);
    const diag = entityBounds(&testEntity(.{ .segment = .{ .half_length = 100.0, .thickness = 6.0 } }, at, std.math.pi / 4.0), 0.0);
    try testing.expectApproxEqAbs(@as(f32, 100.0 * @sqrt(0.5) + 3.0), diag.halfSize().x, 1e-2);

    // A moving rectangle's bounds follow the evaluated position, not the anchor.
    var rect = testEntity(.{ .rect = .{ .half_w = 40.0, .half_h = 10.0 } }, at, 0.0);
    rect.motion = .{ .patrol = .{ .dx = 0.0, .dy = 80.0, .freq_hz = 0.25, .phase = 0.0 } };
    try expectVec(at, entityBounds(&rect, 0.0).center());
    try expectVec(.{ .x = 400.0, .y = 380.0 }, entityBounds(&rect, 1.0).center());
    try expectVec(.{ .x = 40.0, .y = 10.0 }, entityBounds(&rect, 1.0).halfSize());
    rect.rot = std.math.pi / 2.0;
    try expectVec(.{ .x = 10.0, .y = 40.0 }, entityBounds(&rect, 0.0).halfSize());
}

test "solveRect applies center and square modifiers independently and together" {
    const limits: Constraints = .init(&wall_kind, world, .{});
    const base: RectDrag = .{
        .sides = .{ .x = 1.0, .y = 1.0 },
        .pin = .{ .x = 300.0, .y = 200.0 },
        .center = .{ .x = 340.0, .y = 230.0 },
        .half_w = 40.0,
        .half_h = 30.0,
        .target = .{ .x = 420.0, .y = 260.0 },
    };

    const plain = solveRect(base, .{}, limits).?;
    try expectVec(.{ .x = 360.0, .y = 230.0 }, plain.center);
    try testing.expectApproxEqAbs(@as(f32, 60.0), plain.shape.rect.half_w, 1e-3);
    try testing.expectApproxEqAbs(@as(f32, 30.0), plain.shape.rect.half_h, 1e-3);

    const square = solveRect(base, .{ .constrain = true }, limits).?;
    try expectVec(.{ .x = 360.0, .y = 260.0 }, square.center);
    try testing.expectApproxEqAbs(@as(f32, 60.0), square.shape.rect.half_h, 1e-3);

    const centered = solveRect(base, .{ .center = true }, limits).?;
    try expectVec(base.center, centered.center);
    try testing.expectApproxEqAbs(@as(f32, 80.0), centered.shape.rect.half_w, 1e-3);
    try testing.expectApproxEqAbs(@as(f32, 30.0), centered.shape.rect.half_h, 1e-3);

    const both = solveRect(base, .{ .center = true, .constrain = true }, limits).?;
    try expectVec(base.center, both.center);
    try testing.expectApproxEqAbs(@as(f32, 80.0), both.shape.rect.half_w, 1e-3);
    try testing.expectApproxEqAbs(@as(f32, 80.0), both.shape.rect.half_h, 1e-3);

    // A constrained edge grows the perpendicular axis equally about its own center.
    var edge = base;
    edge.sides = .{ .x = 1.0, .y = 0.0 };
    edge.pin = .{ .x = 300.0, .y = 230.0 };
    const edge_square = solveRect(edge, .{ .constrain = true }, limits).?;
    try expectVec(.{ .x = 360.0, .y = 230.0 }, edge_square.center);
    try testing.expectApproxEqAbs(@as(f32, 60.0), edge_square.shape.rect.half_h, 1e-3);
}

test "solveRect keeps the pin at size limits and anchor bounds, and rejects conflicts" {
    const limits: Constraints = .init(&wall_kind, world, .{});
    var drag: RectDrag = .{
        .sides = .{ .x = 1.0, .y = 0.0 },
        .pin = .{ .x = 300.0, .y = 200.0 },
        .center = .{ .x = 340.0, .y = 200.0 },
        .half_w = 40.0,
        .half_h = 30.0,
        .target = .{ .x = 120.0, .y = 200.0 },
    };

    // Dragging past the pin stops at the minimum size instead of inverting.
    const smallest = solveRect(drag, .{}, limits).?;
    try expectVec(.{ .x = 308.0, .y = 200.0 }, smallest.center);
    try testing.expectApproxEqAbs(@as(f32, 8.0), smallest.shape.rect.half_w, 1e-3);

    drag.target.x = 1100.0;
    const largest = solveRect(drag, .{}, limits).?;
    try expectVec(.{ .x = 500.0, .y = 200.0 }, largest.center);

    // The center may not leave the level, so growth stops with the pin intact.
    drag.pin.x = 1100.0;
    drag.target.x = 1500.0;
    const bounded = solveRect(drag, .{}, limits).?;
    try expectVec(.{ .x = 1200.0, .y = 200.0 }, bounded.center);
    try testing.expectApproxEqAbs(@as(f32, 100.0), bounded.shape.rect.half_w, 1e-3);

    // A pin too close to the bound cannot satisfy the minimum size at all.
    drag.pin.x = 1196.0;
    try testing.expect(solveRect(drag, .{}, limits) == null);

    // Bounds apply to the stored anchor, so a motion offset shifts what is reachable.
    drag.pin.x = 1196.0;
    const shifted = solveRect(drag, .{}, .init(&wall_kind, world, .{ .x = 50.0, .y = 0.0 })).?;
    try expectVec(.{ .x = 1250.0, .y = 200.0 }, shifted.center);
}

test "solveSegment pins either endpoint, preserves ordering and quantizes direction" {
    const limits: Constraints = .init(&mirror_kind, world, .{});
    var drag: SegmentDrag = .{
        .moves_end = true,
        .pin = .{ .x = 400.0, .y = 300.0 },
        .center = .{ .x = 450.0, .y = 300.0 },
        .thickness = 9.0,
        .fallback_rot = 0.3,
        .target = .{ .x = 400.0, .y = 420.0 },
    };

    const end = solveSegment(drag, .{}, limits).?;
    try expectVec(.{ .x = 400.0, .y = 360.0 }, end.center);
    try testing.expectApproxEqAbs(@as(f32, std.math.pi / 2.0), end.rot, 1e-4);
    try testing.expectApproxEqAbs(@as(f32, 60.0), end.shape.segment.half_length, 1e-3);
    try testing.expectEqual(@as(f32, 9.0), end.shape.segment.thickness);

    // Moving the start to the same point yields the reverse direction: start -> end.
    drag.moves_end = false;
    const start = solveSegment(drag, .{}, limits).?;
    try expectVec(end.center, start.center);
    try testing.expectApproxEqAbs(@as(f32, -std.math.pi / 2.0), start.rot, 1e-4);

    drag.moves_end = true;
    drag.target = .{ .x = 500.0, .y = 380.0 };
    const quantized = solveSegment(drag, .{ .constrain = true }, limits).?;
    try testing.expectApproxEqAbs(@as(f32, std.math.pi / 4.0), quantized.rot, 1e-4);
    try expectVec(drag.pin, quantized.center.sub(unitVec(quantized.rot).scale(quantized.shape.segment.half_length)));

    const centered = solveSegment(drag, .{ .center = true, .constrain = true }, limits).?;
    try expectVec(drag.center, centered.center);

    // Coincident endpoints keep the previous direction at minimum length.
    drag.target = drag.pin;
    const degenerate = solveSegment(drag, .{}, limits).?;
    try testing.expectApproxEqAbs(@as(f32, 0.3), degenerate.rot, 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 20.0), degenerate.shape.segment.half_length, 1e-3);
}

test "DeltaRange ignores locked axes, honors restricted ranges and never forces a jump" {
    const rail: EntityKindDef = .{
        .kind = "rail",
        .label = "Rail",
        .default_shape = .point,
        .allowed_shapes = &.{.point},
        .axis_lock = .{ .lock_x = .{ .value = 72.0, .min_y = 80.0, .max_y = 640.0 } },
    };
    var range: DeltaRange = .{};
    range.include(.{ .x = 72.0, .y = 600.0 }, .init(&rail, world));
    try expectVec(.{ .x = 0.0, .y = 40.0 }, range.clamp(.{ .x = 50.0, .y = 90.0 }));

    range.include(.{ .x = 1180.0, .y = 300.0 }, .init(&wall_kind, world));
    try expectVec(.{ .x = 20.0, .y = 40.0 }, range.clamp(.{ .x = 50.0, .y = 90.0 }));

    range.include(.{ .x = -30.0, .y = 300.0 }, .init(&wall_kind, world));
    try expectVec(.{ .x = 0.0, .y = 0.0 }, range.clamp(.{ .x = 0.0, .y = 0.0 }));
}

test "normalizeRadians wraps negatives and treats a full turn as zero" {
    try testing.expectApproxEqAbs(@as(f32, 0.0), normalizeRadians(std.math.tau), 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 1.5 * std.math.pi), normalizeRadians(-0.5 * std.math.pi), 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 0.0), normalizeRadians(-1e-9), 1e-6);
}
