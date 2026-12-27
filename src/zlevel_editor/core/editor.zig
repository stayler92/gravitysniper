//! Headless 2D level editor state machine (`Editor`).
//!
//! Manages the active document, ordered multi-selection, marquee and group moves,
//! direct geometry/motion handles, drag-to-draw placement with automatic paired links,
//! structural batch commands with a session clipboard, camera pan/zoom, grid snapping,
//! motion preview time scrubbing, and coalesced Undo/Redo.
const std = @import("std");
const format = @import("../format/root.zig");
const camera_mod = @import("camera.zig");
const history_mod = @import("history.zig");
const input_mod = @import("input.zig");
const handles_mod = @import("handles.zig");
const geometry = @import("geometry.zig");
const selection_mod = @import("selection.zig");
const batch = @import("batch.zig");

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
pub const Selection = selection_mod.Selection;
pub const Modifiers = geometry.Modifiers;
pub const SharedCapacity = batch.SharedCapacity;

/// Pointer travel in screen pixels that turns a click into a drag, at any zoom.
pub const DRAG_THRESHOLD_PX: f32 = 4.0;
/// Displacement of a duplicate, and of each successive paste, from its source.
pub const COPY_OFFSET: Vec2 = .{ .x = 32.0, .y = 32.0 };

pub const ToolMode = union(enum) {
    select: void,
    place: []const u8, // kind name owned by Schema
};

pub const UpdateResult = struct {
    /// True when `input.key_escape` was pressed while no drag, placement tool,
    /// or entity selection remained to cancel (so a host may open a menu).
    escape_unhandled: bool = false,
};

/// Edge or midline of the original group bounds each member aligns to.
pub const Alignment = enum {
    left,
    center_x,
    right,
    top,
    center_y,
    bottom,

    fn isHorizontal(self: Alignment) bool {
        return switch (self) {
            .left, .center_x, .right => true,
            .top, .center_y, .bottom => false,
        };
    }

    /// Displacement along the aligned axis moving `box` onto the matching edge of `group`.
    fn displacement(self: Alignment, box: geometry.Aabb, group: geometry.Aabb) f32 {
        return switch (self) {
            .left => group.min.x - box.min.x,
            .center_x => group.center().x - box.center().x,
            .right => group.max.x - box.max.x,
            .top => group.min.y - box.min.y,
            .center_y => group.center().y - box.center().y,
            .bottom => group.max.y - box.max.y,
        };
    }
};

/// Press-time pointer state shared by every threshold-gated gesture.
pub const Press = struct {
    screen: Vec2,
    world: Vec2,
    /// Latches once the pointer travels past `DRAG_THRESHOLD_PX`.
    crossed: bool = false,

    fn track(self: *Press, pointer_screen: Vec2) bool {
        if (self.screen.distSq(pointer_screen) >= DRAG_THRESHOLD_PX * DRAG_THRESHOLD_PX) self.crossed = true;
        return self.crossed;
    }
};

/// Effect of releasing over a body without dragging it.
const BodyClick = enum {
    keep,
    /// Select only the pressed member.
    collapse,
    /// Remove the pressed member from the selection.
    deselect,
};

pub const ActiveDrag = union(enum) {
    none: void,
    pan: struct {
        last_screen: Vec2,
    },
    /// Placement waiting for release: a click stamps, a drag draws `geometry`.
    draw: struct {
        kind: *const format.EntityKindDef,
        template: format.Shape,
        press: Press,
        /// Latest valid drawn geometry; `null` until the threshold is crossed.
        geometry: ?geometry.Geometry = null,
    },
    marquee: struct {
        press: Press,
        current_world: Vec2,
    },
    move_group: struct {
        press: Press,
        grabbed_id: EntityId,
        click: BodyClick,
    },
    handle: struct {
        press: Press,
        entity_id: EntityId,
        handle: HandleKind,
        /// Handle position at press; the pointer's grab offset never shifts the value.
        start: Vec2,
    },
};

/// Geometry of the entity the Place tool would create right now.
pub const PlacementPreview = struct {
    kind: *const format.EntityKindDef,
    geometry: geometry.Geometry,
    /// Automatically linked partner center for pair kinds.
    partner: ?Vec2 = null,
};

