//! Headless gesture, group and clipboard tests driving `Editor` through `CanvasInput`.
const std = @import("std");
const format = @import("../format/root.zig");
const editor_mod = @import("editor.zig");
const camera_mod = @import("camera.zig");
const input_mod = @import("input.zig");
const geometry = @import("geometry.zig");
const gizmos = @import("gizmos.zig");
const handles = @import("handles.zig");

const testing = std.testing;
const Vec2 = format.Vec2;
const Entity = format.Entity;
const EntityId = format.EntityId;
const Editor = editor_mod.Editor;
const CanvasInput = input_mod.CanvasInput;

const schema: format.Schema = .{
    .game_id = "canvas",
    .display_name = "Canvas",
    .default_bounds = .{ .width = 1200.0, .height = 720.0 },
    .entity_kinds = &.{
        .{
            .kind = "tee",
            .label = "Tee",
            .default_shape = .point,
            .allowed_shapes = &.{.point},
            .axis_lock = .{ .lock_x = .{ .value = 72.0, .min_y = 80.0, .max_y = 640.0 } },
            .min_count = 1,
            .max_count = 1,
            .supports_motion = false,
        },
        .{
            .kind = "wall",
            .label = "Wall",
            .default_shape = .{ .rect = .{ .half_w = 16.0, .half_h = 100.0 } },
            .allowed_shapes = &.{.rect},
            .min_half_extent = 8.0,
            .max_half_extent = 400.0,
            .props = &.{.{ .name = "hp", .label = "HP", .prop_type = .int, .default_value = .{ .int = 0 } }},
        },
        .{
            .kind = "zone",
            .label = "Zone",
            .default_shape = .{ .circle = .{ .radius = 85.0 } },
            .allowed_shapes = &.{ .circle, .rect },
            .min_half_extent = 16.0,
            .max_half_extent = 240.0,
        },
        .{
            .kind = "mirror",
            .label = "Mirror",
            .default_shape = .{ .segment = .{ .half_length = 100.0, .thickness = 6.0 } },
            .allowed_shapes = &.{.segment},
            .min_half_length = 20.0,
            .max_half_length = 300.0,
            .supports_rotation = true,
        },
        .{
            .kind = "portal",
            .label = "Portal",
            .default_shape = .{ .circle = .{ .radius = 26.0 } },
            .allowed_shapes = &.{.circle},
            .max_count = 6,
            .pair_link_role = "pair",
            .pair_spawn_offset = .{ .x = 220.0, .y = 0.0 },
            .link_rules = &.{.{ .role = "pair", .target_kind = "portal", .bidirectional = true, .required = true }},
        },
        .{
            .kind = "target",
            .label = "Target",
            .default_shape = .{ .circle = .{ .radius = 28.0 } },
            .allowed_shapes = &.{.circle},
            .min_count = 1,
            .max_count = 4,
        },
    },
};

const Mods = struct { shift: bool = false, ctrl: bool = false, alt: bool = false };

/// Editor plus a fake pointer addressed in world coordinates.
const Rig = struct {
    ed: Editor,
    vp: camera_mod.ViewportRect = .{ .x = 0.0, .y = 0.0, .w = 1200.0, .h = 720.0 },
    pointer: Vec2 = .{},

    fn init() !Rig {
        var rig: Rig = .{ .ed = try .init(testing.allocator, &schema) };
        rig.ed.camera.grid_snap = false;
        return rig;
    }

    fn deinit(self: *Rig) void {
        self.ed.deinit();
    }

    fn input(self: *Rig, world: Vec2, mods: Mods) CanvasInput {
        const screen = self.ed.camera.worldToScreen(world, self.vp, self.ed.level.bounds);
        return .{
            .viewport = self.vp,
            .pointer_screen = screen,
            .pointer_in_viewport = self.vp.contains(screen),
            .shift_down = mods.shift,
            .ctrl_down = mods.ctrl,
            .alt_down = mods.alt,
        };
    }

    fn press(self: *Rig, world: Vec2, mods: Mods) !void {
        var in = self.input(world, mods);
        in.left_down = true;
        in.left_pressed = true;
        _ = try self.ed.update(in);
    }

    fn hold(self: *Rig, world: Vec2, mods: Mods) !void {
        var in = self.input(world, mods);
        in.left_down = true;
        _ = try self.ed.update(in);
    }

    fn release(self: *Rig, world: Vec2, mods: Mods) !void {
        var in = self.input(world, mods);
        in.left_released = true;
        _ = try self.ed.update(in);
    }

    fn click(self: *Rig, world: Vec2, mods: Mods) !void {
        try self.press(world, mods);
        try self.release(world, mods);
    }

    fn drag(self: *Rig, from: Vec2, to: Vec2, mods: Mods) !void {
        try self.press(from, mods);
        try self.hold(from.add(to.sub(from).scale(0.5)), mods);
        try self.release(to, mods);
    }

    fn escape(self: *Rig, world: Vec2) !void {
        var in = self.input(world, .{});
        in.left_down = true;
        in.key_escape = true;
        const res = try self.ed.update(in);
        try testing.expect(!res.escape_unhandled);
    }

    fn place(self: *Rig, kind: []const u8, x: f32, y: f32) !EntityId {
        return (try self.ed.placeEntityAt(kind, .{ .x = x, .y = y }, true)).?;
    }

    fn get(self: *Rig, id: EntityId) *Entity {
        return self.ed.level.findEntityMut(id).?;
    }

    fn select(self: *Rig, ids: []const EntityId) !void {
        self.ed.selectEntity(null);
        for (ids) |id| try self.ed.selection.add(testing.allocator, id);
    }

    fn expectSelected(self: *Rig, ids: []const EntityId) !void {
        try testing.expectEqualSlices(EntityId, ids, self.ed.selection.slice());
    }
};

