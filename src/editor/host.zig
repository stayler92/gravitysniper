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
const zrend = @import("zrend");
const editor_overlay = @import("../game_render/editor_overlay.zig");
const ui_input = @import("../ui/input.zig");
const editor_contract = @import("../ui/editor_contract.zig");
const zstorage = @import("zstorage");
const content_storage = @import("../platform/content_storage.zig");
const reference_clear_storage = @import("../platform/reference_clear_storage.zig");
const FileActions = @import("file_actions.zig");
const inspector_events = @import("inspector_events.zig");
const library_mod = @import("library.zig");
const solver_worker = @import("solver_worker.zig");

const types = gravity_sniper.types;
const physics = gravity_sniper.physics;
const course = gravity_sniper.course;
const adapter = gravity_sniper.level_adapter;
const sim_rc = gravity_sniper.reference_clear;

pub const ENABLED: bool = app_build_options.enable_editor;

pub const SubMode = editor_contract.SubMode;
pub const EditorOverlay = editor_contract.EditorOverlay;
pub const PinnedShot = editor_contract.PinnedShot;
pub const SolverSummary = editor_contract.SolverSummary;
pub const ExplorerItem = editor_contract.ExplorerItem;
pub const EditorView = editor_contract.EditorView;
pub const EditorEvent = editor_contract.EditorEvent;
pub const EditorLibrary = library_mod.EditorLibrary;

pub const SolverStatus = union(enum) {
    unchecked: void,
    solvable: course.WinningShot,
    unsolvable: void,
};

pub const PlaytestRecorder = if (!ENABLED) struct {} else struct {
    hole_start_tick: u64 = 0,
    last_event_seq: u64 = 0,
    shots: sim_rc.ReferenceClear = .empty,
    had_abort: bool = false,
    overflowed: bool = false,
    saved_for_attempt: bool = false,

    pub fn reset(self: *PlaytestRecorder, game: *const gravity_sniper.Game) void {
        var max_seq: u64 = 0;
        for (game.renderSnapshot().eventSlice()) |ev| {
            if (ev.seq > max_seq) max_seq = ev.seq;
        }
        self.* = .{
            .hole_start_tick = game.stageClock().tick,
            .last_event_seq = max_seq,
        };
    }

    pub fn clear(self: *PlaytestRecorder) void {
        self.* = .{};
    }

    pub fn observe(self: *PlaytestRecorder, snap: *const gravity_sniper.RenderSnapshot) void {
        for (snap.eventSlice()) |ev| {
            if (ev.seq <= self.last_event_seq) continue;
            self.last_event_seq = ev.seq;
            switch (ev.payload) {
                .shot_fired => |sf| {
                    const rel_tick: u32 = if (sf.tick >= self.hole_start_tick)
                        @intCast(@min(sf.tick - self.hole_start_tick, std.math.maxInt(u32)))
                    else
                        0;
                    self.shots.push(sim_rc.ReferenceShot.fromRadians(
                        sf.aim_angle,
                        sf.power,
                        rel_tick,
                    )) catch {
                        self.overflowed = true;
                    };
                },
                .impact => |imp| {
                    if (imp.outcome == .aborted) {
                        self.had_abort = true;
                    }
                },
                else => {},
            }
        }
    }
};

/// Simulation buffers shared by two entity kinds. The generic schema only limits each
/// kind, so copies are also checked against the capacity both kinds draw from.
const SHARED_CAPACITIES = if (!ENABLED) .{} else [_]zlevel.core.SharedCapacity{
    .{ .kinds = &.{ "black_hole", "white_hole" }, .max_count = types.MAX_WELLS },
    .{ .kinds = &.{ "accelerator", "decelerator" }, .max_count = types.MAX_SPEED_ZONES },
};

const GizmoCacheKey = if (!ENABLED) struct {} else struct {
    revision: u64 = 0,
    selection_revision: u64 = 0,
    /// Covers every in-progress gesture visual: marquee corners, drawn geometry, state.
    gesture_revision: u64 = 0,
    preview_time: f32 = -1.0,
    view_scale: f32 = 1.0,
    hovered_id: ?zlevel.format.EntityId = null,
    hovered_handle: ?zlevel.core.HandleKind = null,
    /// Schema-owned kind name while the Place tool is active.
    place_kind: ?[]const u8 = null,
    cursor_in_viewport: bool = false,
    cursor_bypass_snap: bool = false,
    cursor_world: zlevel.format.Vec2 = .{},
    grid_visible: bool = true,
    grid_spacing: f32 = 20.0,

    fn fromEditor(ed: *const zlevel.core.Editor) @This() {
        return .{
            .revision = ed.revision,
            .selection_revision = ed.selection.revision,
            .gesture_revision = ed.gesture_revision,
            .preview_time = ed.preview_time,
            .view_scale = ed.view_scale,
            .hovered_id = ed.hovered_id,
            .hovered_handle = ed.hovered_handle,
            .place_kind = switch (ed.tool) {
                .place => |kind| kind,
                .select => null,
            },
            .cursor_in_viewport = ed.cursor_in_viewport,
            .cursor_bypass_snap = if (ed.tool == .place) ed.cursor_bypass_snap else false,
            .cursor_world = if (ed.tool == .place) ed.cursor_world else .{},
            .grid_visible = ed.camera.grid_visible,
            .grid_spacing = ed.camera.grid_spacing,
        };
    }

    fn eql(a: @This(), b: @This()) bool {
        return a.revision == b.revision and
            a.selection_revision == b.selection_revision and
            a.gesture_revision == b.gesture_revision and
            @abs(a.preview_time - b.preview_time) <= 1e-4 and
            @abs(a.view_scale - b.view_scale) <= 1e-5 and
            a.hovered_id == b.hovered_id and
            a.hovered_handle == b.hovered_handle and
            samePlaceKind(a.place_kind, b.place_kind) and
            a.cursor_in_viewport == b.cursor_in_viewport and
            a.cursor_bypass_snap == b.cursor_bypass_snap and
            a.cursor_world.approxEql(b.cursor_world, 1e-3) and
            a.grid_visible == b.grid_visible and
            @abs(a.grid_spacing - b.grid_spacing) <= 1e-3;
    }

    fn samePlaceKind(a: ?[]const u8, b: ?[]const u8) bool {
        if (a == null or b == null) return a == null and b == null;
        return std.mem.eql(u8, a.?, b.?);
    }
};

