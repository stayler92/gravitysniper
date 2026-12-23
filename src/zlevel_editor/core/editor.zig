//! Headless 2D level editor state machine (`Editor`).
//!
//! Manages active document, selection, Smart Select + direct geometry/motion
//! handles, palette placement with automatic paired links, camera pan/zoom,
//! grid snapping, motion preview time scrubbing, and coalesced Undo/Redo.
const std = @import("std");
const format = @import("../format/root.zig");
const camera_mod = @import("camera.zig");
const history_mod = @import("history.zig");
const input_mod = @import("input.zig");
const handles_mod = @import("handles.zig");

pub const Vec2 = format.Vec2;
pub const EntityId = format.EntityId;
pub const Entity = format.Entity;
pub const Level = format.Level;
pub const Schema = format.Schema;
pub const Camera = camera_mod.Camera;
pub const ViewportRect = camera_mod.ViewportRect;
pub const History = history_mod.History;
pub const CanvasInput = input_mod.CanvasInput;
pub const HandleKind = handles_mod.HandleKind;

pub const ToolMode = union(enum) {
    select: void,
    place: []const u8, // kind name owned by Schema
};

pub const ActiveDrag = union(enum) {
    none: void,
    pan: struct {
        last_screen: Vec2,
    },
    move_entity: struct {
        entity_id: EntityId,
        start_anchor: Vec2,
        grab_world: Vec2,
        has_moved: bool,
    },
    handle: struct {
        entity_id: EntityId,
        handle: HandleKind,
    },
};