/// Asserts that an operation leaves history, redo and dirty state exactly as they were.
const HistoryProbe = struct {
    undo: usize,
    redo: usize,
    dirty: bool,
    state_id: u64,

    fn of(ed: *const Editor) HistoryProbe {
        return .{
            .undo = ed.history.undoCount(),
            .redo = ed.history.redoCount(),
            .dirty = ed.isDirty(),
            .state_id = ed.history.current_state_id,
        };
    }

    fn expectUnchanged(self: HistoryProbe, ed: *const Editor) !void {
        try testing.expectEqual(self, HistoryProbe.of(ed));
    }
};

fn at(x: f32, y: f32) Vec2 {
    return .{ .x = x, .y = y };
}

fn expectAt(expected: Vec2, actual: Vec2) !void {
    try testing.expectApproxEqAbs(expected.x, actual.x, 1e-2);
    try testing.expectApproxEqAbs(expected.y, actual.y, 1e-2);
}

// ----------------------------------------------------------------------------
// Drawing & resizing
// ----------------------------------------------------------------------------

test "east edge drag at a scrubbed time grows from the pinned west edge in one undo step" {
    var rig = try Rig.init();
    defer rig.deinit();
    const id = try rig.place("wall", 500.0, 300.0);
    rig.get(id).motion = .{ .patrol = .{ .dx = 30.0, .dy = 80.0, .freq_hz = 0.25, .phase = 0.2 } };
    rig.ed.setPreviewTime(1.3);
    rig.ed.markSaved();
    const before = rig.get(id).*;
    const undo_before = rig.ed.history.undoCount();
    const east = before.evalPos(1.3).add(at(16.0, 0.0));

    // Grabbing slightly off the handle center must not shift the result.
    try rig.drag(east.add(at(2.0, 3.0)), east.add(at(22.0, 3.0)), .{});
    const after = rig.get(id);
    try testing.expectApproxEqAbs(before.pos.x + 10.0, after.pos.x, 1e-2);
    try testing.expectApproxEqAbs(before.pos.y, after.pos.y, 1e-2);
    try testing.expectApproxEqAbs(@as(f32, 26.0), after.shape.rect.half_w, 1e-2);
    try testing.expectApproxEqAbs(@as(f32, 100.0), after.shape.rect.half_h, 1e-2);
    try testing.expect(after.motion.approxEql(before.motion, 0.0));
    try testing.expectEqual(undo_before + 1, rig.ed.history.undoCount());

    try testing.expect(try rig.ed.undo());
    try testing.expect(rig.get(id).pos.approxEql(before.pos, 1e-4));
    try testing.expect(!rig.ed.isDirty());
}

test "clicking a handle never edits, and Escape rolls a live resize back" {
    var rig = try Rig.init();
    defer rig.deinit();
    const id = try rig.place("wall", 503.0, 307.0);
    rig.ed.camera.grid_snap = true;
    rig.ed.markSaved();
    const probe: HistoryProbe = .of(&rig.ed);
    const before_pos = rig.get(id).pos;
    const before_shape = rig.get(id).shape;

    // The off-grid wall would snap if a click counted as a drag.
    try rig.click(at(519.0, 307.0), .{});
    try testing.expect(rig.get(id).shape.approxEql(before_shape, 0.0));
    try probe.expectUnchanged(&rig.ed);

    try rig.press(at(519.0, 307.0), .{});
    try rig.hold(at(600.0, 307.0), .{});
    try testing.expect(rig.get(id).shape.rect.half_w > 40.0);
    try rig.escape(at(600.0, 307.0));
    try testing.expect(rig.get(id).pos.approxEql(before_pos, 0.0));
    try testing.expect(rig.get(id).shape.approxEql(before_shape, 0.0));
    try testing.expect(!rig.ed.isCapturing());
    try probe.expectUnchanged(&rig.ed);
    try rig.expectSelected(&.{id});
}

test "placement stamps below four screen pixels and draws beyond them at any zoom" {
    for ([_]f32{ 1.0, 4.0 }) |zoom| {
        var rig = try Rig.init();
        defer rig.deinit();
        rig.ed.camera.zoom = zoom;
        rig.ed.setPlaceTool("wall");

        // Three screen pixels is a click: nothing exists until release stamps the default.
        try rig.press(at(600.0, 360.0), .{});
        try rig.hold(at(600.0 + 3.0 / zoom, 360.0), .{});
        try testing.expectEqual(@as(usize, 0), rig.ed.level.entities.items.len);
        try rig.release(at(600.0 + 3.0 / zoom, 360.0), .{});
        try testing.expectEqual(@as(usize, 1), rig.ed.level.entities.items.len);
        const stamped = &rig.ed.level.entities.items[0];
        try expectAt(at(600.0, 360.0), stamped.pos);
        try testing.expect(stamped.shape.approxEql(schema.entity_kinds[1].default_shape, 1e-4));

        // Five screen pixels crosses the threshold; returning to the press keeps it latched.
        try rig.press(at(620.0, 380.0), .{});
        try rig.hold(at(620.0 + 5.0 / zoom, 380.0), .{});
        try testing.expect(rig.ed.drag.draw.press.crossed);
        try rig.release(at(621.0, 381.0), .{});
        const drawn = &rig.ed.level.entities.items[1];
        try testing.expectApproxEqAbs(@as(f32, 8.0), drawn.shape.rect.half_w, 1e-3);
        try testing.expectApproxEqAbs(@as(f32, 8.0), drawn.shape.rect.half_h, 1e-3);
    }
}