pub const EditorHost = if (!ENABLED) struct {} else struct {
    allocator: std.mem.Allocator,
    store: content_storage.Store,
    editor: zlevel.core.Editor,
    gizmos: zlevel.core.GizmoList = .{},
    preview_game: gravity_sniper.Game,

    submode: SubMode = .edit,
    /// A canvas gesture owned the pointer this frame, including the frame it was released.
    canvas_captured: bool = false,
    synced_revision: u64 = 0,
    synced_preview_time: f32 = -1.0,
    last_gizmo_key: ?GizmoCacheKey = null,
    current_hole_spec: types.HoleSpec = .{},

    active_file_path: ?[]u8 = null,
    overlay: EditorOverlay = .none,
    library: EditorLibrary = .{},
    catalog_dirty: bool = false,
    exit_requested: bool = false,
    quit_requested: bool = false,
    files: FileActions = .{},

    // Tier 1: Playtest committed-shot recording for verified reference clears
    playtest_recorder: PlaytestRecorder = .{},

    // Tier 2: Live Pinned Test-Shot trajectory
    pinned_shot: PinnedShot = .{},
    pinned_sim: physics.ShotSimResult = .{},
    pinned_sim_revision: u64 = 0,
    pinned_shot_dirty: bool = true,

    // Tier 3: On-Demand Asynchronous Solvability Check
    solver: solver_worker.AsyncSolver,
    solver_status: SolverStatus = .unchecked,
    solver_revision: u64 = 0,

    // Diagnostics & status bar feedback
    validation_errors: usize = 0,
    status_buf: [192]u8 = @splat(0),
    status_len: usize = 0,
    status_is_error: bool = false,

    pub fn init(store: content_storage.Store) !EditorHost {
        const allocator = store.allocator;
        var host: EditorHost = blk: {
            var ed = try zlevel.core.Editor.init(allocator, &adapter.SCHEMA);
            errdefer ed.deinit();
            ed.shared_capacities = &SHARED_CAPACITIES;

            var starter = try adapter.createStarterLevel(allocator);
            defer starter.deinit(allocator);
            try ed.loadLevel(&starter);

            var pgame = try gravity_sniper.Game.init(allocator, .{});
            errdefer pgame.deinit();

            break :blk .{
                .allocator = allocator,
                .store = store,
                .editor = ed,
                .gizmos = .{},
                .preview_game = pgame,
                .solver = solver_worker.AsyncSolver.init(allocator, store.io),
            };
        };
        errdefer host.deinit();
        host.setStatus(false, "Ready — open Explorer to browse levels, or place entities.", .{});
        try host.syncPreview();
        try host.refreshLibrary();
        return host;
    }

    pub fn deinit(self: *EditorHost) void {
        self.solver.deinit();
        if (self.active_file_path) |p| self.allocator.free(p);
        self.files.deinit(self.allocator);
        self.library.deinit();
        self.gizmos.deinit(self.allocator);
        self.preview_game.deinit();
        self.editor.deinit();
        self.* = undefined;
    }

    pub fn refreshLibrary(self: *EditorHost) !void {
        try self.library.refresh(self.store);
        self.warnIfSharedId();
    }

    fn warnIfSharedId(self: *EditorHost) void {
        const path = self.active_file_path orelse return;
        if (self.library.duplicateWarning(path)) |warning| self.setStatus(false, "{s}", .{warning});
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
        if (self.solver.isRunning()) return .solving;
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
            .selected_id = self.editor.selection.primary(),
            .selected_ids = self.editor.selection.slice(),
            .canvas_captured = self.canvas_captured,
            .camera = self.editor.camera,
            .preview_time = self.editor.preview_time,
            .preview_playing = self.editor.preview_playing,
            .has_motion = self.hasMotion(),
            .cursor_world = self.editor.cursor_world,
            .is_dirty = self.editor.isDirty(),
            .can_undo = self.editor.canUndo(),
            .can_redo = self.editor.canRedo(),
            .clipboard = self.editor.clipboard.entities.items,
            .shared_capacities = self.editor.shared_capacities,
            .playtest_strokes = rs.strokes_this_hole,
            .playtest_par = self.current_hole_spec.par,
            .playtest_cleared = rs.phase == .hole_clear,
            .playtest_can_save_clear = self.clearBlockReason() == null,
            .playtest_clear_saved = self.playtest_recorder.saved_for_attempt,
            .active_file_path = self.active_file_path,
            .overlay = self.overlay,
            .generation = self.library.generation,
            .entries = self.library.entries,
            .has_file_clipboard = self.files.clipboard != null,
            .naming_save = self.files.naming_save,
            .field_error = self.files.field_error,
            .deletion = if (self.files.deletion) |d| d.view else null,
            .tree_change = self.files.change,
            .pinned_shot = self.pinned_shot,
            .pinned_outcome = self.pinned_sim.outcome,
            .pinned_bounces = self.pinned_sim.bounces_total,
            .pinned_warps = self.pinned_sim.warps_total,
            .solver_summary = self.solverSummary(),
            .solver_progress_pct = self.solver.progressPercent(),
            .validation_errors = self.validation_errors,
            .status_text = self.statusText(),
            .status_is_error = self.status_is_error,
            .inspector_dragging = self.editor.history.hasActiveTransaction() and self.editor.drag == .none,
        };
    }

    /// Dispatches typed `EditorEvent` intents emitted by the Clay UI layer and syncs preview state.
    pub fn handleEvents(self: *EditorHost, events: []const EditorEvent) !void {
        if (events.len == 0) return;
        // Resolve path intents against their displayed generation before explicit refresh.
        var refresh = false;
        for (events) |ev| {
            if (ev == .refresh_library) {
                refresh = true;
            } else try self.handleEvent(ev);
        }
        if (refresh) try self.handleEvent(.refresh_library);
        try self.syncPreview();
    }

    pub fn handleEvent(self: *EditorHost, ev: EditorEvent) !void {
        if (self.exit_requested) return;
        if (self.files.naming_save and ev != .respond and !(ev == .file and ev.file.action == .save_as)) return;
        if ((self.overlay == .unsaved or self.overlay == .deletion) and ev != .respond) return;
        switch (ev) {
            .file, .metadata, .save_level, .respond, .exit_editor, .quit_editor, .refresh_library => {
                self.files.field_error = null;
                self.documentEvent(ev) catch |err| {
                    if (ev == .file or ev == .metadata) self.files.field_error = FileActions.errorMessage(err);
                    self.setStatus(true, "{s} failed: {s}", .{ if (ev == .file) @tagName(ev.file.action) else @tagName(ev), FileActions.errorMessage(err) });
                };
            },
            .open_menu => try self.openMenu(),
            .close_menu => if (self.overlay == .menu) {
                self.overlay = .none;
            },

            .enter_playtest => try self.enterPlaytest(),
            .exit_playtest => try self.exitPlaytest(),
            .replay_playtest => try self.replayPlaytest(),
            .save_reference_clear => try self.savePlaytestReferenceClear(),

            .undo => _ = try self.editor.undo(),
            .redo => _ = try self.editor.redo(),
            .toggle_grid => self.editor.camera.grid_visible = !self.editor.camera.grid_visible,
            .toggle_snap => self.editor.camera.grid_snap = !self.editor.camera.grid_snap,
            .fit_view => self.editor.camera.fitToBounds(self.editor.level.bounds),
            .set_grid_spacing => |sp| self.editor.camera.grid_spacing = std.math.clamp(sp, 4.0, 200.0),
            .toggle_preview_playing => if (self.hasMotion()) self.editor.togglePreviewPlaying(),
            .reset_preview_time => self.editor.resetPreviewTime(),
            .set_preview_time => |t| {
                self.editor.preview_playing = false;
                self.editor.setPreviewTime(t);
            },

            .check_solvable => try self.startSolveCheck(),
            .cancel_solvable => self.cancelSolveCheck(),
            .pin_solver_winning_shot => self.pinSolverWinningShot(),
            .set_pinned_shot => |shot| self.setPinnedShot(shot),

            .set_select_tool => self.editor.setSelectTool(),
            .set_place_tool => |kind| self.editor.setPlaceTool(kind),
            .select_entity => |id| self.editor.selectEntity(id),
            .select_all => try self.editor.selectAll(),
            .cut_selected => _ = try self.editor.cutSelected(),
            .paste_clipboard => _ = try self.editor.paste(),
            .copy_selected => _ = try self.editor.copySelected(),
            .duplicate_selected => _ = try self.editor.duplicateSelected(),
            .delete_selected => _ = try self.editor.deleteSelected(),
            .align_selected => |alignment| _ = try self.editor.alignSelected(alignment),

            .set_par => |next_par| _ = try self.editor.setMetaProp("par", .{ .int = next_par }),

            else => _ = try inspector_events.applyInspectorEvent(&self.editor, ev),
        }
    }

    fn documentEvent(self: *EditorHost, ev: EditorEvent) !void {
        switch (ev) {
            .file => |cmd| try self.files.file(self, cmd),
            .metadata => |edit| try FileActions.metadata(self, edit),
            .save_level => try self.files.save(self, null),
            .respond => |choice| try self.files.respond(self, choice),
            .exit_editor => try self.files.request(self, .exit),
            .quit_editor => try self.files.request(self, .quit),
            .refresh_library => try self.refreshLibrary(),
            else => unreachable,
        }
    }

    // ------------------------------------------------------------------------
    // Level Management (New / Load HoleSpec / Disk File Lifecycle)
    // ------------------------------------------------------------------------

    pub fn loadStarter(self: *EditorHost) !void {
        var starter = try adapter.createStarterLevel(self.allocator);
        defer starter.deinit(self.allocator);
        try self.applyLoadedLevel(&starter, null);
        self.setStatus(false, "Created new unsaved starter level.", .{});
    }

    pub fn loadHoleSpec(self: *EditorHost, hole: *const types.HoleSpec, label: []const u8) !void {
        var lvl = try adapter.holeSpecToLevel(self.allocator, hole);
        defer lvl.deinit(self.allocator);
        try self.applyLoadedLevel(&lvl, null);
        self.setStatus(false, "Loaded {s}", .{label});
    }

    /// Whether any entity in the active document moves.
    pub fn hasMotion(self: *const EditorHost) bool {
        for (self.editor.level.entities.items) |*ent| {
            if (ent.motion != .static) return true;
        }
        return false;
    }

    pub fn commitInspectorDragIfOpen(self: *EditorHost) !void {
        if (self.editor.history.hasActiveTransaction() and self.editor.drag == .none) {
            _ = try self.editor.commitEditTransaction();
        }
    }

    pub fn openMenu(self: *EditorHost) !void {
        if (self.submode != .edit) return;
        try self.commitInspectorDragIfOpen();
        self.overlay = .menu;
    }

    pub fn applyLoadedLevel(
        self: *EditorHost,
        loaded: *const zlevel.format.Level,
        file_path: ?[]const u8,
    ) !void {
        if (self.submode == .playtest) self.submode = .edit;
        self.playtest_recorder.clear();
        self.solver.cancel();
        self.overlay = .none;
        const path = if (file_path) |key| try self.allocator.dupe(u8, key) else null;
        self.editor.loadLevel(loaded) catch |err| {
            if (path) |key| self.allocator.free(key);
            return err;
        };
        if (self.active_file_path) |old| self.allocator.free(old);
        self.active_file_path = path;
        self.solver_status = .unchecked;
        self.pinned_shot = .{};
        self.pinned_shot_dirty = true;
        self.setStatus(false, "Loaded {s}", .{self.active_file_path orelse loaded.name});
        self.warnIfSharedId();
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

    fn applyPinnedPose(self: *EditorHost) !void {
        if (self.pinned_shot.enabled) {
            try self.preview_game.setSniperPose(.{
                .aim_angle = self.pinned_shot.angle,
                .power = self.pinned_shot.power,
            });
        }
    }

    pub fn enterPlaytest(self: *EditorHost) !void {
        if (self.submode == .playtest) return;

        // Finalize any open inspector drag transaction before entering Playtest
        try self.commitInspectorDragIfOpen();
        self.overlay = .none;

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
        try self.applyPinnedPose();
        self.playtest_recorder.reset(&self.preview_game);

        self.submode = .playtest;
        self.setStatus(false, "Playtesting — press Tab or Edit to return.", .{});
        self.warnIfSharedId();
    }

    pub fn exitPlaytest(self: *EditorHost) !void {
        if (self.submode == .edit) return;
        self.submode = .edit;
        self.playtest_recorder.clear();
        self.synced_revision = 0;
        self.synced_preview_time = -1.0;
        try self.syncPreview();
        self.setStatus(false, "Returned to Edit mode (document preserved).", .{});
    }

    pub fn replayPlaytest(self: *EditorHost) !void {
        if (self.submode != .playtest) return;
        _ = try self.preview_game.replayHole();
        try self.applyPinnedPose();
        self.playtest_recorder.reset(&self.preview_game);
    }

    fn clearBlockReason(self: *const EditorHost) ?[]const u8 {
        const rs = self.preview_game.runState();
        const recorder = &self.playtest_recorder;
        if (self.submode != .playtest or rs.phase != .hole_clear) return "Clear the hole in Playtest first.";
        if (self.active_file_path == null or self.editor.isDirty()) return "Save this level before saving a clear.";
        if (self.editor.level.id.len == 0) return "The level has an empty ID.";
        if (recorder.had_abort) return "Replay without aborting a shot.";
        if (recorder.overflowed or recorder.shots.count == 0 or recorder.shots.count != rs.strokes_this_hole)
            return "The recorded shots do not match the attempt.";
        if (rs.strokes_this_hole >= self.current_hole_spec.par) return "Clear the hole under par.";
        return null;
    }

    /// Verify quantized shots from the default pose before replacing this ID's entry.
    pub fn savePlaytestReferenceClear(self: *EditorHost) !void {
        if (self.clearBlockReason()) |reason| {
            self.setStatus(true, "Cannot save clear: {s}", .{reason});
            return;
        }

        const has_motion = sim_rc.holeHasMotion(&self.current_hole_spec);
        const candidate = self.playtest_recorder.shots.quantize(!has_motion);
        candidate.validate() catch |err| {
            self.setStatus(true, "Cannot save clear: invalid shot data ({s}).", .{@errorName(err)});
            return;
        };

        var verify_game = try gravity_sniper.Game.init(self.allocator, .{});
        defer verify_game.deinit();
        try verify_game.startPracticeSpec(self.current_hole_spec);

        const report = sim_rc.playReferenceClear(&verify_game, &candidate) catch |err| {
            switch (err) {
                error.MissedReleaseWindow => self.setStatus(
                    true,
                    "Verify failed: real controls from default pose cannot reach shot timing (disable pinned pose and replay).",
                    .{},
                ),
                error.SteerTimeout => self.setStatus(
                    true,
                    "Verify failed: replay steering timed out before reaching shot pose.",
                    .{},
                ),
                else => self.setStatus(true, "Verify failed: {s}", .{@errorName(err)}),
            }
            return;
        };

        if (report.phase != .hole_clear or report.strokes != candidate.count) {
            self.setStatus(
                true,
                "Verify failed: quantized replay from default pose did not clear ({t}, {d}/{d} shots).",
                .{ verify_game.runState().last_outcome, report.strokes, candidate.count },
            );
            return;
        }

        reference_clear_storage.upsertHole(
            self.store,
            self.editor.level.id,
            candidate,
        ) catch |err| {
            self.setStatus(true, "Failed to write reference_clears.json: {s}", .{@errorName(err)});
            return;
        };

        self.playtest_recorder.saved_for_attempt = true;
        self.setStatus(false, "Saved verified {d}-shot clear for '{s}'.", .{
            candidate.count,
            self.editor.level.id,
        });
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
        self.pinned_sim = physics.simulateFromTee(.{
            .tee_y = self.current_hole_spec.tee_y,
            .angle = self.pinned_shot.angle,
            .power = self.pinned_shot.power,
            .fire_time = self.pinned_shot.start_t,
        }, field, .{ .record_points = true });
        self.pinned_sim_revision = self.editor.revision;
        self.pinned_shot_dirty = false;
    }

    // ------------------------------------------------------------------------
    // Tier 3: On-Demand Asynchronous Solvability Verification
    // ------------------------------------------------------------------------

    /// Validates the current layout and launches a background solvability search
    /// on `self.solver` without blocking the main loop.
    pub fn startSolveCheck(self: *EditorHost) !void {
        var conv = try adapter.levelToHoleSpec(self.allocator, &self.editor.level);
        defer conv.deinit(self.allocator);

        if (conv.hole == null) {
            self.solver.cancel();
            self.solver_status = .unsolvable;
            self.solver_revision = self.editor.revision;
            self.setStatus(true, "Level invalid ({d} error(s)) — fix errors before checking solvability.", .{
                conv.report.errorCount(),
            });
            return;
        }

        const hole = conv.hole.?;
        try self.solver.start(self.editor.revision, hole, types.GravityParams.defaults);
        self.setStatus(false, "Solving in background...", .{});
    }

    /// Cancels an active background solvability search.
    pub fn cancelSolveCheck(self: *EditorHost) void {
        if (!self.solver.isRunning()) return;
        self.solver.cancel();
        self.setStatus(false, "Solvability check canceled.", .{});
    }

    /// Polls for a completed background solve and applies its result if it matches
    /// the current document revision.
    pub fn pollSolver(self: *EditorHost) void {
        const done = self.solver.poll() orelse return;
        self.applySolverCompletion(done);
    }

    /// Blocks until any in-flight background solve completes and applies its result.
    /// Useful for deterministic tests and headless tooling.
    pub fn waitForSolve(self: *EditorHost) void {
        const done = self.solver.waitForCompletion() orelse return;
        self.applySolverCompletion(done);
    }

    fn applySolverCompletion(self: *EditorHost, done: solver_worker.SolveCompletion) void {
        // Discard stale results if the level changed after the solve started.
        if (done.revision != self.editor.revision) return;
        self.solver_revision = done.revision;
        if (done.winning_shot) |win| {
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
    // Per-Frame Update, Overlay & Preview Sync
    // ------------------------------------------------------------------------

    /// Builds the read-only `EditorRenderOverlay` for `WorldPass` while in `.edit` submode.
    /// Returns `null` during `.playtest` so the playtest view matches normal gameplay.
    pub fn buildRenderOverlay(self: *const EditorHost) ?editor_overlay.EditorRenderOverlay {
        if (self.submode != .edit) return null;
        return .{
            .camera = self.editor.camera,
            .bounds = self.editor.level.bounds,
            .gizmos = self.gizmos.items.items,
            .pinned_trajectory = if (self.pinned_shot.enabled) .{
                .points = self.pinned_sim.pointSlice(),
                .outcome = self.pinned_sim.outcome,
                .final_pos = self.pinned_sim.final_pos,
            } else null,
        };
    }

    /// Consumes a pending editor exit request, exiting playtest cleanly if active.
    /// Returns `null` when no exit was requested, or `bool` indicating whether the
    /// on-disk course catalog changed and should be reloaded.
    pub fn consumeExit(self: *EditorHost) !?bool {
        if (!self.exit_requested) return null;
        self.exit_requested = false;
        if (self.submode == .playtest) try self.exitPlaytest();
        const reload_catalog = self.catalog_dirty;
        self.catalog_dirty = false;
        return reload_catalog;
    }

    /// Cancels any transient pointer drag or hover highlight and clears held playtest
    /// input when the editor scene is suspended beneath a modal overlay (e.g. Settings).
    pub fn cancelTransientInteraction(self: *EditorHost) void {
        if (self.editor.isCapturing()) {
            _ = self.editor.cancel();
        }
        self.canvas_captured = false;
        self.commitInspectorDragIfOpen() catch {};
        self.editor.hovered_id = null;
        self.editor.hovered_handle = null;
        self.editor.cursor_in_viewport = false;
        self.last_gizmo_key = null;
        self.preview_game.clearInput();
    }

    /// Convenience adapter accepting a physical `zrend.Rect` playfield slot so callers
    /// do not need to import `zlevel_editor.core.ViewportRect`.
    pub fn updateEditRect(
        self: *EditorHost,
        input: ui_input.EditorInput,
        slot: zrend.Rect,
        ui_blocked: bool,
        dt: f32,
    ) !void {
        try self.updateEdit(input, .{
            .x = slot.x,
            .y = slot.y,
            .w = slot.width,
            .h = slot.height,
        }, ui_blocked, dt);
    }

    pub fn updateEdit(
        self: *EditorHost,
        input: ui_input.EditorInput,
        viewport_phys: zlevel.core.ViewportRect,
        ui_blocked: bool,
        dt: f32,
    ) !void {
        const was_capturing = self.editor.isCapturing();
        self.canvas_captured = was_capturing;
        if (self.overlay != .none or self.files.naming_save) {
            if (input.key_escape) {
                self.files.cancel(self);
            }
            self.pollSolver();
            return;
        }
        // Saving or playtesting mid-gesture would capture an uncommitted document.
        if (input.key_save and !was_capturing) {
            try self.handleEvent(.save_level);
            return;
        }
        if (input.key_toggle_playtest and !was_capturing) {
            try self.togglePlaytest();
            return;
        }

        const pointer: zlevel.format.Vec2 = .{ .x = input.mouse_pos.x, .y = input.mouse_pos.y };
        const in_vp = !ui_blocked and viewport_phys.contains(pointer);
        // Widgets that own the pointer also own the keyboard; Escape always gets through.
        const keys = !ui_blocked;

        const canvas_input: zlevel.core.CanvasInput = .{
            .viewport = viewport_phys,
            .pointer_screen = pointer,
            .pointer_in_viewport = in_vp,
            .left_down = input.left_down and (!ui_blocked or was_capturing),
            .left_pressed = input.left_pressed and in_vp,
            .left_released = input.left_released,
            .right_down = input.right_down and (!ui_blocked or was_capturing),
            .right_pressed = input.right_pressed and in_vp,
            .right_released = input.right_released,
            .middle_down = input.middle_down and (!ui_blocked or was_capturing),
            .middle_pressed = input.middle_pressed and in_vp,
            .middle_released = input.middle_released,
            .wheel_y = if (in_vp) input.wheel_y else 0.0,
            .shift_down = input.shift_down,
            .ctrl_down = input.ctrl_down,
            .alt_down = input.alt_down,
            .space_down = input.space_down,
            .key_escape = input.key_escape,
            .key_delete = keys and input.key_delete,
            .key_undo = keys and input.key_undo,
            .key_redo = keys and input.key_redo,
            .key_duplicate = keys and input.key_duplicate,
            .key_reset_view = keys and input.key_reset_view,
            .key_toggle_grid = keys and input.key_toggle_grid,
            .key_toggle_snap = keys and input.key_toggle_snap,
            .key_select_all = keys and input.key_select_all,
            .key_copy = keys and input.key_copy,
            .key_cut = keys and input.key_cut,
            .key_paste = keys and input.key_paste,
            .key_select_tool = keys and input.key_select_tool,
            .palette_digit = if (keys) input.palette_digit else null,
            .nudge = if (keys) .{ .x = input.nudge.x, .y = input.nudge.y } else .{},
            .dt = dt,
        };

        const update_res = try self.editor.update(canvas_input);
        self.canvas_captured = was_capturing or self.editor.isCapturing();
        if (update_res.escape_unhandled) {
            try self.openMenu();
        }
        try self.syncPreview();
        self.pollSolver();
    }

    pub fn updatePlaytest(
        self: *EditorHost,
        sim_input: gravity_sniper.components.SimInput,
        action: ui_input.PlaytestAction,
        dt: f32,
    ) !void {
        self.pollSolver();
        switch (action) {
            .exit => return self.exitPlaytest(),
            .replay => return self.replayPlaytest(),
            .none => {},
        }
        if (self.preview_game.runState().phase == .hole_clear) {
            // Keep the rebound abort action available after a clear.
            if (sim_input.abort_shot) {
                try self.replayPlaytest();
            }
            return;
        }
        if (sim_input.abort_shot and self.preview_game.renderSnapshot().projectile.active) {
            self.playtest_recorder.had_abort = true;
        }
        self.preview_game.setInput(sim_input);
        _ = try self.preview_game.stepFrame(dt);
        self.playtest_recorder.observe(self.preview_game.renderSnapshot());
    }

    pub fn syncPreview(self: *EditorHost) !void {
        if (self.submode != .edit) return;

        const rev_changed = self.synced_revision != self.editor.revision;
        const time_changed = @abs(self.synced_preview_time - self.editor.preview_time) > 1e-4;

        if (rev_changed) {
            // Any document edit invalidates an in-flight solve for an older revision.
            if (self.solver.isRunning()) {
                self.solver.cancel();
            }

            // Single-source conversion + combined-limit validation (matching Playtest & Solver)
            var conv = try adapter.levelToHoleSpec(self.allocator, &self.editor.level);
            defer conv.deinit(self.allocator);

            self.current_hole_spec = conv.preview_hole;
            self.validation_errors = conv.report.errorCount();
            try self.preview_game.syncPreviewSpec(self.current_hole_spec);

            self.synced_revision = self.editor.revision;
            self.pinned_shot_dirty = true;
            if (!self.hasMotion()) self.editor.preview_playing = false;
        }

        if (rev_changed or time_changed) {
            try self.preview_game.syncMotionPreviewAt(self.editor.preview_time);
            self.synced_preview_time = self.editor.preview_time;
        }

        if (self.pinned_shot_dirty or self.pinned_sim_revision != self.editor.revision) {
            self.recomputePinnedTrajectory();
            try self.applyPinnedPose();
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

test "EditorHost Tier 1/2/3: Edit <-> Playtest preservation, live pinned trajectory, and async solvability check" {
    if (comptime !ENABLED) return;
    _ = solver_worker;
    _ = FileActions;
    _ = @import("content_authoring.zig");
    _ = library_mod;

    const alloc = testing.allocator;
    var mem = zstorage.MemoryBackend.init(alloc);
    defer mem.deinit();
    var host = try EditorHost.init(.{ .allocator = alloc, .io = testing.io, .backend = zstorage.backend(&mem) });
    defer host.deinit();

    // Load fixture Hole 1 (single Black Hole + Target)
    const hole1 = gravity_sniper.test_fixtures.holeByIndex(1);
    try host.loadHoleSpec(&hole1, "Test Hole 1");
    try testing.expectEqual(SubMode.edit, host.submode);
    try testing.expectEqual(@as(usize, 0), host.validation_errors);

    // Tier 3: Async solvability check finds a winning shot on Hole 1 and can pin it
    try host.startSolveCheck();
    host.waitForSolve();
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
    const events_before_move = host.activeSnapshot().eventSlice().len;
    host.editor.selectEntity(bh_id.?);
    try host.editor.beginEditTransaction();
    host.editor.level.findEntityMut(bh_id.?).?.pos.y += 120.0;
    _ = try host.editor.commitEditTransaction();
    try host.syncPreview();

    try testing.expect(host.editor.isDirty());
    try testing.expect(!host.isSolverFresh());
    // Moving entities in Edit mode updates the preview silently without emitting `.stage_loaded` cues.
    try testing.expectEqual(events_before_move, host.activeSnapshot().eventSlice().len);
    // Trajectory deflected significantly from original winning endpoint
    try testing.expect(host.pinned_sim.final_pos.dist(winning_final_pos) > 5.0);

    // Tier 1: Enter Playtest on unsaved edits, fire a shot, exit Playtest -> document & selection intact!
    const pre_rev = host.editor.revision;
    const pre_sel = host.editor.selection.primary();
    const pre_undo_count = host.editor.history.undoCount();

    try host.enterPlaytest();
    try testing.expectEqual(SubMode.playtest, host.submode);
    // Entering Playtest emits a single `.stage_loaded` cue.
    try testing.expect(host.activeSnapshot().eventSlice().len > events_before_move);
    try host.updatePlaytest(.{ .fire = true }, .none, types.FIXED_DT);
    try host.updatePlaytest(.{}, .none, types.FIXED_DT);
    try testing.expectEqual(@as(u32, 1), host.preview_game.runState().strokes_this_hole);

    try host.exitPlaytest();
    try testing.expectEqual(SubMode.edit, host.submode);
    try testing.expectEqual(pre_rev, host.editor.revision);
    try testing.expectEqual(pre_sel, host.editor.selection.primary());
    try testing.expectEqual(pre_undo_count, host.editor.history.undoCount());
    try testing.expect(host.editor.isDirty());

    // Tier 3 negative case: seal off the arena with a full-height indestructible wall -> unsolvable
    const wall_id = (try host.editor.placeEntityAt("block", .{ .x = 300.0, .y = 360.0 }, true)).?;
    host.editor.level.findEntityMut(wall_id).?.shape = .{ .rect = .{ .half_w = 24.0, .half_h = 360.0 } };
    host.editor.bumpRevision();
    try host.syncPreview();
    try host.startSolveCheck();
    host.waitForSolve();
    try testing.expect(host.solver_status == .unsolvable);

    // Tier 3 cancellation: editing while solving cancels stale background job cleanly
    try host.startSolveCheck();
    host.editor.bumpRevision();
    try host.syncPreview();
    try testing.expect(!host.solver.isRunning());
    try testing.expect(host.solverSummary() != .solving);
}

test "EditorHost.handleEvents coalesces inspector drag transactions and status bar matches combined MAX_WELLS validation" {
    if (comptime !ENABLED) return;

    const alloc = testing.allocator;
    var mem = zstorage.MemoryBackend.init(alloc);
    defer mem.deinit();
    var host = try EditorHost.init(.{ .allocator = alloc, .io = testing.io, .backend = zstorage.backend(&mem) });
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

test "EditorHost direct storage lifecycle: open, save, refresh and create leave campaign bytes unchanged" {
    if (comptime !ENABLED) return;

    const io = testing.io;
    const alloc = testing.allocator;

    var mem = zstorage.MemoryBackend.init(alloc);
    defer mem.deinit();
    const store: content_storage.Store = .{ .allocator = alloc, .io = io, .backend = zstorage.backend(&mem) };
    const nested = "a/nested.level.json";
    const campaign =
        \\{"schema_version":1,"chapters":[{"id":"one","name":"One","levels":["a/nested.level.json"]}]}
    ;
    try store.backend.writeAtomic(io, alloc, content_storage.CAMPAIGN, campaign);
    var starter = try adapter.createStarterLevel(alloc);
    defer starter.deinit(alloc);
    try starter.setId(alloc, "nested");
    try store.saveLevelJson(nested, &starter, .{});
    try store.backend.writeAtomic(io, alloc, "broken.level.json", "{ not valid json");

    var host = try EditorHost.init(store);
    defer host.deinit();
    try testing.expectEqual(3, host.library.entries.len);
    try testing.expect(!host.library.entries[2].valid);
    try host.handleEvents(&.{.{ .file = .{ .action = .open, .generation = host.library.generation, .path = "broken.level.json" } }});
    try testing.expect(host.status_is_error);
    try testing.expect(std.mem.indexOf(u8, host.statusText(), "InvalidJson") != null);

    // Ctrl+S starts first-save naming without publishing until confirmation.
    try host.handleEvents(&.{.{ .set_par = 5 }});
    try testing.expect(host.editor.isDirty());
    try testing.expect(host.active_file_path == null);

    try host.updateEdit(.{ .key_save = true }, .{ .x = 0, .y = 0, .w = 800, .h = 600 }, false, types.FIXED_DT);
    try testing.expect(host.files.naming_save);
    try host.handleEvents(&.{.{ .file = .{ .action = .save_as, .generation = host.library.generation, .value = "custom_01" } }});
    try testing.expect(!host.editor.isDirty());
    try testing.expect(host.catalog_dirty);
    try testing.expect(host.active_file_path != null);
    try testing.expectEqualStrings("custom_01", host.editor.level.id);

    // Verify saved JSON has matching id and updated par=5.
    var saved_level = try store.loadLevelJson(host.active_file_path.?);
    defer saved_level.deinit(alloc);
    try testing.expectEqualStrings("custom_01", saved_level.id);
    try testing.expectEqual(@as(i64, 5), saved_level.getIntMeta("par", 0));

    // Refresh changes the sort order, but the open event targets the displayed row.
    try store.saveLevelJson("0.level.json", &saved_level, .{});
    try host.handleEvents(&.{ .refresh_library, .{ .file = .{ .action = .open, .generation = host.library.generation, .path = nested } } });
    try testing.expectEqualStrings(nested, host.active_file_path.?);
    try host.handleEvents(&.{ .{ .set_par = 6 }, .save_level, .refresh_library });
    try testing.expect(!host.editor.isDirty());
    try testing.expectEqual(6, host.library.entries[1].par);
    try testing.expectEqualStrings(nested, host.active_file_path.?);
    try host.handleEvents(&.{.{ .file = .{ .action = .new_level, .generation = host.library.generation, .value = "custom_02" } }});
    try testing.expectEqualStrings("custom_02", host.editor.level.id);
    try host.handleEvents(&.{ .refresh_library, .{ .file = .{ .action = .open, .generation = host.library.generation, .path = nested } } });
    try testing.expectEqual(6, host.editor.level.getIntMeta("par", 0));
    try host.handleEvents(&.{.{ .file = .{ .action = .open, .generation = host.library.generation, .path = "custom_01.level.json" } }});
    for ([_][]const u8{ "0.level.json", "custom_01.level.json", "shared solution" }) |part| {
        try testing.expect(std.mem.indexOf(u8, host.statusText(), part) != null);
    }
    const unchanged = try store.backend.readAll(io, alloc, content_storage.CAMPAIGN, .{});
    defer alloc.free(unchanged);
    try testing.expectEqualStrings(campaign, unchanged);
    try host.handleEvents(&.{.exit_editor});
    try testing.expect((try host.consumeExit()).?);
}

test "End-to-end editor workflow: Hole 9 edit, live pinned arc, reflector handle, t>0 drag, playtest, solver, JSON save/reload, full pipeline" {
    if (comptime !ENABLED) return;

    const game_render = @import("../game_render/root.zig");
    const ui_fonts = @import("../ui/fonts.zig");
    const ui_shell = @import("../ui/shell.zig");
    const alloc = testing.allocator;

    var nb = zrend.NullBackend.init(alloc);
    defer nb.deinit();
    var proc_atlas = try game_render.ProceduralAtlas.init(alloc);
    defer proc_atlas.deinit(alloc);
    const font_tex = try nb.createTexture(.{ .width = 64, .height = 64, .pixels = &.{} });
    defer nb.destroyTexture(font_tex);

    var font_set = try ui_fonts.FontSet.initMonospace(alloc, font_tex, 1.0);
    defer font_set.deinit(alloc, null);
    ui_fonts.setActiveFonts(&font_set);
    defer ui_fonts.setActiveFonts(null);

    var pipe = try game_render.initGamePipeline(
        zrend.NullBackend,
        alloc,
        &nb,
        &proc_atlas,
        1280,
        800,
        game_render.headlessShaders(),
    );
    defer pipe.deinit(&nb);

    var ui = try ui_shell.UiShell.init(alloc, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();
    var vfx_state = game_render.VfxState.init();

    var mem = zstorage.MemoryBackend.init(alloc);
    defer mem.deinit();
    var host = try EditorHost.init(.{ .allocator = alloc, .io = testing.io, .backend = zstorage.backend(&mem) });
    defer host.deinit();
    host.editor.camera.grid_snap = false;

    // 1. Load fixture Hole 9 (Black Hole, White Hole, Reflector, Wormhole pair, orbiting Target)
    const hole9 = gravity_sniper.test_fixtures.holeByIndex(9);
    try host.loadHoleSpec(&hole9, "Test Hole 9");
    try host.startSolveCheck();
    host.waitForSolve();
    try testing.expect(host.solver_status == .solvable);
    host.pinSolverWinningShot();
    const orig_arc_end = host.pinned_sim.final_pos;

    {
        const ed_view = host.buildUiView();
        ui.beginFrame(.{ .width = 1280, .height = 800 }, .{}, 1);
        ui_shell.screens.editor.build(&ui, ed_view);
        ui.endFrame(.{});
    }
    const pf = ui.playfieldBoxPhysical().?;
    const vp: zlevel.core.ViewportRect = .{ .x = pf.x, .y = pf.y, .w = pf.width, .h = pf.height };

    // 2. Drag Black Hole via synthetic canvas pointer events and verify live pinned trajectory bends
    var bh_id: zlevel.format.EntityId = 0;
    var ref_id: zlevel.format.EntityId = 0;
    var tgt_id: zlevel.format.EntityId = 0;
    for (host.editor.level.entities.items) |*e| {
        if (std.mem.eql(u8, e.kind, "black_hole")) bh_id = e.id;
        if (std.mem.eql(u8, e.kind, "reflector")) ref_id = e.id;
        if (std.mem.eql(u8, e.kind, "target")) tgt_id = e.id;
    }
    try testing.expect(bh_id != 0 and ref_id != 0 and tgt_id != 0);

    const bh_s0 = host.editor.camera.worldToScreen(host.editor.level.findEntity(bh_id).?.pos, vp, host.editor.level.bounds);
    const bh_s1 = host.editor.camera.worldToScreen(host.editor.level.findEntity(bh_id).?.pos.add(.{ .x = 0, .y = 90 }), vp, host.editor.level.bounds);
    try host.updateEdit(.{ .mouse_pos = .{ .x = bh_s0.x, .y = bh_s0.y }, .left_down = true, .left_pressed = true }, vp, false, types.FIXED_DT);
    try host.updateEdit(.{ .mouse_pos = .{ .x = bh_s1.x, .y = bh_s1.y }, .left_down = true }, vp, false, types.FIXED_DT);
    try host.updateEdit(.{ .mouse_pos = .{ .x = bh_s1.x, .y = bh_s1.y }, .left_released = true }, vp, false, types.FIXED_DT);
    try testing.expect(host.pinned_sim.final_pos.dist(orig_arc_end) > 5.0);

    // 3. Edit Reflector endpoint handle (rotates & resizes reflector)
    host.editor.selectEntity(ref_id);
    const ref_before = host.editor.level.findEntity(ref_id).?.*;
    const ref_handles = zlevel.core.handles.computeHandles(&ref_before, 0.0, 1.0);
    var end_world: zlevel.format.Vec2 = .{};
    for (ref_handles.slice()) |h| {
        if (h.kind == .segment_end) end_world = h.world_pos;
    }
    const ref_s0 = host.editor.camera.worldToScreen(end_world, vp, host.editor.level.bounds);
    const ref_s1 = host.editor.camera.worldToScreen(end_world.add(.{ .x = 30, .y = -25 }), vp, host.editor.level.bounds);
    try host.updateEdit(.{ .mouse_pos = .{ .x = ref_s0.x, .y = ref_s0.y }, .left_down = true, .left_pressed = true }, vp, false, types.FIXED_DT);
    try host.updateEdit(.{ .mouse_pos = .{ .x = ref_s1.x, .y = ref_s1.y }, .left_down = true }, vp, false, types.FIXED_DT);
    try host.updateEdit(.{ .mouse_pos = .{ .x = ref_s1.x, .y = ref_s1.y }, .left_released = true }, vp, false, types.FIXED_DT);
    try testing.expect(@abs(host.editor.level.findEntity(ref_id).?.rot - ref_before.rot) > 0.01);

    // 4. Scrub to t > 0 and drag orbiting Target -> anchor shifts cleanly
    host.editor.setPreviewTime(1.2);
    try host.syncPreview();
    const tgt_anchor_before = host.editor.level.findEntity(tgt_id).?.pos;
    const tgt_eval_before = host.editor.level.findEntity(tgt_id).?.evalPos(1.2);
    const tgt_s0 = host.editor.camera.worldToScreen(tgt_eval_before, vp, host.editor.level.bounds);
    const tgt_s1 = host.editor.camera.worldToScreen(tgt_eval_before.add(.{ .x = -25, .y = 15 }), vp, host.editor.level.bounds);
    host.editor.selectEntity(tgt_id);
    try host.updateEdit(.{ .mouse_pos = .{ .x = tgt_s0.x, .y = tgt_s0.y }, .left_down = true, .left_pressed = true }, vp, false, types.FIXED_DT);
    try host.updateEdit(.{ .mouse_pos = .{ .x = tgt_s1.x, .y = tgt_s1.y }, .left_down = true }, vp, false, types.FIXED_DT);
    try host.updateEdit(.{ .mouse_pos = .{ .x = tgt_s1.x, .y = tgt_s1.y }, .left_released = true }, vp, false, types.FIXED_DT);
    try testing.expect(host.editor.level.findEntity(tgt_id).?.pos.approxEql(tgt_anchor_before.add(.{ .x = -25, .y = 15 }), 1.5));

    // Render full pipeline in Edit mode using `host.buildRenderOverlay()`
    const overlay = host.buildRenderOverlay().?;
    try game_render.renderGameFrame(&pipe, &nb, .{
        .surface_width = 1280,
        .surface_height = 800,
        .playfield_box_physical = ui.playfieldBoxPhysical(),
        .snapshot = host.activeSnapshot(),
        .clay_commands = ui.renderCommands(),
        .fonts = &font_set,
        .vfx = &vfx_state,
        .editor_overlay = &overlay,
    });
    try testing.expectEqual(@as(u32, 0), nb.unbalanced_scissor_passes);
    try testing.expectEqual(@as(u32, 0), nb.invalid_handle_uses);

    // 5. Toggle Playtest, fire shot, exit back to Edit
    try host.togglePlaytest();
    try testing.expectEqual(SubMode.playtest, host.submode);
    try testing.expect(host.buildRenderOverlay() == null);
    try host.updatePlaytest(.{ .fire = true }, .none, types.FIXED_DT);
    try host.updatePlaytest(.{}, .none, types.FIXED_DT);
    try testing.expectEqual(@as(u32, 1), host.preview_game.runState().strokes_this_hole);
    try host.togglePlaytest();
    try testing.expectEqual(SubMode.edit, host.submode);

    // 6. Save to `.level.json` and reload -> exact round-trip fidelity!
    const tmp_path = "editor_smoke.level.json";

    var expected_copy = try host.editor.level.clone(alloc);
    defer expected_copy.deinit(alloc);

    try host.store.saveLevelJson(tmp_path, &host.editor.level, .{});
    host.editor.markSaved();
    try testing.expect(!host.editor.isDirty());

    var reloaded = try host.store.loadLevelJson(tmp_path);
    defer reloaded.deinit(alloc);
    try host.applyLoadedLevel(&reloaded, tmp_path);
    try testing.expect(host.editor.level.eql(&expected_copy));
    try testing.expectEqualStrings(tmp_path, host.active_file_path.?);
    try testing.expect(!host.editor.isDirty());
}

test "EditorHost Escape unwinds drag -> place tool -> selection -> menu, and toggles overlays cleanly" {
    if (comptime !ENABLED) return;

    const alloc = testing.allocator;
    var mem = zstorage.MemoryBackend.init(alloc);
    defer mem.deinit();
    var host = try EditorHost.init(.{ .allocator = alloc, .io = testing.io, .backend = zstorage.backend(&mem) });
    defer host.deinit();
    host.editor.camera.grid_snap = false;

    const vp: zlevel.core.ViewportRect = .{ .x = 0, .y = 0, .w = 1200, .h = 720 };

    // 1. Place a black hole -> both Place tool and entity selection are active
    host.editor.setPlaceTool("black_hole");
    const place_screen = host.editor.camera.worldToScreen(.{ .x = 400, .y = 300 }, vp, host.editor.level.bounds);
    try host.updateEdit(.{
        .mouse_pos = .{ .x = place_screen.x, .y = place_screen.y },
        .left_down = true,
        .left_pressed = true,
    }, vp, false, types.FIXED_DT);
    try testing.expect(host.editor.tool == .place);
    try testing.expect(host.editor.selection.primary() != null);
    try testing.expectEqual(EditorOverlay.none, host.overlay);

    // 2. Escape #1 cancels Place tool -> returns to Select (entity still selected, menu still closed)
    try host.updateEdit(.{ .key_escape = true }, vp, false, types.FIXED_DT);
    try testing.expect(host.editor.tool == .select);
    try testing.expect(host.editor.selection.primary() != null);
    try testing.expectEqual(EditorOverlay.none, host.overlay);

    // 3. Begin dragging selected entity -> Escape #2 cancels drag without deselecting or opening menu
    const drag_start = host.editor.camera.worldToScreen(.{ .x = 400, .y = 300 }, vp, host.editor.level.bounds);
    const drag_mid = host.editor.camera.worldToScreen(.{ .x = 520, .y = 360 }, vp, host.editor.level.bounds);
    try host.updateEdit(.{ .mouse_pos = .{ .x = drag_start.x, .y = drag_start.y }, .left_down = true, .left_pressed = true }, vp, false, types.FIXED_DT);
    try host.updateEdit(.{ .mouse_pos = .{ .x = drag_mid.x, .y = drag_mid.y }, .left_down = true }, vp, false, types.FIXED_DT);
    try testing.expect(host.editor.drag != .none);
    try host.updateEdit(.{ .mouse_pos = .{ .x = drag_mid.x, .y = drag_mid.y }, .left_down = true, .key_escape = true }, vp, false, types.FIXED_DT);
    try testing.expect(host.editor.drag == .none);
    try testing.expect(host.editor.selection.primary() != null);
    try testing.expectEqual(EditorOverlay.none, host.overlay);

    // 4. Escape #3 deselects entity (menu still closed)
    try host.updateEdit(.{ .key_escape = true }, vp, false, types.FIXED_DT);
    try testing.expect(host.editor.selection.isEmpty());
    try testing.expectEqual(EditorOverlay.none, host.overlay);

    // 5. Escape #4 when idle opens the Editor Menu
    try host.updateEdit(.{ .key_escape = true }, vp, false, types.FIXED_DT);
    try testing.expectEqual(EditorOverlay.menu, host.overlay);

    // While menu is open, canvas shortcuts like Tab (playtest) are blocked
    try host.updateEdit(.{ .key_toggle_playtest = true }, vp, false, types.FIXED_DT);
    try testing.expectEqual(SubMode.edit, host.submode);
    try testing.expectEqual(EditorOverlay.menu, host.overlay);

    try host.handleEvents(&.{.close_menu});
    try testing.expectEqual(EditorOverlay.none, host.overlay);

    // 7. Re-open menu via Escape, then dismiss via Escape (Resume)
    try host.updateEdit(.{ .key_escape = true }, vp, false, types.FIXED_DT);
    try testing.expectEqual(EditorOverlay.menu, host.overlay);
    try host.updateEdit(.{ .key_escape = true }, vp, false, types.FIXED_DT);
    try testing.expectEqual(EditorOverlay.none, host.overlay);

    // 8. Open menu via Escape, then exit via `.exit_editor` while dirty -> prompts `.unsaved`; discard exits cleanly
    try host.updateEdit(.{ .key_escape = true }, vp, false, types.FIXED_DT);
    try testing.expectEqual(EditorOverlay.menu, host.overlay);
    try host.handleEvents(&.{.exit_editor});
    try testing.expectEqual(EditorOverlay.unsaved, host.overlay);
    try testing.expect(!host.exit_requested);
    try host.handleEvents(&.{.{ .respond = .discard }});
    try testing.expectEqual(EditorOverlay.none, host.overlay);
    try testing.expect(host.exit_requested);
}

test "EditorHost.cancelTransientInteraction clears active gizmo drag and hover state cleanly" {
    if (comptime !ENABLED) return;

    const alloc = testing.allocator;
    var mem = zstorage.MemoryBackend.init(alloc);
    defer mem.deinit();
    var host = try EditorHost.init(.{ .allocator = alloc, .io = testing.io, .backend = zstorage.backend(&mem) });
    defer host.deinit();

    const vp: zlevel.core.ViewportRect = .{ .x = 0, .y = 0, .w = 1200, .h = 720 };
    const well_id = (try host.editor.placeEntityAt("black_hole", .{ .x = 400, .y = 300 }, true)).?;
    host.editor.selectEntity(well_id);
    try host.syncPreview();

    // Start dragging the selected well across the canvas.
    const start_px = host.editor.camera.worldToScreen(.{ .x = 400, .y = 300 }, vp, host.editor.level.bounds);
    const mid_px = host.editor.camera.worldToScreen(.{ .x = 540, .y = 380 }, vp, host.editor.level.bounds);
    try host.updateEdit(.{
        .mouse_pos = .{ .x = start_px.x, .y = start_px.y },
        .left_down = true,
        .left_pressed = true,
    }, vp, false, types.FIXED_DT);
    try host.updateEdit(.{
        .mouse_pos = .{ .x = mid_px.x, .y = mid_px.y },
        .left_down = true,
    }, vp, false, types.FIXED_DT);
    try testing.expect(host.editor.drag != .none);

    // Suspending the editor cancels drag, rolls back entity position, and clears hover state.
    host.editor.hovered_id = well_id;
    host.editor.cursor_in_viewport = true;
    host.cancelTransientInteraction();

    try testing.expect(host.editor.drag == .none);
    try testing.expect(host.editor.hovered_id == null);
    try testing.expect(host.editor.hovered_handle == null);
    try testing.expect(!host.editor.cursor_in_viewport);
    const ent = host.editor.level.findEntity(well_id).?;
    try testing.expectApproxEqAbs(@as(f32, 400.0), ent.pos.x, 1e-3);
    try testing.expectApproxEqAbs(@as(f32, 300.0), ent.pos.y, 1e-3);
}

fn stepPlaytestUntilResolved(host: *EditorHost, max_ticks: usize) !void {
    for (0..max_ticks) |_| {
        try host.updatePlaytest(.{}, .none, types.FIXED_DT);
        if (host.preview_game.runState().phase != .playing) break;
        if (!host.preview_game.renderSnapshot().projectile.active) break;
    }
}

test "EditorHost PlaytestRecorder: unpublished single/multi-shot saves preserve sibling holes and strip static release_tick" {
    if (comptime !ENABLED) return;

    const alloc = testing.allocator;
    var mem = zstorage.MemoryBackend.init(alloc);
    defer mem.deinit();
    const store: content_storage.Store = .{ .allocator = alloc, .io = testing.io, .backend = zstorage.backend(&mem) };

    const h1_path = "01_test/h01.level.json";
    const h2_path = "01_test/h02.level.json";

    // Hole 1: simple static straight shot (par 2).
    var h1_spec: types.HoleSpec = .{
        .hole_index = 1,
        .name = types.HoleName.fromSlice("Static One"),
        .par = 2,
        .tee_y = 360.0,
        .target_count = 1,
    };
    h1_spec.targets[0] = .{ .radius = 28.0, .motion = .{ .static = .{ .x = 800.0, .y = 360.0 } } };
    var lvl1 = try adapter.holeSpecToLevel(alloc, &h1_spec);
    defer lvl1.deinit(alloc);
    try lvl1.setId(alloc, "test_h01");
    try store.saveLevelJson(h1_path, &lvl1, .{});

    // Hole 2: two static targets requiring 2 shots (par 3).
    var h2_spec: types.HoleSpec = .{
        .hole_index = 2,
        .name = types.HoleName.fromSlice("Static Two"),
        .par = 3,
        .tee_y = 360.0,
        .target_count = 2,
    };
    h2_spec.targets[0] = .{ .radius = 28.0, .motion = .{ .static = .{ .x = 800.0, .y = 360.0 } } };
    h2_spec.targets[1] = .{ .radius = 28.0, .motion = .{ .static = .{ .x = 800.0, .y = 500.0 } } };
    var lvl2 = try adapter.holeSpecToLevel(alloc, &h2_spec);
    defer lvl2.deinit(alloc);
    try lvl2.setId(alloc, "test_h02");
    try store.saveLevelJson(h2_path, &lvl2, .{});

    // Seed sibling entry that must be preserved untouched.
    try reference_clear_storage.upsertHole(store, "sibling_hole", try sim_rc.ReferenceClear.fromSlice(&.{
        .{ .angle_deg = 10.0, .power = 0.6 },
    }));

    var host = try EditorHost.init(store);
    defer host.deinit();
    host.pinned_shot.enabled = false;

    // 1. Open Hole 1, clear in 1 shot, save via EditorEvent.save_reference_clear.
    try host.handleEvents(&.{.{ .file = .{ .action = .open, .generation = host.library.generation, .path = h1_path } }});
    host.pinned_shot.enabled = false;
    try host.enterPlaytest();
    try host.updatePlaytest(.{ .fire = true }, .none, types.FIXED_DT);
    try stepPlaytestUntilResolved(&host, 200);
    try testing.expectEqual(types.RunPhase.hole_clear, host.preview_game.runState().phase);
    try testing.expectEqual(@as(usize, 1), host.playtest_recorder.shots.count);
    try testing.expect(host.buildUiView().playtest_can_save_clear);
    try testing.expect(!host.buildUiView().playtest_clear_saved);

    try host.handleEvents(&.{.save_reference_clear});
    try testing.expect(!host.status_is_error);
    try testing.expect(host.buildUiView().playtest_clear_saved);

    // Replay resets recorded state & saved flag cleanly.
    try host.replayPlaytest();
    try testing.expectEqual(@as(usize, 0), host.playtest_recorder.shots.count);
    try testing.expect(!host.playtest_recorder.saved_for_attempt);
    try host.exitPlaytest();

    // 2. Open Hole 2, clear in 2 shots (straight + angled down), save and verify both entries + sibling preserved.
    try host.handleEvents(&.{.{ .file = .{ .action = .open, .generation = host.library.generation, .path = h2_path } }});
    host.pinned_shot.enabled = false;
    try host.enterPlaytest();
    try host.updatePlaytest(.{ .fire = true }, .none, types.FIXED_DT);
    try stepPlaytestUntilResolved(&host, 200);
    try testing.expectEqual(types.RunPhase.playing, host.preview_game.runState().phase);
    try testing.expectEqual(@as(usize, 1), host.playtest_recorder.shots.count);

    // Steer down toward (800, 500) -> atan2(140, 728) = +0.190 rad (~10.9 deg).
    const aim_target = std.math.atan2(@as(f32, 140.0), @as(f32, 800.0 - types.SNIPER_RAIL_X));
    while (host.preview_game.renderSnapshot().sniper.aim_angle < aim_target - 0.01) {
        try host.updatePlaytest(.{ .aim_cw = true }, .none, types.FIXED_DT);
    }
    try host.updatePlaytest(.{ .fire = true }, .none, types.FIXED_DT);
    try stepPlaytestUntilResolved(&host, 200);
    try testing.expectEqual(types.RunPhase.hole_clear, host.preview_game.runState().phase);
    try testing.expectEqual(@as(usize, 2), host.playtest_recorder.shots.count);

    try host.handleEvents(&.{.save_reference_clear});
    try testing.expect(!host.status_is_error);
    try testing.expect(host.buildUiView().playtest_clear_saved);

    var persisted = try reference_clear_storage.load(store);
    defer persisted.deinit(alloc);
    try testing.expectEqual(@as(usize, 3), persisted.count());
    try testing.expect(persisted.contains("sibling_hole"));
    const saved_h1 = persisted.get("test_h01").?;
    try testing.expectEqual(@as(usize, 1), saved_h1.count);
    try testing.expectEqual(@as(?u32, null), saved_h1.slice()[0].release_tick);
    const saved_h2 = persisted.get("test_h02").?;
    try testing.expectEqual(@as(usize, 2), saved_h2.count);
    try testing.expectEqual(@as(?u32, null), saved_h2.slice()[0].release_tick);
    try testing.expectEqual(@as(?u32, null), saved_h2.slice()[1].release_tick);
}

test "EditorHost PlaytestRecorder: rejects invalid attempts and moving-hole pinned-pose timing mismatches" {
    if (comptime !ENABLED) return;

    const alloc = testing.allocator;
    var mem = zstorage.MemoryBackend.init(alloc);
    defer mem.deinit();
    const store: content_storage.Store = .{ .allocator = alloc, .io = testing.io, .backend = zstorage.backend(&mem) };

    const static_path = "02_reject/static.level.json";
    const moving_path = "02_reject/moving.level.json";

    // Static hole (par 2)
    var static_spec: types.HoleSpec = .{
        .hole_index = 1,
        .name = types.HoleName.fromSlice("Static"),
        .par = 2,
        .tee_y = 360.0,
        .target_count = 1,
    };
    static_spec.targets[0] = .{ .radius = 28.0, .motion = .{ .static = .{ .x = 800.0, .y = 360.0 } } };
    var lvl_static = try adapter.holeSpecToLevel(alloc, &static_spec);
    defer lvl_static.deinit(alloc);
    try lvl_static.setId(alloc, "rej_static");
    try store.saveLevelJson(static_path, &lvl_static, .{});

    // Moving hole where a wide-angle pinned pose fires at tick 19 (impossible from angle 0.0!).
    var moving_spec: types.HoleSpec = .{
        .hole_index = 2,
        .name = types.HoleName.fromSlice("Moving Pin Trap"),
        .par = 2,
        .tee_y = 560.0,
        .target_count = 1,
    };
    // Target sits along angle -0.80 rad at t ~ 0.9s (with patrol motion so holeHasMotion is true).
    const pin_angle: f32 = -0.80;
    const hit_dist: f32 = 340.0;
    const target_x = types.SNIPER_RAIL_X + types.SNIPER_BARREL_LEN * @cos(pin_angle) + hit_dist * @cos(pin_angle);
    const target_y = 560.0 + types.SNIPER_BARREL_LEN * @sin(pin_angle) + hit_dist * @sin(pin_angle);
    moving_spec.targets[0] = .{
        .radius = 40.0,
        .motion = .{ .patrol = .{
            .origin = .{ .x = target_x, .y = target_y },
            .delta = .{ .x = 0.0, .y = 10.0 },
            .freq_hz = 0.2,
            .phase = 0.0,
        } },
    };
    var lvl_moving = try adapter.holeSpecToLevel(alloc, &moving_spec);
    defer lvl_moving.deinit(alloc);
    try lvl_moving.setId(alloc, "rej_moving");
    try store.saveLevelJson(moving_path, &lvl_moving, .{});

    var host = try EditorHost.init(store);
    defer host.deinit();
    host.pinned_shot.enabled = false;

    try host.handleEvents(&.{.{ .file = .{ .action = .open, .generation = host.library.generation, .path = static_path } }});
    host.pinned_shot.enabled = false;
    try host.enterPlaytest();
    try expectClearBlocked(&host);
    try host.updatePlaytest(.{ .fire = true }, .none, types.FIXED_DT);
    try stepPlaytestUntilResolved(&host, 200);
    try testing.expect(host.buildUiView().playtest_can_save_clear);
    host.playtest_recorder.had_abort = true;
    try expectClearBlocked(&host);
    host.playtest_recorder.had_abort = false;
    host.playtest_recorder.overflowed = true;
    try expectClearBlocked(&host);
    host.playtest_recorder.overflowed = false;
    host.playtest_recorder.shots.count = 2;
    try expectClearBlocked(&host);
    host.playtest_recorder.shots.count = 0;
    try expectClearBlocked(&host);
    host.playtest_recorder.shots.count = 1;
    try host.editor.level.setId(alloc, "");
    try expectClearBlocked(&host);
    try host.exitPlaytest();

    try host.applyLoadedLevel(&lvl_static, null);
    host.pinned_shot.enabled = false;
    try host.enterPlaytest();
    try host.updatePlaytest(.{ .fire = true }, .none, types.FIXED_DT);
    try stepPlaytestUntilResolved(&host, 200);
    try testing.expectEqual(types.RunPhase.hole_clear, host.preview_game.runState().phase);
    try expectClearBlocked(&host);
    try host.exitPlaytest();

    try host.handleEvents(&.{.{ .file = .{ .action = .open, .generation = host.library.generation, .path = static_path } }});
    host.pinned_shot.enabled = false;
    try host.handleEvents(&.{.{ .set_par = 3 }}); // dirty!
    try testing.expect(host.editor.isDirty());
    try host.enterPlaytest();
    try host.updatePlaytest(.{ .fire = true }, .none, types.FIXED_DT);
    try stepPlaytestUntilResolved(&host, 200);
    try expectClearBlocked(&host);
    try host.exitPlaytest();
    try host.handleEvents(&.{.undo}); // restore clean par=2
    try testing.expect(!host.editor.isDirty());

    // Aborted shot marks attempt unclean and rejects save even if cleared on stroke 2 (also >= par 2).
    try host.enterPlaytest();
    try host.updatePlaytest(.{ .fire = true }, .none, types.FIXED_DT);
    try host.updatePlaytest(.{ .abort_shot = true }, .none, types.FIXED_DT);
    try testing.expect(host.playtest_recorder.had_abort);
    try host.updatePlaytest(.{ .fire = true }, .none, types.FIXED_DT);
    try stepPlaytestUntilResolved(&host, 200);
    try testing.expectEqual(types.RunPhase.hole_clear, host.preview_game.runState().phase);
    try expectClearBlocked(&host);

    // At-par clean clear (2 strokes on par 2 without abort) rejected cleanly.
    try host.replayPlaytest();
    try testing.expect(!host.playtest_recorder.had_abort);
    // Miss high on stroke 1, then return to 0 and hit on stroke 2 (2 strokes == par 2 -> not under par).
    for (0..35) |_| try host.updatePlaytest(.{ .aim_ccw = true }, .none, types.FIXED_DT);
    try host.updatePlaytest(.{ .fire = true }, .none, types.FIXED_DT);
    try stepPlaytestUntilResolved(&host, 300);
    try testing.expectEqual(types.RunPhase.playing, host.preview_game.runState().phase);
    while (host.preview_game.renderSnapshot().sniper.aim_angle < -0.01) {
        try host.updatePlaytest(.{ .aim_cw = true }, .none, types.FIXED_DT);
    }
    try host.updatePlaytest(.{ .fire = true }, .none, types.FIXED_DT);
    try stepPlaytestUntilResolved(&host, 200);
    try testing.expectEqual(types.RunPhase.hole_clear, host.preview_game.runState().phase);
    try testing.expectEqual(@as(u32, 2), host.preview_game.runState().strokes_this_hole);
    try testing.expect(!host.playtest_recorder.had_abort);
    try expectClearBlocked(&host);
    try host.exitPlaytest();

    // Moving hole cleared immediately from a wide pinned pose -> pre-save verification catches
    //    MissedReleaseWindow from default pose (0.0, DEFAULT_POWER) without writing disk!
    try host.handleEvents(&.{.{ .file = .{ .action = .open, .generation = host.library.generation, .path = moving_path } }});
    host.setPinnedShot(.{ .enabled = true, .angle = pin_angle, .power = types.DEFAULT_POWER, .start_t = 0.0 });
    try host.enterPlaytest();
    // Fire immediately on tick 0 from pinned angle -0.80 rad -> releases at tick 19!
    try host.updatePlaytest(.{ .fire = true }, .none, types.FIXED_DT);
    try stepPlaytestUntilResolved(&host, 200);
    try testing.expectEqual(types.RunPhase.hole_clear, host.preview_game.runState().phase);
    try testing.expectEqual(@as(usize, 1), host.playtest_recorder.shots.count);

    try host.handleEvents(&.{.save_reference_clear});
    try testing.expect(host.status_is_error);
    try testing.expect(!host.playtest_recorder.saved_for_attempt);
    try testing.expect(std.mem.indexOf(u8, host.statusText(), "Verify failed") != null);
    try testing.expectError(error.NotFound, reference_clear_storage.load(store));
}

fn expectClearBlocked(host: *EditorHost) !void {
    try testing.expect(!host.buildUiView().playtest_can_save_clear);
    try host.handleEvents(&.{.save_reference_clear});
    try testing.expect(host.status_is_error);
    try testing.expect(!host.playtest_recorder.saved_for_attempt);
    try testing.expectError(error.NotFound, reference_clear_storage.load(host.store));
}
