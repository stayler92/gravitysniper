//! Backend-agnostic 2D gizmo primitive list (`GizmoList`).
//!
//! All emitted primitives are in world coordinates so any 2D renderer can draw
//! them cleanly through its active camera transform without coupling
//! `zlevel_editor` to any rendering backend.
const std = @import("std");
const format = @import("../format/root.zig");
const editor_mod = @import("editor.zig");
const handles_mod = @import("handles.zig");
const geometry = @import("geometry.zig");

pub const Vec2 = format.Vec2;
pub const ColorRgba = format.ColorRgba;
pub const Editor = editor_mod.Editor;

pub const GizmoLayer = enum(u8) {
    grid = 0,
    motion_path = 1,
    links = 2,
    selection = 3,
    handles = 4,
    ghost = 5,
};

pub const GizmoPrimitive = union(enum) {
    line: struct {
        a: Vec2,
        b: Vec2,
        thickness: f32 = 1.5,
        color: ColorRgba,
        dashed: bool = false,
    },
    circle_outline: struct {
        center: Vec2,
        radius: f32,
        thickness: f32 = 1.5,
        color: ColorRgba,
        dashed: bool = false,
        screen_space: bool = false,
    },
    circle_filled: struct {
        center: Vec2,
        radius: f32,
        color: ColorRgba,
        screen_space: bool = false,
    },
    rect_outline: struct {
        center: Vec2,
        half_w: f32,
        half_h: f32,
        rot: f32 = 0.0,
        thickness: f32 = 1.5,
        color: ColorRgba,
        dashed: bool = false,
    },
    cross: struct {
        center: Vec2,
        size: f32 = 7.0,
        thickness: f32 = 1.5,
        color: ColorRgba,
    },
};

pub const GizmoItem = struct {
    layer: GizmoLayer,
    primitive: GizmoPrimitive,
};

pub const GizmoList = struct {
    items: std.ArrayList(GizmoItem) = .empty,

    pub fn deinit(self: *GizmoList, allocator: std.mem.Allocator) void {
        self.items.deinit(allocator);
        self.* = undefined;
    }

    pub fn clear(self: *GizmoList) void {
        self.items.clearRetainingCapacity();
    }

    pub fn push(self: *GizmoList, allocator: std.mem.Allocator, layer: GizmoLayer, primitive: GizmoPrimitive) std.mem.Allocator.Error!void {
        try self.items.append(allocator, .{ .layer = layer, .primitive = primitive });
    }
};

const COL_GRID_MINOR: ColorRgba = .{ .r = 120, .g = 155, .b = 200, .a = 28 };
const COL_GRID_MAJOR: ColorRgba = .{ .r = 135, .g = 175, .b = 225, .a = 52 };
const COL_BOUNDS: ColorRgba = .{ .r = 140, .g = 190, .b = 255, .a = 95 };
const COL_LINK: ColorRgba = .{ .r = 190, .g = 120, .b = 255, .a = 150 };
const COL_LINK_SEL: ColorRgba = .{ .r = 235, .g = 165, .b = 255, .a = 235 };
const COL_MOTION: ColorRgba = .{ .r = 110, .g = 220, .b = 255, .a = 115 };
const COL_MOTION_SEL: ColorRgba = .{ .r = 120, .g = 240, .b = 255, .a = 220 };
const COL_ANCHOR_GHOST: ColorRgba = .{ .r = 255, .g = 220, .b = 110, .a = 195 };
const COL_HOVER: ColorRgba = .{ .r = 255, .g = 255, .b = 255, .a = 120 };
const COL_SELECT: ColorRgba = .{ .r = 255, .g = 230, .b = 95, .a = 245 };
const COL_GROUP: ColorRgba = .{ .r = 255, .g = 230, .b = 95, .a = 95 };
const COL_MARQUEE: ColorRgba = .{ .r = 110, .g = 255, .b = 220, .a = 210 };
const COL_START_GHOST: ColorRgba = .{ .r = 120, .g = 240, .b = 255, .a = 110 };
const COL_PHASE: ColorRgba = .{ .r = 120, .g = 240, .b = 255, .a = 255 };
const COL_HANDLE_FILL: ColorRgba = .{ .r = 255, .g = 245, .b = 170, .a = 255 };
const COL_HANDLE_HOT: ColorRgba = .{ .r = 110, .g = 255, .b = 220, .a = 255 };
const COL_HANDLE_RIM: ColorRgba = .{ .r = 20, .g = 26, .b = 42, .a = 240 };