test "drawing spans every quadrant and commits one undoable entity" {
    var rig = try Rig.init();
    defer rig.deinit();
    for ([_]Vec2{ at(80.0, 60.0), at(-80.0, 60.0), at(80.0, -60.0), at(-80.0, -60.0) }) |span| {
        rig.ed.setPlaceTool("wall");
        const undo_before = rig.ed.history.undoCount();
        try rig.drag(at(600.0, 360.0), at(600.0, 360.0).add(span), .{});
        const wall = rig.ed.selectedEntity().?;
        try expectAt(at(600.0, 360.0).add(span.scale(0.5)), wall.pos);
        try testing.expectApproxEqAbs(@as(f32, 40.0), wall.shape.rect.half_w, 1e-2);
        try testing.expectApproxEqAbs(@as(f32, 30.0), wall.shape.rect.half_h, 1e-2);
        try testing.expectEqual(@as(f32, 0.0), wall.rot);
        try testing.expectEqual(@as(i64, 0), wall.getIntProp("hp", -1));
        try testing.expectEqual(undo_before + 1, rig.ed.history.undoCount());
        try testing.expect(try rig.ed.undo());
        try testing.expectEqual(@as(usize, 0), rig.ed.level.entities.items.len);

        // Reflectors run from press to release in the drawn direction.
        rig.ed.setPlaceTool("mirror");
        try rig.drag(at(600.0, 360.0), at(600.0, 360.0).add(span), .{});
        const mirror = rig.ed.selectedEntity().?;
        const ends = handles.computeHandles(mirror, 0.0, 1.0);
        try expectAt(at(600.0, 360.0), ends.find(.segment_start).?.world_pos);
        try expectAt(at(600.0, 360.0).add(span), ends.find(.segment_end).?.world_pos);
        try testing.expectEqual(@as(f32, 6.0), mirror.shape.segment.thickness);
        try testing.expect(try rig.ed.undo());
    }
}

test "circle-default zones stamp circles and draw axis-aligned rectangles" {
    var rig = try Rig.init();
    defer rig.deinit();
    rig.ed.setPlaceTool("zone");
    try rig.click(at(300.0, 300.0), .{});
    try testing.expectApproxEqAbs(@as(f32, 85.0), rig.ed.selectedEntity().?.shape.circle.radius, 1e-4);
    try rig.drag(at(700.0, 500.0), at(600.0, 420.0), .{});
    const zone = rig.ed.selectedEntity().?;
    try expectAt(at(650.0, 460.0), zone.pos);
    try testing.expectApproxEqAbs(@as(f32, 50.0), zone.shape.rect.half_w, 1e-2);
    try testing.expectEqual(@as(f32, 0.0), zone.rot);

    // Pair kinds keep stamping immediately on press.
    rig.ed.setPlaceTool("portal");
    try rig.press(at(300.0, 600.0), .{});
    try testing.expectEqual(@as(usize, 4), rig.ed.level.entities.items.len);
    try testing.expect(!rig.ed.isCapturing());
}

test "drawing modifiers combine live and Alt bypasses only the grid" {
    var rig = try Rig.init();
    defer rig.deinit();
    rig.ed.camera.grid_snap = true;
    rig.ed.camera.grid_spacing = 20.0;

    rig.ed.setPlaceTool("wall");
    try rig.press(at(403.0, 298.0), .{});
    try rig.hold(at(497.0, 352.0), .{});
    try expectAt(at(450.0, 330.0), rig.ed.placementPreview().?.geometry.center);
    // Same pointer, new modifiers: the preview follows without waiting for movement.
    try rig.hold(at(497.0, 352.0), .{ .alt = true });
    try expectAt(at(450.0, 325.0), rig.ed.placementPreview().?.geometry.center);
    try rig.release(at(497.0, 352.0), .{ .ctrl = true, .shift = true, .alt = true });
    const wall = rig.ed.selectedEntity().?;
    try expectAt(at(403.0, 298.0), wall.pos);
    try testing.expectApproxEqAbs(@as(f32, 94.0), wall.shape.rect.half_w, 1e-2);
    try testing.expectApproxEqAbs(@as(f32, 94.0), wall.shape.rect.half_h, 1e-2);

    rig.ed.setPlaceTool("mirror");
    try rig.drag(at(603.0, 298.0), at(701.0, 390.0), .{ .ctrl = true, .shift = true, .alt = true });
    const mirror = rig.ed.selectedEntity().?;
    try expectAt(at(603.0, 298.0), mirror.pos);
    try testing.expectApproxEqAbs(@as(f32, std.math.pi / 4.0), mirror.rot, 1e-4);
}

test "drawing accepts a release outside the viewport and Escape inserts nothing" {
    var rig = try Rig.init();
    defer rig.deinit();
    rig.vp.w = 1000.0;
    rig.ed.markSaved();
    const probe: HistoryProbe = .of(&rig.ed);

    rig.ed.setPlaceTool("wall");
    try rig.press(at(900.0, 300.0), .{});
    try rig.hold(at(1000.0, 400.0), .{});
    try testing.expect(rig.ed.placementPreview() != null);
    try rig.escape(at(1000.0, 400.0));
    try testing.expect(rig.ed.drag == .none);
    try testing.expect(rig.ed.tool == .place);
    try probe.expectUnchanged(&rig.ed);
    try rig.release(at(1000.0, 400.0), .{});
    try testing.expectEqual(@as(usize, 0), rig.ed.level.entities.items.len);

    try rig.press(at(900.0, 300.0), .{});
    const far = at(1300.0, 400.0);
    try testing.expect(!rig.input(far, .{}).pointer_in_viewport);
    try rig.release(far, .{});
    const wall = rig.ed.selectedEntity().?;
    try testing.expectApproxEqAbs(@as(f32, 900.0), geometry.entityBounds(wall, 0.0).min.x, 1e-2);
    try testing.expectApproxEqAbs(@as(f32, 1300.0), geometry.entityBounds(wall, 0.0).max.x, 1e-2);
}

test "drawn shapes survive a JSON round trip in the existing format" {
    var rig = try Rig.init();
    defer rig.deinit();
    rig.ed.setPlaceTool("wall");
    try rig.drag(at(300.0, 200.0), at(420.0, 260.0), .{});
    rig.ed.setPlaceTool("mirror");
    try rig.drag(at(800.0, 500.0), at(700.0, 420.0), .{});

    const text = try format.json.serializeLevel(testing.allocator, &rig.ed.level);
    defer testing.allocator.free(text);
    var parsed = try format.json.parseLevel(testing.allocator, text);
    defer parsed.deinit(testing.allocator);
    try testing.expect(parsed.eql(&rig.ed.level));
}

