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
const content_authoring = @import("content_authoring.zig");
const inspector_events = @import("inspector_events.zig");
const library_mod = @import("library.zig");
const solver_worker = @import("solver_worker.zig");

const types = gravity_sniper.types;
const physics = gravity_sniper.physics;
const course = gravity_sniper.course;
const adapter = gravity_sniper.level_adapter;

pub const ENABLED: bool = app_build_options.enable_editor;

pub const SubMode = editor_contract.SubMode;
pub const EditorOverlay = editor_contract.EditorOverlay;
pub const PinnedShot = editor_contract.PinnedShot;
pub const SolverSummary = editor_contract.SolverSummary;
pub const BrowserLevelItem = editor_contract.BrowserLevelItem;
pub const BrowserPackItem = editor_contract.BrowserPackItem;
pub const EditorView = editor_contract.EditorView;
pub const EditorEvent = editor_contract.EditorEvent;
pub const EditorLibrary = library_mod.EditorLibrary;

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
    cursor_bypass_snap: bool = false,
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
            .cursor_bypass_snap = if (ed.tool == .place) ed.cursor_bypass_snap else false,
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
            a.cursor_bypass_snap == b.cursor_bypass_snap and
            a.cursor_world.approxEql(b.cursor_world, 1e-3) and
            a.grid_visible == b.grid_visible and
            @abs(a.grid_spacing - b.grid_spacing) <= 1e-3;
    }
};

