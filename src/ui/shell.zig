//! Clay UI shell owning the arena, per-frame string scratch buffer, pointer click state,
//! keyboard focus/navigation state, `UiEvent` queue, `playfield_slot` lookup, and top-level
//! screen router.
//!
//! ## Keyboard focus model
//!
//! Focusable widgets call `interact()` during the build pass, which registers them in
//! declaration order and reports `focused` / `activated` / picker `delta` based on the focus
//! at the *start* of the frame. After `endLayout()`, `resolveFocus()` validates the focus and
//! applies Up/Down/Left/Right/Tab movement spatially using the fresh bounding boxes; the new
//! focus takes effect on the next frame. Focus is remembered per `RunPhase`.
const std = @import("std");
const app_build_options = @import("app_build_options");
const clay = @import("clay");
const zrend = @import("zrend");
const gravity_sniper = @import("gravity_sniper");
const ui_audio = @import("audio.zig");
const ui_display = @import("display.zig");
const ui_input = @import("input.zig");
const ui_fonts = @import("fonts.zig");
const perf = @import("perf.zig");
const widgets = @import("widgets.zig");
const hud = @import("screens/hud.zig");
const title = @import("screens/title.zig");
const practice_select = @import("screens/practice_select.zig");
const leaderboard_screen = @import("screens/leaderboard.zig");
const pause = @import("screens/pause.zig");
const settings_screen = @import("screens/settings.zig");
const summary = @import("screens/summary.zig");
const perf_window = @import("screens/perf_window.zig");
const gravity_window = @import("screens/gravity_window.zig");
const editor_contract = @import("editor_contract.zig");
const editor_screen = @import("screens/editor/root.zig");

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