pub const Editor = struct {
    allocator: std.mem.Allocator,
    schema: *const Schema,
    level: Level,
    history: History,
    camera: Camera,

    tool: ToolMode = .select,
    selection: Selection,
    hovered_id: ?EntityId = null,
    hovered_handle: ?HandleKind = null,
    drag: ActiveDrag = .none,

    preview_time: f32 = 0.0,
    preview_playing: bool = false,
    cursor_world: Vec2 = .{},
    cursor_in_viewport: bool = false,
    cursor_bypass_snap: bool = false,
    /// Screen pixels per world unit as of the last update, for screen-sized gizmo spacing.
    view_scale: f32 = 1.0,

    /// Host-supplied limits spanning several kinds, applied when inserting copies.
    shared_capacities: []const SharedCapacity = &.{},

    /// Session clipboard. Survives level replacement and is never part of history.
    clipboard: batch.Snapshot = .{},
    /// Successful pastes of the current clipboard content.
    paste_count: u32 = 0,

    /// Selection captured at press, for additive marquees and cancellation.
    gesture_base: std.ArrayList(EntityId) = .empty,

    /// Document revision. Selection and gesture visuals have their own counters so they
    /// never invalidate document-derived state.
    revision: u64 = 1,
    gesture_revision: u64 = 1,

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
            .selection = try .init(allocator),
            .level = level,
            .history = hist,
            .camera = Camera.initForBounds(schema.default_bounds),
            .revision = 1,
        };
    }

    pub fn deinit(self: *Editor) void {
        self.clipboard.deinit(self.allocator);
        self.gesture_base.deinit(self.allocator);
        self.selection.deinit(self.allocator);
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

    /// The selected entity when exactly one is selected. Handles and single-entity edits
    /// act only on this.
    pub fn selectedEntity(self: *const Editor) ?*const Entity {
        return self.level.findEntity(self.selection.single() orelse return null);
    }

    pub fn selectedEntityMut(self: *Editor) ?*Entity {
        return self.level.findEntityMut(self.selection.single() orelse return null);
    }

    /// True while a pointer gesture owns input, including between press and threshold.
    pub fn isCapturing(self: *const Editor) bool {
        return self.drag != .none;
    }

    /// True while a gesture depends on evaluated positions, so preview time must hold still.
    fn isManipulating(self: *const Editor) bool {
        return self.drag != .none and self.drag != .pan;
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
        self.selection.clear();
        self.hovered_id = null;
        self.hovered_handle = null;
        self.drag = .none;
        self.gesture_revision += 1;
        self.tool = .select;
        self.preview_time = 0.0;
        self.preview_playing = false;
        self.revision += 1;
    }

    // ------------------------------------------------------------------------
    // Tool & Time Controls
    // ------------------------------------------------------------------------

    pub fn setSelectTool(self: *Editor) void {
        self.abortGesture();
        self.tool = .select;
    }

    pub fn setPlaceTool(self: *Editor, kind: []const u8) void {
        if (self.schema.findKind(kind)) |kdef| {
            self.abortGesture();
            self.tool = .{ .place = kdef.kind };
        }
    }

    /// Chooses the Place tool for a one-based palette position. Missing slots do nothing.
    pub fn setPlaceToolByDigit(self: *Editor, digit: u8) void {
        if (digit == 0 or digit > self.schema.entity_kinds.len) return;
        self.setPlaceTool(self.schema.entity_kinds[digit - 1].kind);
    }

    /// Selects only `id`, or clears the selection when it is `null` or missing.
    pub fn selectEntity(self: *Editor, id: ?EntityId) void {
        self.abortGesture();
        if (id) |eid| {
            if (self.level.findEntity(eid) != null) {
                self.selection.setSingle(eid);
                self.tool = .select;
                return;
            }
        }
        self.selection.clear();
    }

    pub fn selectAll(self: *Editor) std.mem.Allocator.Error!void {
        if (self.isCapturing()) return;
        var all: std.ArrayList(EntityId) = .empty;
        defer all.deinit(self.allocator);
        try all.ensureTotalCapacityPrecise(self.allocator, self.level.entities.items.len);
        for (self.level.entities.items) |*e| all.appendAssumeCapacity(e.id);
        try self.selection.ensureCapacity(self.allocator, all.items.len);
        self.selection.assignAssumeCapacity(all.items);
        self.tool = .select;
    }

    /// Cancels the highest-priority active canvas operation in order:
    /// active gesture (restoring its document and selection) -> placement tool (returning
    /// to Select) -> entity selection. Returns `true` if something was canceled, or
    /// `false` if the editor was already idle.
    pub fn cancel(self: *Editor) bool {
        if (self.isCapturing()) {
            self.abortGesture();
            return true;
        }
        if (self.tool == .place) {
            self.tool = .select;
            return true;
        }
        if (!self.selection.isEmpty()) {
            self.selection.clear();
            return true;
        }
        return false;
    }

    /// Discards the active gesture, rolling back any live document edit it made.
    fn abortGesture(self: *Editor) void {
        switch (self.drag) {
            .none => return,
            .pan, .draw => {},
            .marquee => self.selection.assignAssumeCapacity(self.gesture_base.items),
            .move_group, .handle => {
                if (self.history.rollbackTransaction(self.allocator, &self.level)) self.revision += 1;
                if (self.drag == .move_group) self.selection.assignAssumeCapacity(self.gesture_base.items);
            },
        }
        self.endGesture();
    }

    fn endGesture(self: *Editor) void {
        self.drag = .none;
        self.gesture_revision += 1;
    }

    pub fn setPreviewTime(self: *Editor, t: f32) void {
        if (self.isManipulating()) return;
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
            self.selection.reconcile(&self.level);
        }
        return committed;
    }

    /// Gate for discrete commands: refuses to compete with a pointer gesture and settles
    /// any open inspector transaction so the command gets its own undo step.
    fn beginCommand(self: *Editor) std.mem.Allocator.Error!bool {
        if (self.isCapturing()) return false;
        _ = try self.commitEditTransaction();
        return true;
    }

    pub fn undo(self: *Editor) std.mem.Allocator.Error!bool {
        if (!try self.beginCommand()) return false;
        const ok = try self.history.undo(self.allocator, &self.level);
        if (ok) {
            self.revision += 1;
            self.selection.reconcile(&self.level);
        }
        return ok;
    }

    pub fn redo(self: *Editor) std.mem.Allocator.Error!bool {
        if (!try self.beginCommand()) return false;
        const ok = try self.history.redo(self.allocator, &self.level);
        if (ok) {
            self.revision += 1;
            self.selection.reconcile(&self.level);
        }
        return ok;
    }

    /// Marks the document mutated during an open inspector/drag transaction so live
    /// previews update immediately before pointer-up commits the undo snapshot.
    pub fn bumpRevision(self: *Editor) void {
        self.revision += 1;
    }

    // ------------------------------------------------------------------------
    // Schema-Validated Property & Transform Mutations (for Inspector / Tools)
    // ------------------------------------------------------------------------

    pub fn setMetaProp(self: *Editor, name: []const u8, value: format.PropValue) std.mem.Allocator.Error!bool {
        const clamped = if (self.schema.findMetaField(name)) |mf| mf.clampValue(value) else value;
        if (self.level.findMeta(name)) |existing| {
            if (existing.eql(clamped)) return false;
        }
        try self.history.pushDiscreteBefore(self.allocator, &self.level);
        try self.level.setMeta(self.allocator, name, clamped);
        self.revision += 1;
        return true;
    }

    pub fn setSelectedPos(self: *Editor, raw_pos: Vec2) std.mem.Allocator.Error!bool {
        if (!std.math.isFinite(raw_pos.x) or !std.math.isFinite(raw_pos.y)) return false;
        const ent = self.selectedEntity() orelse return false;
        const clamped = geometry.clampAnchor(self.schema.findKind(ent.kind), self.level.bounds, raw_pos);
        if (ent.pos.approxEql(clamped, 1e-5)) return false;
        try self.history.pushDiscreteBefore(self.allocator, &self.level);
        self.selectedEntityMut().?.pos = clamped;
        self.revision += 1;
        return true;
    }

    pub fn setSelectedRot(self: *Editor, rot: f32) std.mem.Allocator.Error!bool {
        if (!std.math.isFinite(rot)) return false;
        const ent = self.selectedEntity() orelse return false;
        if (self.schema.findKind(ent.kind)) |kdef| {
            if (!kdef.supports_rotation) return false;
        }
        if (@abs(ent.rot - rot) <= 1e-5) return false;
        try self.history.pushDiscreteBefore(self.allocator, &self.level);
        self.selectedEntityMut().?.rot = rot;
        self.revision += 1;
        return true;
    }

    pub fn setSelectedShapeKind(self: *Editor, sk: format.ShapeKind) std.mem.Allocator.Error!bool {
        const ent = self.selectedEntity() orelse return false;
        if (std.meta.activeTag(ent.shape) == sk) return false;
        const kdef = self.schema.findKind(ent.kind);
        if (kdef) |kd| {
            if (!kd.allowsShape(sk)) return false;
        }
        var next_shape: format.Shape = if (kdef != null and std.meta.activeTag(kdef.?.default_shape) == sk)
            kdef.?.default_shape
        else switch (sk) {
            .point => .point,
            .circle => .{ .circle = .{ .radius = 85.0 } },
            .rect => .{ .rect = .{ .half_w = 70.0, .half_h = 55.0 } },
            .segment => .{ .segment = .{ .half_length = 100.0, .thickness = 6.0 } },
        };
        if (kdef) |kd| {
            next_shape = kd.clampShape(next_shape);
        }
        try self.history.pushDiscreteBefore(self.allocator, &self.level);
        self.selectedEntityMut().?.shape = next_shape;
        self.revision += 1;
        return true;
    }

    pub fn setSelectedShape(self: *Editor, raw_shape: format.Shape) std.mem.Allocator.Error!bool {
        if (!raw_shape.isValid()) return false;
        const ent = self.selectedEntity() orelse return false;
        const kdef = self.schema.findKind(ent.kind);
        if (kdef) |kd| {
            if (!kd.allowsShape(std.meta.activeTag(raw_shape))) return false;
        }
        const clamped = if (kdef) |kd| kd.clampShape(raw_shape) else raw_shape;
        if (ent.shape.approxEql(clamped, 1e-5)) return false;
        try self.history.pushDiscreteBefore(self.allocator, &self.level);
        self.selectedEntityMut().?.shape = clamped;
        self.revision += 1;
        return true;
    }

    pub fn setSelectedProp(self: *Editor, name: []const u8, value: format.PropValue) std.mem.Allocator.Error!bool {
        const ent = self.selectedEntity() orelse return false;
        var clamped = value;
        if (self.schema.findKind(ent.kind)) |kdef| {
            if (kdef.findProp(name)) |pdef| {
                clamped = pdef.clampValue(value);
            }
        }
        if (ent.findProp(name)) |existing| {
            if (existing.eql(clamped)) return false;
        }
        try self.history.pushDiscreteBefore(self.allocator, &self.level);
        try self.selectedEntityMut().?.setProp(self.allocator, name, clamped);
        self.revision += 1;
        return true;
    }

    pub fn setSelectedMotion(self: *Editor, raw_motion: format.MotionSpec) std.mem.Allocator.Error!bool {
        const ent = self.selectedEntity() orelse return false;
        if (self.schema.findKind(ent.kind)) |kdef| {
            if (!kdef.supports_motion and raw_motion != .static) return false;
        }
        const motion: format.MotionSpec = switch (raw_motion) {
            .static => .static,
            .patrol => |p| .{ .patrol = .{
                .dx = if (std.math.isFinite(p.dx)) p.dx else 0.0,
                .dy = if (std.math.isFinite(p.dy)) p.dy else 0.0,
                .freq_hz = if (std.math.isFinite(p.freq_hz)) @max(@as(f32, 0.01), p.freq_hz) else 0.22,
                .phase = if (std.math.isFinite(p.phase)) p.phase else 0.0,
            } },
            .orbit => |o| .{ .orbit = .{
                .radius = if (std.math.isFinite(o.radius)) @max(@as(f32, 1.0), o.radius) else 65.0,
                .angular_vel = if (std.math.isFinite(o.angular_vel)) o.angular_vel else 0.85,
                .phase = if (std.math.isFinite(o.phase)) o.phase else 0.0,
            } },
        };
        if (ent.motion.approxEql(motion, 1e-5)) return false;
        try self.history.pushDiscreteBefore(self.allocator, &self.level);
        self.selectedEntityMut().?.motion = motion;
        self.revision += 1;
        return true;
    }

    // ------------------------------------------------------------------------
    // Placement
    // ------------------------------------------------------------------------

    /// Stamps `kind` with its schema defaults, plus a linked partner for pair kinds.
    pub fn placeEntityAt(self: *Editor, kind: []const u8, raw_world_pos: Vec2, bypass_snap: bool) std.mem.Allocator.Error!?EntityId {
        const kdef = self.schema.findKind(kind) orelse return null;
        return self.insertInstance(kdef, self.stampPreview(kdef, raw_world_pos, bypass_snap));
    }

    /// What the Place tool would create at this moment, shared by the ghost and commit.
    pub fn placementPreview(self: *const Editor) ?PlacementPreview {
        const kind = switch (self.tool) {
            .place => |k| k,
            .select => return null,
        };
        switch (self.drag) {
            .draw => |d| {
                if (!d.press.crossed) return self.stampPreview(d.kind, d.press.world, self.cursor_bypass_snap);
                return .{ .kind = d.kind, .geometry = d.geometry orelse return null };
            },
            else => {
                if (!self.cursor_in_viewport) return null;
                return self.stampPreview(self.schema.findKind(kind) orelse return null, self.cursor_world, self.cursor_bypass_snap);
            },
        }
    }

    fn stampPreview(self: *const Editor, kdef: *const format.EntityKindDef, raw: Vec2, bypass_snap: bool) PlacementPreview {
        const center = geometry.clampAnchor(kdef, self.level.bounds, self.camera.snapWorld(raw, bypass_snap));
        return .{
            .kind = kdef,
            .geometry = .{ .center = center, .shape = kdef.default_shape },
            .partner = if (kdef.pair_link_role != null)
                geometry.clampAnchor(kdef, self.level.bounds, self.camera.snapWorld(center.add(kdef.pair_spawn_offset), bypass_snap))
            else
                null,
        };
    }

    fn insertInstance(self: *Editor, kdef: *const format.EntityKindDef, preview: PlacementPreview) std.mem.Allocator.Error!?EntityId {
        const needed: u32 = if (preview.partner != null) 2 else 1;
        if (kdef.max_count) |max| {
            if (batch.countKind(self.level.entities.items, kdef.kind) + needed > max) return null;
        }
        if (!try self.beginCommand()) return null;

        const alloc = self.allocator;
        const first_id = self.nextEntityId();
        var staged: batch.Snapshot = .{};
        defer staged.deinit(alloc);
        try staged.entities.ensureTotalCapacityPrecise(alloc, needed);

        staged.entities.appendAssumeCapacity(try self.buildInstance(kdef, first_id, preview.geometry));
        if (preview.partner) |partner_center| {
            var partner_geometry = preview.geometry;
            partner_geometry.center = partner_center;
            staged.entities.appendAssumeCapacity(try self.buildInstance(kdef, first_id + 1, partner_geometry));
            const role = kdef.pair_link_role.?;
            try staged.entities.items[0].setLink(alloc, role, first_id + 1);
            try staged.entities.items[1].setLink(alloc, role, first_id);
        }

        try self.commitInsertion(&staged);
        self.selection.setSingle(first_id);
        return first_id;
    }

    fn buildInstance(self: *Editor, kdef: *const format.EntityKindDef, id: EntityId, g: geometry.Geometry) std.mem.Allocator.Error!Entity {
        var ent = try Entity.init(self.allocator, id, kdef.kind, g.center, g.shape);
        errdefer ent.deinit(self.allocator);
        ent.rot = g.rot;
        for (kdef.props) |pdef| {
            try ent.setProp(self.allocator, pdef.name, pdef.default_value);
        }
        return ent;
    }

    fn nextEntityId(self: *Editor) EntityId {
        self.level.syncNextEntityId();
        return self.level.next_entity_id;
    }

    /// Moves every staged entity into the level as one undo step and selects them all.
    /// Either everything is inserted or, on allocation failure, nothing changes.
    fn commitInsertion(self: *Editor, staged: *batch.Snapshot) std.mem.Allocator.Error!void {
        const added = staged.entities.items;
        try self.level.entities.ensureUnusedCapacity(self.allocator, added.len);
        try self.selection.ensureCapacity(self.allocator, added.len);
        try self.history.pushDiscreteBefore(self.allocator, &self.level);

        self.selection.clear();
        for (added) |ent| {
            self.level.entities.appendAssumeCapacity(ent);
            self.selection.ids.appendAssumeCapacity(ent.id);
        }
        self.level.next_entity_id = added[added.len - 1].id + 1;
        staged.entities.clearRetainingCapacity();
        self.selection.revision += 1;
        self.revision += 1;
    }

    // ------------------------------------------------------------------------
    // Structural Batch Commands & Session Clipboard
    // ------------------------------------------------------------------------

    /// Deletes every eligible selected unit. Required survivors stay selected.
    pub fn deleteSelected(self: *Editor) std.mem.Allocator.Error!bool {
        if (!try self.beginCommand()) return false;
        const mask = try batch.planRemoval(self.allocator, self.schema, self.level.entities.items, self.selection.slice());
        defer self.allocator.free(mask);
        return self.removeAccepted(mask);
    }

    fn removeAccepted(self: *Editor, mask: []const bool) std.mem.Allocator.Error!bool {
        if (batch.acceptedCount(mask) == 0) return false;
        try self.history.pushDiscreteBefore(self.allocator, &self.level);

        var i = mask.len;
        while (i > 0) {
            i -= 1;
            if (!mask[i]) continue;
            const id = self.level.entities.items[i].id;
            _ = self.level.removeEntity(self.allocator, id);
            self.level.removeLinksTo(self.allocator, id);
        }
        self.hovered_id = null;
        self.hovered_handle = null;
        self.selection.reconcile(&self.level);
        self.revision += 1;
        return true;
    }

    /// Duplicates the selection at `COPY_OFFSET` without touching the clipboard.
    pub fn duplicateSelected(self: *Editor) std.mem.Allocator.Error!bool {
        if (!try self.beginCommand()) return false;
        var source = try self.snapshotSelected();
        defer source.deinit(self.allocator);
        return self.insertCopies(source.entities.items, COPY_OFFSET);
    }

    /// Copies the selection to the clipboard and restarts the paste offset sequence.
    pub fn copySelected(self: *Editor) std.mem.Allocator.Error!bool {
        if (self.isCapturing()) return false;
        const source = try self.snapshotSelected();
        if (source.isEmpty()) return false;
        self.publishClipboard(source);
        return true;
    }

    /// Copies and deletes the removable part of the selection. Protected entities stay in
    /// the level and are not copied.
    pub fn cutSelected(self: *Editor) std.mem.Allocator.Error!bool {
        if (!try self.beginCommand()) return false;
        const mask = try batch.planRemoval(self.allocator, self.schema, self.level.entities.items, self.selection.slice());
        defer self.allocator.free(mask);
        var source = try batch.Snapshot.capture(self.allocator, self.level.entities.items, mask);
        errdefer source.deinit(self.allocator);
        if (!try self.removeAccepted(mask)) return false;
        self.publishClipboard(source);
        return true;
    }

    /// Pastes the clipboard, stepping one `COPY_OFFSET` further on each success.
    pub fn paste(self: *Editor) std.mem.Allocator.Error!bool {
        if (!try self.beginCommand()) return false;
        const steps: f32 = @floatFromInt(self.paste_count + 1);
        if (!try self.insertCopies(self.clipboard.entities.items, COPY_OFFSET.scale(steps))) return false;
        self.paste_count += 1;
        return true;
    }

    fn snapshotSelected(self: *Editor) std.mem.Allocator.Error!batch.Snapshot {
        const mask = try batch.planCopy(self.allocator, self.schema, self.level.entities.items, self.selection.slice());
        defer self.allocator.free(mask);
        return batch.Snapshot.capture(self.allocator, self.level.entities.items, mask);
    }

    fn publishClipboard(self: *Editor, source: batch.Snapshot) void {
        self.clipboard.deinit(self.allocator);
        self.clipboard = source;
        self.paste_count = 0;
    }

    fn insertCopies(self: *Editor, source: []const Entity, offset: Vec2) std.mem.Allocator.Error!bool {
        const alloc = self.allocator;
        const mask = try batch.planInsertion(alloc, self.schema, self.shared_capacities, self.level.entities.items, source);
        defer alloc.free(mask);
        if (batch.acceptedCount(mask) == 0) return false;

        var staged = try batch.stageInsertion(alloc, self.schema, self.level.bounds, source, mask, self.nextEntityId(), offset);
        defer staged.deinit(alloc);
        try self.commitInsertion(&staged);
        return true;
    }

    // ------------------------------------------------------------------------
    // Group Transforms
    // ------------------------------------------------------------------------

    /// Translates the selection by exactly `delta`, limited by shared anchor constraints.
    pub fn nudgeSelected(self: *Editor, delta: Vec2) std.mem.Allocator.Error!bool {
        if (!try self.beginCommand()) return false;
        const shared = self.deltaRange(&self.level).clamp(delta);
        if (shared.lenSq() == 0.0) return false;
        try self.history.pushDiscreteBefore(self.allocator, &self.level);
        self.translateMembers(null, shared);
        self.revision += 1;
        return true;
    }

    /// Aligns each member's evaluated bounds to the original group bounds. Members move
    /// as far as their own constraints allow and never along the other axis.
    pub fn alignSelected(self: *Editor, alignment: Alignment) std.mem.Allocator.Error!bool {
        if (self.selection.count() < 2) return false;
        if (!try self.beginCommand()) return false;
        const group = self.selectionBounds() orelse return false;

        const targets = try self.allocator.alloc(Vec2, self.selection.count());
        defer self.allocator.free(targets);
        var changed = false;
        for (self.selection.slice(), targets) |id, *target| {
            const ent = self.level.findEntity(id).?;
            target.* = ent.pos;
            const shift = alignment.displacement(geometry.entityBounds(ent, self.preview_time), group);
            if (@abs(shift) <= 1e-4) continue;
            const range = self.anchorRange(ent);
            if (alignment.isHorizontal()) {
                if (range.min.x != range.max.x) target.x = std.math.clamp(ent.pos.x + shift, range.min.x, range.max.x);
            } else {
                if (range.min.y != range.max.y) target.y = std.math.clamp(ent.pos.y + shift, range.min.y, range.max.y);
            }
            if (!target.approxEql(ent.pos, 1e-5)) changed = true;
        }
        if (!changed) return false;

        try self.history.pushDiscreteBefore(self.allocator, &self.level);
        for (self.selection.slice(), targets) |id, target| self.level.findEntityMut(id).?.pos = target;
        self.revision += 1;
        return true;
    }

    /// Union of every selected entity's evaluated bounds.
    pub fn selectionBounds(self: *const Editor) ?geometry.Aabb {
        var out: ?geometry.Aabb = null;
        for (self.selection.slice()) |id| {
            const box = geometry.entityBounds(self.level.findEntity(id) orelse continue, self.preview_time);
            out = if (out) |acc| acc.unionWith(box) else box;
        }
        return out;
    }

    fn anchorRange(self: *const Editor, ent: *const Entity) geometry.AnchorRange {
        return .init(self.schema.findKind(ent.kind), self.level.bounds);
    }

    /// Displacements every selected member permits, measured from its position in `source`.
    fn deltaRange(self: *const Editor, source: *const Level) geometry.DeltaRange {
        var range: geometry.DeltaRange = .{};
        for (self.selection.slice()) |id| {
            const ent = source.findEntity(id) orelse continue;
            range.include(ent.pos, self.anchorRange(ent));
        }
        return range;
    }

    /// Moves members by `delta` from their positions in `source` (default: current ones),
    /// leaving locked coordinates untouched.
    fn translateMembers(self: *Editor, source: ?*const Level, delta: Vec2) void {
        for (self.selection.slice()) |id| {
            const ent = self.level.findEntityMut(id) orelse continue;
            const from = if (source) |src| (src.findEntity(id) orelse continue).pos else ent.pos;
            const range = self.anchorRange(ent);
            ent.pos = .{
                .x = if (range.min.x == range.max.x) from.x else from.x + delta.x,
                .y = if (range.min.y == range.max.y) from.y else from.y + delta.y,
            };
        }
    }

    // ------------------------------------------------------------------------
    // Main Per-Frame Update
    // ------------------------------------------------------------------------

    pub fn update(self: *Editor, input: CanvasInput) std.mem.Allocator.Error!UpdateResult {
        // Evaluated positions hold still while a gesture measures against them.
        if (self.preview_playing and input.dt > 0.0 and !self.isManipulating()) {
            self.preview_time += input.dt;
            if (self.preview_time > 60.0) self.preview_time -= 60.0;
        }

        const result = try self.handleShortcuts(input);
        if (result.escape_unhandled) return result;

        self.cursor_in_viewport = input.pointer_in_viewport;
        self.cursor_bypass_snap = input.alt_down;
        self.cursor_world = self.camera.screenToWorld(input.pointer_screen, input.viewport, self.level.bounds);

        if (input.pointer_in_viewport and @abs(input.wheel_y) > 1e-4) {
            const factor = std.math.pow(f32, 1.12, input.wheel_y);
            self.camera.zoomAt(input.pointer_screen, factor, input.viewport, self.level.bounds);
            self.cursor_world = self.camera.screenToWorld(input.pointer_screen, input.viewport, self.level.bounds);
        }
        self.view_scale = self.camera.effectiveScale(input.viewport, self.level.bounds);

        if (input.pointer_in_viewport and input.right_pressed and self.tool == .place) {
            self.setSelectTool();
            return result;
        }

        if (try self.stepActiveDrag(input)) return result;

        if (!input.pointer_in_viewport) {
            self.hovered_id = null;
            self.hovered_handle = null;
            return result;
        }

        if (input.middle_pressed or (input.right_pressed and self.tool == .select) or (input.space_down and input.left_pressed)) {
            self.drag = .{ .pan = .{ .last_screen = input.pointer_screen } };
            return result;
        }

        switch (self.tool) {
            .place => |kind| {
                self.hovered_id = null;
                self.hovered_handle = null;
                if (input.left_pressed) try self.beginPlacement(self.schema.findKind(kind).?, input);
            },
            .select => {
                const handle = self.updateHover(input);
                if (input.left_pressed) try self.beginSelectGesture(handle, input);
            },
        }
        return result;
    }

    fn handleShortcuts(self: *Editor, input: CanvasInput) std.mem.Allocator.Error!UpdateResult {
        // Only Escape may interrupt a gesture; every other command waits for release.
        if (!self.isCapturing()) {
            if (input.key_undo) _ = try self.undo();
            if (input.key_redo) _ = try self.redo();
            if (input.key_select_all) try self.selectAll();
            if (input.key_copy) _ = try self.copySelected();
            if (input.key_cut) _ = try self.cutSelected();
            if (input.key_paste) _ = try self.paste();
            if (input.key_delete) _ = try self.deleteSelected();
            if (input.key_duplicate) _ = try self.duplicateSelected();
            if (input.nudge.x != 0.0 or input.nudge.y != 0.0) {
                const step: f32 = if (input.alt_down) 1.0 else self.camera.grid_spacing;
                _ = try self.nudgeSelected(input.nudge.scale(step));
            }
            if (input.key_select_tool) self.setSelectTool();
            if (input.palette_digit) |digit| self.setPlaceToolByDigit(digit);
            if (input.key_reset_view) self.camera.fitToBounds(self.level.bounds);
            if (input.key_toggle_grid) self.camera.grid_visible = !self.camera.grid_visible;
            if (input.key_toggle_snap) self.camera.grid_snap = !self.camera.grid_snap;
        }

        var result: UpdateResult = .{};
        if (input.key_escape and !self.cancel()) {
            result.escape_unhandled = true;
        }
        return result;
    }

    // ------------------------------------------------------------------------
    // Pointer Gestures
    // ------------------------------------------------------------------------

    fn beginPlacement(self: *Editor, kdef: *const format.EntityKindDef, input: CanvasInput) std.mem.Allocator.Error!void {
        const template = geometry.drawTemplate(kdef) orelse {
            _ = try self.placeEntityAt(kdef.kind, self.cursor_world, input.alt_down);
            return;
        };
        self.drag = .{ .draw = .{ .kind = kdef, .template = template, .press = self.pressAt(input) } };
        self.gesture_revision += 1;
    }

    fn beginSelectGesture(self: *Editor, handle: ?handles_mod.HandlePoint, input: CanvasInput) std.mem.Allocator.Error!void {
        // A gesture owns its own transaction, so settle one left open by the inspector.
        if (!try self.beginCommand()) return;
        self.gesture_base.clearRetainingCapacity();
        try self.gesture_base.appendSlice(self.allocator, self.selection.slice());
        self.gesture_revision += 1;

        const press = self.pressAt(input);
        if (handle) |h| {
            if (self.selection.single()) |id| {
                self.drag = .{ .handle = .{ .press = press, .entity_id = id, .handle = h.kind, .start = h.value_pos } };
                return;
            }
        }
        const hit = self.hovered_id orelse {
            self.drag = .{ .marquee = .{ .press = press, .current_world = press.world } };
            return;
        };

        const was_selected = self.selection.contains(hit);
        var click: BodyClick = .keep;
        if (input.shift_down) {
            if (was_selected) click = .deselect else try self.selection.add(self.allocator, hit);
        } else if (!was_selected) {
            self.selection.setSingle(hit);
        } else {
            // Defer collapsing so dragging a member keeps the group together.
            click = .collapse;
        }
        self.drag = .{ .move_group = .{ .press = press, .grabbed_id = hit, .click = click } };
    }

    fn pressAt(self: *const Editor, input: CanvasInput) Press {
        return .{ .screen = input.pointer_screen, .world = self.cursor_world };
    }

    /// Advances the active gesture, applying the release position before finishing.
    fn stepActiveDrag(self: *Editor, input: CanvasInput) std.mem.Allocator.Error!bool {
        const released = !input.left_down or input.left_released;
        const mods: Modifiers = .{
            .center = input.ctrl_down,
            .constrain = input.shift_down,
            .bypass_snap = input.alt_down,
        };
        switch (self.drag) {
            .none => return false,
            .pan => |*p| {
                const still_panning = input.middle_down or input.right_down or (input.space_down and input.left_down);
                if (!still_panning) {
                    self.endGesture();
                } else {
                    const delta = input.pointer_screen.sub(p.last_screen);
                    self.camera.panScreenDelta(delta, input.viewport, self.level.bounds);
                    p.last_screen = input.pointer_screen;
                }
            },
            .draw => |*d| {
                if (d.press.track(input.pointer_screen)) {
                    const next = self.solveDrawing(d.kind, d.template, d.press.world, d.geometry, mods);
                    if (next != null and !std.meta.eql(next, d.geometry)) {
                        d.geometry = next;
                        self.gesture_revision += 1;
                    }
                }
                if (released) {
                    const preview = self.placementPreview();
                    self.endGesture();
                    if (preview) |pv| _ = try self.insertInstance(pv.kind, pv);
                }
            },
            .marquee => |*q| {
                if (q.press.track(input.pointer_screen)) {
                    if (!q.current_world.approxEql(self.cursor_world, 0.0)) {
                        q.current_world = self.cursor_world;
                        self.gesture_revision += 1;
                    }
                    try self.selectEnclosed(.fromCorners(q.press.world, q.current_world), mods.constrain);
                }
                if (released) {
                    if (!q.press.crossed and !input.shift_down) self.selection.clear();
                    self.endGesture();
                }
            },
            .move_group => |*m| {
                if (m.press.track(input.pointer_screen)) {
                    try self.beginEditTransaction();
                    self.moveGroup(m.grabbed_id, self.cursor_world.sub(m.press.world), mods.bypass_snap);
                }
                if (released) {
                    const done = m.*;
                    if (done.press.crossed) {
                        _ = try self.commitEditTransaction();
                    } else switch (done.click) {
                        .keep => {},
                        .collapse => self.selection.setSingle(done.grabbed_id),
                        .deselect => self.selection.remove(done.grabbed_id),
                    }
                    self.endGesture();
                }
            },
            .handle => |*h| {
                if (h.press.track(input.pointer_screen)) {
                    try self.beginEditTransaction();
                    self.dragHandle(h.entity_id, h.handle, h.start.add(self.cursor_world.sub(h.press.world)), mods);
                }
                if (released) {
                    _ = try self.commitEditTransaction();
                    self.endGesture();
                }
            },
        }
        return true;
    }

    /// Drawn geometry for the current pointer, or the last valid one when constraints conflict.
    fn solveDrawing(
        self: *const Editor,
        kdef: *const format.EntityKindDef,
        template: format.Shape,
        press_world: Vec2,
        previous: ?geometry.Geometry,
        mods: Modifiers,
    ) ?geometry.Geometry {
        return geometry.solveDraw(
            template,
            self.camera.snapWorld(press_world, mods.bypass_snap),
            self.camera.snapWorld(self.cursor_world, mods.bypass_snap),
            self.cursor_world.sub(press_world),
            if (previous) |g| g.rot else null,
            mods,
            .init(kdef, self.level.bounds, .{}),
        ) orelse previous;
    }

    /// Selects every entity enclosed by `box`, keeping the press-time selection if `additive`.
    fn selectEnclosed(self: *Editor, box: geometry.Aabb, additive: bool) std.mem.Allocator.Error!void {
        var next: std.ArrayList(EntityId) = .empty;
        defer next.deinit(self.allocator);
        const base: []const EntityId = if (additive) self.gesture_base.items else &.{};
        try next.appendSlice(self.allocator, base);
        for (self.level.entities.items) |*ent| {
            if (!box.encloses(geometry.entityBounds(ent, self.preview_time))) continue;
            if (std.mem.indexOfScalar(EntityId, base, ent.id) != null) continue;
            try next.append(self.allocator, ent.id);
        }
        try self.selection.ensureCapacity(self.allocator, next.items.len);
        self.selection.assignAssumeCapacity(next.items);
    }

    /// Moves the group so the grabbed anchor follows the pointer, snapping only that anchor.
    fn moveGroup(self: *Editor, grabbed_id: EntityId, pointer_delta: Vec2, bypass_snap: bool) void {
        const source = self.history.pendingLevel() orelse return;
        const grabbed = source.findEntity(grabbed_id) orelse return;
        const snapped = self.camera.snapWorld(grabbed.pos.add(pointer_delta), bypass_snap);
        var delta = snapped.sub(grabbed.pos);

        // A locked coordinate never moves, so snap the group's displacement on that axis
        // instead of offsetting it by the locked anchor's distance to the grid.
        const range = self.anchorRange(grabbed);
        if (range.min.x == range.max.x) delta.x = self.camera.snapScalar(pointer_delta.x, bypass_snap);
        if (range.min.y == range.max.y) delta.y = self.camera.snapScalar(pointer_delta.y, bypass_snap);

        self.translateMembers(source, self.deltaRange(source).clamp(delta));
        self.revision += 1;
    }

    fn dragHandle(self: *Editor, id: EntityId, handle: HandleKind, point: Vec2, mods: Modifiers) void {
        const source = self.history.pendingLevel() orelse return;
        const original = source.findEntity(id) orelse return;
        const edit = handles_mod.solveHandleDrag(
            original,
            handle,
            point,
            self.preview_time,
            self.schema.findKind(original.kind),
            self.camera,
            self.level.bounds,
            mods,
        ) orelse return;
        edit.applyTo(self.level.findEntityMut(id) orelse return);
        self.revision += 1;
    }

    fn updateHover(self: *Editor, input: CanvasInput) ?handles_mod.HandlePoint {
        const handle = if (self.selectedEntity()) |sel| handles_mod.hitTestHandle(
            sel,
            self.preview_time,
            input.pointer_screen,
            self.camera,
            input.viewport,
            self.level.bounds,
        ) else null;
        self.hovered_handle = if (handle) |h| h.kind else null;
        self.hovered_id = self.hitTestTopEntity(self.cursor_world, self.view_scale);
        return handle;
    }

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
    _ = try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 72, .y = 360 }, .pointer_in_viewport = true, .left_down = true, .left_pressed = true });
    _ = try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 400, .y = 500 }, .pointer_in_viewport = true, .left_down = true });
    _ = try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 400, .y = 500 }, .pointer_in_viewport = true, .left_released = true });
    try testing.expectEqual(@as(f32, 72.0), ed.level.findEntity(tee_id).?.pos.x);
    try testing.expectApproxEqAbs(@as(f32, 500.0), ed.level.findEntity(tee_id).?.pos.y, 1e-3);

    // Circle radius handle resize + minimum radius clamp
    const well_id = (try ed.placeEntityAt("well", .{ .x = 500.0, .y = 300.0 }, true)).?;
    ed.selectEntity(well_id);
    // Rim handle is at (524, 300)
    _ = try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 524, .y = 300 }, .pointer_in_viewport = true, .left_down = true, .left_pressed = true });
    _ = try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 560, .y = 300 }, .pointer_in_viewport = true, .left_down = true });
    _ = try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 502, .y = 300 }, .pointer_in_viewport = true, .left_down = true }); // below min_radius 12
    _ = try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 502, .y = 300 }, .pointer_in_viewport = true, .left_released = true });
    try testing.expectApproxEqAbs(@as(f32, 12.0), ed.level.findEntity(well_id).?.shape.circle.radius, 1e-3);

    // Segment endpoint handle rotates and resizes the reflector about its pinned start
    const ref_id = (try ed.placeEntityAt("reflector", .{ .x = 600.0, .y = 400.0 }, true)).?;
    ed.selectEntity(ref_id);
    // End handle is at (700, 400)
    _ = try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 700, .y = 400 }, .pointer_in_viewport = true, .left_down = true, .left_pressed = true });
    _ = try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 600, .y = 550 }, .pointer_in_viewport = true, .left_down = true });
    _ = try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 600, .y = 550 }, .pointer_in_viewport = true, .left_released = true });
    const refl = ed.level.findEntity(ref_id).?;
    try testing.expect(refl.pos.approxEql(.{ .x = 550.0, .y = 475.0 }, 1e-2));
    try testing.expectApproxEqAbs(@as(f32, 0.5) * @sqrt(@as(f32, 100.0 * 100.0 + 150.0 * 150.0)), refl.shape.segment.half_length, 1e-2);
    try testing.expectApproxEqAbs(std.math.atan2(@as(f32, 150.0), @as(f32, 100.0)), refl.rot, 1e-3);
}

