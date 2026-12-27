//! Direct manipulation handles and spatial hit-testing for 2D entities.
const std = @import("std");
const format = @import("../format/root.zig");
const camera = @import("camera.zig");
const geometry = @import("geometry.zig");

pub const Vec2 = format.Vec2;
pub const Entity = format.Entity;
pub const EntityId = format.EntityId;
pub const EntityKindDef = format.EntityKindDef;
pub const Camera = camera.Camera;
pub const ViewportRect = camera.ViewportRect;
pub const rotateVec = geometry.rotateVec;

pub const HandleKind = enum {
    circle_radius,
    rect_corner_ne,
    rect_corner_nw,
    rect_corner_se,
    rect_corner_sw,
    rect_edge_n,
    rect_edge_s,
    rect_edge_e,
    rect_edge_w,
    segment_start,
    segment_end,
    patrol_delta,
    patrol_delta_neg,
    orbit_radius,
    orbit_phase,

    /// Signed local sides moved by a rectangle handle (`+x` east, `+y` south).
    pub fn rectSides(self: HandleKind) ?Vec2 {
        return switch (self) {
            .rect_corner_ne => .{ .x = 1.0, .y = -1.0 },
            .rect_corner_nw => .{ .x = -1.0, .y = -1.0 },
            .rect_corner_se => .{ .x = 1.0, .y = 1.0 },
            .rect_corner_sw => .{ .x = -1.0, .y = 1.0 },
            .rect_edge_n => .{ .x = 0.0, .y = -1.0 },
            .rect_edge_s => .{ .x = 0.0, .y = 1.0 },
            .rect_edge_e => .{ .x = 1.0, .y = 0.0 },
            .rect_edge_w => .{ .x = -1.0, .y = 0.0 },
            else => null,
        };
    }
};

const RECT_HANDLES = [_]HandleKind{
    .rect_corner_ne, .rect_corner_nw, .rect_corner_se, .rect_corner_sw,
    .rect_edge_n,    .rect_edge_s,    .rect_edge_e,    .rect_edge_w,
};

pub const HandlePoint = struct {
    kind: HandleKind,
    /// Where the handle is drawn and picked.
    world_pos: Vec2,
    /// Point whose movement edits the value. Differs from `world_pos` only when a motion
    /// handle was displaced to stay clear of its neighbors.
    value_pos: Vec2,
};

pub const MAX_ENTITY_HANDLES: usize = 10;

pub const PICK_RADIUS_PX: f32 = 11.0;
/// Motion handles stay at least this far from every other handle so pick areas never overlap.
const SEPARATION_PX: f32 = PICK_RADIUS_PX * 2.0 + 1.0;
/// Length of the start-phase stem beyond the entity rim.
const PHASE_STEM_PX: f32 = 24.0;

pub const HandleSet = struct {
    items: [MAX_ENTITY_HANDLES]HandlePoint = undefined,
    len: usize = 0,
    /// Entity rim point at `t = 0` where the start-phase stem begins.
    phase_stem_start: ?Vec2 = null,

    pub fn slice(self: *const HandleSet) []const HandlePoint {
        return self.items[0..self.len];
    }

    pub fn find(self: *const HandleSet, kind: HandleKind) ?HandlePoint {
        for (self.slice()) |h| {
            if (h.kind == kind) return h;
        }
        return null;
    }

    fn append(self: *HandleSet, kind: HandleKind, world_pos: Vec2) void {
        self.appendPoint(.{ .kind = kind, .world_pos = world_pos, .value_pos = world_pos });
    }

    fn appendPoint(self: *HandleSet, point: HandlePoint) void {
        std.debug.assert(self.len < MAX_ENTITY_HANDLES);
        self.items[self.len] = point;
        self.len += 1;
    }

    /// Nearest position to `start` along unit `dir` that clears every existing handle.
    fn clearedPosition(self: *const HandleSet, start: Vec2, dir: Vec2, separation: f32) Vec2 {
        var pos = start;
        // A ray leaves each clearance disc at most once, so one pass per handle settles it.
        for (0..self.len) |_| {
            var moved = false;
            for (self.slice()) |h| {
                const rel = h.world_pos.sub(pos);
                const excess = rel.lenSq() - separation * separation;
                if (excess >= -1e-3 * separation) continue;
                const along = rel.dot(dir);
                pos = pos.add(dir.scale(along + @sqrt(along * along - excess)));
                moved = true;
            }
            if (!moved) break;
        }
        return pos;
    }
};