// ----------------------------------------------------------------------------
// Motion starts
// ----------------------------------------------------------------------------

test "orbit phase and radius handles edit independently while previewing another time" {
    var rig = try Rig.init();
    defer rig.deinit();
    const id = try rig.place("zone", 600.0, 360.0);
    rig.get(id).shape = .{ .rect = .{ .half_w = 60.0, .half_h = 40.0 } };
    rig.get(id).motion = .{ .orbit = .{ .radius = 80.0, .angular_vel = 0.85, .phase = 0.0 } };
    rig.ed.setPreviewTime(2.0);
    rig.ed.camera.grid_snap = true;
    rig.ed.markSaved();

    const phase_handle = handles.computeHandles(rig.get(id), 2.0, 1.0).find(.orbit_phase).?.world_pos;
    const undo_before = rig.ed.history.undoCount();
    const aim = rig.get(id).pos.add(geometry.unitVec(std.math.degreesToRadians(97.0)).scale(190.0));
    try rig.drag(phase_handle, aim, .{});
    try testing.expectApproxEqAbs(@as(f32, std.math.pi / 2.0), rig.get(id).motion.orbit.phase, 1e-4);
    try testing.expectEqual(@as(f32, 80.0), rig.get(id).motion.orbit.radius);
    try expectAt(at(600.0, 360.0), rig.get(id).pos);
    try testing.expectEqual(undo_before + 1, rig.ed.history.undoCount());

    const radius_handle = handles.computeHandles(rig.get(id), 2.0, 1.0).find(.orbit_radius).?;
    const outward = radius_handle.value_pos.sub(rig.get(id).pos).scale(1.0 / 80.0);
    try rig.drag(radius_handle.world_pos, radius_handle.world_pos.add(outward.scale(33.0)), .{});
    try testing.expectApproxEqAbs(@as(f32, 120.0), rig.get(id).motion.orbit.radius, 1e-3);
    try testing.expectApproxEqAbs(@as(f32, std.math.pi / 2.0), rig.get(id).motion.orbit.phase, 1e-4);
}

test "preview time freezes during manipulation and resumes afterwards" {
    var rig = try Rig.init();
    defer rig.deinit();
    const id = try rig.place("target", 600.0, 360.0);
    rig.get(id).motion = .{ .patrol = .{ .dx = 0.0, .dy = 100.0, .freq_hz = 0.2, .phase = 0.0 } };
    rig.ed.togglePreviewPlaying();

    try rig.press(at(600.0, 362.0), .{});
    const frozen = rig.ed.preview_time;
    for (0..10) |i| try rig.hold(at(600.0 + @as(f32, @floatFromInt(i)) * 5.0, 362.0), .{});
    rig.ed.setPreviewTime(9.0);
    try testing.expectEqual(frozen, rig.ed.preview_time);
    try rig.release(at(650.0, 362.0), .{});
    try expectAt(at(650.0, 360.0), rig.get(id).pos);
    try rig.release(at(650.0, 362.0), .{});
    try testing.expect(rig.ed.preview_time > frozen);
}

// ----------------------------------------------------------------------------
// Selection
// ----------------------------------------------------------------------------

test "marquee selects exactly the fully enclosed entities in either direction" {
    var rig = try Rig.init();
    defer rig.deinit();
    const a = try rig.place("wall", 300.0, 300.0); // x 284..316, y 200..400
    const b = try rig.place("target", 420.0, 300.0); // radius 28
    const c = try rig.place("wall", 600.0, 300.0);
    rig.get(b).motion = .{ .patrol = .{ .dx = 0.0, .dy = 60.0, .freq_hz = 0.25, .phase = 0.0 } };
    rig.ed.selectEntity(c);
    rig.ed.markSaved();
    const probe: HistoryProbe = .of(&rig.ed);

    // Right edge touches b's evaluated bounds exactly; c is untouched.
    try rig.drag(at(260.0, 180.0), at(448.0, 420.0), .{});
    try rig.expectSelected(&.{ a, b });
    // Reverse direction, one pixel short of b's right edge.
    try rig.drag(at(447.0, 420.0), at(260.0, 180.0), .{});
    try rig.expectSelected(&.{a});
    // Partial overlap with a excludes it even though b fits.
    try rig.drag(at(330.0, 220.0), at(500.0, 380.0), .{});
    try rig.expectSelected(&.{b});
    // At t = 1 the patrol carries b out of the same box.
    rig.ed.setPreviewTime(1.0);
    try rig.drag(at(330.0, 220.0), at(500.0, 380.0), .{});
    try rig.expectSelected(&.{});

    try probe.expectUnchanged(&rig.ed);
}

test "shift extends and toggles, clicks collapse, and cancellation restores the selection" {
    var rig = try Rig.init();
    defer rig.deinit();
    const a = try rig.place("target", 300.0, 300.0);
    const b = try rig.place("target", 450.0, 300.0);
    const c = try rig.place("target", 700.0, 300.0);
    rig.ed.selectEntity(c);
    const rev = rig.ed.revision;

    try rig.drag(at(250.0, 250.0), at(500.0, 350.0), .{ .shift = true });
    try rig.expectSelected(&.{ c, a, b });
    try rig.click(at(300.0, 300.0), .{ .shift = true });
    try rig.expectSelected(&.{ c, b });
    try rig.click(at(300.0, 300.0), .{ .shift = true });
    try rig.expectSelected(&.{ c, b, a });

    // A canceled marquee restores the press-time set in order.
    try rig.press(at(250.0, 250.0), .{});
    try rig.hold(at(350.0, 350.0), .{});
    try rig.expectSelected(&.{a});
    try rig.escape(at(350.0, 350.0));
    try rig.expectSelected(&.{ c, b, a });

    // Shift on empty canvas keeps the set; a plain click on a member collapses to it.
    try rig.click(at(1000.0, 600.0), .{ .shift = true });
    try rig.expectSelected(&.{ c, b, a });
    try rig.click(at(450.0, 300.0), .{});
    try rig.expectSelected(&.{b});
    try testing.expect(rig.ed.selectedEntity() != null);
    try testing.expectEqual(rev, rig.ed.revision);

    var all = rig.input(at(0.0, 0.0), .{});
    all.key_select_all = true;
    _ = try rig.ed.update(all);
    try rig.expectSelected(&.{ a, b, c });
    try rig.click(at(1000.0, 600.0), .{});
    try rig.expectSelected(&.{});
}