test "Editor palette placement creates paired wormholes and right-click cancels to select" {
    const alloc = testing.allocator;
    var ed = try Editor.init(alloc, &editor_test_schema);
    defer ed.deinit();
    ed.camera.grid_snap = false;

    ed.setPlaceTool("wormhole");
    _ = try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 400, .y = 300 }, .pointer_in_viewport = true, .left_down = true, .left_pressed = true });
    try testing.expectEqual(@as(usize, 2), ed.level.entities.items.len);
    const a = &ed.level.entities.items[0];
    const b = &ed.level.entities.items[1];
    try testing.expectEqual(b.id, a.findLink("pair").?);
    try testing.expectEqual(a.id, b.findLink("pair").?);

    // Right click cancels back to select tool
    _ = try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 400, .y = 300 }, .pointer_in_viewport = true, .right_pressed = true });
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
    _ = try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 500, .y = 400 }, .pointer_in_viewport = true, .left_down = true, .left_pressed = true });
    _ = try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 550, .y = 370 }, .pointer_in_viewport = true, .left_down = true });
    _ = try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 550, .y = 370 }, .pointer_in_viewport = true, .left_released = true });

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
    _ = try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 500, .y = 300 }, .pointer_in_viewport = true, .left_down = true, .left_pressed = true });
    _ = try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 680, .y = 420 }, .pointer_in_viewport = true, .left_down = true });
    try testing.expect(ed.level.findEntity(wid).?.pos.approxEql(.{ .x = 680, .y = 420 }, 1e-3));

    // Press Escape mid-drag -> position rolls back to (500, 300), clean state & undo count intact
    const esc_res = try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 680, .y = 420 }, .pointer_in_viewport = true, .left_down = true, .key_escape = true });
    try testing.expect(!esc_res.escape_unhandled);
    try testing.expect(ed.drag == .none);
    try testing.expect(ed.level.findEntity(wid).?.pos.approxEql(.{ .x = 500, .y = 300 }, 1e-3));
    try testing.expect(!ed.isDirty());
    try testing.expectEqual(undo_before, ed.history.undoCount());
    try testing.expect(ed.revision > rev_before);
}