/// Computes every handle of `entity`. `scale` is screen pixels per world unit and only
/// affects screen-sized spacing of the motion handles.
pub fn computeHandles(entity: *const Entity, preview_time: f32, scale: f32) HandleSet {
    var set: HandleSet = .{};
    const pos = entity.evalPos(preview_time);
    const px = 1.0 / @max(scale, 1e-4);
    const separation = SEPARATION_PX * px;

    switch (entity.shape) {
        .point => {},
        .circle => |c| set.append(.circle_radius, .{ .x = pos.x + c.radius, .y = pos.y }),
        .rect => |r| for (RECT_HANDLES) |kind| {
            const sides = kind.rectSides().?;
            set.append(kind, pos.add(rotateVec(.{ .x = sides.x * r.half_w, .y = sides.y * r.half_h }, entity.rot)));
        },
        .segment => |s| {
            const dir = geometry.unitVec(entity.rot);
            set.append(.segment_start, pos.sub(dir.scale(s.half_length)));
            set.append(.segment_end, pos.add(dir.scale(s.half_length)));
        },
    }

    switch (entity.motion) {
        .static => {},
        .patrol => |p| {
            const delta: Vec2 = .{ .x = p.dx, .y = p.dy };
            const pos_end = entity.pos.add(delta);
            const neg_end = entity.pos.sub(delta);
            const reach = delta.len();
            const outward: Vec2 = if (reach > 1e-3) delta.scale(1.0 / reach) else .{ .x = 0.0, .y = 1.0 };
            // Place the patrol handle on whichever turnaround endpoint is not covered by the moving body at time `t`.
            const flipped = pos.distSq(pos_end) < 16.0 * 16.0 and pos.distSq(neg_end) > pos.distSq(pos_end);
            const end = if (flipped) neg_end else pos_end;
            set.appendPoint(.{
                .kind = if (flipped) .patrol_delta_neg else .patrol_delta,
                .world_pos = set.clearedPosition(end, if (flipped) outward.scale(-1.0) else outward, separation),
                .value_pos = end,
            });
        },
        .orbit => |o| {
            // Radius sits on the ring opposite the evaluated body.
            const away = geometry.unitVec(o.angular_vel * preview_time + o.phase + std.math.pi);
            const on_ring = entity.pos.add(away.scale(o.radius));
            set.appendPoint(.{
                .kind = .orbit_radius,
                .world_pos = set.clearedPosition(on_ring, away, separation),
                .value_pos = on_ring,
            });

            // Phase is a short stem beyond the rim of the body at t = 0. Any point along
            // this ray has the same angle about the anchor, so displacement is harmless.
            const dir = geometry.unitVec(o.phase);
            const rim = entity.evalPos(0.0).add(dir.scale(geometry.rimDistance(entity.shape, entity.rot, dir)));
            const tip = set.clearedPosition(rim.add(dir.scale(PHASE_STEM_PX * px)), dir, separation);
            set.phase_stem_start = rim;
            set.append(.orbit_phase, tip);
        },
    }

    return set;
}

pub fn hitTestHandle(
    entity: *const Entity,
    preview_time: f32,
    screen_pos: Vec2,
    cam: Camera,
    vp: ViewportRect,
    bounds: format.Bounds,
) ?HandlePoint {
    const handles = computeHandles(entity, preview_time, cam.effectiveScale(vp, bounds));
    var best: ?HandlePoint = null;
    var best_dist_sq: f32 = PICK_RADIUS_PX * PICK_RADIUS_PX;

    for (handles.slice()) |h| {
        const hs = cam.worldToScreen(h.world_pos, vp, bounds);
        const d2 = hs.distSq(screen_pos);
        if (d2 <= best_dist_sq) {
            best_dist_sq = d2;
            best = h;
        }
    }
    return best;
}