pub const EditorHost = if (!ENABLED) struct {} else struct {
    allocator: std.mem.Allocator,
    store: content_storage.Store,
    editor: zlevel.core.Editor,
    gizmos: zlevel.core.GizmoList = .{},
    preview_game: gravity_sniper.Game,

    submode: SubMode = .edit,
    synced_revision: u64 = 0,
    synced_preview_time: f32 = -1.0,
    last_gizmo_key: ?GizmoCacheKey = null,
    current_hole_spec: types.HoleSpec = .{},

    active_file_path: ?[]u8 = null,
    active_pack_path: ?[]u8 = null,
    overlay: EditorOverlay = .none,
    selected_browser_pack: usize = 0,
    library: EditorLibrary = .{},
    catalog_dirty: bool = false,
    exit_requested: bool = false,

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
        host.setStatus(false, "Ready — open FILES to browse chapter packs, or place entities.", .{});
        try host.syncPreview();
        try host.refreshLibrary();
        return host;
    }

    pub fn deinit(self: *EditorHost) void {
        self.solver.deinit();
        if (self.active_file_path) |p| self.allocator.free(p);
        if (self.active_pack_path) |p| self.allocator.free(p);
        self.library.deinit(self.allocator);
        self.gizmos.deinit(self.allocator);
        self.preview_game.deinit();
        self.editor.deinit();
        self.* = undefined;
    }

    pub fn refreshLibrary(self: *EditorHost) !void {
        var disc = try self.store.discoverContent(.{ .build_catalog = false });
        defer disc.deinit(self.allocator);
        try self.library.replaceFromDiscovery(self.allocator, &disc);
        if (self.selected_browser_pack > self.library.pack_views.len) {
            self.selected_browser_pack = 0;
        }
    }

    pub fn saveCurrentLevel(self: *EditorHost) !void {
        if (self.active_file_path) |path| {
            if (self.store.saveLevelJson(path, &self.editor.level)) {
                self.editor.markSaved();
                self.catalog_dirty = true;
                if (self.active_pack_path) |pp| {
                    content_authoring.syncPackCoursePar(self.store, pp) catch |err| {
                        self.setStatus(true, "Level saved, pack update failed: {s}", .{@errorName(err)});
                        try self.refreshLibrary();
                        return;
                    };
                }
                self.setStatus(false, "Saved {s}", .{path});
                try self.refreshLibrary();
            } else |err| {
                self.setStatus(true, "Save failed ({s}): {s}", .{ path, @errorName(err) });
            }
        } else {
            var target = content_authoring.nextLooseLevelPath(self.store) catch |err| {
                self.setStatus(true, "Create level failed: {s}", .{@errorName(err)});
                return;
            };
            defer target.deinit(self.allocator);

            try self.editor.level.setId(self.allocator, target.id);
            if (self.store.saveLevelJson(target.path, &self.editor.level)) {
                try self.setActivePaths(target.path, null);
                self.editor.markSaved();
                self.catalog_dirty = true;
                self.setStatus(false, "Saved new level {s}", .{target.path});
                try self.refreshLibrary();
            } else |err| {
                self.setStatus(true, "Save failed ({s}): {s}", .{ target.path, @errorName(err) });
            }
        }
    }

    pub fn openPackLevel(self: *EditorHost, pack_idx: usize, level_idx: usize) !void {
        if (pack_idx >= self.library.packs_owned.len) return;
        const pack = &self.library.packs_owned[pack_idx];
        if (level_idx >= pack.levels_owned.len) return;
        const target = &pack.levels_owned[level_idx];
        if (self.store.loadLevelJson(target.path)) |loaded_lvl| {
            var lvl = loaded_lvl;
            defer lvl.deinit(self.allocator);
            try self.applyLoadedLevel(&lvl, target.path, pack.pack_path);
        } else |err| {
            if (target.error_msg.len > 0) {
                self.setStatus(true, "Load failed ({s}): {s}", .{ target.path, target.error_msg });
            } else {
                self.setStatus(true, "Load failed ({s}): {s}", .{ target.path, @errorName(err) });
            }
        }
    }

    pub fn openLooseLevel(self: *EditorHost, idx: usize) !void {
        if (idx >= self.library.loose_owned.len) return;
        const target = &self.library.loose_owned[idx];
        if (self.store.loadLevelJson(target.path)) |loaded_lvl| {
            var lvl = loaded_lvl;
            defer lvl.deinit(self.allocator);
            try self.applyLoadedLevel(&lvl, target.path, null);
        } else |err| {
            if (target.error_msg.len > 0) {
                self.setStatus(true, "Load failed ({s}): {s}", .{ target.path, target.error_msg });
            } else {
                self.setStatus(true, "Load failed ({s}): {s}", .{ target.path, @errorName(err) });
            }
        }
    }

    pub fn createLevelInPack(self: *EditorHost, pack_idx: usize) !void {
        if (pack_idx >= self.library.pack_views.len) return;
        const pack = self.library.pack_views[pack_idx];
        const pack_path_copy = try self.allocator.dupe(u8, pack.pack_path);
        defer self.allocator.free(pack_path_copy);

        if (content_authoring.createLevelInPack(self.store, pack_path_copy)) |new_path| {
            defer self.allocator.free(new_path);
            self.catalog_dirty = true;
            try self.refreshLibrary();
            if (self.store.loadLevelJson(new_path)) |loaded_lvl| {
                var lvl = loaded_lvl;
                defer lvl.deinit(self.allocator);
                try self.applyLoadedLevel(&lvl, new_path, pack_path_copy);
                self.setStatus(false, "Created & added {s} to pack", .{new_path});
            } else |err| {
                self.setStatus(true, "Created {s} but load failed: {s}", .{ new_path, @errorName(err) });
            }
        } else |err| {
            self.setStatus(true, "Create in pack failed: {s}", .{@errorName(err)});
        }
    }

    pub fn createLooseLevel(self: *EditorHost) !void {
        if (content_authoring.createLooseLevel(self.store)) |new_path| {
            defer self.allocator.free(new_path);
            self.catalog_dirty = true;
            try self.refreshLibrary();
            if (self.store.loadLevelJson(new_path)) |loaded_lvl| {
                var lvl = loaded_lvl;
                defer lvl.deinit(self.allocator);
                try self.applyLoadedLevel(&lvl, new_path, null);
                self.setStatus(false, "Created loose level {s}", .{new_path});
            } else |err| {
                self.setStatus(true, "Created {s} but load failed: {s}", .{ new_path, @errorName(err) });
            }
        } else |err| {
            self.setStatus(true, "Create loose level failed: {s}", .{@errorName(err)});
        }
    }

    pub fn movePackLevel(self: *EditorHost, pack_idx: usize, level_idx: usize, delta: i32) !void {
        if (pack_idx >= self.library.pack_views.len) return;
        const pack_path_copy = try self.allocator.dupe(u8, self.library.pack_views[pack_idx].pack_path);
        defer self.allocator.free(pack_path_copy);

        if (content_authoring.reorderPackLevel(self.store, pack_path_copy, level_idx, delta)) |moved| {
            if (moved) {
                self.catalog_dirty = true;
                try self.refreshLibrary();
                self.setStatus(false, "Updated pack order in {s}", .{pack_path_copy});
            }
        } else |err| {
            self.setStatus(true, "Reorder failed: {s}", .{@errorName(err)});
        }
    }

    pub fn setActivePaths(
        self: *EditorHost,
        file_path: ?[]const u8,
        pack_path: ?[]const u8,
    ) !void {
        const next_file: ?[]u8 = if (file_path) |fp| try self.allocator.dupe(u8, fp) else null;
        errdefer if (next_file) |nf| self.allocator.free(nf);
        const next_pack: ?[]u8 = if (pack_path) |pp| try self.allocator.dupe(u8, pp) else null;
        errdefer if (next_pack) |np| self.allocator.free(np);

        if (self.active_file_path) |old| self.allocator.free(old);
        if (self.active_pack_path) |old| self.allocator.free(old);
        self.active_file_path = next_file;
        self.active_pack_path = next_pack;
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
            .active_file_path = self.active_file_path,
            .active_pack_path = self.active_pack_path,
            .overlay = self.overlay,
            .browser_packs = self.library.pack_views,
            .browser_loose = self.library.loose_views,
            .selected_browser_pack = self.selected_browser_pack,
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
        for (events) |ev| {
            try self.handleEvent(ev);
        }
        try self.syncPreview();
    }

    pub fn handleEvent(self: *EditorHost, ev: EditorEvent) !void {
        switch (ev) {
            .exit_editor => self.requestExit(),
            .load_starter => try self.loadStarter(),
            .open_menu => try self.openMenu(),
            .close_menu => {
                if (self.overlay == .menu) self.overlay = .none;
            },
            .toggle_browser => {
                if (self.overlay == .browser) {
                    self.overlay = .none;
                } else {
                    try self.commitInspectorDragIfOpen();
                    self.overlay = .browser;
                    try self.refreshLibrary();
                }
            },
            .close_browser => {
                if (self.overlay == .browser) self.overlay = .none;
            },
            .refresh_library => try self.refreshLibrary(),
            .select_browser_pack => |idx| {
                self.selected_browser_pack = @min(idx, self.library.pack_views.len);
            },
            .open_pack_level => |req| try self.openPackLevel(req.pack_idx, req.level_idx),
            .open_loose_level => |idx| try self.openLooseLevel(idx),
            .save_level => try self.saveCurrentLevel(),
            .create_level_in_pack => |pack_idx| try self.createLevelInPack(pack_idx),
            .create_loose_level => try self.createLooseLevel(),
            .move_pack_level => |mv| try self.movePackLevel(mv.pack_idx, mv.level_idx, mv.delta),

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

            .check_solvable => try self.startSolveCheck(),
            .cancel_solvable => self.cancelSolveCheck(),
            .pin_solver_winning_shot => self.pinSolverWinningShot(),
            .set_pinned_shot => |shot| self.setPinnedShot(shot),

            .set_select_tool => self.editor.setSelectTool(),
            .set_place_tool => |kind| self.editor.setPlaceTool(kind),
            .select_entity => |id| self.editor.selectEntity(id),
            .duplicate_selected => _ = try self.editor.duplicateSelected(),
            .delete_selected => _ = try self.editor.deleteSelected(),

            .set_par => |next_par| _ = try self.editor.setMetaProp("par", .{ .int = next_par }),

            else => _ = try inspector_events.applyInspectorEvent(&self.editor, ev),
        }
    }

    // ------------------------------------------------------------------------
    // Level Management (New / Load HoleSpec / Disk File & Pack Lifecycle)
    // ------------------------------------------------------------------------

    pub fn loadStarter(self: *EditorHost) !void {
        var starter = try adapter.createStarterLevel(self.allocator);
        defer starter.deinit(self.allocator);
        try self.applyLoadedLevel(&starter, null, null);
        self.setStatus(false, "Created new unsaved starter level.", .{});
    }

    pub fn loadHoleSpec(self: *EditorHost, hole: *const types.HoleSpec, label: []const u8) !void {
        var lvl = try adapter.holeSpecToLevel(self.allocator, hole);
        defer lvl.deinit(self.allocator);
        try self.applyLoadedLevel(&lvl, null, null);
        self.setStatus(false, "Loaded {s}", .{label});
    }

    fn commitInspectorDragIfOpen(self: *EditorHost) !void {
        if (self.editor.history.hasActiveTransaction() and self.editor.drag == .none) {
            _ = try self.editor.commitEditTransaction();
        }
    }

    pub fn openMenu(self: *EditorHost) !void {
        if (self.submode != .edit) return;
        try self.commitInspectorDragIfOpen();
        self.overlay = .menu;
    }

    pub fn requestExit(self: *EditorHost) void {
        self.solver.cancel();
        self.overlay = .none;
        self.exit_requested = true;
    }

    pub fn applyLoadedLevel(
        self: *EditorHost,
        loaded: *const zlevel.format.Level,
        file_path: ?[]const u8,
        pack_path: ?[]const u8,
    ) !void {
        if (self.submode == .playtest) self.submode = .edit;
        self.solver.cancel();
        self.overlay = .none;
        try self.editor.loadLevel(loaded);
        try self.setActivePaths(file_path, pack_path);
        self.solver_status = .unchecked;
        self.pinned_shot_dirty = true;
        self.setStatus(false, "Loaded {s}", .{file_path orelse loaded.name});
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
        try self.applyPinnedPose();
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
        if (self.editor.drag != .none) {
            _ = self.editor.cancel();
        }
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
        if (self.overlay != .none) {
            if (input.key_escape) {
                self.overlay = .none;
            }
            self.pollSolver();
            return;
        }
        if (input.key_save) {
            try self.saveCurrentLevel();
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

        const update_res = try self.editor.update(canvas_input);
        if (update_res.escape_unhandled) {
            try self.openMenu();
        }
        try self.syncPreview();
        self.pollSolver();
    }

    pub fn updatePlaytest(
        self: *EditorHost,
        sim_input: gravity_sniper.components.SimInput,
        toggle_playtest: bool,
        dt: f32,
    ) !void {
        self.pollSolver();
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
    const pre_sel = host.editor.selected_id;
    const pre_undo_count = host.editor.history.undoCount();

    try host.enterPlaytest();
    try testing.expectEqual(SubMode.playtest, host.submode);
    // Entering Playtest emits a single `.stage_loaded` cue.
    try testing.expect(host.activeSnapshot().eventSlice().len > events_before_move);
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

test "EditorHost direct storage lifecycle: init library refresh, Ctrl+S + concurrent event, single-write unsaved save, pack CRUD, and invalid file diagnostics" {
    if (comptime !ENABLED) return;

    const io = testing.io;
    const alloc = testing.allocator;

    var mem = zstorage.MemoryBackend.init(alloc);
    defer mem.deinit();
    const store: content_storage.Store = .{ .allocator = alloc, .io = io, .backend = zstorage.backend(&mem) };
    const tmp_pack_path = "01_test_pack/pack.json";
    const tmp_l1_path = "01_test_pack/h01.level.json";
    const tmp_bad_path = "broken.level.json";

    // Seed one pack with one valid level and one broken loose file.
    {
        var starter = try adapter.createStarterLevel(alloc);
        defer starter.deinit(alloc);
        try store.saveLevelJson(tmp_l1_path, &starter);

        var manifest = try zlevel.format.PackManifest.init(alloc, adapter.GAME_ID, "Host Test Pack");
        defer manifest.deinit(alloc);
        try manifest.setMeta(alloc, adapter.PACK_META_CHAPTER, .{ .int = 1 });
        try manifest.addLevelPath(alloc, "h01.level.json");
        try store.savePackJson(tmp_pack_path, &manifest);

        try store.backend.writeAtomic(io, alloc, tmp_bad_path, "{ not valid json");
    }

    // Initialization populates the library immediately.
    var host = try EditorHost.init(store);
    defer host.deinit();
    try testing.expectEqual(@as(usize, 1), host.library.pack_views.len);
    try testing.expectEqual(@as(usize, 1), host.library.pack_views[0].levels.len);
    try testing.expectEqual(@as(usize, 1), host.library.loose_owned.len);
    try testing.expect(!host.library.loose_owned[0].valid);
    try testing.expect(host.library.loose_owned[0].error_msg.len > 0);

    // 2. Trying to open the invalid loose file reports the preserved diagnostic error_msg.
    try host.handleEvents(&.{.{ .open_loose_level = 0 }});
    try testing.expect(host.status_is_error);
    try testing.expect(std.mem.indexOf(u8, host.statusText(), host.library.loose_owned[0].error_msg) != null);

    // 3. Ctrl+S via updateEdit saves unsaved level directly in a single write with matching id,
    //    and a concurrent toggle_browser event in the same frame cannot clobber the save!
    try host.handleEvents(&.{.{ .set_par = 5 }});
    try testing.expect(host.editor.isDirty());
    try testing.expect(host.active_file_path == null);

    try host.updateEdit(.{ .key_save = true }, .{ .x = 0, .y = 0, .w = 800, .h = 600 }, false, types.FIXED_DT);
    try host.handleEvents(&.{.toggle_browser});
    try testing.expectEqual(EditorOverlay.browser, host.overlay);
    try testing.expect(!host.editor.isDirty());
    try testing.expect(host.catalog_dirty);
    try testing.expect(host.active_file_path != null);
    try testing.expectEqualStrings("custom_01", host.editor.level.id);

    // Verify saved JSON has matching id and updated par=5.
    var saved_level = try store.loadLevelJson(host.active_file_path.?);
    defer saved_level.deinit(alloc);
    try testing.expectEqualStrings("custom_01", saved_level.id);
    try testing.expectEqual(@as(i64, 5), saved_level.getIntMeta("par", 0));

    // 4. Pack operations: createLevelInPack, movePackLevel, openPackLevel, and saveCurrentLevel with course_par sync.
    try host.handleEvents(&.{.{ .create_level_in_pack = 0 }});
    try testing.expectEqual(@as(usize, 2), host.library.pack_views[0].levels.len);
    try testing.expect(host.active_pack_path != null);

    try host.handleEvents(&.{.{ .move_pack_level = .{ .pack_idx = 0, .level_idx = 1, .delta = -1 } }});
    try testing.expectEqualStrings(host.active_file_path.?, host.library.pack_views[0].levels[0].path);

    try host.handleEvents(&.{.{ .open_pack_level = .{ .pack_idx = 0, .level_idx = 1 } }});
    try testing.expectEqualStrings(tmp_l1_path, host.active_file_path.?);
    try host.handleEvents(&.{ .{ .set_par = 6 }, .save_level });
    try testing.expect(!host.editor.isDirty());
    try testing.expectEqual(@as(u32, 6), host.library.pack_views[0].levels[1].par);

    // 5. createLooseLevel adds another standalone level and opens it.
    try host.handleEvents(&.{.create_loose_level});
    try testing.expectEqualStrings("custom_02", host.editor.level.id);
    try testing.expect(host.active_pack_path == null);
    try testing.expectEqual(@as(usize, 3), host.library.loose_views.len);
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
    const ref_handles = zlevel.core.handles.computeHandles(&ref_before, 0.0);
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
    try host.updatePlaytest(.{ .fire = true }, false, types.FIXED_DT);
    try host.updatePlaytest(.{}, false, types.FIXED_DT);
    try testing.expectEqual(@as(u32, 1), host.preview_game.runState().strokes_this_hole);
    try host.togglePlaytest();
    try testing.expectEqual(SubMode.edit, host.submode);

    // 6. Save to `.level.json` and reload -> exact round-trip fidelity!
    const tmp_path = "editor_smoke.level.json";

    var expected_copy = try host.editor.level.clone(alloc);
    defer expected_copy.deinit(alloc);

    try host.store.saveLevelJson(tmp_path, &host.editor.level);
    host.editor.markSaved();
    try testing.expect(!host.editor.isDirty());

    var reloaded = try host.store.loadLevelJson(tmp_path);
    defer reloaded.deinit(alloc);
    try host.applyLoadedLevel(&reloaded, tmp_path, null);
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
    try testing.expect(host.editor.selected_id != null);
    try testing.expectEqual(EditorOverlay.none, host.overlay);

    // 2. Escape #1 cancels Place tool -> returns to Select (entity still selected, menu still closed)
    try host.updateEdit(.{ .key_escape = true }, vp, false, types.FIXED_DT);
    try testing.expect(host.editor.tool == .select);
    try testing.expect(host.editor.selected_id != null);
    try testing.expectEqual(EditorOverlay.none, host.overlay);

    // 3. Begin dragging selected entity -> Escape #2 cancels drag without deselecting or opening menu
    const drag_start = host.editor.camera.worldToScreen(.{ .x = 400, .y = 300 }, vp, host.editor.level.bounds);
    const drag_mid = host.editor.camera.worldToScreen(.{ .x = 520, .y = 360 }, vp, host.editor.level.bounds);
    try host.updateEdit(.{ .mouse_pos = .{ .x = drag_start.x, .y = drag_start.y }, .left_down = true, .left_pressed = true }, vp, false, types.FIXED_DT);
    try host.updateEdit(.{ .mouse_pos = .{ .x = drag_mid.x, .y = drag_mid.y }, .left_down = true }, vp, false, types.FIXED_DT);
    try testing.expect(host.editor.drag != .none);
    try host.updateEdit(.{ .mouse_pos = .{ .x = drag_mid.x, .y = drag_mid.y }, .left_down = true, .key_escape = true }, vp, false, types.FIXED_DT);
    try testing.expect(host.editor.drag == .none);
    try testing.expect(host.editor.selected_id != null);
    try testing.expectEqual(EditorOverlay.none, host.overlay);

    // 4. Escape #3 deselects entity (menu still closed)
    try host.updateEdit(.{ .key_escape = true }, vp, false, types.FIXED_DT);
    try testing.expect(host.editor.selected_id == null);
    try testing.expectEqual(EditorOverlay.none, host.overlay);

    // 5. Escape #4 when idle opens the Editor Menu
    try host.updateEdit(.{ .key_escape = true }, vp, false, types.FIXED_DT);
    try testing.expectEqual(EditorOverlay.menu, host.overlay);

    // While menu is open, canvas shortcuts like Tab (playtest) are blocked
    try host.updateEdit(.{ .key_toggle_playtest = true }, vp, false, types.FIXED_DT);
    try testing.expectEqual(SubMode.edit, host.submode);
    try testing.expectEqual(EditorOverlay.menu, host.overlay);

    // 6. Opening Files from menu switches to `.browser`; Escape closes browser back to `.none`
    try host.handleEvents(&.{.toggle_browser});
    try testing.expectEqual(EditorOverlay.browser, host.overlay);
    try host.updateEdit(.{ .key_escape = true }, vp, false, types.FIXED_DT);
    try testing.expectEqual(EditorOverlay.none, host.overlay);

    // 7. Re-open menu via Escape, then dismiss via Escape (Resume)
    try host.updateEdit(.{ .key_escape = true }, vp, false, types.FIXED_DT);
    try testing.expectEqual(EditorOverlay.menu, host.overlay);
    try host.updateEdit(.{ .key_escape = true }, vp, false, types.FIXED_DT);
    try testing.expectEqual(EditorOverlay.none, host.overlay);

    // 8. Open menu via Escape, then exit via `.exit_editor` -> resets overlay to `.none`
    try host.updateEdit(.{ .key_escape = true }, vp, false, types.FIXED_DT);
    try testing.expectEqual(EditorOverlay.menu, host.overlay);
    try host.handleEvents(&.{.exit_editor});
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