/// Physical surface dimensions and logical UI scale factor passed to `UiShell.buildFrame`.
pub const LayoutSurface = struct {
    width: f32,
    height: f32,
    scale: f32 = 1.0,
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
    monitor_resolution: ui_display.Resolution = ui_display.Resolution.default,
    available_resolutions: []const ui_display.Resolution = &ui_display.STANDARD_RESOLUTIONS,
    display_confirm: ?DisplayConfirmView = null,
    fps: i32 = 60,
    ui_time: f32 = 0.0,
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

const Focusable = struct {
    id: clay.ElementId,
    picker: bool,
    preferred: bool,
};

const MAX_FOCUSABLES = 48;

pub const ErrorStats = struct {
    count: usize = 0,
    last_type: ?clay.ErrorType = null,
};

fn onClayError(err: clay.TypedErrorData(*ErrorStats)) void {
    err.user_data.count += 1;
    err.user_data.last_type = err.error_type;
}

pub const UiShell = struct {
    allocator: std.mem.Allocator,
    clay_mem: []u8,
    ctx: *clay.Context,
    error_stats: *ErrorStats,

    // Per-frame backing storage for dynamic Clay strings (valid until next `buildFrame`).
    text_scratch: [16384]u8 = undefined,
    text_used: usize = 0,

    // Per-frame backing storage for typed Clay `.custom` payloads (e.g. UI sprites).
    custom_scratch: [96]UiCustomPayload = undefined,
    custom_used: usize = 0,

    // Current-frame logical screen and pointer state captured before `beginLayout()` so widgets
    // detect clicks and drags inline in logical UI space.
    screen_dims: clay.Dimensions = .{ .width = 1280, .height = 800 },
    ui_scale: f32 = 1.0,
    mouse_pos: clay.Vector2 = .{ .x = 0, .y = 0 },
    mouse_pressed: bool = false,
    mouse_down: bool = false,
    mouse_released: bool = false,

    // Single exclusive pointer drag owner across sliders and floating windows (0 = none).
    active_drag_id: u32 = 0,
    drag_alive_this_frame: bool = false,

    // Explicit pointer suppression for underlying layers while a modal overlay is open.
    pointer_suppressed: bool = false,

    // Previous-frame bounding boxes of higher-z floating windows occluding lower ones.
    floating_occluders: [8]clay.BoundingBox = undefined,
    floating_occluder_count: usize = 0,
    // Completed-frame bounding boxes of all visible floating windows (for `wantsPointer`).
    last_floating_occluders: [8]clay.BoundingBox = undefined,
    last_floating_occluder_count: usize = 0,

    // Keyboard navigation input for the current frame.
    nav: NavInput = .{},

    // Focusables registered during the current (or most recent) build pass, in declaration order.
    focusables: [MAX_FOCUSABLES]Focusable = undefined,
    focus_count: usize = 0,
    // `ElementId.id` of the focused widget (0 = none).
    focused_id: u32 = 0,
    // Remembered focus per screen.
    focus_memory: std.EnumArray(types.RunPhase, u32) = std.EnumArray(types.RunPhase, u32).initFill(0),
    last_phase: ?types.RunPhase = null,
    // Read-only hover/focus transition tracking exposed via `feedback()`.
    last_hovered_id: u32 = 0,
    frame_hovered_id: u32 = 0,
    last_feedback: UiFeedback = .{},

    // Per-frame emitted events collected from widget interactions.
    events: [16]UiEvent = undefined,
    event_count: usize = 0,
    editor_events: [32]EditorEvent = undefined,
    editor_event_count: usize = 0,

    last_commands: []const clay.RenderCommand = &.{},
    playfield_box: clay.BoundingBox = .{},
    playfield_found: bool = false,
    perf_window: widgets.FloatingWindowState = .{},
    gravity_window: widgets.FloatingWindowState = .{},

    pub fn init(
        allocator: std.mem.Allocator,
        initial_dims: clay.Dimensions,
        comptime measure_fn: fn ([]const u8, *clay.TextElementConfig) clay.Dimensions,
    ) !UiShell {
        const error_stats = try allocator.create(ErrorStats);
        errdefer allocator.destroy(error_stats);
        error_stats.* = .{};

        clay.setMaxElementCount(2048);
        clay.setMaxMeasureTextCacheWordCount(4096);
        const mem_size = clay.minMemorySize();
        const clay_mem = try allocator.alloc(u8, mem_size);
        errdefer allocator.free(clay_mem);

        const err_handler = clay.ErrorHandler.init(*ErrorStats, error_stats, onClayError);
        const ctx = clay.initialize(clay.Arena.init(clay_mem), initial_dims, err_handler) orelse return error.ClayInitFailed;
        clay.setCurrentContext(ctx);
        clay.setMeasureTextFunction(void, {}, measure_fn);

        return .{
            .allocator = allocator,
            .clay_mem = clay_mem,
            .ctx = ctx,
            .error_stats = error_stats,
        };
    }

    pub fn deinit(self: *UiShell) void {
        if (clay.getCurrentContext() == self.ctx) {
            clay.setCurrentContext(null);
        }
        self.allocator.free(self.clay_mem);
        self.allocator.destroy(self.error_stats);
    }

    pub fn fmt(self: *UiShell, comptime format_str: []const u8, args: anytype) []const u8 {
        const remaining = self.text_scratch[self.text_used..];
        const written = std.fmt.bufPrint(remaining, format_str, args) catch return "...";
        self.text_used += written.len;
        return written;
    }

    /// Allocates a per-frame typed `UiCustomPayload` in scratch memory for a Clay `.custom` element.
    pub fn allocCustom(self: *UiShell, payload: UiCustomPayload) ?*anyopaque {
        if (self.custom_used >= self.custom_scratch.len) return null;
        const slot = &self.custom_scratch[self.custom_used];
        slot.* = payload;
        self.custom_used += 1;
        return @ptrCast(slot);
    }

    pub fn emit(self: *UiShell, ev: UiEvent) void {
        if (self.event_count < self.events.len) {
            self.events[self.event_count] = ev;
            self.event_count += 1;
        }
    }

    pub fn emitEditor(self: *UiShell, ev: EditorEvent) void {
        if (comptime !app_build_options.enable_editor) return;
        if (self.editor_event_count < self.editor_events.len) {
            self.editor_events[self.editor_event_count] = ev;
            self.editor_event_count += 1;
        }
    }

    pub fn isDraggingElement(self: *const UiShell, id: clay.ElementId) bool {
        return self.active_drag_id != 0 and self.active_drag_id == id.id;
    }

    pub fn isAnyDragging(self: *const UiShell) bool {
        return self.active_drag_id != 0;
    }

    /// Returns `true` and refreshes liveness when `id` owns the active pointer drag this frame.
    pub fn continueDrag(self: *UiShell, id: clay.ElementId) bool {
        if (self.pointer_suppressed) return false;
        if (self.active_drag_id != 0 and self.active_drag_id == id.id and self.mouse_down) {
            self.drag_alive_this_frame = true;
            return true;
        }
        return false;
    }

    /// Claims exclusive pointer drag ownership for `id` on mouse press if no other widget owns it.
    pub fn tryBeginDrag(self: *UiShell, id: clay.ElementId) bool {
        if (self.pointer_suppressed) return false;
        if (self.active_drag_id == 0 and self.mouse_pressed and self.mouse_down) {
            self.active_drag_id = id.id;
            self.drag_alive_this_frame = true;
            return true;
        }
        return false;
    }

    /// Suppresses pointer hover, click, and drag interactions for subsequently built
    /// underlying layers (such as chrome behind an open modal overlay).
    pub fn setPointerSuppressed(self: *UiShell, suppressed: bool) void {
        self.pointer_suppressed = suppressed;
    }

    pub fn isPointerOccluded(self: *const UiShell) bool {
        if (self.pointer_suppressed) return true;
        const p = self.mouse_pos;
        for (self.floating_occluders[0..self.floating_occluder_count]) |box| {
            if (p.x >= box.x and p.x <= box.x + box.width and
                p.y >= box.y and p.y <= box.y + box.height)
            {
                return true;
            }
        }
        return false;
    }

    /// Returns `true` when the UI owns the pointer (either an active widget/window drag
    /// or `mouse_phys` falls inside a visible floating tool window) so canvas interactions
    /// behind floating chrome do not fire.
    pub fn wantsPointer(self: *const UiShell, mouse_phys: clay.Vector2) bool {
        if (self.active_drag_id != 0) return true;
        const s: f32 = if (std.math.isFinite(self.ui_scale) and self.ui_scale > 1e-3) self.ui_scale else 1.0;
        const p: clay.Vector2 = .{ .x = mouse_phys.x / s, .y = mouse_phys.y / s };
        for (self.last_floating_occluders[0..self.last_floating_occluder_count]) |box| {
            if (p.x >= box.x and p.x <= box.x + box.width and
                p.y >= box.y and p.y <= box.y + box.height)
            {
                return true;
            }
        }
        return false;
    }

    fn recordFloatingOccluder(self: *UiShell, id: clay.ElementId) void {
        if (self.floating_occluder_count >= self.floating_occluders.len) return;
        const data = clay.getElementData(id);
        if (data.found) {
            self.floating_occluders[self.floating_occluder_count] = data.bounding_box;
            self.floating_occluder_count += 1;
        }
    }

    pub fn wasClicked(self: *const UiShell, id: clay.ElementId) bool {
        return !self.isPointerOccluded() and self.mouse_released and clay.pointerOver(id);
    }

    /// Registers `id` for keyboard focus (unless `opts.focusable == false`) and reports its
    /// hover / focus / activation (click or Enter while focused) / picker step for this frame.
    pub fn interact(self: *UiShell, id: clay.ElementId, opts: FocusOpts) Interaction {
        const pointer_ok = !self.isPointerOccluded();
        var result: Interaction = .{
            .hovered = pointer_ok and clay.pointerOver(id),
            .activated = pointer_ok and self.wasClicked(id),
        };
        if (result.hovered) {
            self.frame_hovered_id = id.id;
        }
        if (!opts.focusable) return result;

        if (self.focus_count < self.focusables.len) {
            self.focusables[self.focus_count] = .{ .id = id, .picker = opts.picker, .preferred = opts.preferred };
            self.focus_count += 1;
        }

        if (self.focused_id != 0 and id.id == self.focused_id) {
            result.focused = true;
            if (opts.picker) {
                if (self.nav.left) result.delta -= 1;
                if (self.nav.right) result.delta += 1;
            } else if (self.nav.activate) {
                result.activated = true;
            }
        }
        return result;
    }

    pub fn isFocused(self: *const UiShell, id: clay.ElementId) bool {
        return self.focused_id != 0 and self.focused_id == id.id;
    }

    pub fn eventsSlice(self: *const UiShell) []const UiEvent {
        return self.events[0..self.event_count];
    }

    pub fn editorEventsSlice(self: *const UiShell) []const EditorEvent {
        return self.editor_events[0..self.editor_event_count];
    }

    pub fn feedback(self: *const UiShell) UiFeedback {
        return self.last_feedback;
    }

    pub fn renderCommands(self: *const UiShell) []const clay.RenderCommand {
        return self.last_commands;
    }

    pub fn playfieldBox(self: *const UiShell) ?clay.BoundingBox {
        if (!self.playfield_found) return null;
        return self.playfield_box;
    }

    /// Returns the playfield viewport slot in physical render-surface pixels (`playfieldBox() * ui_scale`).
    pub fn playfieldBoxPhysical(self: *const UiShell) ?clay.BoundingBox {
        if (!self.playfield_found) return null;
        const s = self.ui_scale;
        return .{
            .x = self.playfield_box.x * s,
            .y = self.playfield_box.y * s,
            .width = self.playfield_box.width * s,
            .height = self.playfield_box.height * s,
        };
    }

    pub fn errorCount(self: *const UiShell) usize {
        return self.error_stats.count;
    }

    /// Invalidates Clay's cached text measurements after font atlases are re-rasterized.
    pub fn invalidateTextCache(self: *UiShell) void {
        clay.setCurrentContext(self.ctx);
        clay.resetMeasureTextCache();
    }

    /// Runs one complete Clay layout pass in logical UI space (`surface / surface.scale`),
    /// dividing physical pointer coordinates by `surface.scale` so hitboxes, sliders, floating
    /// windows, and spatial focus stay aligned with `ClayUiPass`'s scaled output.
    pub fn buildFrame(
        self: *UiShell,
        surface: LayoutSurface,
        input: UiInput,
        view: UiView,
    ) void {
        const s: f32 = if (std.math.isFinite(surface.scale) and surface.scale > 1e-3) surface.scale else 1.0;
        self.ui_scale = s;

        const logical_dims: clay.Dimensions = .{
            .width = @max(1.0, surface.width / s),
            .height = @max(1.0, surface.height / s),
        };
        const logical_mouse: clay.Vector2 = .{
            .x = input.mouse_pos.x / s,
            .y = input.mouse_pos.y / s,
        };

        clay.setCurrentContext(self.ctx);
        clay.setLayoutDimensions(logical_dims);
        clay.setPointerState(logical_mouse, input.mouse_down);

        const had_active_drag = self.active_drag_id != 0;
        if (!input.mouse_down) {
            self.active_drag_id = 0;
        }
        self.drag_alive_this_frame = false;
        self.pointer_suppressed = false;
        self.floating_occluder_count = 0;

        self.screen_dims = logical_dims;
        self.mouse_pos = logical_mouse;
        self.mouse_pressed = input.mouse_pressed;
        self.mouse_down = input.mouse_down;
        self.text_used = 0;
        self.custom_used = 0;
        self.event_count = 0;
        self.editor_event_count = 0;
        self.mouse_released = input.mouse_released and !had_active_drag;
        self.nav = input.nav;
        const prev_focused_id = self.focused_id;
        const prev_hovered_id = self.last_hovered_id;
        self.frame_hovered_id = 0;

        // Screen transition: remember the old screen's focus and restore the new screen's.
        const phase = view.snapshot.phase;
        const phase_changed = self.last_phase == null or self.last_phase.? != phase;
        if (phase_changed) {
            if (self.last_phase) |lp| self.focus_memory.set(lp, self.focused_id);
            self.focused_id = self.focus_memory.get(phase);
            self.last_phase = phase;
        } else if (self.nav.pointer_moved and !had_active_drag) {
            // Mouse movement over a focusable moves keyboard focus to it (single highlight).
            for (self.focusables[0..self.focus_count]) |f| {
                if (clay.pointerOver(f.id)) {
                    self.focused_id = f.id.id;
                    break;
                }
            }
        }
        self.focus_count = 0;

        clay.beginLayout();

        if (comptime app_build_options.enable_editor) {
            if (view.editor) |ed_view| {
                editor_screen.build(self, ed_view);
            } else {
                self.buildGameScreens(view, phase);
            }
        } else {
            self.buildGameScreens(view, phase);
        }

        // Ensure floating tool windows are never suppressed by an underlying screen.
        self.pointer_suppressed = false;

        // Optional floating tool windows evaluated in reverse z-order (z=41 -> z=40) so
        // topmost windows exclusively claim drags and occlude pointer hits on lower windows.
        if (view.show_gravity_window) {
            gravity_window.build(self, view.snapshot.gravity, view.perf_metrics != null);
            self.recordFloatingOccluder(clay.ElementId.initStatic(gravity_window.WINDOW_ID));
        }
        if (view.perf_metrics) |pm| {
            perf_window.build(self, pm);
            self.recordFloatingOccluder(clay.ElementId.initStatic(perf_window.WINDOW_ID));
        }
        self.floating_occluder_count = 0;

        // Release drag if the dragged widget or floating window was not rendered this frame.
        if (!self.drag_alive_this_frame) {
            self.active_drag_id = 0;
        }

        self.last_commands = clay.endLayout();

        // Capture fresh floating window bounds after endLayout for `wantsPointer`.
        self.last_floating_occluder_count = 0;
        if (view.show_gravity_window) self.recordCompletedFloating(clay.ElementId.initStatic(gravity_window.WINDOW_ID));
        if (view.perf_metrics != null) self.recordCompletedFloating(clay.ElementId.initStatic(perf_window.WINDOW_ID));

        const pf_data = clay.getElementData(clay.ElementId.initStatic(hud.PLAYFIELD_SLOT_ID));
        self.playfield_found = pf_data.found;
        if (pf_data.found) {
            self.playfield_box = pf_data.bounding_box;
        }

        self.resolveFocus();

        self.last_feedback = .{
            .focus_changed = !phase_changed and prev_focused_id != 0 and self.focused_id != 0 and self.focused_id != prev_focused_id,
            .hover_changed = !phase_changed and self.frame_hovered_id != 0 and self.frame_hovered_id != prev_hovered_id,
        };
        self.last_hovered_id = self.frame_hovered_id;
    }

    fn buildGameScreens(self: *UiShell, view: UiView, phase: types.RunPhase) void {
        // Base chrome (HUD bar + open playfield viewport slot + bottom hints).
        hud.build(self, view);

        // Route active modal overlay cleanly by phase.
        switch (phase) {
            .playing => {},
            .title => title.build(self, view),
            .practice_select => practice_select.build(self, view),
            .leaderboard => leaderboard_screen.build(self, view),
            .paused => pause.build(self, view),
            .settings => settings_screen.build(self, view),
            .hole_clear, .course_complete => summary.build(self, view),
        }
    }

    fn recordCompletedFloating(self: *UiShell, id: clay.ElementId) void {
        if (self.last_floating_occluder_count >= self.last_floating_occluders.len) return;
        const data = clay.getElementData(id);
        if (data.found) {
            self.last_floating_occluders[self.last_floating_occluder_count] = data.bounding_box;
            self.last_floating_occluder_count += 1;
        }
    }

    fn indexOfFocused(self: *const UiShell) ?usize {
        if (self.focused_id == 0) return null;
        for (self.focusables[0..self.focus_count], 0..) |f, i| {
            if (f.id.id == self.focused_id) return i;
        }
        return null;
    }

    /// Validates focus against this frame's focusables and applies navigation movement.
    fn resolveFocus(self: *UiShell) void {
        const list = self.focusables[0..self.focus_count];
        if (list.len == 0) return;

        const cur = self.indexOfFocused() orelse blk: {
            var idx: usize = 0;
            for (list, 0..) |f, i| {
                if (f.preferred) {
                    idx = i;
                    break;
                }
            }
            self.focused_id = list[idx].id.id;
            break :blk idx;
        };

        const nav = self.nav;
        const next: usize = if (nav.next)
            (cur + 1) % list.len
        else if (nav.prev)
            (cur + list.len - 1) % list.len
        else if (nav.up)
            self.spatialVertical(cur, .up)
        else if (nav.down)
            self.spatialVertical(cur, .down)
        else if ((nav.left or nav.right) and !list[cur].picker)
            self.spatialHorizontal(cur, if (nav.left) .left else .right)
        else
            cur;

        self.focused_id = list[next].id.id;
    }

    const Dir = enum { up, down, left, right };

    fn boxOf(f: Focusable) clay.BoundingBox {
        return clay.getElementData(f.id).bounding_box;
    }

    /// Picks the nearest focusable row above/below `cur`, breaking ties on that row by
    /// horizontal center alignment (and then declaration order). Wraps to the opposite
    /// extreme row when nothing lies in that direction.
    fn spatialVertical(self: *const UiShell, cur: usize, dir: Dir) usize {
        const list = self.focusables[0..self.focus_count];
        const a = boxOf(list[cur]);
        const a_cx = a.x + a.width * 0.5;
        const eps: f32 = 1.0;
        const row_tol: f32 = 4.0;

        // Pass 1: find the nearest vertical gap strictly in `dir`.
        var min_gap: f32 = std.math.floatMax(f32);
        var found_dir = false;
        for (list, 0..) |f, i| {
            if (i == cur) continue;
            const b = boxOf(f);
            const gap = switch (dir) {
                .down => b.y - (a.y + a.height),
                .up => a.y - (b.y + b.height),
                else => unreachable,
            };
            if (gap < -eps) continue;
            const clamped = @max(gap, 0.0);
            if (clamped < min_gap) {
                min_gap = clamped;
                found_dir = true;
            }
        }

        if (found_dir) {
            var best: ?usize = null;
            var best_dx: f32 = std.math.floatMax(f32);
            for (list, 0..) |f, i| {
                if (i == cur) continue;
                const b = boxOf(f);
                const gap = switch (dir) {
                    .down => b.y - (a.y + a.height),
                    .up => a.y - (b.y + b.height),
                    else => unreachable,
                };
                if (gap < -eps) continue;
                if (@max(gap, 0.0) > min_gap + row_tol) continue;
                const dx = @abs((b.x + b.width * 0.5) - a_cx);
                if (dx < best_dx - 0.5) {
                    best_dx = dx;
                    best = i;
                }
            }
            if (best) |b| return b;
        }

        // Wrap: find the opposite extreme row (top-most for .down, bottom-most for .up),
        // then pick the item on that row closest horizontally to `cur`.
        var extreme_y: f32 = if (dir == .down) std.math.floatMax(f32) else -std.math.floatMax(f32);
        for (list, 0..) |f, i| {
            if (i == cur) continue;
            const b = boxOf(f);
            if (dir == .down) {
                if (b.y < extreme_y) extreme_y = b.y;
            } else {
                if (b.y > extreme_y) extreme_y = b.y;
            }
        }

        var best: ?usize = null;
        var best_dx: f32 = std.math.floatMax(f32);
        for (list, 0..) |f, i| {
            if (i == cur) continue;
            const b = boxOf(f);
            if (@abs(b.y - extreme_y) > row_tol) continue;
            const dx = @abs((b.x + b.width * 0.5) - a_cx);
            if (dx < best_dx - 0.5) {
                best_dx = dx;
                best = i;
            }
        }
        return best orelse cur;
    }

    /// Picks the nearest focusable to the left/right within the same row (no wrap).
    fn spatialHorizontal(self: *const UiShell, cur: usize, dir: Dir) usize {
        const list = self.focusables[0..self.focus_count];
        const a = boxOf(list[cur]);
        const a_cy = a.y + a.height * 0.5;
        const eps: f32 = 1.0;

        var best: ?usize = null;
        var best_score: f32 = std.math.floatMax(f32);
        for (list, 0..) |f, i| {
            if (i == cur) continue;
            const b = boxOf(f);
            const overlaps_row = b.y < a.y + a.height and b.y + b.height > a.y;
            if (!overlaps_row) continue;
            const gap = switch (dir) {
                .right => b.x - (a.x + a.width),
                .left => a.x - (b.x + b.width),
                else => unreachable,
            };
            if (gap < -eps) continue;
            const score = @max(gap, 0.0) + 2.0 * @abs((b.y + b.height * 0.5) - a_cy);
            if (score < best_score - 0.5) {
                best_score = score;
                best = i;
            }
        }
        return best orelse cur;
    }
};

// ====================================================================
// HEADLESS CLAY LAYOUT TESTS
// ====================================================================

const testing = std.testing;

test "UiShell - lays out every RunPhase screen cleanly with zero Clay errors and valid playfield_slot" {
    var font_set = try ui_fonts.FontSet.initMonospace(testing.allocator, @fromBackingInt(@intCast(1)), 1.0);
    defer font_set.deinit(testing.allocator, null);
    ui_fonts.setActiveFonts(&font_set);
    defer ui_fonts.setActiveFonts(null);

    var ui = try UiShell.init(testing.allocator, .{ .width = 1280, .height = 720 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    const kb = ActionKeyNames.defaults();
    var test_pack = try gravity_sniper.test_fixtures.createTestPack(testing.allocator);
    defer test_pack.deinit(testing.allocator);
    const packs = [_]gravity_sniper.CoursePack{test_pack};

    var lb = gravity_sniper.LeaderboardStore.init();
    defer lb.deinit(testing.allocator);
    _ = try lb.recordCourseRun(testing.allocator, &test_pack, .course, "ACE", &.{ 2, 2, 3, 3, 3, 3, 3, 3, 4, 4 });

    var snap: RenderSnapshot = .{
        .pack_id = test_pack.id,
        .pack_name = test_pack.name,
        .hole_count = test_pack.holeCount(),
        .hole_index = 3,
        .hole_name = types.HoleName.fromSlice("Mirror Bank"),
        .hole_par = 3,
        .strokes_this_hole = 2,
        .total_strokes = 6,
        .holes_completed = 2,
        .course_par_completed = 4,
        .course_total_par = test_pack.totalPar(),
    };

    const phases = [_]types.RunPhase{
        .title,
        .practice_select,
        .leaderboard,
        .playing,
        .hole_clear,
        .course_complete,
        .paused,
        .settings,
    };

    for (phases) |phase| {
        snap.phase = phase;
        ui.buildFrame(
            .{ .width = 1280, .height = 720 },
            .{},
            .{
                .snapshot = &snap,
                .bindings = &kb,
                .packs = &packs,
                .leaderboard = &lb,
                .settings_tab = if (phase == .settings) .display else .controls,
                .capturing_action = if (phase == .settings) .fire else null,
                .fps = 60,
            },
        );

        try testing.expectEqual(@as(usize, 0), ui.errorCount());
        try testing.expect(ui.renderCommands().len > 0);
        const pf = ui.playfieldBox() orelse return error.MissingPlayfieldSlot;
        try testing.expect(pf.width > 1000.0);
        try testing.expect(pf.height > 500.0);

        const bar = clay.getElementData(clay.ElementId.initStatic("hud_bottom_bar"));
        try testing.expect(bar.found);
        try testing.expectApproxEqAbs(@as(f32, 1280.0), bar.bounding_box.width, 1.0);
        try testing.expectApproxEqAbs(@as(f32, 36.0), bar.bounding_box.height, 1.0);
        try testing.expectApproxEqAbs(@as(f32, 720.0 - 36.0), bar.bounding_box.y, 1.0);
    }
}

test "UiShell - pointer clicks emit UiEvents and window resizes reflow cleanly" {
    var ui = try UiShell.init(testing.allocator, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    const kb = ActionKeyNames.defaults();
    var test_pack = try gravity_sniper.test_fixtures.createTestPack(testing.allocator);
    defer test_pack.deinit(testing.allocator);
    const packs = [_]gravity_sniper.CoursePack{test_pack};

    var snap: RenderSnapshot = .{
        .phase = .title,
        .pack_id = test_pack.id,
        .pack_name = test_pack.name,
        .hole_count = test_pack.holeCount(),
    };

    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{}, .{
        .snapshot = &snap,
        .bindings = &kb,
        .packs = &packs,
    });
    const start_box = clay.getElementData(clay.ElementId.initStatic("title_play_course")).bounding_box;
    try testing.expect(start_box.width > 100.0 and start_box.height >= 30.0);

    ui.buildFrame(
        .{ .width = 1280, .height = 800 },
        .{
            .mouse_pos = .{ .x = start_box.x + start_box.width * 0.5, .y = start_box.y + start_box.height * 0.5 },
            .mouse_released = true,
        },
        .{ .snapshot = &snap, .bindings = &kb, .packs = &packs },
    );
    try testing.expectEqual(@as(usize, 1), ui.eventsSlice().len);
    try testing.expectEqual(UiEvent.start_course, ui.eventsSlice()[0]);

    snap.phase = .playing;
    for ([_]LayoutSurface{
        .{ .width = 1920, .height = 1080 },
        .{ .width = 960, .height = 600 },
    }) |dims| {
        ui.buildFrame(dims, .{}, .{ .snapshot = &snap, .bindings = &kb });
        try testing.expectEqual(@as(usize, 0), ui.errorCount());
        const pf = ui.playfieldBox() orelse return error.MissingPlayfieldSlot;
        try testing.expect(pf.width > 0.0 and pf.height > 0.0);
    }
}

// --------------------------------------------------------------------
// Keyboard navigation tests
// --------------------------------------------------------------------

const NavHarness = struct {
    ui: UiShell,
    kb: ActionKeyNames,
    pack: gravity_sniper.CoursePack,
    snap: RenderSnapshot,
    lb_tab: u32 = 0,
    settings_tab: SettingsTab = .display,

    fn init() !NavHarness {
        var pack = try gravity_sniper.test_fixtures.createTestPack(testing.allocator);
        errdefer pack.deinit(testing.allocator);
        return .{
            .ui = try UiShell.init(testing.allocator, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText),
            .kb = ActionKeyNames.defaults(),
            .pack = pack,
            .snap = .{
                .phase = .title,
                .pack_id = pack.id,
                .pack_name = pack.name,
                .hole_count = pack.holeCount(),
                .course_total_par = pack.totalPar(),
            },
        };
    }

    fn deinit(self: *NavHarness) void {
        self.pack.deinit(testing.allocator);
        self.ui.deinit();
    }

    fn frame(self: *NavHarness, input: UiInput) []const UiEvent {
        const packs = [_]gravity_sniper.CoursePack{self.pack};
        self.ui.buildFrame(.{ .width = 1280, .height = 800 }, input, .{
            .snapshot = &self.snap,
            .bindings = &self.kb,
            .packs = &packs,
            .leaderboard_tab = self.lb_tab,
            .settings_tab = self.settings_tab,
        });
        return self.ui.eventsSlice();
    }

    fn nav(self: *NavHarness, n: NavInput) []const UiEvent {
        return self.frame(.{ .nav = n });
    }

    fn expectFocus(self: *NavHarness, comptime label: []const u8) !void {
        if (!self.ui.isFocused(clay.ElementId.initStatic(label))) {
            std.debug.print("expected focus on '{s}'\n", .{label});
            return error.WrongFocus;
        }
    }
};

test "Title screen Level Editor button respects compile-time enable_editor option" {
    var h = try NavHarness.init();
    defer h.deinit();

    _ = h.nav(.{});
    const ed_btn = clay.getElementData(clay.ElementId.initStatic("title_level_editor"));
    if (comptime app_build_options.enable_editor) {
        try testing.expect(ed_btn.found);
    } else {
        try testing.expect(!ed_btn.found);
    }
}

test "UiShell.wantsPointer detects pointer inside floating tool window and ignores open canvas" {
    var h = try NavHarness.init();
    defer h.deinit();

    var pm = perf.PerfMetrics.init();
    const kb = ActionKeyNames.defaults();
    h.ui.buildFrame(.{ .width = 1280, .height = 800, .scale = 1.0 }, .{}, .{
        .snapshot = &h.snap,
        .bindings = &kb,
        .perf_metrics = &pm,
    });

    const pwin = clay.getElementData(clay.ElementId.initStatic(perf_window.WINDOW_ID));
    try testing.expect(pwin.found);
    const inside: clay.Vector2 = .{
        .x = pwin.bounding_box.x + pwin.bounding_box.width * 0.5,
        .y = pwin.bounding_box.y + pwin.bounding_box.height * 0.5,
    };
    try testing.expect(h.ui.wantsPointer(inside));
    try testing.expect(!h.ui.wantsPointer(.{ .x = 640.0, .y = 400.0 }));
}

test "Nav - title focuses Play Course by default and Enter emits start_course" {
    var h = try NavHarness.init();
    defer h.deinit();

    _ = h.nav(.{});
    try h.expectFocus("title_play_course");

    const evs = h.nav(.{ .activate = true });
    try testing.expectEqual(@as(usize, 1), evs.len);
    try testing.expectEqual(UiEvent.start_course, evs[0]);
}

test "Nav - spatial up/down/left/right on title and mode-aware Pause/Summary buttons" {
    var h = try NavHarness.init();
    defer h.deinit();

    _ = h.nav(.{});
    try h.expectFocus("title_play_course");

    _ = h.nav(.{ .down = true });
    _ = h.nav(.{});
    try h.expectFocus("title_practice");

    _ = h.nav(.{ .right = true });
    _ = h.nav(.{});
    try h.expectFocus("title_leaderboard");

    _ = h.nav(.{ .down = true });
    _ = h.nav(.{});
    try h.expectFocus("title_quit");

    // Pause in Course Mode omits pause_replay; Pause in Practice Mode includes pause_replay.
    h.snap.phase = .paused;
    h.snap.play_mode = .course;
    _ = h.nav(.{});
    try testing.expect(!clay.getElementData(clay.ElementId.initStatic("pause_replay")).found);
    try testing.expect(clay.getElementData(clay.ElementId.initStatic("pause_restart")).found);

    h.snap.play_mode = .practice;
    _ = h.nav(.{});
    try testing.expect(clay.getElementData(clay.ElementId.initStatic("pause_replay")).found);
}

test "Nav - hole_clear supports Next Hole in Course Mode and Replay Hole in Practice Mode" {
    var h = try NavHarness.init();
    defer h.deinit();

    h.snap.phase = .hole_clear;
    h.snap.play_mode = .course;
    _ = h.nav(.{});
    try h.expectFocus("summary_next");
    try testing.expect(!clay.getElementData(clay.ElementId.initStatic("summary_replay")).found);

    const next_evs = h.nav(.{ .activate = true });
    try testing.expectEqual(@as(usize, 1), next_evs.len);
    try testing.expectEqual(UiEvent.continue_summary, next_evs[0]);

    h.snap.play_mode = .practice;
    h.ui.focused_id = 0;
    _ = h.nav(.{});
    try h.expectFocus("summary_replay");
    const replay_evs = h.nav(.{ .activate = true });
    try testing.expectEqual(@as(usize, 1), replay_evs.len);
    try testing.expectEqual(UiEvent.replay_hole, replay_evs[0]);
}

test "Nav - focus is remembered per screen" {
    var h = try NavHarness.init();
    defer h.deinit();

    _ = h.nav(.{});
    _ = h.nav(.{ .down = true });
    _ = h.nav(.{});
    try h.expectFocus("title_practice");

    h.snap.phase = .settings;
    h.settings_tab = .controls;
    _ = h.nav(.{});
    _ = h.nav(.{});
    try testing.expect(h.ui.isFocused(clay.ElementId.initStatic("settings_tab_display")) or
        h.ui.isFocused(clay.ElementId.initIndex("keybind_row", 0)));

    h.snap.phase = .title;
    _ = h.nav(.{});
    try h.expectFocus("title_practice");
}

test "Nav - pointer movement moves focus; stationary pointer does not steal it" {
    var h = try NavHarness.init();
    defer h.deinit();

    _ = h.nav(.{});
    const quit_box = clay.getElementData(clay.ElementId.initStatic("title_quit")).bounding_box;
    const over_quit: clay.Vector2 = .{ .x = quit_box.x + quit_box.width * 0.5, .y = quit_box.y + quit_box.height * 0.5 };

    _ = h.frame(.{ .mouse_pos = over_quit, .nav = .{ .pointer_moved = true } });
    _ = h.frame(.{ .mouse_pos = over_quit });
    try h.expectFocus("title_quit");

    _ = h.frame(.{ .mouse_pos = over_quit, .nav = .{ .up = true } });
    _ = h.frame(.{ .mouse_pos = over_quit });
    try h.expectFocus("title_leaderboard");
}

test "Nav - playing phase has no focusables and nav emits nothing" {
    var h = try NavHarness.init();
    defer h.deinit();

    h.snap.phase = .playing;
    try testing.expectEqual(@as(usize, 0), h.nav(.{ .activate = true, .down = true }).len);
    try testing.expectEqual(@as(usize, 0), h.ui.focus_count);
}

test "PerfWindow - lays out cleanly, drags via title bar, clamps on resize, and closes cleanly" {
    var ui = try UiShell.init(testing.allocator, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    const kb = ActionKeyNames.defaults();
    const snap: RenderSnapshot = .{
        .phase = .playing,
    };
    var pm = perf.PerfMetrics.init();
    for (0..40) |i| {
        pm.record(.{
            .frame_ms = 4.17 + @as(f32, @floatFromInt(i % 5)) * 0.5,
            .sim_ms = 0.25,
            .vfx_ms = 0.12,
            .ui_ms = 0.30,
            .render_ms = 0.85,
        });
    }

    // Pass 1: open perf window; verify layout, zero errors, and zero focusables stolen.
    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{}, .{
        .snapshot = &snap,
        .bindings = &kb,
        .fps = 240,
        .perf_metrics = &pm,
    });
    try testing.expectEqual(@as(usize, 0), ui.errorCount());
    try testing.expectEqual(@as(usize, 0), ui.focus_count);

    const win0 = clay.getElementData(clay.ElementId.initStatic(perf_window.WINDOW_ID));
    const title_bar = clay.getElementData(clay.ElementId.initStatic(perf_window.TITLE_BAR_ID));
    const close_btn = clay.getElementData(clay.ElementId.initStatic(perf_window.CLOSE_BTN_ID));
    const graph_box = clay.getElementData(clay.ElementId.initStatic(perf_window.GRAPH_ID));
    try testing.expect(win0.found and title_bar.found and close_btn.found and graph_box.found);
    try testing.expectApproxEqAbs(perf_window.WINDOW_WIDTH, win0.bounding_box.width, 1.0);
    try testing.expect(graph_box.bounding_box.height >= 70.0);

    // Pass 2: press on title bar (left side, away from close button) -> starts dragging.
    const grab_x = title_bar.bounding_box.x + 40.0;
    const grab_y = title_bar.bounding_box.y + title_bar.bounding_box.height * 0.5;
    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{ .x = grab_x, .y = grab_y },
        .mouse_pressed = true,
        .mouse_down = true,
    }, .{ .snapshot = &snap, .bindings = &kb, .perf_metrics = &pm });
    try testing.expect(ui.isDraggingElement(clay.ElementId.initStatic(perf_window.TITLE_BAR_ID)));

    // Pass 3: drag left by 200px and down by 120px.
    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{ .x = grab_x - 200.0, .y = grab_y + 120.0 },
        .mouse_down = true,
    }, .{ .snapshot = &snap, .bindings = &kb, .perf_metrics = &pm });
    const win1 = clay.getElementData(clay.ElementId.initStatic(perf_window.WINDOW_ID));
    try testing.expectApproxEqAbs(win0.bounding_box.x - 200.0, win1.bounding_box.x, 1.5);
    try testing.expectApproxEqAbs(win0.bounding_box.y + 120.0, win1.bounding_box.y, 1.5);

    // Pass 4: release mouse -> drag stops; resize smaller -> clamps inside screen.
    ui.buildFrame(.{ .width = 640, .height = 480 }, .{
        .mouse_pos = .{ .x = grab_x - 200.0, .y = grab_y + 120.0 },
        .mouse_released = true,
    }, .{ .snapshot = &snap, .bindings = &kb, .perf_metrics = &pm });
    try testing.expect(!ui.isAnyDragging());
    const win2 = clay.getElementData(clay.ElementId.initStatic(perf_window.WINDOW_ID));
    try testing.expect(win2.bounding_box.x >= 0.0);
    try testing.expect(win2.bounding_box.x + win2.bounding_box.width <= 640.5);

    // Pass 5: click close button -> emits `.toggle_perf`.
    const close2 = clay.getElementData(clay.ElementId.initStatic(perf_window.CLOSE_BTN_ID)).bounding_box;
    ui.buildFrame(.{ .width = 640, .height = 480 }, .{
        .mouse_pos = .{ .x = close2.x + close2.width * 0.5, .y = close2.y + close2.height * 0.5 },
        .mouse_released = true,
    }, .{ .snapshot = &snap, .bindings = &kb, .perf_metrics = &pm });
    try testing.expectEqual(@as(usize, 1), ui.eventsSlice().len);
    try testing.expectEqual(UiEvent.toggle_perf, ui.eventsSlice()[0]);

    // Pass 6: clicking HUD FPS pill also emits `.toggle_perf`.
    const hud_toggle = clay.getElementData(clay.ElementId.initStatic("hud_perf_toggle")).bounding_box;
    ui.buildFrame(.{ .width = 640, .height = 480 }, .{
        .mouse_pos = .{ .x = hud_toggle.x + hud_toggle.width * 0.5, .y = hud_toggle.y + hud_toggle.height * 0.5 },
        .mouse_released = true,
    }, .{ .snapshot = &snap, .bindings = &kb, .perf_metrics = null });
    try testing.expectEqual(@as(usize, 1), ui.eventsSlice().len);
    try testing.expectEqual(UiEvent.toggle_perf, ui.eventsSlice()[0]);
}