pub fn hitTestEntityBody(
    entity: *const Entity,
    preview_time: f32,
    world_pos: Vec2,
    scale: f32,
) bool {
    const pos = entity.evalPos(preview_time);
    const pad: f32 = if (scale > 1e-4) 10.0 / scale else 10.0;

    return switch (entity.shape) {
        .point => world_pos.dist(pos) <= @max(14.0, pad * 1.4),
        .circle => |c| world_pos.dist(pos) <= @max(c.radius + pad * 0.35, pad * 1.2),
        .rect => |r| {
            const local = rotateVec(world_pos.sub(pos), -entity.rot);
            return @abs(local.x) <= r.half_w + pad * 0.4 and @abs(local.y) <= r.half_h + pad * 0.4;
        },
        .segment => |s| {
            const dir: Vec2 = .{ .x = @cos(entity.rot), .y = @sin(entity.rot) };
            const a = pos.sub(dir.scale(s.half_length));
            const b = pos.add(dir.scale(s.half_length));
            const dist = distPointToSegment(world_pos, a, b);
            return dist <= @max(s.thickness * 0.5 + 6.0, pad);
        },
    };
}

/// Editable fields produced by one handle drag.
pub const HandleEdit = struct {
    pos: Vec2,
    rot: f32,
    shape: format.Shape,
    motion: format.MotionSpec,

    fn of(entity: *const Entity) HandleEdit {
        return .{ .pos = entity.pos, .rot = entity.rot, .shape = entity.shape, .motion = entity.motion };
    }

    pub fn applyTo(self: HandleEdit, entity: *Entity) void {
        entity.pos = self.pos;
        entity.rot = self.rot;
        entity.shape = self.shape;
        entity.motion = self.motion;
    }
};

/// Solves a handle drag against the press-time entity `original`, where `point` is the
/// handle's raw (unsnapped) world position. Returns `null` when no legal geometry keeps
/// the opposite side pinned, in which case the caller retains its last valid result.
pub fn solveHandleDrag(
    original: *const Entity,
    handle: HandleKind,
    point: Vec2,
    preview_time: f32,
    kind_def: ?*const EntityKindDef,
    cam: Camera,
    bounds: format.Bounds,
    mods: geometry.Modifiers,
) ?HandleEdit {
    var edit = HandleEdit.of(original);
    const center = original.evalPos(preview_time);
    const offset = center.sub(original.pos);
    const limits: geometry.Constraints = .init(kind_def, bounds, offset);
    const snapped = cam.snapWorld(point, mods.bypass_snap);

    const solved: ?geometry.Geometry = switch (handle) {
        .rect_corner_ne,
        .rect_corner_nw,
        .rect_corner_se,
        .rect_corner_sw,
        .rect_edge_n,
        .rect_edge_s,
        .rect_edge_e,
        .rect_edge_w,
        => blk: {
            if (original.shape != .rect) return null;
            const r = original.shape.rect;
            const sides = handle.rectSides().?;
            break :blk geometry.solveRect(.{
                .sides = sides,
                .pin = center.sub(rotateVec(.{ .x = sides.x * r.half_w, .y = sides.y * r.half_h }, original.rot)),
                .center = center,
                .rot = original.rot,
                .half_w = r.half_w,
                .half_h = r.half_h,
                .target = snapped,
            }, mods, limits) orelse return null;
        },
        .segment_start, .segment_end => blk: {
            if (original.shape != .segment) return null;
            const s = original.shape.segment;
            const moves_end = handle == .segment_end;
            const to_pin = geometry.unitVec(original.rot).scale(if (moves_end) -s.half_length else s.half_length);
            break :blk geometry.solveSegment(.{
                .moves_end = moves_end,
                .pin = center.add(to_pin),
                .center = center,
                .thickness = s.thickness,
                .fallback_rot = original.rot,
                .target = snapped,
            }, mods, limits) orelse return null;
        },
        .circle_radius => {
            if (original.shape != .circle) return null;
            const radius = cam.snapScalar(point.dist(center), mods.bypass_snap);
            edit.shape = limits.clampShape(.{ .circle = .{ .radius = radius } });
            return edit;
        },
        .patrol_delta, .patrol_delta_neg => {
            if (original.motion != .patrol) return null;
            const reach = if (handle == .patrol_delta) snapped.sub(original.pos) else original.pos.sub(snapped);
            edit.motion.patrol.dx = reach.x;
            edit.motion.patrol.dy = reach.y;
            return edit;
        },
        .orbit_radius => {
            if (original.motion != .orbit) return null;
            const radius = cam.snapScalar(point.dist(original.pos), mods.bypass_snap);
            edit.motion.orbit.radius = std.math.clamp(radius, 1.0, 500.0);
            return edit;
        },
        .orbit_phase => {
            if (original.motion != .orbit) return null;
            const spoke = point.sub(original.pos);
            if (spoke.lenSq() < 1e-6) return null;
            var angle = std.math.atan2(spoke.y, spoke.x);
            if (cam.grid_snap and !mods.bypass_snap) angle = geometry.snapAngle(angle, geometry.PHASE_ANGLE_STEP);
            // Keep the authored representation when the direction is unchanged.
            const turn = geometry.normalizeRadians(angle - original.motion.orbit.phase);
            if (@min(turn, std.math.tau - turn) > 1e-5) edit.motion.orbit.phase = geometry.normalizeRadians(angle);
            return edit;
        },
    };

    const g = solved.?;
    edit.pos = g.center.sub(offset);
    edit.rot = g.rot;
    edit.shape = g.shape;
    return edit;
}