pub fn buildGizmos(
    allocator: std.mem.Allocator,
    ed: *const Editor,
    list: *GizmoList,
) std.mem.Allocator.Error!void {
    list.clear();

    // 1. World bounds + optional editor grid
    try emitGrid(allocator, ed, list);

    // 2. Links between entities
    try emitLinks(allocator, ed, list);

    // 3. Motion paths & t = 0 anchor ghosts
    try emitMotionPaths(allocator, ed, list);

    // 4. Hovered entity outline
    if (ed.hovered_id) |hid| {
        if (!ed.selection.contains(hid)) {
            if (ed.level.findEntity(hid)) |ent| {
                try emitEntityOutline(allocator, ent, ed.preview_time, .selection, COL_HOVER, 1.5, list);
            }
        }
    }

    // 5. Every selected member, then either singleton handles or subtle group bounds
    for (ed.selection.slice()) |id| {
        const member = ed.level.findEntity(id) orelse continue;
        const thickness: f32 = if (ed.selection.primary() == id) 2.2 else 1.6;
        try emitEntityOutline(allocator, member, ed.preview_time, .selection, COL_SELECT, thickness, list);
    }
    if (ed.selectedEntity()) |sel| {
        try emitSingleSelection(allocator, ed, sel, list);
    } else if (ed.selection.count() > 1) {
        if (ed.selectionBounds()) |group| {
            const half = group.halfSize();
            try list.push(allocator, .selection, .{ .rect_outline = .{
                .center = group.center(),
                .half_w = half.x + 8.0,
                .half_h = half.y + 8.0,
                .thickness = 1.0,
                .color = COL_GROUP,
                .dashed = true,
            } });
        }
    }

    // 6. Live marquee
    switch (ed.drag) {
        .marquee => |q| if (q.press.crossed) {
            const box: geometry.Aabb = .fromCorners(q.press.world, q.current_world);
            const half = box.halfSize();
            try list.push(allocator, .ghost, .{ .rect_outline = .{
                .center = box.center(),
                .half_w = half.x,
                .half_h = half.y,
                .thickness = 1.4,
                .color = COL_MARQUEE,
                .dashed = true,
            } });
        },
        else => {},
    }

    // 7. Placement ghost, using the exact geometry a release would commit
    if (ed.placementPreview()) |preview| {
        const hint = preview.kind.color_hint;
        const color: ColorRgba = .{ .r = hint.r, .g = hint.g, .b = hint.b, .a = 185 };
        const g = preview.geometry;
        try emitShapeOutline(allocator, g.shape, g.center, g.rot, .ghost, color, 2.0, true, list);
        if (preview.partner) |partner| {
            try emitShapeOutline(allocator, g.shape, partner, g.rot, .ghost, color, 2.0, true, list);
            try list.push(allocator, .ghost, .{ .line = .{
                .a = g.center,
                .b = partner,
                .thickness = 1.6,
                .color = COL_LINK_SEL,
                .dashed = true,
            } });
        }
    }
}

/// Motion anchor tether plus every direct handle of the only selected entity.
fn emitSingleSelection(allocator: std.mem.Allocator, ed: *const Editor, sel: *const format.Entity, list: *GizmoList) std.mem.Allocator.Error!void {
    // If moving, show a crisp t = 0 anchor ghost & connecting tether
    if (sel.motion.isMoving()) {
        const cur_pos = sel.evalPos(ed.preview_time);
        try list.push(allocator, .selection, .{ .cross = .{
            .center = sel.pos,
            .size = 8.0,
            .thickness = 2.0,
            .color = COL_ANCHOR_GHOST,
        } });
        if (cur_pos.distSq(sel.pos) > 4.0) {
            try list.push(allocator, .selection, .{ .line = .{
                .a = sel.pos,
                .b = cur_pos,
                .thickness = 1.2,
                .color = COL_ANCHOR_GHOST,
                .dashed = true,
            } });
        }
    }

    const hset = handles_mod.computeHandles(sel, ed.preview_time, ed.view_scale);
    if (hset.phase_stem_start) |rim| {
        const start_pos = sel.evalPos(0.0);
        // The stem belongs to the t = 0 body, so show it once the preview moves away.
        if (start_pos.distSq(sel.evalPos(ed.preview_time)) > 4.0) {
            try emitShapeOutline(allocator, sel.shape, start_pos, sel.rot, .selection, COL_START_GHOST, 1.2, true, list);
        }
        try list.push(allocator, .handles, .{ .line = .{
            .a = rim,
            .b = hset.find(.orbit_phase).?.world_pos,
            .thickness = 2.0,
            .color = COL_PHASE,
        } });
    }

    const active: ?handles_mod.HandleKind = switch (ed.drag) {
        .handle => |dh| dh.handle,
        else => ed.hovered_handle,
    };
    for (hset.slice()) |h| {
        const is_hot = active == h.kind;
        const r: f32 = if (is_hot) 7.5 else 6.0;
        const fill = if (is_hot) COL_HANDLE_HOT else if (h.kind == .orbit_phase) COL_PHASE else COL_HANDLE_FILL;
        try list.push(allocator, .handles, .{ .circle_filled = .{
            .center = h.world_pos,
            .radius = r,
            .color = fill,
            .screen_space = true,
        } });
        try list.push(allocator, .handles, .{ .circle_outline = .{
            .center = h.world_pos,
            .radius = r,
            .thickness = 1.8,
            .color = COL_HANDLE_RIM,
            .screen_space = true,
        } });
    }
}