test "GravityWindow - drags, updates sliders and presets, clamps on resize, and closes cleanly" {
    var ui = try UiShell.init(testing.allocator, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    const kb = ActionKeyNames.defaults();
    var snap: RenderSnapshot = .{
        .phase = .playing,
    };

    // Pass 1: open gravity pop-out window; verify layout, zero errors, and zero focusables stolen.
    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{}, .{
        .snapshot = &snap,
        .bindings = &kb,
        .show_gravity_window = true,
    });
    try testing.expectEqual(@as(usize, 0), ui.errorCount());
    try testing.expectEqual(@as(usize, 0), ui.focus_count);

    const win0 = clay.getElementData(clay.ElementId.initStatic(gravity_window.WINDOW_ID));
    const title_bar = clay.getElementData(clay.ElementId.initStatic(gravity_window.TITLE_BAR_ID));
    const slider_g = clay.getElementData(clay.ElementId.initStatic(gravity_window.SLIDER_GRAVITY_G_ID));
    try testing.expect(win0.found and title_bar.found and slider_g.found);
    try testing.expectApproxEqAbs(gravity_window.WINDOW_WIDTH, win0.bounding_box.width, 1.0);

    // Pass 2: drag the Gravity G slider near its right end -> emits updated `.set_gravity_params`.
    const near_right_x = slider_g.bounding_box.x + slider_g.bounding_box.width * 0.85;
    const slider_cy = slider_g.bounding_box.y + slider_g.bounding_box.height * 0.5;
    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{ .x = near_right_x, .y = slider_cy },
        .mouse_pressed = true,
        .mouse_down = true,
    }, .{ .snapshot = &snap, .bindings = &kb, .show_gravity_window = true });
    try testing.expect(ui.isDraggingElement(clay.ElementId.initStatic(gravity_window.SLIDER_GRAVITY_G_ID)));
    try testing.expectEqual(@as(usize, 1), ui.eventsSlice().len);
    switch (ui.eventsSlice()[0]) {
        .set_gravity_params => |p| {
            try testing.expect(p.gravity_g > types.GravityParams.defaults.gravity_g);
            snap.gravity = p;
        },
        else => return error.UnexpectedEvent,
    }

    // Release slider drag.
    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{ .x = near_right_x, .y = slider_cy },
        .mouse_released = true,
    }, .{ .snapshot = &snap, .bindings = &kb, .show_gravity_window = true });
    try testing.expect(!ui.isAnyDragging());

    // Pass 3: click 1x preset -> sets classic gravity_g = 1600.0.
    const preset_1x = clay.getElementData(clay.ElementId.initStatic(gravity_window.PRESET_1X_ID)).bounding_box;
    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{ .x = preset_1x.x + preset_1x.width * 0.5, .y = preset_1x.y + preset_1x.height * 0.5 },
        .mouse_released = true,
    }, .{ .snapshot = &snap, .bindings = &kb, .show_gravity_window = true });
    try testing.expectEqual(@as(usize, 1), ui.eventsSlice().len);
    switch (ui.eventsSlice()[0]) {
        .set_gravity_params => |p| {
            try testing.expectApproxEqAbs(@as(f32, 1600.0), p.gravity_g, 1e-3);
            snap.gravity = p;
        },
        else => return error.UnexpectedEvent,
    }

    // Pass 4: drag title bar left by 150px and down by 80px.
    const grab_x = title_bar.bounding_box.x + 30.0;
    const grab_y = title_bar.bounding_box.y + title_bar.bounding_box.height * 0.5;
    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{ .x = grab_x, .y = grab_y },
        .mouse_pressed = true,
        .mouse_down = true,
    }, .{ .snapshot = &snap, .bindings = &kb, .show_gravity_window = true });
    try testing.expect(ui.isDraggingElement(clay.ElementId.initStatic(gravity_window.TITLE_BAR_ID)));

    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{ .x = grab_x - 150.0, .y = grab_y + 80.0 },
        .mouse_down = true,
    }, .{ .snapshot = &snap, .bindings = &kb, .show_gravity_window = true });
    const win1 = clay.getElementData(clay.ElementId.initStatic(gravity_window.WINDOW_ID));
    try testing.expectApproxEqAbs(win0.bounding_box.x - 150.0, win1.bounding_box.x, 1.5);
    try testing.expectApproxEqAbs(win0.bounding_box.y + 80.0, win1.bounding_box.y, 1.5);

    // Pass 5: release & resize smaller -> clamps inside screen; then click close button -> `.toggle_gravity`.
    ui.buildFrame(.{ .width = 640, .height = 480 }, .{
        .mouse_pos = .{ .x = grab_x - 150.0, .y = grab_y + 80.0 },
        .mouse_released = true,
    }, .{ .snapshot = &snap, .bindings = &kb, .show_gravity_window = true });
    try testing.expect(!ui.isAnyDragging());
    const win2 = clay.getElementData(clay.ElementId.initStatic(gravity_window.WINDOW_ID));
    try testing.expect(win2.bounding_box.x >= 0.0);
    try testing.expect(win2.bounding_box.x + win2.bounding_box.width <= 640.5);

    const close_box = clay.getElementData(clay.ElementId.initStatic(gravity_window.CLOSE_BTN_ID)).bounding_box;
    ui.buildFrame(.{ .width = 640, .height = 480 }, .{
        .mouse_pos = .{ .x = close_box.x + close_box.width * 0.5, .y = close_box.y + close_box.height * 0.5 },
        .mouse_released = true,
    }, .{ .snapshot = &snap, .bindings = &kb, .show_gravity_window = true });
    try testing.expectEqual(@as(usize, 1), ui.eventsSlice().len);
    try testing.expectEqual(UiEvent.toggle_gravity, ui.eventsSlice()[0]);
}

