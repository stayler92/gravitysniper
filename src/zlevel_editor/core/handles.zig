//! Direct manipulation handles and spatial hit-testing for 2D entities.
const std = @import("std");
const format = @import("../format/root.zig");
const camera = @import("camera.zig");

pub const Vec2 = format.Vec2;
pub const Entity = format.Entity;
pub const EntityId = format.EntityId;
pub const EntityKindDef = format.EntityKindDef;
pub const Camera = camera.Camera;
pub const ViewportRect = camera.ViewportRect;

pub const HandleKind = enum {
    circle_radius,
    rect_corner_ne,
    rect_corner_nw,
    rect_corner_se,
    rect_corner_sw,
    rect_edge_x,
    rect_edge_y,
    segment_start,
    segment_end,
    patrol_delta,
    patrol_delta_neg,
    orbit_radius,
};

pub const HandlePoint = struct {
    kind: HandleKind,
    world_pos: Vec2,
};

pub const MAX_ENTITY_HANDLES: usize = 8;

pub const HandleSet = struct {
    items: [MAX_ENTITY_HANDLES]HandlePoint = undefined,
    len: usize = 0,

    pub fn slice(self: *const HandleSet) []const HandlePoint {
        return self.items[0..self.len];
    }

    fn append(self: *HandleSet, kind: HandleKind, world_pos: Vec2) void {
        if (self.len < MAX_ENTITY_HANDLES) {
            self.items[self.len] = .{ .kind = kind, .world_pos = world_pos };
            self.len += 1;
        }
    }
};