pub fn distPointToSegment(p: Vec2, a: Vec2, b: Vec2) f32 {
    const ab = b.sub(a);
    const ab_len_sq = ab.lenSq();
    if (ab_len_sq <= 1e-6) return p.dist(a);
    const t = std.math.clamp(p.sub(a).dot(ab) / ab_len_sq, 0.0, 1.0);
    const closest = a.add(ab.scale(t));
    return p.dist(closest);
}

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;
const test_bounds: format.Bounds = .{};

fn snapCam(grid_snap: bool) Camera {
    return .{ .grid_snap = grid_snap, .grid_spacing = 20.0 };
}

fn drag(ent: *const Entity, handle: HandleKind, delta: Vec2, t: f32, cam: Camera, mods: geometry.Modifiers) Entity {
    const start = computeHandles(ent, t, 1.0).find(handle).?.value_pos;
    var out = ent.*;
    solveHandleDrag(ent, handle, start.add(delta), t, null, cam, test_bounds, mods).?.applyTo(&out);
    return out;
}

test "all eight rectangle handles pin the opposite side at any preview time" {
    var ent: Entity = .{
        .id = 1,
        .kind = "wall",
        .pos = .{ .x = 503.0, .y = 307.0 },
        .shape = .{ .rect = .{ .half_w = 40.0, .half_h = 30.0 } },
        .motion = .{ .patrol = .{ .dx = 25.0, .dy = -60.0, .freq_hz = 0.25, .phase = 0.4 } },
    };
    for ([_]f32{ 0.0, 0.7, 2.3 }) |t| {
        const before = geometry.entityBounds(&ent, t);
        for (RECT_HANDLES) |kind| {
            const sides = kind.rectSides().?;
            const moved = drag(&ent, kind, .{ .x = 20.0 * sides.x, .y = 12.0 * sides.y }, t, snapCam(false), .{});
            const after = geometry.entityBounds(&moved, t);
            // Moved sides travel with the pointer; every other side is untouched.
            try testing.expectApproxEqAbs(before.min.x - @as(f32, if (sides.x < 0.0) 20.0 else 0.0), after.min.x, 1e-2);
            try testing.expectApproxEqAbs(before.max.x + @as(f32, if (sides.x > 0.0) 20.0 else 0.0), after.max.x, 1e-2);
            try testing.expectApproxEqAbs(before.min.y - @as(f32, if (sides.y < 0.0) 12.0 else 0.0), after.min.y, 1e-2);
            try testing.expectApproxEqAbs(before.max.y + @as(f32, if (sides.y > 0.0) 12.0 else 0.0), after.max.y, 1e-2);
            try testing.expect(moved.motion.approxEql(ent.motion, 0.0));
            try testing.expectEqual(@as(f32, 0.0), moved.rot);
        }
    }
}

test "segment endpoint handles pin the other endpoint at any preview time" {
    var ent: Entity = .{
        .id = 1,
        .kind = "mirror",
        .pos = .{ .x = 500.0, .y = 300.0 },
        .rot = 0.6,
        .shape = .{ .segment = .{ .half_length = 80.0, .thickness = 7.0 } },
        .motion = .{ .orbit = .{ .radius = 45.0, .angular_vel = 1.3, .phase = 0.2 } },
    };
    for ([_]f32{ 0.0, 1.1 }) |t| {
        const before = computeHandles(&ent, t, 1.0);
        inline for (.{ .{ .segment_start, .segment_end }, .{ .segment_end, .segment_start } }) |pair| {
            const moved = drag(&ent, pair[0], .{ .x = 35.0, .y = -50.0 }, t, snapCam(false), .{});
            const after = computeHandles(&moved, t, 1.0);
            try testing.expect(after.find(pair[1]).?.world_pos.approxEql(before.find(pair[1]).?.world_pos, 1e-2));
            try testing.expect(after.find(pair[0]).?.world_pos.approxEql(before.find(pair[0]).?.world_pos.add(.{ .x = 35.0, .y = -50.0 }), 1e-2));
            try testing.expectEqual(@as(f32, 7.0), moved.shape.segment.thickness);
        }
    }
}