fn emitGrid(allocator: std.mem.Allocator, ed: *const Editor, list: *GizmoList) std.mem.Allocator.Error!void {
    const w = ed.level.bounds.width;
    const h = ed.level.bounds.height;

    try list.push(allocator, .grid, .{ .rect_outline = .{
        .center = .{ .x = w * 0.5, .y = h * 0.5 },
        .half_w = w * 0.5,
        .half_h = h * 0.5,
        .thickness = 1.5,
        .color = COL_BOUNDS,
    } });

    if (!ed.camera.grid_visible or ed.camera.grid_spacing < 4.0) return;

    const step = ed.camera.grid_spacing;
    const major_every: u32 = 5;

    var xi: u32 = 1;
    while (@as(f32, @floatFromInt(xi)) * step < w) : (xi += 1) {
        const x = @as(f32, @floatFromInt(xi)) * step;
        const is_major = (xi % major_every) == 0;
        try list.push(allocator, .grid, .{ .line = .{
            .a = .{ .x = x, .y = 0.0 },
            .b = .{ .x = x, .y = h },
            .thickness = if (is_major) 1.2 else 1.0,
            .color = if (is_major) COL_GRID_MAJOR else COL_GRID_MINOR,
        } });
    }

    var yi: u32 = 1;
    while (@as(f32, @floatFromInt(yi)) * step < h) : (yi += 1) {
        const y = @as(f32, @floatFromInt(yi)) * step;
        const is_major = (yi % major_every) == 0;
        try list.push(allocator, .grid, .{ .line = .{
            .a = .{ .x = 0.0, .y = y },
            .b = .{ .x = w, .y = y },
            .thickness = if (is_major) 1.2 else 1.0,
            .color = if (is_major) COL_GRID_MAJOR else COL_GRID_MINOR,
        } });
    }
}

fn emitLinks(allocator: std.mem.Allocator, ed: *const Editor, list: *GizmoList) std.mem.Allocator.Error!void {
    for (ed.level.entities.items) |*ent| {
        for (ent.links.items) |link| {
            const target = ed.level.findEntity(link.target_id) orelse continue;
            // Deduplicate bidirectional links by emitting once from lower ID to higher ID
            if (target.findLink(link.role)) |back_id| {
                if (back_id == ent.id and ent.id > target.id) continue;
            }
            const selected = ed.selection.contains(ent.id) or ed.selection.contains(target.id);
            try list.push(allocator, .links, .{ .line = .{
                .a = ent.evalPos(ed.preview_time),
                .b = target.evalPos(ed.preview_time),
                .thickness = if (selected) 2.2 else 1.5,
                .color = if (selected) COL_LINK_SEL else COL_LINK,
                .dashed = true,
            } });
        }
    }
}

