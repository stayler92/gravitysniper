//! Pure UI data contract shared between `src/ui/`, `src/app_shell.zig`,
//! `src/game_audio/`, `src/game_render/clay_pass.zig`, and `src/debug_io/`.
//!
//! Contains typed events, read-only view structs, interaction/focus descriptors,
//! custom render payloads, and floating window state without importing `UiShell`
//! or any screen modules.
const clay = @import("clay");
const gravity_sniper = @import("gravity_sniper");
const zrend = @import("zrend");

const ui_audio = @import("audio.zig");
const ui_display = @import("display.zig");
const ui_input = @import("input.zig");
const editor_contract = @import("editor_contract.zig");
const perf = @import("perf.zig");

const types = gravity_sniper.types;
const RenderSnapshot = gravity_sniper.RenderSnapshot;

pub const GameAction = ui_input.GameAction;
pub const ActionKeyNames = ui_input.ActionKeyNames;
pub const NavInput = ui_input.NavInput;
pub const UiInput = ui_input.UiInput;
pub const EditorView = editor_contract.EditorView;
pub const EditorEvent = editor_contract.EditorEvent;

pub const SettingsTab = enum {
    display,
    audio,
    controls,
};

pub const AudioVolumeChange = struct {
    channel: ui_audio.AudioChannel,
    percent: u8,
};

/// Read-only per-frame interaction transitions exposed to downstream presentation
/// consumers (e.g. `GameAudio`) so `src/ui/` stays 100% free of audio imports.
pub const UiFeedback = struct {
    focus_changed: bool = false,
    hover_changed: bool = false,
};

pub const DisplayConfirmView = struct {
    remaining_sec: f32,
    previous_mode: ui_display.WindowMode,
    previous_resolution: ui_display.Resolution,
};

/// Physical surface dimensions and logical UI scale factor passed to `UiShell.beginFrame`.
pub const LayoutSurface = struct {
    width: f32,
    height: f32,
    scale: f32 = 1.0,
};

/// Context-sensitive bottom-bar key hint preset selected by the active top scene.
pub const HintMode = enum {
    gameplay,
    menu,
    pause,
    settings,
    summary,
};

/// Global floating tool-window state passed to `UiShell.endFrame`.
pub const FloatingView = struct {
    gravity: types.GravityParams = .{},
    show_gravity_window: bool = false,
    perf_metrics: ?*const perf.PerfMetrics = null,
};

pub const UiEvent = union(enum) {
    step_pack: i32,
    select_pack: usize,
    start_course,
    open_practice_select,
    start_practice: u32,
    open_leaderboard,
    select_leaderboard_tab: u32,
    restart_course,
    replay_hole,
    toggle_pause,
    open_settings,
    close_settings,
    select_settings_tab: SettingsTab,
    set_draft_window_mode: ui_display.WindowMode,
    set_draft_resolution: ui_display.Resolution,
    apply_display_mode,
    confirm_display_mode,
    revert_display_mode,
    set_render_scale: ui_display.RenderScale,
    set_ui_scale: ui_display.UiScalePreset,
    set_audio_volume: AudioVolumeChange,
    toggle_audio_mute: ui_audio.AudioChannel,
    begin_rebind: GameAction,
    reset_bindings,
    continue_summary,
    submit_course_score,
    return_to_title,
    toggle_perf,
    toggle_gravity,
    set_gravity_params: types.GravityParams,
    open_editor,
    quit_game,
};

pub const UiSpriteId = enum {
    title_emblem,
};

/// Semantic vector glyphs drawn by `ClayUiPass` without texture or font assets.
pub const UiIconId = enum {
    play,
    pause,
    reset_time,
    chevron_right,
    chevron_down,
    explorer,
    build,
    sidebar_left,
    sidebar_right,
    grid,
    snap,
    fit,
    file,
    folder,
    folder_open,
    folder_plus,
    plus,
    refresh,
    collapse_all,
};

