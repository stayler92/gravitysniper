//! Gravity Sniper Level Editor host (`EditorHost`).
//!
//! Wraps the game-agnostic `zlevel_editor.core.Editor`, synchronizes document revisions
//! into an isolated preview `Game`, and implements the three Gravity Sniper feedback tiers:
//!   - Tier 1: One-click Edit <-> Playtest toggle preserving unsaved editor state
//!   - Tier 2: Live Pinned Test-Shot trajectory recomputed via `physics.simulateShot`
//!   - Tier 3: On-demand deterministic solvability check via `course.findWinningShot`
//!
//! When `-Denable_editor=false`, `EditorHost` compiles to an empty stub so editor state
//! and `zlevel_editor.core` are completely omitted from release/player binaries.
const std = @import("std");
const app_build_options = @import("app_build_options");
const gravity_sniper = @import("gravity_sniper");
const zlevel = @import("zlevel_editor");
const ui_input = @import("../ui/input.zig");
const editor_contract = @import("../ui/editor_contract.zig");

const types = gravity_sniper.types;
const physics = gravity_sniper.physics;
const course = gravity_sniper.course;
const adapter = gravity_sniper.level_adapter;

pub const ENABLED: bool = app_build_options.enable_editor;

pub const SubMode = editor_contract.SubMode;
pub const PinnedShot = editor_contract.PinnedShot;
pub const SolverSummary = editor_contract.SolverSummary;
pub const EditorView = editor_contract.EditorView;
pub const EditorEvent = editor_contract.EditorEvent;

pub const SolverStatus = union(enum) {
    unchecked: void,
    solvable: course.WinningShot,
    unsolvable: void,
};

const GizmoCacheKey = if (!ENABLED) struct {} else struct {
    revision: u64 = 0,
    preview_time: f32 = -1.0,
    selected_id: ?zlevel.format.EntityId = null,
    hovered_id: ?zlevel.format.EntityId = null,
    hovered_handle: ?zlevel.core.HandleKind = null,
    drag_tag: std.meta.Tag(zlevel.core.ActiveDrag) = .none,
    tool_tag: std.meta.Tag(zlevel.core.ToolMode) = .select,
    cursor_in_viewport: bool = false,
    cursor_world: zlevel.format.Vec2 = .{},
    grid_visible: bool = true,
    grid_spacing: f32 = 20.0,

    fn fromEditor(ed: *const zlevel.core.Editor) @This() {
        return .{
            .revision = ed.revision,
            .preview_time = ed.preview_time,
            .selected_id = ed.selected_id,
            .hovered_id = ed.hovered_id,
            .hovered_handle = ed.hovered_handle,
            .drag_tag = std.meta.activeTag(ed.drag),
            .tool_tag = std.meta.activeTag(ed.tool),
            .cursor_in_viewport = ed.cursor_in_viewport,
            .cursor_world = if (ed.tool == .place) ed.cursor_world else .{},
            .grid_visible = ed.camera.grid_visible,
            .grid_spacing = ed.camera.grid_spacing,
        };
    }

    fn eql(a: @This(), b: @This()) bool {
        return a.revision == b.revision and
            @abs(a.preview_time - b.preview_time) <= 1e-4 and
            a.selected_id == b.selected_id and
            a.hovered_id == b.hovered_id and
            a.hovered_handle == b.hovered_handle and
            a.drag_tag == b.drag_tag and
            a.tool_tag == b.tool_tag and
            a.cursor_in_viewport == b.cursor_in_viewport and
            a.cursor_world.approxEql(b.cursor_world, 1e-3) and
            a.grid_visible == b.grid_visible and
            @abs(a.grid_spacing - b.grid_spacing) <= 1e-3;
    }
};