pub const Editor = struct {
    allocator: std.mem.Allocator,
    schema: *const Schema,
    level: Level,
    history: History,
    camera: Camera,

    tool: ToolMode = .select,
    selected_id: ?EntityId = null,
    hovered_id: ?EntityId = null,
    hovered_handle: ?HandleKind = null,
    drag: ActiveDrag = .none,

    preview_time: f32 = 0.0,
    preview_playing: bool = false,
    cursor_world: Vec2 = .{},
    cursor_in_viewport: bool = false,

    revision: u64 = 1,

    pub fn init(allocator: std.mem.Allocator, schema: *const Schema) std.mem.Allocator.Error!Editor {
        var level = try Level.init(
            allocator,
            schema.game_id,
            "custom_01",
            "Untitled Level",
            schema.default_bounds,
        );
        errdefer level.deinit(allocator);
        try applySchemaDefaultMeta(allocator, &level, schema);

        var hist = History.init();
        hist.resetClean(allocator);

        return .{
            .allocator = allocator,
            .schema = schema,
            .level = level,
            .history = hist,
            .camera = Camera.initForBounds(schema.default_bounds),
            .revision = 1,
        };
    }

    pub fn deinit(self: *Editor) void {
        self.history.deinit(self.allocator);
        self.level.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn isDirty(self: *const Editor) bool {
        return self.history.isDirty();
    }

    pub fn markSaved(self: *Editor) void {
        self.history.markSaved();
    }

    pub fn canUndo(self: *const Editor) bool {
        return self.history.canUndo();
    }

    pub fn canRedo(self: *const Editor) bool {
        return self.history.canRedo();
    }

    pub fn selectedEntity(self: *const Editor) ?*const Entity {
        const id = self.selected_id orelse return null;
        return self.level.findEntity(id);
    }

    pub fn selectedEntityMut(self: *Editor) ?*Entity {
        const id = self.selected_id orelse return null;
        return self.level.findEntityMut(id);
    }

    pub fn newLevel(self: *Editor, id: []const u8, name: []const u8) std.mem.Allocator.Error!void {
        var next = try Level.init(self.allocator, self.schema.game_id, id, name, self.schema.default_bounds);
        errdefer next.deinit(self.allocator);
        try applySchemaDefaultMeta(self.allocator, &next, self.schema);
        self.replaceLevelClean(next);
    }

    /// Loads a parsed/converted `Level` into the editor, cloning it so caller retains ownership.
    pub fn loadLevel(self: *Editor, source: *const Level) std.mem.Allocator.Error!void {
        const copy = try source.clone(self.allocator);
        self.replaceLevelClean(copy);
    }

    fn replaceLevelClean(self: *Editor, owned_level: Level) void {
        self.level.deinit(self.allocator);
        self.level = owned_level;
        self.level.syncNextEntityId();
        self.history.resetClean(self.allocator);
        self.camera.fitToBounds(self.level.bounds);
        self.selected_id = null;
        self.hovered_id = null;
        self.hovered_handle = null;
        self.drag = .none;
        self.tool = .select;
        self.preview_time = 0.0;
        self.preview_playing = false;
        self.revision += 1;
    }

    // ------------------------------------------------------------------------
    // Tool & Time Controls
    // ------------------------------------------------------------------------

    pub fn setSelectTool(self: *Editor) void {
        self.tool = .select;
    }

    pub fn setPlaceTool(self: *Editor, kind: []const u8) void {
        if (self.schema.findKind(kind)) |kdef| {
            self.tool = .{ .place = kdef.kind };
            self.drag = .none;
        }
    }

    pub fn selectEntity(self: *Editor, id: ?EntityId) void {
        if (id) |eid| {
            if (self.level.findEntity(eid) != null) {
                self.selected_id = eid;
                self.tool = .select;
                return;
            }
        }
        self.selected_id = null;
    }

    pub fn setPreviewTime(self: *Editor, t: f32) void {
        self.preview_time = std.math.clamp(t, 0.0, 60.0);
    }

    pub fn togglePreviewPlaying(self: *Editor) void {
        self.preview_playing = !self.preview_playing;
    }

    pub fn resetPreviewTime(self: *Editor) void {
        self.preview_time = 0.0;
        self.preview_playing = false;
    }

    // ------------------------------------------------------------------------
    // Undo / Redo & Inspector Transactions
    // ------------------------------------------------------------------------

    pub fn beginEditTransaction(self: *Editor) std.mem.Allocator.Error!void {
        try self.history.beginTransaction(self.allocator, &self.level);
    }

    pub fn commitEditTransaction(self: *Editor) std.mem.Allocator.Error!bool {
        const committed = try self.history.commitTransaction(self.allocator, &self.level);
        if (committed) {
            self.revision += 1;
            self.reconcileSelection();
        }
        return committed;
    }

    pub fn undo(self: *Editor) std.mem.Allocator.Error!bool {
        self.drag = .none;
        const ok = try self.history.undo(self.allocator, &self.level);
        if (ok) {
            self.revision += 1;
            self.reconcileSelection();
        }
        return ok;
    }

    pub fn redo(self: *Editor) std.mem.Allocator.Error!bool {
        self.drag = .none;
        const ok = try self.history.redo(self.allocator, &self.level);
        if (ok) {
            self.revision += 1;
            self.reconcileSelection();
        }
        return ok;
    }

    /// Marks the document mutated during an open inspector/drag transaction so live
    /// previews update immediately before pointer-up commits the undo snapshot.
    pub fn bumpRevision(self: *Editor) void {
        self.revision += 1;
    }

    // ------------------------------------------------------------------------
    // Discrete Document Mutations
    // ------------------------------------------------------------------------

    pub fn placeEntityAt(self: *Editor, kind: []const u8, raw_world_pos: Vec2, bypass_snap: bool) std.mem.Allocator.Error!?EntityId {
        const kdef = self.schema.findKind(kind) orelse return null;

        // Enforce schema max_count before placing
        if (kdef.max_count) |max_c| {
            const needed: u32 = if (kdef.pair_link_role != null) 2 else 1;
            const current_count = self.countKind(kdef.kind);
            if (current_count + needed > max_c) return null;
        }

        try self.history.pushDiscreteBefore(self.allocator, &self.level);

        const pos_a = self.clampPosForKind(kdef, self.camera.snapWorld(raw_world_pos, bypass_snap));
        const ent_a = try self.spawnKindInstance(kdef, pos_a);
        const id_a = ent_a.id;

        if (kdef.pair_link_role) |role| {
            const raw_b = pos_a.add(kdef.pair_spawn_offset);
            const pos_b = self.clampPosForKind(kdef, self.camera.snapWorld(raw_b, bypass_snap));
            const ent_b = try self.spawnKindInstance(kdef, pos_b);
            const id_b = ent_b.id;

            try self.level.findEntityMut(id_a).?.setLink(self.allocator, role, id_b);
            try self.level.findEntityMut(id_b).?.setLink(self.allocator, role, id_a);
        }

        self.selected_id = id_a;
        self.revision += 1;
        return id_a;
    }

    pub fn deleteSelected(self: *Editor) std.mem.Allocator.Error!bool {
        const id = self.selected_id orelse return false;
        return try self.deleteEntity(id);
    }

    pub fn deleteEntity(self: *Editor, id: EntityId) std.mem.Allocator.Error!bool {
        const ent = self.level.findEntity(id) orelse return false;
        const kdef = self.schema.findKind(ent.kind);

        // Enforce schema min_count (e.g. don't delete the sole Tee if min_count == 1)
        if (kdef) |kd| {
            const to_remove: u32 = if (kd.pair_link_role != null) 2 else 1;
            const existing = self.countKind(kd.kind);
            if (existing < kd.min_count + to_remove) return false;
        }

        var partner_id: ?EntityId = null;
        if (kdef) |kd| {
            if (kd.pair_link_role) |role| {
                partner_id = ent.findLink(role);
            }
        }

        try self.history.pushDiscreteBefore(self.allocator, &self.level);

        _ = self.level.removeEntity(self.allocator, id);
        if (partner_id) |pid| {
            if (pid != id) {
                _ = self.level.removeEntity(self.allocator, pid);
            }
        }
        // Scrub any remaining references to deleted IDs
        for (self.level.entities.items) |*other| {
            var i: usize = 0;
            while (i < other.links.items.len) {
                const tid = other.links.items[i].target_id;
                if (tid == id or (partner_id != null and tid == partner_id.?)) {
                    other.links.items[i].deinit(self.allocator);
                    _ = other.links.orderedRemove(i);
                } else {
                    i += 1;
                }
            }
        }

        self.selected_id = null;
        self.drag = .none;
        self.revision += 1;
        return true;
    }

    pub fn duplicateSelected(self: *Editor) std.mem.Allocator.Error!?EntityId {
        const sel_id = self.selected_id orelse return null;
        const src = self.level.findEntity(sel_id) orelse return null;
        const kdef = self.schema.findKind(src.kind);

        if (kdef) |kd| {
            const needed: u32 = if (kd.pair_link_role != null) 2 else 1;
            if (kd.max_count) |max_c| {
                if (self.countKind(kd.kind) + needed > max_c) return null;
            }
        }

        const offset: Vec2 = .{ .x = 32.0, .y = 32.0 };
        var cloned = try src.clone(self.allocator);
        errdefer cloned.deinit(self.allocator);

        var partner_clone: ?Entity = null;
        errdefer if (partner_clone) |*pc| pc.deinit(self.allocator);

        if (kdef) |kd| {
            if (kd.pair_link_role) |role| {
                if (src.findLink(role)) |pid| {
                    if (self.level.findEntity(pid)) |partner| {
                        partner_clone = try partner.clone(self.allocator);
                    }
                }
            }
        }

        try self.history.pushDiscreteBefore(self.allocator, &self.level);

        const new_id = self.level.allocateId();
        cloned.id = new_id;
        cloned.pos = if (kdef) |kd| self.clampPosForKind(kd, cloned.pos.add(offset)) else cloned.pos.add(offset);
        // Clear old links before re-linking
        for (cloned.links.items) |l| l.deinit(self.allocator);
        cloned.links.clearRetainingCapacity();

        try self.level.entities.append(self.allocator, cloned);

        if (partner_clone) |*pc| {
            const new_pid = self.level.allocateId();
            pc.id = new_pid;
            pc.pos = if (kdef) |kd| self.clampPosForKind(kd, pc.pos.add(offset)) else pc.pos.add(offset);
            for (pc.links.items) |l| l.deinit(self.allocator);
            pc.links.clearRetainingCapacity();
            try self.level.entities.append(self.allocator, pc.*);
            partner_clone = null;

            const role = kdef.?.pair_link_role.?;
            try self.level.findEntityMut(new_id).?.setLink(self.allocator, role, new_pid);
            try self.level.findEntityMut(new_pid).?.setLink(self.allocator, role, new_id);
        }

        self.selected_id = new_id;
        self.revision += 1;
        return new_id;
    }

    // ------------------------------------------------------------------------
    // Main Per-Frame Update
    // ------------------------------------------------------------------------

    pub fn update(self: *Editor, input: CanvasInput) std.mem.Allocator.Error!void {
        // Advance preview time without mutating document or dirty state
        if (self.preview_playing and input.dt > 0.0) {
            self.preview_time += input.dt;
            if (self.preview_time > 60.0) self.preview_time -= 60.0;
        }

        // Global shortcuts
        if (input.key_undo) _ = try self.undo();
        if (input.key_redo) _ = try self.redo();
        if (input.key_delete) _ = try self.deleteSelected();
        if (input.key_duplicate) _ = try self.duplicateSelected();
        if (input.key_reset_view) self.camera.fitToBounds(self.level.bounds);
        if (input.key_toggle_grid) self.camera.grid_visible = !self.camera.grid_visible;
        if (input.key_toggle_snap) self.camera.grid_snap = !self.camera.grid_snap;

        if (input.key_escape) {
            if (self.drag != .none) {
                if (self.history.rollbackTransaction(self.allocator, &self.level)) {
                    self.revision += 1;
                    self.reconcileSelection();
                }
                self.drag = .none;
            } else if (self.tool == .place) {
                self.tool = .select;
            } else {
                self.selected_id = null;
            }
        }

        self.cursor_in_viewport = input.pointer_in_viewport;
        self.cursor_world = self.camera.screenToWorld(input.pointer_screen, input.viewport, self.level.bounds);

        // Zoom on wheel inside viewport
        if (input.pointer_in_viewport and @abs(input.wheel_y) > 1e-4) {
            const factor = std.math.pow(f32, 1.12, input.wheel_y);
            self.camera.zoomAt(input.pointer_screen, factor, input.viewport, self.level.bounds);
            self.cursor_world = self.camera.screenToWorld(input.pointer_screen, input.viewport, self.level.bounds);
        }

        // Right-click cancels placement mode
        if (input.pointer_in_viewport and input.right_pressed and self.tool == .place) {
            self.tool = .select;
            return;
        }

        // Active drag continuation / completion
        switch (self.drag) {
            .pan => |*p| {
                const still_panning = input.middle_down or input.right_down or (input.space_down and input.left_down);
                if (!still_panning) {
                    self.drag = .none;
                } else {
                    const delta = input.pointer_screen.sub(p.last_screen);
                    self.camera.panScreenDelta(delta, input.viewport, self.level.bounds);
                    p.last_screen = input.pointer_screen;
                }
                return;
            },
            .move_entity => |*m| {
                if (!input.left_down or input.left_released) {
                    _ = try self.commitEditTransaction();
                    self.drag = .none;
                    return;
                }
                if (self.level.findEntityMut(m.entity_id)) |ent| {
                    const delta = self.cursor_world.sub(m.grab_world);
                    if (delta.lenSq() > 1e-4) m.has_moved = true;
                    const raw_anchor = m.start_anchor.add(delta);
                    const snapped_anchor = self.camera.snapWorld(raw_anchor, input.alt_down);
                    const final_anchor = if (self.schema.findKind(ent.kind)) |kdef|
                        self.clampPosForKind(kdef, snapped_anchor)
                    else
                        snapped_anchor;
                    if (!ent.pos.approxEql(final_anchor, 1e-5)) {
                        ent.pos = final_anchor;
                        self.revision += 1;
                    }
                }
                return;
            },
            .handle => |h| {
                if (!input.left_down or input.left_released) {
                    _ = try self.commitEditTransaction();
                    self.drag = .none;
                    return;
                }
                if (self.level.findEntityMut(h.entity_id)) |ent| {
                    const kdef = self.schema.findKind(ent.kind);
                    handles_mod.applyHandleDrag(
                        ent,
                        h.handle,
                        self.cursor_world,
                        self.preview_time,
                        kdef,
                        self.camera,
                        input.alt_down,
                    );
                    self.revision += 1;
                }
                return;
            },
            .none => {},
        }

        if (!input.pointer_in_viewport) {
            self.hovered_id = null;
            self.hovered_handle = null;
            return;
        }

        // Start pan (middle button, right button in select mode, or space + left button)
        if (input.middle_pressed or (input.right_pressed and self.tool == .select) or (input.space_down and input.left_pressed)) {
            self.drag = .{ .pan = .{ .last_screen = input.pointer_screen } };
            return;
        }

        // Palette placement mode
        switch (self.tool) {
            .place => |kind| {
                self.hovered_id = null;
                self.hovered_handle = null;
                if (input.left_pressed) {
                    _ = try self.placeEntityAt(kind, self.cursor_world, input.alt_down);
                }
                return;
            },
            .select => {},
        }

        // Smart Select hover & press handling
        self.hovered_handle = null;
        if (self.selectedEntity()) |sel| {
            self.hovered_handle = handles_mod.hitTestHandle(
                sel,
                self.preview_time,
                input.pointer_screen,
                self.camera,
                input.viewport,
                self.level.bounds,
            );
        }

        const scale = self.camera.effectiveScale(input.viewport, self.level.bounds);
        self.hovered_id = self.hitTestTopEntity(self.cursor_world, scale);

        if (input.left_pressed) {
            // 1. Selected entity handle takes highest priority
            if (self.hovered_handle) |hkind| {
                if (self.selected_id) |sid| {
                    try self.beginEditTransaction();
                    self.drag = .{ .handle = .{ .entity_id = sid, .handle = hkind } };
                    return;
                }
            }
            // 2. Entity body selection + drag start
            if (self.hovered_id) |hit_id| {
                self.selected_id = hit_id;
                if (self.level.findEntity(hit_id)) |ent| {
                    try self.beginEditTransaction();
                    self.drag = .{ .move_entity = .{
                        .entity_id = hit_id,
                        .start_anchor = ent.pos,
                        .grab_world = self.cursor_world,
                        .has_moved = false,
                    } };
                }
            } else {
                self.selected_id = null;
            }
        }
    }

    // ------------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------------

    fn hitTestTopEntity(self: *const Editor, world_pos: Vec2, scale: f32) ?EntityId {
        var i: usize = self.level.entities.items.len;
        while (i > 0) {
            i -= 1;
            const ent = &self.level.entities.items[i];
            if (handles_mod.hitTestEntityBody(ent, self.preview_time, world_pos, scale)) {
                return ent.id;
            }
        }
        return null;
    }

    fn spawnKindInstance(self: *Editor, kdef: *const format.EntityKindDef, pos: Vec2) std.mem.Allocator.Error!*Entity {
        const ent = try self.level.addEntity(self.allocator, kdef.kind, pos, kdef.default_shape);
        for (kdef.props) |pdef| {
            try ent.setProp(self.allocator, pdef.name, pdef.default_value);
        }
        return ent;
    }

    fn clampPosForKind(self: *const Editor, kdef: *const format.EntityKindDef, pos: Vec2) Vec2 {
        var out = kdef.axis_lock.clampPos(pos);
        out.x = std.math.clamp(out.x, 0.0, self.level.bounds.width);
        out.y = std.math.clamp(out.y, 0.0, self.level.bounds.height);
        // Re-apply axis lock in case bounds clamping moved locked axis
        return kdef.axis_lock.clampPos(out);
    }

    fn countKind(self: *const Editor, kind: []const u8) u32 {
        var count: u32 = 0;
        for (self.level.entities.items) |*e| {
            if (std.mem.eql(u8, e.kind, kind)) count += 1;
        }
        return count;
    }

    fn reconcileSelection(self: *Editor) void {
        if (self.selected_id) |sid| {
            if (self.level.findEntity(sid) == null) {
                self.selected_id = null;
            }
        }
    }
};

fn applySchemaDefaultMeta(allocator: std.mem.Allocator, level: *Level, schema: *const Schema) std.mem.Allocator.Error!void {
    for (schema.meta_fields) |mf| {
        try level.setMeta(allocator, mf.name, mf.default_value);
    }
}

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

const editor_test_schema: Schema = .{
    .game_id = "test_gs",
    .display_name = "Test GS",
    .default_bounds = .{ .width = 1200.0, .height = 720.0 },
    .meta_fields = &.{
        .{ .name = "par", .label = "Par", .prop_type = .int, .default_value = .{ .int = 3 }, .min_value = 1, .max_value = 9 },
    },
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
            .kind = "well",
            .label = "Well",
            .default_shape = .{ .circle = .{ .radius = 24.0 } },
            .allowed_shapes = &.{.circle},
            .min_radius = 12.0,
            .max_radius = 80.0,
            .props = &.{
                .{ .name = "mass", .label = "Mass", .prop_type = .float, .default_value = .{ .float = 2400.0 }, .min_value = 200.0, .max_value = 6000.0 },
            },
        },
        .{
            .kind = "reflector",
            .label = "Reflector",
            .default_shape = .{ .segment = .{ .half_length = 100.0, .thickness = 6.0 } },
            .allowed_shapes = &.{.segment},
            .min_half_length = 25.0,
            .max_half_length = 250.0,
            .supports_rotation = true,
        },
        .{
            .kind = "wormhole",
            .label = "Wormhole",
            .default_shape = .{ .circle = .{ .radius = 22.0 } },
            .allowed_shapes = &.{.circle},
            .pair_link_role = "pair",
            .pair_spawn_offset = .{ .x = 140.0, .y = 0.0 },
            .link_rules = &.{
                .{ .role = "pair", .target_kind = "wormhole", .bidirectional = true, .required = true },
            },
        },
    },
};