test "selection resets on load and new, and reconciles after undo and redo" {
    var rig = try Rig.init();
    defer rig.deinit();
    const a = try rig.place("target", 300.0, 300.0);
    const b = try rig.place("target", 500.0, 300.0);
    try rig.select(&.{ a, b });
    try testing.expect(try rig.ed.undo()); // removes b
    try rig.expectSelected(&.{a});
    try testing.expectEqual(@as(?EntityId, a), rig.ed.selection.primary());
    try testing.expect(try rig.ed.redo());
    try rig.expectSelected(&.{a});

    try rig.ed.newLevel("n", "N");
    try testing.expect(rig.ed.selection.isEmpty());
}

fn countLayer(list: *const gizmos.GizmoList, layer: gizmos.GizmoLayer) usize {
    var n: usize = 0;
    for (list.items.items) |item| {
        if (item.layer == layer) n += 1;
    }
    return n;
}

test "gizmos show group bounds and marquee, and handles only for a singleton" {
    var rig = try Rig.init();
    defer rig.deinit();
    var list: gizmos.GizmoList = .{};
    defer list.deinit(testing.allocator);
    const a = try rig.place("wall", 300.0, 300.0);
    const b = try rig.place("wall", 500.0, 300.0);

    try rig.select(&.{a});
    try gizmos.buildGizmos(testing.allocator, &rig.ed, &list);
    try testing.expectEqual(@as(usize, 16), countLayer(&list, .handles)); // fill + rim per handle
    try testing.expectEqual(@as(usize, 1), countLayer(&list, .selection));

    try rig.select(&.{ a, b });
    try gizmos.buildGizmos(testing.allocator, &rig.ed, &list);
    try testing.expectEqual(@as(usize, 0), countLayer(&list, .handles));
    try testing.expectEqual(@as(usize, 3), countLayer(&list, .selection)); // two members + group

    try rig.press(at(50.0, 50.0), .{});
    try rig.hold(at(150.0, 90.0), .{});
    try gizmos.buildGizmos(testing.allocator, &rig.ed, &list);
    try testing.expectEqual(@as(usize, 1), countLayer(&list, .ghost));
}

// ----------------------------------------------------------------------------
// Group transforms
// ----------------------------------------------------------------------------

test "dragging any member moves the group by one constrained delta and undoes together" {
    var rig = try Rig.init();
    defer rig.deinit();
    const tee = try rig.place("tee", 72.0, 600.0);
    const wall = try rig.place("wall", 407.0, 300.0);
    const target = try rig.place("target", 1150.0, 300.0);
    try rig.select(&.{ tee, wall, target });
    const undo_before = rig.ed.history.undoCount();

    // Target limits x to +50; the Tee's range limits y to +40.
    try rig.drag(at(407.0, 300.0), at(507.0, 400.0), .{});
    try rig.expectSelected(&.{ tee, wall, target });
    try expectAt(at(72.0, 640.0), rig.get(tee).pos);
    try expectAt(at(457.0, 340.0), rig.get(wall).pos);
    try expectAt(at(1200.0, 340.0), rig.get(target).pos);
    try testing.expectEqual(undo_before + 1, rig.ed.history.undoCount());
    try testing.expect(try rig.ed.undo());
    try expectAt(at(72.0, 600.0), rig.get(tee).pos);
    try expectAt(at(407.0, 300.0), rig.get(wall).pos);

    // Snapping aligns only the grabbed anchor; the others keep their spacing.
    rig.ed.camera.grid_snap = true;
    try rig.drag(at(407.0, 300.0), at(431.0, 270.0), .{});
    try expectAt(at(440.0, 280.0), rig.get(wall).pos);
    try expectAt(at(1183.0, 280.0), rig.get(target).pos);
    try expectAt(at(72.0, 580.0), rig.get(tee).pos);

    // Grabbing the locked member still moves everyone in whole grid steps.
    try rig.drag(at(72.0, 580.0), at(30.0, 580.0), .{});
    try expectAt(at(400.0, 280.0), rig.get(wall).pos);
}

test "group drag cancellation restores positions, selection and history" {
    var rig = try Rig.init();
    defer rig.deinit();
    const a = try rig.place("target", 300.0, 300.0);
    const b = try rig.place("target", 500.0, 300.0);
    try rig.select(&.{ a, b });
    rig.ed.markSaved();
    const probe: HistoryProbe = .of(&rig.ed);

    try rig.press(at(300.0, 300.0), .{});
    try rig.hold(at(380.0, 360.0), .{});
    try expectAt(at(580.0, 360.0), rig.get(b).pos);
    // Commands cannot compete with the gesture.
    var in = rig.input(at(380.0, 360.0), .{});
    in.left_down = true;
    in.key_delete = true;
    in.key_undo = true;
    in.palette_digit = 2;
    _ = try rig.ed.update(in);
    try testing.expect(rig.ed.drag == .move_group and rig.ed.tool == .select);
    try testing.expectEqual(@as(usize, 2), rig.ed.level.entities.items.len);

    try rig.escape(at(380.0, 360.0));
    try expectAt(at(300.0, 300.0), rig.get(a).pos);
    try expectAt(at(500.0, 300.0), rig.get(b).pos);
    try rig.expectSelected(&.{ a, b });
    try probe.expectUnchanged(&rig.ed);
}