test "Editor Escape progression: drag -> place tool -> deselect -> escape_unhandled" {
    const alloc = testing.allocator;
    var ed = try Editor.init(alloc, &editor_test_schema);
    defer ed.deinit();
    ed.camera.grid_snap = false;

    // Idle editor -> Escape immediately reports escape_unhandled
    const idle_res = try ed.update(.{ .viewport = test_vp, .key_escape = true });
    try testing.expect(idle_res.escape_unhandled);

    // Place a well (selects it) while keeping Place tool active
    ed.setPlaceTool("well");
    _ = try ed.update(.{ .viewport = test_vp, .pointer_screen = .{ .x = 500, .y = 300 }, .pointer_in_viewport = true, .left_down = true, .left_pressed = true });
    try testing.expect(ed.tool == .place);
    try testing.expect(ed.selection.single() != null);

    // 1. Escape cancels Place tool back to Select (entity stays selected)
    const cancel_place = try ed.update(.{ .viewport = test_vp, .key_escape = true });
    try testing.expect(!cancel_place.escape_unhandled);
    try testing.expect(ed.tool == .select);
    try testing.expect(ed.selection.single() != null);

    // 2. Escape deselects the entity
    const cancel_select = try ed.update(.{ .viewport = test_vp, .key_escape = true });
    try testing.expect(!cancel_select.escape_unhandled);
    try testing.expect(ed.selection.isEmpty());

    // 3. Escape when idle reports escape_unhandled (and does not process canvas clicks on that frame)
    const open_menu = try ed.update(.{
        .viewport = test_vp,
        .pointer_screen = .{ .x = 500, .y = 300 },
        .pointer_in_viewport = true,
        .left_down = true,
        .left_pressed = true,
        .key_escape = true,
    });
    try testing.expect(open_menu.escape_unhandled);
    try testing.expect(ed.selection.isEmpty());
    try testing.expect(ed.drag == .none);
}