const test_vp: ViewportRect = .{ .x = 0.0, .y = 0.0, .w = 1200.0, .h = 720.0 };

test "Editor Smart Select: circle radius handle, segment endpoint handle, and axis lock" {
    const alloc = testing.allocator;
    var ed = try Editor.init(alloc, &editor_test_schema);
    defer ed.deinit();
    ed.camera.grid_snap = false;

    const tee_id = (try ed.placeEntityAt("tee", .{ .x = 300.0, .y = 360.0 }, true)).?;
    try testing.expectEqual(@as(f32, 72.0), ed.level.findEntity(tee_id).?.pos.x);

    // Drag tee horizontally & vertically: x stays locked at 72, y moves
    try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 72, .y = 360 }, .pointer_in_viewport = true, .left_down = true, .left_pressed = true });
    try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 400, .y = 500 }, .pointer_in_viewport = true, .left_down = true });
    try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 400, .y = 500 }, .pointer_in_viewport = true, .left_released = true });
    try testing.expectEqual(@as(f32, 72.0), ed.level.findEntity(tee_id).?.pos.x);
    try testing.expectApproxEqAbs(@as(f32, 500.0), ed.level.findEntity(tee_id).?.pos.y, 1e-3);

    // Circle radius handle resize + minimum radius clamp
    const well_id = (try ed.placeEntityAt("well", .{ .x = 500.0, .y = 300.0 }, true)).?;
    ed.selectEntity(well_id);
    // Rim handle is at (524, 300)
    try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 524, .y = 300 }, .pointer_in_viewport = true, .left_down = true, .left_pressed = true });
    try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 560, .y = 300 }, .pointer_in_viewport = true, .left_down = true });
    try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 502, .y = 300 }, .pointer_in_viewport = true, .left_down = true }); // below min_radius 12
    try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 502, .y = 300 }, .pointer_in_viewport = true, .left_released = true });
    try testing.expectApproxEqAbs(@as(f32, 12.0), ed.level.findEntity(well_id).?.shape.circle.radius, 1e-3);

    // Segment endpoint handle rotates and resizes reflector
    const ref_id = (try ed.placeEntityAt("reflector", .{ .x = 600.0, .y = 400.0 }, true)).?;
    ed.selectEntity(ref_id);
    // End handle is at (700, 400)
    try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 700, .y = 400 }, .pointer_in_viewport = true, .left_down = true, .left_pressed = true });
    try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 600, .y = 550 }, .pointer_in_viewport = true, .left_down = true });
    try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 600, .y = 550 }, .pointer_in_viewport = true, .left_released = true });
    const refl = ed.level.findEntity(ref_id).?;
    try testing.expectApproxEqAbs(@as(f32, 150.0), refl.shape.segment.half_length, 1e-3);
    try testing.expectApproxEqAbs(@as(f32, std.math.pi * 0.5), refl.rot, 1e-3);
}