test "nudges move one step per press, preserve off-grid spacing and skip blocked moves" {
    var rig = try Rig.init();
    defer rig.deinit();
    const tee = try rig.place("tee", 72.0, 300.0);
    const wall = try rig.place("wall", 403.0, 311.0);
    try rig.select(&.{ tee, wall });
    const undo_before = rig.ed.history.undoCount();

    var right = rig.input(at(600.0, 600.0), .{});
    right.nudge = at(1.0, 0.0);
    _ = try rig.ed.update(right);
    _ = try rig.ed.update(right);
    try expectAt(at(443.0, 311.0), rig.get(wall).pos);
    try expectAt(at(72.0, 300.0), rig.get(tee).pos);
    try testing.expectEqual(undo_before + 2, rig.ed.history.undoCount());

    var up = rig.input(at(600.0, 600.0), .{ .alt = true });
    up.nudge = at(0.0, -1.0);
    _ = try rig.ed.update(up);
    try expectAt(at(443.0, 310.0), rig.get(wall).pos);
    try expectAt(at(72.0, 299.0), rig.get(tee).pos);

    // A lone Tee cannot move horizontally, so no history is recorded.
    try rig.select(&.{tee});
    const probe: HistoryProbe = .of(&rig.ed);
    _ = try rig.ed.update(right);
    try probe.expectUnchanged(&rig.ed);
}

test "alignment uses original evaluated bounds, preserves the other axis and is one undo step" {
    var rig = try Rig.init();
    defer rig.deinit();
    const tee = try rig.place("tee", 72.0, 500.0);
    const wall = try rig.place("wall", 400.0, 300.0); // x 384..416, y 200..400
    const target = try rig.place("target", 600.0, 420.0); // 572..628, 392..448
    rig.get(target).motion = .{ .patrol = .{ .dx = 40.0, .dy = 0.0, .freq_hz = 0.25, .phase = 0.0 } };
    rig.ed.setPreviewTime(1.0); // target evaluates at x = 640: 612..668

    const Case = struct { how: editor_mod.Alignment, wall: Vec2, target: Vec2 };
    for ([_]Case{
        .{ .how = .left, .wall = at(400.0, 300.0), .target = at(372.0, 420.0) },
        .{ .how = .center_x, .wall = at(526.0, 300.0), .target = at(486.0, 420.0) },
        .{ .how = .right, .wall = at(652.0, 300.0), .target = at(600.0, 420.0) },
        .{ .how = .top, .wall = at(400.0, 300.0), .target = at(600.0, 228.0) },
        .{ .how = .center_y, .wall = at(400.0, 324.0), .target = at(600.0, 324.0) },
        .{ .how = .bottom, .wall = at(400.0, 348.0), .target = at(600.0, 420.0) },
    }) |case| {
        try rig.select(&.{ wall, target });
        const undo_before = rig.ed.history.undoCount();
        try testing.expect(try rig.ed.alignSelected(case.how));
        try expectAt(case.wall, rig.get(wall).pos);
        try expectAt(case.target, rig.get(target).pos);
        try testing.expectEqual(undo_before + 1, rig.ed.history.undoCount());

        // Repeating a satisfied alignment records nothing.
        const probe: HistoryProbe = .of(&rig.ed);
        try testing.expect(!try rig.ed.alignSelected(case.how));
        try probe.expectUnchanged(&rig.ed);
        try testing.expect(try rig.ed.undo());
        try expectAt(at(400.0, 300.0), rig.get(wall).pos);
    }

    // Locked and range-limited members move only as far as they may.
    try rig.select(&.{ tee, wall });
    try testing.expect(!try rig.ed.alignSelected(.right)); // only the locked Tee is out of line
    try testing.expect(try rig.ed.alignSelected(.left));
    try expectAt(at(72.0, 500.0), rig.get(tee).pos);
    try expectAt(at(88.0, 300.0), rig.get(wall).pos);
    rig.get(target).pos = at(600.0, 30.0);
    try rig.select(&.{ tee, target });
    try testing.expect(try rig.ed.alignSelected(.top)); // group top = 2, Tee stops at 80
    try expectAt(at(72.0, 80.0), rig.get(tee).pos);
}

// ----------------------------------------------------------------------------
// Structural commands & clipboard
// ----------------------------------------------------------------------------

test "delete keeps required entities, removes whole pairs and undo restores links" {
    var rig = try Rig.init();
    defer rig.deinit();
    const tee = try rig.place("tee", 72.0, 300.0);
    const target = try rig.place("target", 900.0, 300.0);
    const portal = try rig.place("portal", 400.0, 300.0);
    const partner = rig.get(portal).findLink("pair").?;
    try rig.select(&.{ tee, target, partner });

    const undo_before = rig.ed.history.undoCount();
    try testing.expect(try rig.ed.deleteSelected());
    try testing.expectEqual(@as(usize, 2), rig.ed.level.entities.items.len);
    try rig.expectSelected(&.{ tee, target });
    try testing.expectEqual(undo_before + 1, rig.ed.history.undoCount());

    // Nothing removable remains: a no-op even with redo history pending.
    try testing.expect(try rig.ed.undo());
    try testing.expectEqual(@as(?EntityId, partner), rig.get(portal).findLink("pair"));
    try testing.expectEqual(@as(?EntityId, portal), rig.get(partner).findLink("pair"));
    try rig.select(&.{ tee, target });
    const probe: HistoryProbe = .of(&rig.ed);
    try testing.expect(!try rig.ed.deleteSelected());
    try testing.expect(!try rig.ed.cutSelected());
    try testing.expect(rig.ed.clipboard.isEmpty());
    try probe.expectUnchanged(&rig.ed);
    try testing.expect(rig.ed.canRedo());
}