test "FloatingWindows - overlapping windows only drag the topmost window" {
    var ui = try UiShell.init(testing.allocator, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    const kb = ActionKeyNames.defaults();
    const snap: RenderSnapshot = .{
        .phase = .playing,
    };
    const pm = perf.PerfMetrics.init();

    // Place both windows directly overlapping at the exact same coordinates.
    ui.perf_window = .{ .initialized_pos = true, .x = 500.0, .y = 120.0 };
    ui.gravity_window = .{ .initialized_pos = true, .x = 500.0, .y = 120.0 };

    // Pass 1: lay out both overlapping windows so Clay records identical bounding boxes.
    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{}, .{
        .snapshot = &snap,
        .bindings = &kb,
        .perf_metrics = &pm,
        .show_gravity_window = true,
    });
    const perf0 = clay.getElementData(clay.ElementId.initStatic(perf_window.WINDOW_ID)).bounding_box;
    const grav0 = clay.getElementData(clay.ElementId.initStatic(gravity_window.WINDOW_ID)).bounding_box;
    const grav_title = clay.getElementData(clay.ElementId.initStatic(gravity_window.TITLE_BAR_ID)).bounding_box;
    try testing.expectApproxEqAbs(perf0.x, grav0.x, 0.5);
    try testing.expectApproxEqAbs(perf0.y, grav0.y, 0.5);

    // Pass 2: press in the overlapping title-bar region -> only topmost Gravity Lab (z=41) captures drag.
    const grab_x = grav_title.x + 40.0;
    const grab_y = grav_title.y + grav_title.height * 0.5;
    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{ .x = grab_x, .y = grab_y },
        .mouse_pressed = true,
        .mouse_down = true,
    }, .{
        .snapshot = &snap,
        .bindings = &kb,
        .perf_metrics = &pm,
        .show_gravity_window = true,
    });
    try testing.expect(ui.isDraggingElement(clay.ElementId.initStatic(gravity_window.TITLE_BAR_ID)));
    try testing.expect(!ui.isDraggingElement(clay.ElementId.initStatic(perf_window.TITLE_BAR_ID)));

    // Pass 3: drag by (-140, +90) -> only Gravity Lab moves; Performance window stays fixed.
    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{ .x = grab_x - 140.0, .y = grab_y + 90.0 },
        .mouse_down = true,
    }, .{
        .snapshot = &snap,
        .bindings = &kb,
        .perf_metrics = &pm,
        .show_gravity_window = true,
    });
    const perf1 = clay.getElementData(clay.ElementId.initStatic(perf_window.WINDOW_ID)).bounding_box;
    const grav1 = clay.getElementData(clay.ElementId.initStatic(gravity_window.WINDOW_ID)).bounding_box;
    try testing.expectApproxEqAbs(grav0.x - 140.0, grav1.x, 1.5);
    try testing.expectApproxEqAbs(grav0.y + 90.0, grav1.y, 1.5);
    try testing.expectApproxEqAbs(perf0.x, perf1.x, 0.5);
    try testing.expectApproxEqAbs(perf0.y, perf1.y, 0.5);
}