test "Editor palette placement creates paired wormholes and right-click cancels to select" {
    const alloc = testing.allocator;
    var ed = try Editor.init(alloc, &editor_test_schema);
    defer ed.deinit();
    ed.camera.grid_snap = false;

    ed.setPlaceTool("wormhole");
    try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 400, .y = 300 }, .pointer_in_viewport = true, .left_down = true, .left_pressed = true });
    try testing.expectEqual(@as(usize, 2), ed.level.entities.items.len);
    const a = &ed.level.entities.items[0];
    const b = &ed.level.entities.items[1];
    try testing.expectEqual(b.id, a.findLink("pair").?);
    try testing.expectEqual(a.id, b.findLink("pair").?);

    // Right click cancels back to select tool
    try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 400, .y = 300 }, .pointer_in_viewport = true, .right_pressed = true });
    try testing.expect(ed.tool == .select);

    // Deleting one paired wormhole removes both cleanly
    ed.selectEntity(a.id);
    try testing.expect(try ed.deleteSelected());
    try testing.expectEqual(@as(usize, 0), ed.level.entities.items.len);
}

test "Editor time scrubbing does not dirty document and dragging at t > 0 shifts anchor" {
    const alloc = testing.allocator;
    var ed = try Editor.init(alloc, &editor_test_schema);
    defer ed.deinit();
    ed.camera.grid_snap = false;

    const wid = (try ed.placeEntityAt("well", .{ .x = 500.0, .y = 300.0 }, true)).?;
    ed.level.findEntityMut(wid).?.motion = .{ .patrol = .{ .dx = 0.0, .dy = 100.0, .freq_hz = 0.25, .phase = 0.0 } };
    ed.markSaved();
    try testing.expect(!ed.isDirty());

    // Scrub to t = 1.0 -> sin(pi/2) = 1.0 -> evalPos = (500, 400)
    ed.setPreviewTime(1.0);
    try testing.expect(!ed.isDirty());
    try testing.expect(ed.level.findEntity(wid).?.evalPos(1.0).approxEql(.{ .x = 500, .y = 400 }, 1e-4));

    // Drag from (500, 400) by (+50, -30) -> anchor shifts from (500, 300) to (550, 270)
    try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 500, .y = 400 }, .pointer_in_viewport = true, .left_down = true, .left_pressed = true });
    try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 550, .y = 370 }, .pointer_in_viewport = true, .left_down = true });
    try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 550, .y = 370 }, .pointer_in_viewport = true, .left_released = true });

    try testing.expect(ed.isDirty());
    const ent = ed.level.findEntity(wid).?;
    try testing.expect(ent.pos.approxEql(.{ .x = 550, .y = 270 }, 1e-3));
    try testing.expect(ent.evalPos(1.0).approxEql(.{ .x = 550, .y = 370 }, 1e-3));
}