/// Typed payload stored in `UiShell`'s per-frame scratch buffer and attached to
/// Clay `.custom` elements so `ClayUiPass` can composite atlas/animated sprites.
pub const UiCustomPayload = union(enum) {
    sprite: struct {
        id: UiSpriteId = .title_emblem,
        anim_time: f32 = 0.0,
        tint: zrend.Color = zrend.Color.white,
        rotation_rad: f32 = 0.0,
    },
    perf_graph: struct {
        metrics: *const perf.PerfMetrics,
        ceiling_ms: f32 = 16.667,
    },
    perf_phase_bar: struct {
        sim_ms: f32 = 0.0,
        vfx_ms: f32 = 0.0,
        ui_ms: f32 = 0.0,
        render_ms: f32 = 0.0,
    },
    slider: struct {
        ratio: f32 = 0.0,
        default_ratio: f32 = 0.5,
        accent: clay.Color = .{ .r = 0, .g = 232, .b = 255, .a = 255 },
        hovered: bool = false,
        dragging: bool = false,
        enabled: bool = true,
    },
    icon: struct {
        id: UiIconId,
        tint: clay.Color,
    },
};

pub const UiView = struct {
    snapshot: *const RenderSnapshot,
    bindings: *const ActionKeyNames,
    packs: []const gravity_sniper.CoursePack = &.{},
    selected_pack_index: usize = 0,
    leaderboard: ?*const gravity_sniper.LeaderboardStore = null,
    leaderboard_tab: u32 = 0,
    player_name: []const u8 = "ACE",
    capturing_action: ?GameAction = null,
    settings_tab: SettingsTab = .display,
    audio_config: ui_audio.AudioConfig = .{},
    display_config: ui_display.DisplayConfig = .{},
    display_draft: ui_display.DisplayConfig = .{},
    display_metrics: ui_display.DisplayMetrics = ui_display.resolveDisplayMetrics(1280, 800, 1.0, .{}),
    fullscreen_native: bool = false,
    monitor_resolution: ui_display.Resolution = ui_display.Resolution.default,
    available_resolutions: []const ui_display.Resolution = &ui_display.STANDARD_RESOLUTIONS,
    display_confirm: ?DisplayConfirmView = null,
    fps: i32 = 60,
    ui_time: f32 = 0.0,
    /// Context-sensitive key hints displayed in the HUD bottom bar.
    hint_mode: HintMode = .gameplay,
    /// When non-null, renders the draggable floating performance metrics window.
    perf_metrics: ?*const perf.PerfMetrics = null,
    /// Debug/test-only floating gravity window (not exposed on Cosmic Golf gameplay HUD).
    show_gravity_window: bool = false,
    /// When non-null (and `-Denable_editor=true`), renders the read-only Level Editor workspace.
    editor: ?EditorView = null,

    pub fn activePack(self: *const UiView) ?*const gravity_sniper.CoursePack {
        if (self.packs.len == 0) return null;
        const idx = @min(self.selected_pack_index, self.packs.len - 1);
        return &self.packs[idx];
    }

    pub fn floatingView(self: UiView) FloatingView {
        return .{
            .gravity = self.snapshot.gravity,
            .show_gravity_window = self.show_gravity_window,
            .perf_metrics = self.perf_metrics,
        };
    }
};

pub const FocusOpts = struct {
    /// Participates in keyboard focus navigation.
    focusable: bool = true,
    /// Left/Right adjust the widget's value (reported via `Interaction.delta`) instead of moving focus.
    picker: bool = false,
    /// Receives focus when the screen has no valid remembered focus.
    preferred: bool = false,
};

pub const Interaction = struct {
    hovered: bool = false,
    focused: bool = false,
    activated: bool = false,
    /// Picker value step requested this frame (-1, 0, +1).
    delta: i32 = 0,
};

/// Position and drag offset state for a draggable floating tool window.
pub const FloatingWindowState = struct {
    initialized_pos: bool = false,
    x: f32 = 0.0,
    y: f32 = 66.0,
    drag_offset_x: f32 = 0.0,
    drag_offset_y: f32 = 0.0,
};