test "GravityWindow - dragging slider across title bar retains slider drag without moving window" {
    var ui = try UiShell.init(testing.allocator, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    const kb = ActionKeyNames.defaults();
    const snap: RenderSnapshot = .{
        .phase = .playing,
    };

    // Pass 1: lay out Gravity Lab window.
    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{}, .{
        .snapshot = &snap,
        .bindings = &kb,
        .show_gravity_window = true,
    });
    const win0 = clay.getElementData(clay.ElementId.initStatic(gravity_window.WINDOW_ID)).bounding_box;
    const title_bar = clay.getElementData(clay.ElementId.initStatic(gravity_window.TITLE_BAR_ID)).bounding_box;
    const slider_g = clay.getElementData(clay.ElementId.initStatic(gravity_window.SLIDER_GRAVITY_G_ID)).bounding_box;

    // Pass 2: press on Gravity G slider.
    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{ .x = slider_g.x + slider_g.width * 0.6, .y = slider_g.y + slider_g.height * 0.5 },
        .mouse_pressed = true,
        .mouse_down = true,
    }, .{
        .snapshot = &snap,
        .bindings = &kb,
        .show_gravity_window = true,
    });
    const slider_id = clay.ElementId.initStatic(gravity_window.SLIDER_GRAVITY_G_ID);
    const title_id = clay.ElementId.initStatic(gravity_window.TITLE_BAR_ID);
    try testing.expect(ui.isDraggingElement(slider_id));

    // Pass 3: keep mouse held and drag directly over the title bar.
    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{ .x = title_bar.x + 30.0, .y = title_bar.y + title_bar.height * 0.5 },
        .mouse_down = true,
    }, .{
        .snapshot = &snap,
        .bindings = &kb,
        .show_gravity_window = true,
    });
    try testing.expect(ui.isDraggingElement(slider_id));
    try testing.expect(!ui.isDraggingElement(title_id));
    const win1 = clay.getElementData(clay.ElementId.initStatic(gravity_window.WINDOW_ID)).bounding_box;
    try testing.expectApproxEqAbs(win0.x, win1.x, 0.5);
    try testing.expectApproxEqAbs(win0.y, win1.y, 0.5);
}