pub fn computeHandles(entity: *const Entity, preview_time: f32) HandleSet {
    var set: HandleSet = .{};
    const pos = entity.evalPos(preview_time);

    switch (entity.shape) {
        .point => {},
        .circle => |c| {
            set.append(.circle_radius, .{ .x = pos.x + c.radius, .y = pos.y });
        },
        .rect => |r| {
            set.append(.rect_corner_ne, pos.add(rotateVec(.{ .x = r.half_w, .y = -r.half_h }, entity.rot)));
            set.append(.rect_corner_nw, pos.add(rotateVec(.{ .x = -r.half_w, .y = -r.half_h }, entity.rot)));
            set.append(.rect_corner_se, pos.add(rotateVec(.{ .x = r.half_w, .y = r.half_h }, entity.rot)));
            set.append(.rect_corner_sw, pos.add(rotateVec(.{ .x = -r.half_w, .y = r.half_h }, entity.rot)));
            set.append(.rect_edge_x, pos.add(rotateVec(.{ .x = r.half_w, .y = 0.0 }, entity.rot)));
            set.append(.rect_edge_y, pos.add(rotateVec(.{ .x = 0.0, .y = r.half_h }, entity.rot)));
        },
        .segment => |s| {
            const dir: Vec2 = .{ .x = @cos(entity.rot), .y = @sin(entity.rot) };
            set.append(.segment_start, pos.sub(dir.scale(s.half_length)));
            set.append(.segment_end, pos.add(dir.scale(s.half_length)));
        },
    }

    switch (entity.motion) {
        .static => {},
        .patrol => |p| {
            const pos_end: Vec2 = .{ .x = entity.pos.x + p.dx, .y = entity.pos.y + p.dy };
            const neg_end: Vec2 = .{ .x = entity.pos.x - p.dx, .y = entity.pos.y - p.dy };
            // Place the patrol handle on whichever turnaround endpoint is not covered by the moving body at time `t`.
            if (pos.distSq(pos_end) < 16.0 * 16.0 and pos.distSq(neg_end) > pos.distSq(pos_end)) {
                set.append(.patrol_delta_neg, neg_end);
            } else {
                set.append(.patrol_delta, pos_end);
            }
        },
        .orbit => |o| {
            const ang = o.angular_vel * preview_time + o.phase + std.math.pi;
            set.append(.orbit_radius, .{
                .x = entity.pos.x + @cos(ang) * o.radius,
                .y = entity.pos.y + @sin(ang) * o.radius,
            });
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
) ?HandleKind {
    const handles = computeHandles(entity, preview_time);
    const pick_radius_px: f32 = 11.0;
    var best_kind: ?HandleKind = null;
    var best_dist_sq: f32 = pick_radius_px * pick_radius_px;

    for (handles.slice()) |h| {
        const hs = cam.worldToScreen(h.world_pos, vp, bounds);
        const d2 = hs.distSq(screen_pos);
        if (d2 <= best_dist_sq) {
            best_dist_sq = d2;
            best_kind = h.kind;
        }
    }
    return best_kind;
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

/// Applies a handle drag directly to `entity`, clamping to schema constraints.
pub fn applyHandleDrag(
    entity: *Entity,
    handle: HandleKind,
    cursor_world: Vec2,
    preview_time: f32,
    kind_def: ?*const EntityKindDef,
    cam: Camera,
    bypass_snap: bool,
) void {
    const eval_pos = entity.evalPos(preview_time);
    const snapped = cam.snapWorld(cursor_world, bypass_snap);

    const min_r: f32 = if (kind_def) |k| k.min_radius else 4.0;
    const max_r: f32 = if (kind_def) |k| k.max_radius else 300.0;
    const min_ext: f32 = if (kind_def) |k| k.min_half_extent else 4.0;
    const max_ext: f32 = if (kind_def) |k| k.max_half_extent else 500.0;
    const min_len: f32 = if (kind_def) |k| k.min_half_length else 12.0;
    const max_len: f32 = if (kind_def) |k| k.max_half_length else 450.0;

    switch (handle) {
        .circle_radius => {
            if (entity.shape == .circle) {
                const raw_r = cursor_world.dist(eval_pos);
                const r = if (cam.grid_snap and !bypass_snap) cam.snapScalar(raw_r, false) else raw_r;
                entity.shape.circle.radius = std.math.clamp(r, min_r, max_r);
            }
        },
        .rect_corner_ne, .rect_corner_nw, .rect_corner_se, .rect_corner_sw => {
            if (entity.shape == .rect) {
                const local = rotateVec(snapped.sub(eval_pos), -entity.rot);
                entity.shape.rect.half_w = std.math.clamp(@abs(local.x), min_ext, max_ext);
                entity.shape.rect.half_h = std.math.clamp(@abs(local.y), min_ext, max_ext);
            }
        },
        .rect_edge_x => {
            if (entity.shape == .rect) {
                const local = rotateVec(snapped.sub(eval_pos), -entity.rot);
                entity.shape.rect.half_w = std.math.clamp(@abs(local.x), min_ext, max_ext);
            }
        },
        .rect_edge_y => {
            if (entity.shape == .rect) {
                const local = rotateVec(snapped.sub(eval_pos), -entity.rot);
                entity.shape.rect.half_h = std.math.clamp(@abs(local.y), min_ext, max_ext);
            }
        },
        .segment_end => {
            if (entity.shape == .segment) {
                const delta = snapped.sub(eval_pos);
                const length = delta.len();
                if (length > 1e-4) {
                    entity.rot = std.math.atan2(delta.y, delta.x);
                    entity.shape.segment.half_length = std.math.clamp(length, min_len, max_len);
                }
            }
        },
        .segment_start => {
            if (entity.shape == .segment) {
                const delta = eval_pos.sub(snapped);
                const length = delta.len();
                if (length > 1e-4) {
                    entity.rot = std.math.atan2(delta.y, delta.x);
                    entity.shape.segment.half_length = std.math.clamp(length, min_len, max_len);
                }
            }
        },
        .patrol_delta => {
            if (entity.motion == .patrol) {
                const delta = snapped.sub(entity.pos);
                entity.motion.patrol.dx = delta.x;
                entity.motion.patrol.dy = delta.y;
            }
        },
        .patrol_delta_neg => {
            if (entity.motion == .patrol) {
                const delta = entity.pos.sub(snapped);
                entity.motion.patrol.dx = delta.x;
                entity.motion.patrol.dy = delta.y;
            }
        },
        .orbit_radius => {
            if (entity.motion == .orbit) {
                const raw_r = cursor_world.dist(entity.pos);
                const r = if (cam.grid_snap and !bypass_snap) cam.snapScalar(raw_r, false) else raw_r;
                entity.motion.orbit.radius = std.math.clamp(r, 0.0, 500.0);
            }
        },
    }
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

pub fn distPointToSegment(p: Vec2, a: Vec2, b: Vec2) f32 {
    const ab = b.sub(a);
    const ab_len_sq = ab.lenSq();
    if (ab_len_sq <= 1e-6) return p.dist(a);
    const t = std.math.clamp(p.sub(a).dot(ab) / ab_len_sq, 0.0, 1.0);
    const closest = a.add(ab.scale(t));
    return p.dist(closest);
}