fn emitMotionPaths(allocator: std.mem.Allocator, ed: *const Editor, list: *GizmoList) std.mem.Allocator.Error!void {
    for (ed.level.entities.items) |*ent| {
        const is_sel = ed.selection.contains(ent.id);
        const col = if (is_sel) COL_MOTION_SEL else COL_MOTION;
        const thick: f32 = if (is_sel) 2.0 else 1.3;

        switch (ent.motion) {
            .static => {},
            .patrol => |p| {
                const a: Vec2 = .{ .x = ent.pos.x - p.dx, .y = ent.pos.y - p.dy };
                const b: Vec2 = .{ .x = ent.pos.x + p.dx, .y = ent.pos.y + p.dy };
                try list.push(allocator, .motion_path, .{ .line = .{
                    .a = a,
                    .b = b,
                    .thickness = thick,
                    .color = col,
                    .dashed = true,
                } });
                try list.push(allocator, .motion_path, .{ .cross = .{
                    .center = ent.pos,
                    .size = 5.0,
                    .thickness = 1.4,
                    .color = col,
                } });
            },
            .orbit => |o| {
                try list.push(allocator, .motion_path, .{ .circle_outline = .{
                    .center = ent.pos,
                    .radius = o.radius,
                    .thickness = thick,
                    .color = col,
                    .dashed = true,
                } });
                try list.push(allocator, .motion_path, .{ .cross = .{
                    .center = ent.pos,
                    .size = 5.0,
                    .thickness = 1.4,
                    .color = col,
                } });
            },
        }
    }
}

fn emitEntityOutline(
    allocator: std.mem.Allocator,
    ent: *const format.Entity,
    t: f32,
    layer: GizmoLayer,
    color: ColorRgba,
    thickness: f32,
    list: *GizmoList,
) std.mem.Allocator.Error!void {
    const pos = ent.evalPos(t);
    try emitShapeOutline(allocator, ent.shape, pos, ent.rot, layer, color, thickness, false, list);
}

fn emitShapeOutline(
    allocator: std.mem.Allocator,
    shape: format.Shape,
    pos: Vec2,
    rot: f32,
    layer: GizmoLayer,
    color: ColorRgba,
    thickness: f32,
    dashed: bool,
    list: *GizmoList,
) std.mem.Allocator.Error!void {
    switch (shape) {
        .point => {
            try list.push(allocator, layer, .{ .circle_outline = .{
                .center = pos,
                .radius = 16.0,
                .thickness = thickness,
                .color = color,
                .dashed = dashed,
            } });
            try list.push(allocator, layer, .{ .cross = .{
                .center = pos,
                .size = 8.0,
                .thickness = thickness,
                .color = color,
            } });
        },
        .circle => |c| {
            try list.push(allocator, layer, .{ .circle_outline = .{
                .center = pos,
                .radius = c.radius + 4.0,
                .thickness = thickness,
                .color = color,
                .dashed = dashed,
            } });
        },
        .rect => |r| {
            try list.push(allocator, layer, .{ .rect_outline = .{
                .center = pos,
                .half_w = r.half_w + 3.0,
                .half_h = r.half_h + 3.0,
                .rot = rot,
                .thickness = thickness,
                .color = color,
                .dashed = dashed,
            } });
        },
        .segment => |s| {
            try list.push(allocator, layer, .{ .rect_outline = .{
                .center = pos,
                .half_w = s.half_length + 3.0,
                .half_h = s.thickness * 0.5 + 4.0,
                .rot = rot,
                .thickness = thickness,
                .color = color,
                .dashed = dashed,
            } });
        },
    }
}

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

const gizmo_test_schema: format.Schema = .{
    .game_id = "test_gizmo",
    .display_name = "Gizmo Test",
    .entity_kinds = &.{
        .{
            .kind = "portal",
            .label = "Portal",
            .default_shape = .{ .circle = .{ .radius = 22.0 } },
            .allowed_shapes = &.{.circle},
            .pair_link_role = "pair",
        },
    },
};

test "buildGizmos emits selection ring, handles, motion path, and link connector" {
    const alloc = testing.allocator;
    var ed = try Editor.init(alloc, &gizmo_test_schema);
    defer ed.deinit();

    const pid = (try ed.placeEntityAt("portal", .{ .x = 300, .y = 200 }, true)).?;
    ed.level.findEntityMut(pid).?.motion = .{ .orbit = .{ .radius = 60.0, .angular_vel = 1.0, .phase = 0.0 } };
    ed.selectEntity(pid);

    var list: GizmoList = .{};
    defer list.deinit(alloc);

    try buildGizmos(alloc, &ed, &list);

    var saw_grid = false;
    var saw_motion = false;
    var saw_links = false;
    var saw_selection = false;
    var saw_handles = false;
    for (list.items.items) |item| {
        switch (item.layer) {
            .grid => saw_grid = true,
            .motion_path => saw_motion = true,
            .links => saw_links = true,
            .selection => saw_selection = true,
            .handles => saw_handles = true,
            .ghost => {},
        }
    }
    try testing.expect(saw_grid);
    try testing.expect(saw_motion);
    try testing.expect(saw_links);
    try testing.expect(saw_selection);
    try testing.expect(saw_handles);
}