pub const EditorHost = if (!ENABLED) struct {} else struct {
    allocator: std.mem.Allocator,
    editor: zlevel.core.Editor,
    gizmos: zlevel.core.GizmoList = .{},
    preview_game: gravity_sniper.Game,

    submode: SubMode = .edit,
    synced_revision: u64 = 0,
    synced_preview_time: f32 = -1.0,
    last_gizmo_key: ?GizmoCacheKey = null,
    current_hole_spec: types.HoleSpec = .{},

    slot_index: u32 = 1,
    template_hole_index: u32 = 1,
    save_requested: bool = false,
    load_requested: bool = false,
    exit_requested: bool = false,
    inspector_dragging: bool = false,

    // Tier 2: Live Pinned Test-Shot trajectory
    pinned_shot: PinnedShot = .{},
    pinned_sim: physics.ShotSimResult = .{},
    pinned_sim_revision: u64 = 0,
    pinned_shot_dirty: bool = true,

    // Tier 3: On-Demand Solvability Check
    solver_status: SolverStatus = .unchecked,
    solver_revision: u64 = 0,

    // Diagnostics & status bar feedback
    validation_errors: usize = 0,
    status_buf: [192]u8 = @splat(0),
    status_len: usize = 0,
    status_is_error: bool = false,

    pub fn init(allocator: std.mem.Allocator) !EditorHost {
        var ed = try zlevel.core.Editor.init(allocator, &adapter.SCHEMA);
        errdefer ed.deinit();

        var starter = try adapter.createStarterLevel(allocator);
        defer starter.deinit(allocator);
        try ed.loadLevel(&starter);

        var pgame = try gravity_sniper.Game.init(allocator, .{});
        errdefer pgame.deinit();

        var host: EditorHost = .{
            .allocator = allocator,
            .editor = ed,
            .gizmos = .{},
            .preview_game = pgame,
        };
        host.setStatus(false, "Ready — select or place entities, drag handles, or load a template hole.", .{});
        try host.syncPreview();
        return host;
    }

    pub fn deinit(self: *EditorHost) void {
        self.gizmos.deinit(self.allocator);
        self.preview_game.deinit();
        self.editor.deinit();
        self.* = undefined;
    }

    pub fn statusText(self: *const EditorHost) []const u8 {
        return self.status_buf[0..self.status_len];
    }

    pub fn setStatus(self: *EditorHost, is_error: bool, comptime fmt_str: []const u8, args: anytype) void {
        self.status_is_error = is_error;
        const written = std.fmt.bufPrint(&self.status_buf, fmt_str, args) catch self.status_buf[0..0];
        self.status_len = written.len;
    }

    pub fn activeSnapshot(self: *const EditorHost) *const gravity_sniper.RenderSnapshot {
        return self.preview_game.renderSnapshot();
    }

    pub fn isSolverFresh(self: *const EditorHost) bool {
        return self.solver_status != .unchecked and self.solver_revision == self.editor.revision;
    }

    pub fn solverSummary(self: *const EditorHost) SolverSummary {
        return switch (self.solver_status) {
            .unchecked => .unchecked,
            .solvable => if (self.isSolverFresh()) .solvable_fresh else .solvable_stale,
            .unsolvable => if (self.isSolverFresh()) .unsolvable_fresh else .unsolvable_stale,
        };
    }

    /// Produces a strictly read-only `EditorView` snapshot for the Clay UI layer.
    pub fn buildUiView(self: *const EditorHost) EditorView {
        const rs = self.preview_game.runState();
        return .{
            .submode = self.submode,
            .level = &self.editor.level,
            .schema = self.editor.schema,
            .tool = self.editor.tool,
            .selected_id = self.editor.selected_id,
            .camera = self.editor.camera,
            .preview_time = self.editor.preview_time,
            .preview_playing = self.editor.preview_playing,
            .cursor_world = self.editor.cursor_world,
            .is_dirty = self.editor.isDirty(),
            .can_undo = self.editor.canUndo(),
            .can_redo = self.editor.canRedo(),
            .playtest_strokes = rs.strokes_this_hole,
            .playtest_par = self.current_hole_spec.par,
            .playtest_cleared = rs.phase == .hole_clear,
            .template_hole_index = self.template_hole_index,
            .slot_index = self.slot_index,
            .pinned_shot = self.pinned_shot,
            .pinned_outcome = self.pinned_sim.outcome,
            .pinned_bounces = self.pinned_sim.bounces_total,
            .pinned_warps = self.pinned_sim.warps_total,
            .solver_summary = self.solverSummary(),
            .validation_errors = self.validation_errors,
            .status_text = self.statusText(),
            .status_is_error = self.status_is_error,
            .inspector_dragging = self.inspector_dragging,
        };
    }

    /// Dispatches typed `EditorEvent` intents emitted by the Clay UI layer and syncs preview state.
    pub fn handleEvents(self: *EditorHost, events: []const EditorEvent) !void {
        if (events.len == 0) return;
        for (events) |ev| {
            try self.handleEvent(ev);
        }
        try self.syncPreview();
    }

    pub fn handleEvent(self: *EditorHost, ev: EditorEvent) !void {
        switch (ev) {
            .exit_editor => self.requestExit(),
            .load_starter => try self.loadStarter(),
            .step_template_hole => |delta| {
                const max_h: u32 = types.COURSE_HOLE_COUNT;
                if (delta < 0) {
                    self.template_hole_index = if (self.template_hole_index <= 1) max_h else self.template_hole_index - 1;
                } else if (delta > 0) {
                    self.template_hole_index = if (self.template_hole_index >= max_h) 1 else self.template_hole_index + 1;
                }
            },
            .load_shipped_hole => |hole_idx| try self.loadShippedHole(hole_idx),
            .step_slot => |delta| {
                if (delta < 0) {
                    self.slot_index = if (self.slot_index <= 1) 99 else self.slot_index - 1;
                } else if (delta > 0) {
                    self.slot_index = if (self.slot_index >= 99) 1 else self.slot_index + 1;
                }
            },
            .save_slot => self.requestSaveSlot(),
            .load_slot => self.requestLoadSlot(),

            .enter_playtest => try self.enterPlaytest(),
            .exit_playtest => try self.exitPlaytest(),
            .replay_playtest => try self.replayPlaytest(),

            .undo => _ = try self.editor.undo(),
            .redo => _ = try self.editor.redo(),
            .toggle_grid => self.editor.camera.grid_visible = !self.editor.camera.grid_visible,
            .toggle_snap => self.editor.camera.grid_snap = !self.editor.camera.grid_snap,
            .fit_view => self.editor.camera.fitToBounds(self.editor.level.bounds),
            .set_grid_spacing => |sp| self.editor.camera.grid_spacing = std.math.clamp(sp, 4.0, 200.0),
            .toggle_preview_playing => self.editor.togglePreviewPlaying(),
            .reset_preview_time => self.editor.resetPreviewTime(),
            .set_preview_time => |t| self.editor.setPreviewTime(t),

            .check_solvable => try self.checkSolvable(),
            .pin_solver_winning_shot => self.pinSolverWinningShot(),
            .set_pinned_shot => |shot| self.setPinnedShot(shot),

            .set_select_tool => self.editor.setSelectTool(),
            .set_place_tool => |kind| self.editor.setPlaceTool(kind),
            .select_entity => |id| self.editor.selectEntity(id),
            .duplicate_selected => _ = try self.editor.duplicateSelected(),
            .delete_selected => _ = try self.editor.deleteSelected(),

            .set_par => |next_par| {
                const clamped = std.math.clamp(next_par, 1, 9);
                if (self.editor.level.getIntMeta("par", 3) != clamped) {
                    try self.editor.beginEditTransaction();
                    try self.editor.level.setMeta(self.allocator, "par", .{ .int = clamped });
                    _ = try self.editor.commitEditTransaction();
                }
            },

            .inspector_drag_state => |dragging| {
                if (dragging and !self.inspector_dragging) {
                    try self.editor.beginEditTransaction();
                    self.inspector_dragging = true;
                } else if (!dragging and self.inspector_dragging) {
                    _ = try self.editor.commitEditTransaction();
                    self.inspector_dragging = false;
                }
            },
            .set_selected_pos_x => |x| {
                if (self.editor.selectedEntityMut()) |ent| {
                    ent.pos.x = x;
                    self.editor.bumpRevision();
                }
            },
            .set_selected_pos_y => |y| {
                if (self.editor.selectedEntityMut()) |ent| {
                    ent.pos.y = y;
                    self.editor.bumpRevision();
                }
            },
            .set_selected_rot => |rot| {
                if (self.editor.selectedEntityMut()) |ent| {
                    ent.rot = rot;
                    self.editor.bumpRevision();
                }
            },
            .set_selected_shape_kind => |sk| {
                if (self.editor.selectedEntityMut()) |ent| {
                    if (std.meta.activeTag(ent.shape) != sk) {
                        try self.editor.beginEditTransaction();
                        ent.shape = switch (sk) {
                            .point => .point,
                            .circle => .{ .circle = .{ .radius = 85.0 } },
                            .rect => .{ .rect = .{ .half_w = 70.0, .half_h = 55.0 } },
                            .segment => .{ .segment = .{ .half_length = 100.0, .thickness = 6.0 } },
                        };
                        _ = try self.editor.commitEditTransaction();
                    }
                }
            },
            .set_selected_circle_radius => |rad| {
                if (self.editor.selectedEntityMut()) |ent| {
                    if (ent.shape == .circle) {
                        ent.shape.circle.radius = rad;
                        self.editor.bumpRevision();
                    }
                }
            },
            .set_selected_rect_half_w => |hw| {
                if (self.editor.selectedEntityMut()) |ent| {
                    if (ent.shape == .rect) {
                        ent.shape.rect.half_w = hw;
                        self.editor.bumpRevision();
                    }
                }
            },
            .set_selected_rect_half_h => |hh| {
                if (self.editor.selectedEntityMut()) |ent| {
                    if (ent.shape == .rect) {
                        ent.shape.rect.half_h = hh;
                        self.editor.bumpRevision();
                    }
                }
            },
            .set_selected_segment_half_len => |hl| {
                if (self.editor.selectedEntityMut()) |ent| {
                    if (ent.shape == .segment) {
                        ent.shape.segment.half_length = hl;
                        self.editor.bumpRevision();
                    }
                }
            },
            .set_selected_prop_float => |pf| {
                if (self.editor.selectedEntityMut()) |ent| {
                    try ent.setProp(self.allocator, pf.name, .{ .float = pf.value });
                    self.editor.bumpRevision();
                }
            },
            .set_selected_prop_int => |pi| {
                if (self.editor.selectedEntityMut()) |ent| {
                    try self.editor.beginEditTransaction();
                    try ent.setProp(self.allocator, pi.name, .{ .int = pi.value });
                    _ = try self.editor.commitEditTransaction();
                }
            },
            .set_selected_motion_kind => |mk| {
                if (self.editor.selectedEntityMut()) |ent| {
                    if (std.meta.activeTag(ent.motion) != mk) {
                        try self.editor.beginEditTransaction();
                        ent.motion = switch (mk) {
                            .static => .static,
                            .patrol => .{ .patrol = .{ .dx = 0.0, .dy = 100.0, .freq_hz = 0.22, .phase = 0.0 } },
                            .orbit => .{ .orbit = .{ .radius = 65.0, .angular_vel = 0.85, .phase = 0.0 } },
                        };
                        _ = try self.editor.commitEditTransaction();
                    }
                }
            },
            .set_selected_patrol_dx => |dx| {
                if (self.editor.selectedEntityMut()) |ent| {
                    if (ent.motion == .patrol) {
                        ent.motion.patrol.dx = dx;
                        self.editor.bumpRevision();
                    }
                }
            },
            .set_selected_patrol_dy => |dy| {
                if (self.editor.selectedEntityMut()) |ent| {
                    if (ent.motion == .patrol) {
                        ent.motion.patrol.dy = dy;
                        self.editor.bumpRevision();
                    }
                }
            },
            .set_selected_patrol_freq => |freq| {
                if (self.editor.selectedEntityMut()) |ent| {
                    if (ent.motion == .patrol) {
                        ent.motion.patrol.freq_hz = freq;
                        self.editor.bumpRevision();
                    }
                }
            },
            .set_selected_orbit_radius => |r| {
                if (self.editor.selectedEntityMut()) |ent| {
                    if (ent.motion == .orbit) {
                        ent.motion.orbit.radius = r;
                        self.editor.bumpRevision();
                    }
                }
            },
            .set_selected_orbit_angular_vel => |w| {
                if (self.editor.selectedEntityMut()) |ent| {
                    if (ent.motion == .orbit) {
                        ent.motion.orbit.angular_vel = w;
                        self.editor.bumpRevision();
                    }
                }
            },
        }
    }

    // ------------------------------------------------------------------------
    // Level Management (New / Shipped Hole Template / Save / Load)
    // ------------------------------------------------------------------------

    pub fn loadStarter(self: *EditorHost) !void {
        if (self.submode == .playtest) self.submode = .edit;
        var starter = try adapter.createStarterLevel(self.allocator);
        defer starter.deinit(self.allocator);
        try self.editor.loadLevel(&starter);
        self.solver_status = .unchecked;
        self.pinned_shot_dirty = true;
        self.setStatus(false, "Created new starter level.", .{});
        try self.syncPreview();
    }

    pub fn loadShippedHole(self: *EditorHost, hole_index: u32) !void {
        if (self.submode == .playtest) self.submode = .edit;
        const clamped = std.math.clamp(hole_index, 1, @as(u32, types.COURSE_HOLE_COUNT));
        self.template_hole_index = clamped;
        const hole = course.holeByIndex(clamped);
        var lvl = try adapter.holeSpecToLevel(self.allocator, &hole);
        defer lvl.deinit(self.allocator);
        try self.editor.loadLevel(&lvl);
        self.solver_status = .unchecked;
        self.pinned_shot_dirty = true;
        self.setStatus(false, "Loaded shipped Hole {d}: {s}", .{ clamped, hole.name });
        try self.syncPreview();
    }

    pub fn requestSaveSlot(self: *EditorHost) void {
        self.save_requested = true;
    }

    pub fn requestLoadSlot(self: *EditorHost) void {
        self.load_requested = true;
    }

    pub fn requestExit(self: *EditorHost) void {
        self.exit_requested = true;
    }

    pub fn applyLoadedLevel(self: *EditorHost, loaded: *const zlevel.format.Level, label: []const u8) !void {
        if (self.submode == .playtest) self.submode = .edit;
        try self.editor.loadLevel(loaded);
        self.solver_status = .unchecked;
        self.pinned_shot_dirty = true;
        self.setStatus(false, "Loaded {s}", .{label});
        try self.syncPreview();
    }

    // ------------------------------------------------------------------------
    // Tier 1: Edit <-> Playtest Toggle
    // ------------------------------------------------------------------------

    pub fn togglePlaytest(self: *EditorHost) !void {
        switch (self.submode) {
            .edit => try self.enterPlaytest(),
            .playtest => try self.exitPlaytest(),
        }
    }

    pub fn enterPlaytest(self: *EditorHost) !void {
        if (self.submode == .playtest) return;

        var conv = try adapter.levelToHoleSpec(self.allocator, &self.editor.level);
        defer conv.deinit(self.allocator);

        if (conv.hole == null) {
            const first_msg = if (conv.report.diagnostics.items.len > 0)
                conv.report.diagnostics.items[0].message
            else
                "level has validation errors";
            self.setStatus(true, "Cannot Playtest ({d} error(s)): {s}", .{
                conv.report.errorCount(),
                first_msg,
            });
            return;
        }

        const hole = conv.hole.?;
        self.current_hole_spec = hole;
        try self.preview_game.startPracticeSpec(hole);

        if (self.pinned_shot.enabled) {
            try self.preview_game.setSniperPose(.{
                .aim_angle = self.pinned_shot.angle,
                .power = self.pinned_shot.power,
            });
        }

        self.submode = .playtest;
        self.setStatus(false, "Playtesting unsaved level — press Tab or Edit to return.", .{});
    }

    pub fn exitPlaytest(self: *EditorHost) !void {
        if (self.submode == .edit) return;
        self.submode = .edit;
        self.synced_revision = 0;
        self.synced_preview_time = -1.0;
        try self.syncPreview();
        self.setStatus(false, "Returned to Edit mode (document preserved).", .{});
    }

    pub fn replayPlaytest(self: *EditorHost) !void {
        if (self.submode != .playtest) return;
        _ = try self.preview_game.replayHole();
        if (self.pinned_shot.enabled) {
            try self.preview_game.setSniperPose(.{
                .aim_angle = self.pinned_shot.angle,
                .power = self.pinned_shot.power,
            });
        }
    }

    // ------------------------------------------------------------------------
    // Tier 2: Live Pinned Test-Shot Trajectory
    // ------------------------------------------------------------------------

    pub fn setPinnedShot(self: *EditorHost, shot: PinnedShot) void {
        self.pinned_shot = .{
            .enabled = shot.enabled,
            .angle = std.math.clamp(shot.angle, types.AIM_MIN_ANGLE, types.AIM_MAX_ANGLE),
            .power = std.math.clamp(shot.power, 0.0, 1.0),
            .start_t = std.math.clamp(shot.start_t, 0.0, 60.0),
        };
        self.pinned_shot_dirty = true;
    }

    pub fn recomputePinnedTrajectory(self: *EditorHost) void {
        if (!self.pinned_shot.enabled) {
            self.pinned_sim = .{};
            self.pinned_shot_dirty = false;
            return;
        }
        var bufs: physics.FieldBuffers = .{};
        const field = physics.packHoleBodies(&self.current_hole_spec, types.GravityParams.defaults, &bufs);
        const sniper_pos: types.Vec2 = .{
            .x = types.SNIPER_RAIL_X,
            .y = self.current_hole_spec.tee_y,
        };
        const start_pos = physics.muzzlePosition(sniper_pos, self.pinned_shot.angle);
        const speed = types.launchSpeedFromPower(self.pinned_shot.power);
        const start_vel = types.Vec2.fromAngle(self.pinned_shot.angle, speed);

        self.pinned_sim = physics.simulateShot(
            start_pos,
            start_vel,
            self.pinned_shot.start_t,
            field,
            .{ .record_points = true },
        );
        self.pinned_sim_revision = self.editor.revision;
        self.pinned_shot_dirty = false;
    }

    // ------------------------------------------------------------------------
    // Tier 3: On-Demand Solvability Verification
    // ------------------------------------------------------------------------

    pub fn checkSolvable(self: *EditorHost) !void {
        var conv = try adapter.levelToHoleSpec(self.allocator, &self.editor.level);
        defer conv.deinit(self.allocator);

        if (conv.hole == null) {
            self.solver_status = .unsolvable;
            self.solver_revision = self.editor.revision;
            self.setStatus(true, "Level invalid ({d} error(s)) — fix errors before checking solvability.", .{
                conv.report.errorCount(),
            });
            return;
        }

        const hole = conv.hole.?;
        self.solver_revision = self.editor.revision;
        if (course.findWinningShot(&hole, .{})) |win| {
            self.solver_status = .{ .solvable = win };
            self.setStatus(false, "Solvable! Angle {d:.2} rad, Power {d}%, Bounces {d}, Warps {d}", .{
                win.angle,
                @as(u32, @intFromFloat(@round(win.power * 100.0))),
                win.bounces,
                win.warps,
            });
        } else {
            self.solver_status = .unsolvable;
            self.setStatus(true, "No deterministic winning shot found on current layout.", .{});
        }
    }

    pub fn pinSolverWinningShot(self: *EditorHost) void {
        switch (self.solver_status) {
            .solvable => |win| {
                self.setPinnedShot(.{
                    .enabled = true,
                    .angle = win.angle,
                    .power = win.power,
                    .start_t = win.start_t,
                });
                self.recomputePinnedTrajectory();
                self.setStatus(false, "Pinned winning shot (t={d:.1}s, angle={d:.2}, pwr={d}%).", .{
                    win.start_t,
                    win.angle,
                    @as(u32, @intFromFloat(@round(win.power * 100.0))),
                });
            },
            else => {},
        }
    }

    // ------------------------------------------------------------------------
    // Per-Frame Update & Preview Sync
    // ------------------------------------------------------------------------

    pub fn updateEdit(
        self: *EditorHost,
        input: ui_input.EditorInput,
        viewport_phys: zlevel.core.ViewportRect,
        ui_blocked: bool,
        dt: f32,
    ) !void {
        if (input.key_save) {
            self.save_requested = true;
        }
        if (input.key_toggle_playtest) {
            try self.togglePlaytest();
            return;
        }

        const pointer: zlevel.format.Vec2 = .{ .x = input.mouse_pos.x, .y = input.mouse_pos.y };
        const in_vp = !ui_blocked and viewport_phys.contains(pointer);

        const canvas_input: zlevel.core.CanvasInput = .{
            .viewport = viewport_phys,
            .pointer_screen = pointer,
            .pointer_in_viewport = in_vp,
            .left_down = input.left_down and (!ui_blocked or self.editor.drag != .none),
            .left_pressed = input.left_pressed and in_vp,
            .left_released = input.left_released,
            .right_down = input.right_down and (!ui_blocked or self.editor.drag != .none),
            .right_pressed = input.right_pressed and in_vp,
            .right_released = input.right_released,
            .middle_down = input.middle_down and (!ui_blocked or self.editor.drag != .none),
            .middle_pressed = input.middle_pressed and in_vp,
            .middle_released = input.middle_released,
            .wheel_y = if (in_vp) input.wheel_y else 0.0,
            .shift_down = input.shift_down,
            .ctrl_down = input.ctrl_down,
            .alt_down = input.alt_down,
            .space_down = input.space_down,
            .key_escape = input.key_escape,
            .key_delete = input.key_delete,
            .key_undo = input.key_undo,
            .key_redo = input.key_redo,
            .key_duplicate = input.key_duplicate,
            .key_reset_view = input.key_reset_view,
            .key_toggle_grid = input.key_toggle_grid,
            .key_toggle_snap = input.key_toggle_snap,
            .dt = dt,
        };

        try self.editor.update(canvas_input);
        try self.syncPreview();
    }

    pub fn updatePlaytest(
        self: *EditorHost,
        sim_input: gravity_sniper.components.SimInput,
        toggle_playtest: bool,
        dt: f32,
    ) !void {
        if (toggle_playtest) {
            try self.exitPlaytest();
            return;
        }
        if (self.preview_game.runState().phase == .hole_clear) {
            // Allow quick replay during playtest via R (abort_shot) or fire
            if (sim_input.abort_shot) {
                try self.replayPlaytest();
            }
            return;
        }
        self.preview_game.setInput(sim_input);
        _ = try self.preview_game.stepFrame(dt);
    }

    pub fn syncPreview(self: *EditorHost) !void {
        if (self.submode != .edit) return;

        const rev_changed = self.synced_revision != self.editor.revision;
        const time_changed = @abs(self.synced_preview_time - self.editor.preview_time) > 1e-4;

        if (rev_changed) {
            // Single-source conversion + combined-limit validation (matching Playtest & Solver)
            var conv = try adapter.levelToHoleSpec(self.allocator, &self.editor.level);
            defer conv.deinit(self.allocator);

            self.current_hole_spec = conv.preview_hole;
            self.validation_errors = conv.report.errorCount();
            try self.preview_game.startPracticeSpec(self.current_hole_spec);
            if (self.pinned_shot.enabled) {
                try self.preview_game.setSniperPose(.{
                    .aim_angle = self.pinned_shot.angle,
                    .power = self.pinned_shot.power,
                });
            }

            self.synced_revision = self.editor.revision;
            self.pinned_shot_dirty = true;
        }

        if (rev_changed or time_changed) {
            try self.preview_game.syncMotionPreviewAt(self.editor.preview_time);
            self.synced_preview_time = self.editor.preview_time;
        }

        if (self.pinned_shot_dirty or self.pinned_sim_revision != self.editor.revision) {
            self.recomputePinnedTrajectory();
            if (self.pinned_shot.enabled) {
                try self.preview_game.setSniperPose(.{
                    .aim_angle = self.pinned_shot.angle,
                    .power = self.pinned_shot.power,
                });
            }
        }

        const next_key = GizmoCacheKey.fromEditor(&self.editor);
        if (self.last_gizmo_key == null or !self.last_gizmo_key.?.eql(next_key)) {
            try zlevel.core.buildGizmos(self.allocator, &self.editor, &self.gizmos);
            self.last_gizmo_key = next_key;
        }
    }
};

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

