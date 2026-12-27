//! Read-only UI view contract (`EditorView`) and typed intent enum (`EditorEvent`)
//! decoupling `src/ui/` from `src/editor/host.zig`.
//!
//! Strictly Raylib-free and mutation-free: `src/ui/screens/editor/` reads `EditorView`
//! and emits `EditorEvent` intents that `EditorHost.handleEvents` dispatches outside layout.
//! When `-Denable_editor=false`, `EditorView` and `EditorEvent` compile to zero-sized stubs
//! so `zlevel_editor.core` is omitted from player binaries.
const app_build_options = @import("app_build_options");
const gravity_sniper = @import("gravity_sniper");

pub const ENABLED: bool = app_build_options.enable_editor;

const types = gravity_sniper.types;

pub const SubMode = enum {
    edit,
    playtest,
};

pub const EditorOverlay = enum {
    none,
    menu,
    browser,
};

pub const PinnedShot = struct {
    enabled: bool = true,
    angle: f32 = -0.35,
    power: f32 = 0.65,
    start_t: f32 = 0.0,
};

pub const SolverSummary = enum {
    unchecked,
    solving,
    solvable_fresh,
    solvable_stale,
    unsolvable_fresh,
    unsolvable_stale,
};

pub const BrowserLevelItem = struct {
    path: []const u8,
    id: []const u8,
    name: []const u8,
    par: u32 = 3,
    valid: bool = true,
};

pub const BrowserPackItem = struct {
    pack_path: []const u8,
    dir_path: []const u8,
    pack_id: []const u8,
    name: []const u8,
    chapter: u32 = 0,
    levels: []const BrowserLevelItem = &.{},
};

pub const EditorView = if (!ENABLED) struct {} else struct {
    const zlevel = @import("zlevel_editor");

    submode: SubMode,
    level: *const zlevel.format.Level,
    schema: *const zlevel.format.Schema,
    tool: zlevel.core.ToolMode,
    /// Primary (last-added) member of the selection.
    selected_id: ?zlevel.format.EntityId,
    /// Every selected ID in selection order, borrowed from the editor for this frame.
    selected_ids: []const zlevel.format.EntityId = &.{},
    /// A canvas gesture owns the pointer, so workspace chrome must ignore it.
    canvas_captured: bool = false,
    camera: zlevel.core.Camera,
    preview_time: f32,
    preview_playing: bool,
    cursor_world: zlevel.format.Vec2,
    is_dirty: bool,
    can_undo: bool,
    can_redo: bool,

    playtest_strokes: u32,
    playtest_par: u32,
    playtest_cleared: bool,
    playtest_can_save_clear: bool = false,
    playtest_clear_saved: bool = false,

    active_file_path: ?[]const u8 = null,
    active_pack_path: ?[]const u8 = null,
    overlay: EditorOverlay = .none,
    browser_packs: []const BrowserPackItem = &.{},
    browser_loose: []const BrowserLevelItem = &.{},
    selected_browser_pack: usize = 0,

    pinned_shot: PinnedShot,
    pinned_outcome: types.ShotOutcome,
    pinned_bounces: u32,
    pinned_warps: u32,

    solver_summary: SolverSummary,
    solver_progress_pct: u8,
    validation_errors: usize,
    status_text: []const u8,
    status_is_error: bool,
    inspector_dragging: bool,

    pub fn isSaved(self: *const @This()) bool {
        return self.active_file_path != null and !self.is_dirty;
    }

    pub fn isSelected(self: *const @This(), id: zlevel.format.EntityId) bool {
        for (self.selected_ids) |sid| {
            if (sid == id) return true;
        }
        return false;
    }
};

pub const EditorEvent = if (!ENABLED) struct {} else union(enum) {
    const zlevel = @import("zlevel_editor");

    // Lifecycle & file/pack browser management
    exit_editor,
    load_starter,
    open_menu,
    close_menu,
    toggle_browser,
    close_browser,
    refresh_library,
    select_browser_pack: usize,
    open_pack_level: struct { pack_idx: usize, level_idx: usize },
    open_loose_level: usize,
    save_level,
    create_level_in_pack: usize,
    create_loose_level,
    move_pack_level: struct { pack_idx: usize, level_idx: usize, delta: i32 },

    // Tier 1: Playtest
    enter_playtest,
    exit_playtest,
    replay_playtest,
    save_reference_clear,

    // History, camera & preview time
    undo,
    redo,
    toggle_grid,
    toggle_snap,
    fit_view,
    set_grid_spacing: f32,
    toggle_preview_playing,
    reset_preview_time,
    set_preview_time: f32,

    // Tier 2 & 3
    check_solvable,
    cancel_solvable,
    pin_solver_winning_shot,
    set_pinned_shot: PinnedShot,

    // Tools & selection
    set_select_tool,
    set_place_tool: []const u8,
    select_entity: zlevel.format.EntityId,
    copy_selected,
    duplicate_selected,
    delete_selected,
    align_selected: zlevel.core.Alignment,

    // Level metadata
    set_par: i64,

    // Inspector drag transaction lifecycle & entity edits
    inspector_drag_state: bool,
    set_selected_pos_x: f32,
    set_selected_pos_y: f32,
    set_selected_rot: f32,
    set_selected_shape_kind: zlevel.format.ShapeKind,
    set_selected_circle_radius: f32,
    set_selected_rect_half_w: f32,
    set_selected_rect_half_h: f32,
    set_selected_segment_half_len: f32,
    set_selected_prop_float: struct { name: []const u8, value: f64 },
    set_selected_prop_int: struct { name: []const u8, value: i64 },
    set_selected_motion_kind: zlevel.format.MotionKind,
    set_selected_patrol_dx: f32,
    set_selected_patrol_dy: f32,
    set_selected_patrol_freq: f32,
    set_selected_orbit_radius: f32,
    set_selected_orbit_angular_vel: f32,
    /// Orbit or Patrol starting angle in degrees; converted to radians when applied.
    set_selected_start_phase_deg: f32,
};