test "orbiting rectangle exposes ten separately pickable handles down to small radii and zooms" {
    for ([_]f32{ 0.3, 1.0, 4.0 }) |scale| {
        for ([_]f32{ 1.0, 12.0, 60.0 }) |radius| {
            for ([_]f32{ 0.0, 0.9, 3.7 }) |t| {
                const ent: Entity = .{
                    .id = 1,
                    .kind = "zone",
                    .pos = .{ .x = 500.0, .y = 300.0 },
                    .shape = .{ .rect = .{ .half_w = 60.0, .half_h = 40.0 } },
                    .motion = .{ .orbit = .{ .radius = radius, .angular_vel = 0.85, .phase = 0.5 } },
                };
                const set = computeHandles(&ent, t, scale);
                try testing.expectEqual(@as(usize, 10), set.len);
                for ([_]HandleKind{ .orbit_radius, .orbit_phase }) |kind| {
                    const h = set.find(kind).?;
                    for (set.slice()) |other| {
                        if (other.kind == kind) continue;
                        try testing.expect(h.world_pos.dist(other.world_pos) * scale > 2.0 * PICK_RADIUS_PX);
                    }
                }
                // The phase stem always leaves the t = 0 rim along the starting direction.
                const spoke = set.find(.orbit_phase).?.world_pos.sub(ent.pos);
                try testing.expectApproxEqAbs(@as(f32, 0.5), std.math.atan2(spoke.y, spoke.x), 1e-3);
                try testing.expect(spoke.len() > radius + 40.0);
            }
        }
    }
}

test "phase drags change only phase with angular snapping, radius drags change only radius" {
    const ent: Entity = .{
        .id = 1,
        .kind = "well",
        .pos = .{ .x = 500.0, .y = 300.0 },
        .shape = .{ .circle = .{ .radius = 24.0 } },
        .motion = .{ .orbit = .{ .radius = 65.0, .angular_vel = 0.85, .phase = 0.0 } },
    };
    const deg = std.math.degreesToRadians;
    const at: Vec2 = ent.pos.add(geometry.unitVec(deg(98.0)).scale(130.0));
    const Case = struct { cam: Camera, mods: geometry.Modifiers, expected: f32 };
    for ([_]Case{
        .{ .cam = snapCam(true), .mods = .{}, .expected = 105.0 },
        .{ .cam = snapCam(true), .mods = .{ .bypass_snap = true }, .expected = 98.0 },
        .{ .cam = snapCam(false), .mods = .{}, .expected = 98.0 },
    }) |case| {
        const edit = solveHandleDrag(&ent, .orbit_phase, at, 1.7, null, case.cam, test_bounds, case.mods).?;
        try testing.expectApproxEqAbs(deg(case.expected), edit.motion.orbit.phase, 1e-4);
        try testing.expectEqual(@as(f32, 65.0), edit.motion.orbit.radius);
        try testing.expectEqual(@as(f32, 0.85), edit.motion.orbit.angular_vel);
        try testing.expect(edit.pos.approxEql(ent.pos, 0.0));
    }
    // The zero vector has no direction.
    try testing.expect(solveHandleDrag(&ent, .orbit_phase, ent.pos, 0.0, null, snapCam(true), test_bounds, .{}) == null);

    const snapped = drag(&ent, .orbit_radius, .{ .x = -28.0, .y = 0.0 }, 0.0, snapCam(true), .{});
    try testing.expectApproxEqAbs(@as(f32, 100.0), snapped.motion.orbit.radius, 1e-3);
    try testing.expectEqual(@as(f32, 0.0), snapped.motion.orbit.phase);
    const free = drag(&ent, .orbit_radius, .{ .x = -28.0, .y = 0.0 }, 0.0, snapCam(true), .{ .bypass_snap = true });
    try testing.expectApproxEqAbs(@as(f32, 93.0), free.motion.orbit.radius, 1e-3);
}