test "EditorHost Tier 1/2/3: Edit <-> Playtest preservation, live pinned trajectory, and solvability check" {
    if (comptime !ENABLED) return;

    const alloc = testing.allocator;
    var host = try EditorHost.init(alloc);
    defer host.deinit();

    // Load Hole 1 (single Black Hole + Target)
    try host.loadShippedHole(1);
    try testing.expectEqual(SubMode.edit, host.submode);
    try testing.expectEqual(@as(usize, 0), host.validation_errors);

    // Tier 3: Check Solvable finds a winning shot on Hole 1 and can pin it
    try host.checkSolvable();
    try testing.expect(host.solver_status == .solvable);
    try testing.expect(host.isSolverFresh());
    host.pinSolverWinningShot();
    try testing.expectEqual(types.ShotOutcome.hit_target, host.pinned_sim.outcome);
    try testing.expect(host.pinned_sim.point_count >= 2);
    const winning_final_pos = host.pinned_sim.final_pos;

    // Tier 2: Moving the Black Hole immediately updates the live pinned trajectory
    var bh_id: ?zlevel.format.EntityId = null;
    for (host.editor.level.entities.items) |*e| {
        if (std.mem.eql(u8, e.kind, "black_hole")) {
            bh_id = e.id;
            break;
        }
    }
    try testing.expect(bh_id != null);
    host.editor.selectEntity(bh_id.?);
    try host.editor.beginEditTransaction();
    host.editor.level.findEntityMut(bh_id.?).?.pos.y += 120.0;
    _ = try host.editor.commitEditTransaction();
    try host.syncPreview();

    try testing.expect(host.editor.isDirty());
    try testing.expect(!host.isSolverFresh());
    // Trajectory deflected significantly from original winning endpoint
    try testing.expect(host.pinned_sim.final_pos.dist(winning_final_pos) > 5.0);

    // Tier 1: Enter Playtest on unsaved edits, fire a shot, exit Playtest -> document & selection intact!
    const pre_rev = host.editor.revision;
    const pre_sel = host.editor.selected_id;
    const pre_undo_count = host.editor.history.undoCount();

    try host.enterPlaytest();
    try testing.expectEqual(SubMode.playtest, host.submode);
    try host.updatePlaytest(.{ .fire = true }, false, types.FIXED_DT);
    try host.updatePlaytest(.{}, false, types.FIXED_DT);
    try testing.expectEqual(@as(u32, 1), host.preview_game.runState().strokes_this_hole);

    try host.exitPlaytest();
    try testing.expectEqual(SubMode.edit, host.submode);
    try testing.expectEqual(pre_rev, host.editor.revision);
    try testing.expectEqual(pre_sel, host.editor.selected_id);
    try testing.expectEqual(pre_undo_count, host.editor.history.undoCount());
    try testing.expect(host.editor.isDirty());

    // Tier 3 negative case: seal off the arena with a full-height indestructible wall -> unsolvable
    const wall_id = (try host.editor.placeEntityAt("block", .{ .x = 300.0, .y = 360.0 }, true)).?;
    host.editor.level.findEntityMut(wall_id).?.shape = .{ .rect = .{ .half_w = 24.0, .half_h = 360.0 } };
    host.editor.bumpRevision();
    try host.syncPreview();
    try host.checkSolvable();
    try testing.expect(host.solver_status == .unsolvable);
}