test "Editor schema-validated mutators clamp constraints, record discrete undo, and honor Alt ghost bypass" {
    const gizmos_mod = @import("gizmos.zig");
    const alloc = testing.allocator;
    var ed = try Editor.init(alloc, &editor_test_schema);
    defer ed.deinit();

    // 1. Tee stays locked to x = 72 and y in [80, 640] even under direct setSelectedPos
    const tid = (try ed.placeEntityAt("tee", .{ .x = 72.0, .y = 360.0 }, true)).?;
    ed.selectEntity(tid);
    try testing.expect(try ed.setSelectedPos(.{ .x = 999.0, .y = 10.0 }));
    try testing.expectApproxEqAbs(@as(f32, 72.0), ed.level.findEntity(tid).?.pos.x, 1e-4);
    try testing.expectApproxEqAbs(@as(f32, 80.0), ed.level.findEntity(tid).?.pos.y, 1e-4);
    try testing.expect(!(try ed.setSelectedMotion(.{ .orbit = .{ .radius = 40.0, .angular_vel = 1.0, .phase = 0.0 } })));

    // 2. Well shape & prop mutations clamp to Schema bounds and record discrete undo outside drag transactions
    const wid = (try ed.placeEntityAt("well", .{ .x = 400.0, .y = 300.0 }, true)).?;
    ed.selectEntity(wid);
    const undo_before = ed.history.undoCount();
    try testing.expect(try ed.setSelectedShape(.{ .circle = .{ .radius = 500.0 } }));
    try testing.expectApproxEqAbs(@as(f32, 80.0), ed.level.findEntity(wid).?.shape.circle.radius, 1e-4);
    try testing.expectEqual(undo_before + 1, ed.history.undoCount());

    try testing.expect(try ed.setSelectedProp("mass", .{ .float = 99999.0 }));
    try testing.expectApproxEqAbs(@as(f32, 6000.0), ed.level.findEntity(wid).?.getFloatProp("mass", 0.0), 1e-3);
    try testing.expect(try ed.undo());
    try testing.expectApproxEqAbs(@as(f32, 2400.0), ed.level.findEntity(wid).?.getFloatProp("mass", 0.0), 1e-3);

    // 3. Alt snap bypass flows into placement ghost preview
    ed.camera.grid_snap = true;
    ed.camera.grid_spacing = 20.0;
    ed.setPlaceTool("well");
    _ = try ed.update(.{
        .viewport = test_vp,
        .pointer_screen = .{ .x = 313.0, .y = 207.0 },
        .pointer_in_viewport = true,
        .alt_down = true,
    });
    var gl: gizmos_mod.GizmoList = .{};
    defer gl.deinit(alloc);
    try gizmos_mod.buildGizmos(alloc, &ed, &gl);
    var saw_unsnapped_ghost = false;
    for (gl.items.items) |item| {
        if (item.layer == .ghost and item.primitive == .circle_outline) {
            if (item.primitive.circle_outline.center.approxEql(.{ .x = 313.0, .y = 207.0 }, 1e-3)) {
                saw_unsnapped_ghost = true;
            }
        }
    }
    try testing.expect(saw_unsnapped_ghost);
}