test "UiShell - scaled logical layout maps physical clicks, slider drags, floating bounds, and playfieldBoxPhysical" {
    var ui = try UiShell.init(testing.allocator, .{ .width = 2560, .height = 1440 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    const kb = ActionKeyNames.defaults();
    var test_pack = try gravity_sniper.test_fixtures.createTestPack(testing.allocator);
    defer test_pack.deinit(testing.allocator);
    const packs = [_]gravity_sniper.CoursePack{test_pack};
    var snap: RenderSnapshot = .{
        .phase = .title,
        .pack_id = test_pack.id,
        .pack_name = test_pack.name,
        .hole_count = test_pack.holeCount(),
    };
    const scale: f32 = 2.0;

    // 1. Physical click at (logical_center * scale) activates Title primary button cleanly.
    ui.buildFrame(.{ .width = 2560, .height = 1440, .scale = scale }, .{}, .{
        .snapshot = &snap,
        .bindings = &kb,
        .packs = &packs,
    });
    try testing.expectEqual(@as(usize, 0), ui.errorCount());

    const pf_log = ui.playfieldBox() orelse return error.MissingPlayfieldSlot;
    const pf_phys = ui.playfieldBoxPhysical() orelse return error.MissingPlayfieldSlot;
    try testing.expectApproxEqAbs(pf_log.x * scale, pf_phys.x, 1e-3);
    try testing.expectApproxEqAbs(pf_log.y * scale, pf_phys.y, 1e-3);
    try testing.expectApproxEqAbs(pf_log.width * scale, pf_phys.width, 1e-3);
    try testing.expectApproxEqAbs(pf_log.height * scale, pf_phys.height, 1e-3);

    const start_box = clay.getElementData(clay.ElementId.initStatic("title_play_course")).bounding_box;
    ui.buildFrame(.{ .width = 2560, .height = 1440, .scale = scale }, .{
        .mouse_pos = .{
            .x = (start_box.x + start_box.width * 0.5) * scale,
            .y = (start_box.y + start_box.height * 0.5) * scale,
        },
        .mouse_released = true,
    }, .{ .snapshot = &snap, .bindings = &kb, .packs = &packs });
    try testing.expectEqual(@as(usize, 1), ui.eventsSlice().len);
    try testing.expectEqual(UiEvent.start_course, ui.eventsSlice()[0]);

    // 2. Slider drag at 1.5x scale maps physical pointer into logical slider endpoints accurately.
    snap.phase = .playing;
    const scale15: f32 = 1.5;
    ui.buildFrame(.{ .width = 1920, .height = 1080, .scale = scale15 }, .{}, .{
        .snapshot = &snap,
        .bindings = &kb,
        .show_gravity_window = true,
    });
    const slider_g = clay.getElementData(clay.ElementId.initStatic(gravity_window.SLIDER_GRAVITY_G_ID)).bounding_box;
    const right_end_phys_x = (slider_g.x + slider_g.width - widgets.SLIDER_PAD_X) * scale15;
    const slider_phys_y = (slider_g.y + slider_g.height * 0.5) * scale15;
    ui.buildFrame(.{ .width = 1920, .height = 1080, .scale = scale15 }, .{
        .mouse_pos = .{ .x = right_end_phys_x, .y = slider_phys_y },
        .mouse_pressed = true,
        .mouse_down = true,
    }, .{ .snapshot = &snap, .bindings = &kb, .show_gravity_window = true });
    try testing.expect(ui.isDraggingElement(clay.ElementId.initStatic(gravity_window.SLIDER_GRAVITY_G_ID)));
    try testing.expectEqual(@as(usize, 1), ui.eventsSlice().len);
    switch (ui.eventsSlice()[0]) {
        .set_gravity_params => |p| try testing.expectApproxEqAbs(types.GravityParams.MAX_GRAVITY_G, p.gravity_g, 1.0),
        else => return error.UnexpectedEvent,
    }

    // 3. Settings screen renders both Display and Controls tabs plus Keep/Revert modal at 2.5x on 4K with zero errors,
    //    and every emitted text command slice remains valid after `buildFrame` returns (no dangling stack buffers).
    snap.phase = .settings;
    const cfg4k: ui_display.DisplayConfig = .{ .ui_scale = .p250 };
    const m4k = ui_display.resolveDisplayMetrics(3840, 2160, 1.0, cfg4k);
    ui.buildFrame(.{ .width = 3840, .height = 2160, .scale = m4k.effective_ui_scale }, .{}, .{
        .snapshot = &snap,
        .bindings = &kb,
        .settings_tab = .display,
        .display_config = cfg4k,
        .display_draft = .{
            .window_mode = .fullscreen,
            .window_resolution = .{ .width = 2560, .height = 1440 },
            .ui_scale = .p250,
        },
        .display_metrics = m4k,
    });
    try testing.expectEqual(@as(usize, 0), ui.errorCount());
    try testing.expect(clay.getElementData(clay.ElementId.initStatic("settings_apply_display")).found);
    const settings_card = clay.getElementData(clay.ElementId.initStatic("settings_card")).bounding_box;
    try testing.expect(settings_card.height <= ui_display.MIN_LOGICAL_UI_HEIGHT + 40.0);

    var saw_resolution_label = false;
    for (ui.renderCommands()) |*cmd| {
        switch (cmd.payload()) {
            .text => |td| {
                if (std.mem.eql(u8, td.slice(), "2560x1440")) {
                    saw_resolution_label = true;
                }
            },
            else => {},
        }
    }
    try testing.expect(saw_resolution_label);

    ui.buildFrame(.{ .width = 3840, .height = 2160, .scale = m4k.effective_ui_scale }, .{}, .{
        .snapshot = &snap,
        .bindings = &kb,
        .display_confirm = .{
            .remaining_sec = 8.4,
            .previous_mode = .windowed,
            .previous_resolution = .{ .width = 1280, .height = 800 },
        },
    });
    try testing.expectEqual(@as(usize, 0), ui.errorCount());
    try testing.expect(clay.getElementData(clay.ElementId.initStatic("confirm_display_keep")).found);
    try testing.expect(clay.getElementData(clay.ElementId.initStatic("confirm_display_revert")).found);
}

test "UiShell - Settings Audio tab renders cleanly, emits audio events, and reports UiFeedback" {
    var ui = try UiShell.init(testing.allocator, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    const kb = ActionKeyNames.defaults();
    var snap: RenderSnapshot = .{ .phase = .settings };
    const audio_cfg: ui_audio.AudioConfig = .{ .master_volume = 80, .music_volume = 70, .sfx_volume = 85 };

    // Frame 1: initial layout on Audio tab (phase transition does not trigger focus/hover cues)
    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{}, .{
        .snapshot = &snap,
        .bindings = &kb,
        .settings_tab = .audio,
        .audio_config = audio_cfg,
    });
    try testing.expectEqual(@as(usize, 0), ui.errorCount());
    try testing.expect(!ui.feedback().focus_changed);
    try testing.expect(!ui.feedback().hover_changed);
    try testing.expect(clay.getElementData(clay.ElementId.initStatic("settings_tab_audio")).found);
    try testing.expect(clay.getElementData(clay.ElementId.initStatic("audio_master_mute")).found);

    // Frame 2: keyboard Down moves focus -> focus_changed = true
    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{ .nav = .{ .down = true } }, .{
        .snapshot = &snap,
        .bindings = &kb,
        .settings_tab = .audio,
        .audio_config = audio_cfg,
    });
    try testing.expect(ui.feedback().focus_changed);

    // Frame 3: idle frame resets feedback cleanly
    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{}, .{
        .snapshot = &snap,
        .bindings = &kb,
        .settings_tab = .audio,
        .audio_config = audio_cfg,
    });
    try testing.expect(!ui.feedback().focus_changed);
    try testing.expect(!ui.feedback().hover_changed);

    // Frame 4: hovering & clicking Master Mute emits toggle_audio_mute(.master) and hover_changed
    const mute_box = clay.getElementData(clay.ElementId.initStatic("audio_master_mute")).bounding_box;
    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{ .x = mute_box.x + mute_box.width * 0.5, .y = mute_box.y + mute_box.height * 0.5 },
        .mouse_released = true,
    }, .{
        .snapshot = &snap,
        .bindings = &kb,
        .settings_tab = .audio,
        .audio_config = audio_cfg,
    });
    try testing.expect(ui.feedback().hover_changed);
    try testing.expectEqual(@as(usize, 1), ui.eventsSlice().len);
    try testing.expectEqual(UiEvent{ .toggle_audio_mute = .master }, ui.eventsSlice()[0]);

    // Frame 5: clicking Music '+' emits set_audio_volume(.music, 75)
    const plus_box = clay.getElementData(clay.ElementId.initStatic("audio_music_next")).bounding_box;
    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{ .x = plus_box.x + plus_box.width * 0.5, .y = plus_box.y + plus_box.height * 0.5 },
        .mouse_released = true,
    }, .{
        .snapshot = &snap,
        .bindings = &kb,
        .settings_tab = .audio,
        .audio_config = audio_cfg,
    });
    try testing.expectEqual(@as(usize, 1), ui.eventsSlice().len);
    try testing.expectEqual(
        UiEvent{ .set_audio_volume = .{ .channel = .music, .percent = 75 } },
        ui.eventsSlice()[0],
    );
}

test {
    _ = summary;
    _ = editor_screen;
}