test "EditorHost.handleEvents coalesces inspector drag transactions and status bar matches combined MAX_WELLS validation" {
    if (comptime !ENABLED) return;

    const alloc = testing.allocator;
    var host = try EditorHost.init(alloc);
    defer host.deinit();

    // 1. Coalesced inspector slider drag via typed EditorEvents -> single Undo step
    var bh_id: zlevel.format.EntityId = 0;
    for (host.editor.level.entities.items) |*e| {
        if (std.mem.eql(u8, e.kind, "black_hole")) bh_id = e.id;
    }
    try testing.expect(bh_id != 0);
    const orig_x = host.editor.level.findEntity(bh_id).?.pos.x;
    host.editor.selectEntity(bh_id);
    host.editor.markSaved();
    const undo_before = host.editor.history.undoCount();

    try host.handleEvents(&.{
        .{ .inspector_drag_state = true },
        .{ .set_selected_pos_x = orig_x + 25.0 },
        .{ .set_selected_pos_x = orig_x + 60.0 },
        .{ .inspector_drag_state = false },
    });
    try testing.expectEqual(undo_before + 1, host.editor.history.undoCount());
    try testing.expectApproxEqAbs(orig_x + 60.0, host.editor.level.findEntity(bh_id).?.pos.x, 1e-3);

    try host.handleEvents(&.{.undo});
    try testing.expectApproxEqAbs(orig_x, host.editor.level.findEntity(bh_id).?.pos.x, 1e-3);
    try testing.expect(!host.editor.isDirty());

    // 2. Combined black_hole + white_hole > MAX_WELLS surfaces in status bar `validation_errors`
    //    (matching enterPlaytest rejection, not silently reporting 0 ERR).
    for (0..types.MAX_WELLS) |i| {
        const kind: []const u8 = if (i % 2 == 0) "black_hole" else "white_hole";
        _ = try host.editor.placeEntityAt(kind, .{ .x = 220.0 + @as(f32, @floatFromInt(i)) * 60.0, .y = 200.0 }, true);
    }
    try host.syncPreview();
    try testing.expect(host.validation_errors > 0);
    try host.enterPlaytest();
    try testing.expectEqual(SubMode.edit, host.submode);
}