test "duplicating a pair selects one fresh reciprocal pair and leaves the clipboard alone" {
    var rig = try Rig.init();
    defer rig.deinit();
    const wall = try rig.place("wall", 300.0, 500.0);
    try testing.expect(try rig.ed.copySelected());
    try testing.expect(try rig.ed.paste());
    const a = try rig.place("portal", 400.0, 300.0);
    const b = rig.get(a).findLink("pair").?;
    try rig.select(&.{ a, b });

    const count = rig.ed.level.entities.items.len;
    const undo_before = rig.ed.history.undoCount();
    try testing.expect(try rig.ed.duplicateSelected());
    try testing.expectEqual(count + 2, rig.ed.level.entities.items.len);
    try testing.expectEqual(undo_before + 1, rig.ed.history.undoCount());
    try testing.expectEqual(@as(usize, 2), rig.ed.selection.count());
    const na = rig.ed.selection.slice()[0];
    const nb = rig.ed.selection.slice()[1];
    try testing.expect(na != a and na != b and nb != a and nb != b);
    try testing.expectEqual(@as(?EntityId, nb), rig.get(na).findLink("pair"));
    try testing.expectEqual(@as(?EntityId, na), rig.get(nb).findLink("pair"));
    try testing.expectEqual(@as(?EntityId, b), rig.get(a).findLink("pair"));
    try expectAt(at(432.0, 332.0), rig.get(na).pos);
    try expectAt(at(652.0, 332.0), rig.get(nb).pos);

    // The clipboard still holds the wall and its offset sequence.
    try testing.expectEqual(@as(u32, 1), rig.ed.paste_count);
    try testing.expect(try rig.ed.paste());
    try expectAt(rig.get(wall).pos.add(at(64.0, 64.0)), rig.ed.selectedEntity().?.pos);

    try testing.expect(try rig.ed.undo());
    try testing.expect(try rig.ed.undo());
    try testing.expect(rig.ed.level.findEntity(na) == null);
    try testing.expect(try rig.ed.redo());
    try testing.expectEqual(@as(?EntityId, nb), rig.get(na).findLink("pair"));
}

test "clipboard survives level changes, steps offsets and never binds to foreign IDs" {
    var rig = try Rig.init();
    defer rig.deinit();
    const portal = try rig.place("portal", 400.0, 300.0);
    const partner = rig.get(portal).findLink("pair").?;
    try rig.get(portal).setProp(testing.allocator, "note", .{ .string = "authored" });
    rig.get(portal).motion = .{ .orbit = .{ .radius = 40.0, .angular_vel = 1.0, .phase = 0.7 } };
    try rig.select(&.{partner});
    const copy_probe: HistoryProbe = .of(&rig.ed);
    try testing.expect(try rig.ed.copySelected());
    try copy_probe.expectUnchanged(&rig.ed);

    // The destination reuses the same numeric IDs for unrelated entities.
    try rig.ed.newLevel("other", "Other");
    const w1 = try rig.place("wall", 200.0, 200.0);
    const w2 = try rig.place("wall", 900.0, 600.0);
    try testing.expectEqual(portal, w1);
    try testing.expectEqual(partner, w2);

    var previous: [2]EntityId = .{ w1, w2 };
    for ([_]f32{ 32.0, 64.0 }) |step| {
        try testing.expect(try rig.ed.paste());
        const pair = rig.ed.selection.slice()[0..2].*;
        for (pair) |id| try testing.expect(id != previous[0] and id != previous[1] and id != w1 and id != w2);
        try testing.expectEqual(@as(?EntityId, pair[1]), rig.get(pair[0]).findLink("pair"));
        try testing.expectEqual(@as(?EntityId, pair[0]), rig.get(pair[1]).findLink("pair"));
        try expectAt(at(400.0 + step, 300.0 + step), rig.get(pair[0]).pos);
        try expectAt(at(620.0 + step, 300.0 + step), rig.get(pair[1]).pos);
        try testing.expectEqualStrings("authored", rig.get(pair[0]).findProp("note").?.string);
        try testing.expectEqual(@as(f32, 0.7), rig.get(pair[0]).motion.orbit.phase);
        previous = pair;
    }

    // The clipboard also survives loading a level from elsewhere.
    var other = try format.Level.init(testing.allocator, "canvas", "x", "X", .{});
    defer other.deinit(testing.allocator);
    try rig.ed.loadLevel(&other);
    try testing.expect(try rig.ed.paste());
    try testing.expectEqual(@as(usize, 2), rig.ed.level.entities.items.len);
}

test "cut takes only removable entities, undoes cleanly and restarts the offset sequence" {
    var rig = try Rig.init();
    defer rig.deinit();
    const target = try rig.place("target", 900.0, 300.0);
    const wall = try rig.place("wall", 400.0, 300.0);
    try rig.select(&.{wall});
    try testing.expect(try rig.ed.copySelected());
    try testing.expect(try rig.ed.paste());
    try testing.expect(try rig.ed.paste());
    try testing.expectEqual(@as(u32, 2), rig.ed.paste_count);

    try rig.select(&.{ target, wall });
    try testing.expect(try rig.ed.cutSelected());
    try testing.expectEqual(@as(u32, 0), rig.ed.paste_count);
    try testing.expect(rig.ed.level.findEntity(wall) == null);
    try testing.expect(rig.ed.level.findEntity(target) != null);
    try testing.expectEqual(@as(usize, 1), rig.ed.clipboard.entities.items.len);

    try testing.expect(try rig.ed.undo());
    try expectAt(at(400.0, 300.0), rig.get(wall).pos);
    try testing.expect(try rig.ed.paste());
    try expectAt(at(432.0, 332.0), rig.ed.selectedEntity().?.pos);
}