test "Editor Escape during active drag rolls back level and preserves clean/history state" {
    const alloc = testing.allocator;
    var ed = try Editor.init(alloc, &editor_test_schema);
    defer ed.deinit();
    ed.camera.grid_snap = false;

    const wid = (try ed.placeEntityAt("well", .{ .x = 500.0, .y = 300.0 }, true)).?;
    ed.markSaved();
    const undo_before = ed.history.undoCount();
    const rev_before = ed.revision;

    // Begin dragging the well and move it across the canvas
    try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 500, .y = 300 }, .pointer_in_viewport = true, .left_down = true, .left_pressed = true });
    try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 680, .y = 420 }, .pointer_in_viewport = true, .left_down = true });
    try testing.expect(ed.level.findEntity(wid).?.pos.approxEql(.{ .x = 680, .y = 420 }, 1e-3));

    // Press Escape mid-drag -> position rolls back to (500, 300), clean state & undo count intact
    try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 680, .y = 420 }, .pointer_in_viewport = true, .left_down = true, .key_escape = true });
    try testing.expect(ed.drag == .none);
    try testing.expect(ed.level.findEntity(wid).?.pos.approxEql(.{ .x = 500, .y = 300 }, 1e-3));
    try testing.expect(!ed.isDirty());
    try testing.expectEqual(undo_before, ed.history.undoCount());
    try testing.expect(ed.revision > rev_before);
}