test "paste inserts what fits, clamps to bounds, and no eligible unit is a no-op" {
    var rig = try Rig.init();
    defer rig.deinit();
    try testing.expect(!try rig.ed.paste());

    const tee = try rig.place("tee", 72.0, 630.0);
    const portal = try rig.place("portal", 400.0, 300.0);
    const wall = try rig.place("wall", 1190.0, 710.0);
    try rig.select(&.{ tee, portal, wall });
    try testing.expect(try rig.ed.copySelected());
    // Five of six portal slots used leaves no room for a pair.
    _ = try rig.place("portal", 400.0, 400.0);
    _ = try rig.ed.level.addEntity(testing.allocator, "portal", at(100.0, 100.0), .{ .circle = .{ .radius = 26.0 } });

    const count = rig.ed.level.entities.items.len;
    try testing.expect(try rig.ed.paste());
    try testing.expectEqual(count + 1, rig.ed.level.entities.items.len);
    try testing.expectEqualStrings("wall", rig.ed.selectedEntity().?.kind);
    try expectAt(at(1200.0, 720.0), rig.ed.selectedEntity().?.pos);

    // Only the Tee copied: its kind is full, so selection, redo and offsets are untouched.
    try rig.select(&.{tee});
    try testing.expect(try rig.ed.copySelected());
    try testing.expect(try rig.ed.undo());
    try rig.select(&.{wall});
    const probe: HistoryProbe = .of(&rig.ed);
    try testing.expect(!try rig.ed.paste());
    try rig.expectSelected(&.{wall});
    try testing.expectEqual(@as(u32, 0), rig.ed.paste_count);
    try probe.expectUnchanged(&rig.ed);
    try testing.expect(rig.ed.canRedo());
}

const Command = enum { place_pair, delete, duplicate, copy, cut, paste, nudge, @"align" };

fn runCommand(ed: *Editor, command: Command) !bool {
    return switch (command) {
        .place_pair => (try ed.placeEntityAt("portal", at(300.0, 600.0), true)) != null,
        .delete => ed.deleteSelected(),
        .duplicate => ed.duplicateSelected(),
        .copy => ed.copySelected(),
        .cut => ed.cutSelected(),
        .paste => ed.paste(),
        .nudge => ed.nudgeSelected(at(10.0, 0.0)),
        .@"align" => ed.alignSelected(.left),
    };
}

test "every command is atomic under allocation failure and leaks nothing" {
    const alloc = testing.allocator;
    for (std.enums.values(Command)) |command| {
        var fail_at: usize = 0;
        while (true) : (fail_at += 1) {
            var failing = std.testing.FailingAllocator.init(alloc, .{});
            var ed = try Editor.init(failing.allocator(), &schema);
            defer ed.deinit();
            _ = try ed.placeEntityAt("target", at(700.0, 200.0), true);
            _ = try ed.placeEntityAt("wall", at(500.0, 300.0), true);
            _ = try ed.copySelected();
            const portal = (try ed.placeEntityAt("portal", at(300.0, 300.0), true)).?;
            _ = try ed.undo();
            _ = try ed.redo();
            for (ed.level.entities.items) |*e| try ed.selection.add(failing.allocator(), e.id);
            ed.selection.remove(portal);

            var before = try ed.level.clone(alloc);
            defer before.deinit(alloc);
            const probe: HistoryProbe = .of(&ed);
            const clip_len = ed.clipboard.entities.items.len;
            const selected = try alloc.dupe(EntityId, ed.selection.slice());
            defer alloc.free(selected);

            failing.fail_index = failing.alloc_index + fail_at;
            const result = runCommand(&ed, command);
            failing.fail_index = std.math.maxInt(usize);

            if (result) |changed| {
                try testing.expect(changed);
                try testing.expect(fail_at > 0);
                break;
            } else |err| {
                try testing.expectEqual(error.OutOfMemory, err);
                try testing.expect(ed.level.eql(&before));
                try testing.expectEqual(clip_len, ed.clipboard.entities.items.len);
                try testing.expectEqualSlices(EntityId, selected, ed.selection.slice());
                try probe.expectUnchanged(&ed);
            }
        }
    }
}

test "repeated copy, load and paste cycles release every clipboard generation" {
    var rig = try Rig.init();
    defer rig.deinit();
    for (0..6) |i| {
        _ = try rig.place("wall", 300.0 + 10.0 * @as(f32, @floatFromInt(i)), 300.0);
        try rig.ed.selectAll();
        try testing.expect(try rig.ed.copySelected());
        try rig.ed.newLevel("n", "N");
        try testing.expect(try rig.ed.paste());
        try testing.expect(try rig.ed.cutSelected());
        try testing.expect(try rig.ed.paste());
    }
}

// ----------------------------------------------------------------------------
// Keyboard tools
// ----------------------------------------------------------------------------

test "palette digits follow schema order, missing slots do nothing and paste keeps the tool" {
    var rig = try Rig.init();
    defer rig.deinit();
    for (schema.entity_kinds, 1..) |kdef, digit| {
        var in = rig.input(at(600.0, 600.0), .{});
        in.palette_digit = @intCast(digit);
        _ = try rig.ed.update(in);
        try testing.expectEqualStrings(kdef.kind, rig.ed.tool.place);
    }
    var missing = rig.input(at(600.0, 600.0), .{});
    missing.palette_digit = 9;
    _ = try rig.ed.update(missing);
    try testing.expectEqualStrings("target", rig.ed.tool.place);

    _ = try rig.place("wall", 400.0, 300.0);
    try testing.expect(try rig.ed.copySelected());
    var paste = rig.input(at(600.0, 600.0), .{ .ctrl = true });
    paste.key_paste = true;
    _ = try rig.ed.update(paste);
    try testing.expectEqual(@as(usize, 2), rig.ed.level.entities.items.len);
    try testing.expectEqualStrings("target", rig.ed.tool.place);

    var select = rig.input(at(600.0, 600.0), .{});
    select.key_select_tool = true;
    _ = try rig.ed.update(select);
    try testing.expect(rig.ed.tool == .select);
}
