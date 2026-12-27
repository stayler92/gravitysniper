//! Clay UI shell owning the arena, per-frame string scratch buffer, pointer click state,
//! keyboard focus/navigation state, `UiEvent` queue, `playfield_slot` lookup, and layered
//! frame composition (`beginFrame` -> per-scene screen builds -> `endFrame`).
//!
//! ## Keyboard focus model
//!
//! Focusable widgets call `interact()` during the build pass, which registers them in
//! declaration order (unless the layer is pointer-suppressed) and reports `focused` /
//! `activated` / picker `delta` based on the focus at the *start* of the frame. After
//! `endLayout()`, `resolve()` validates the focus and applies Up/Down/Left/Right/Tab movement
//! spatially using the fresh bounding boxes; the new focus takes effect on the next frame.
//! Focus is remembered per opaque `u32` focus-scope key.
const std = @import("std");
const app_build_options = @import("app_build_options");
const clay = @import("clay");
const gravity_sniper = @import("gravity_sniper");
const contract = @import("contract.zig");
const focus_mod = @import("focus.zig");
const ui_fonts = @import("fonts.zig");
const perf = @import("perf.zig");
const hud = @import("screens/hud.zig");
const title = @import("screens/title.zig");
const practice_select = @import("screens/practice_select.zig");
const leaderboard_screen = @import("screens/leaderboard.zig");
const pause = @import("screens/pause.zig");
const settings_screen = @import("screens/settings/root.zig");
const summary = @import("screens/summary.zig");
const perf_window = @import("screens/perf_window.zig");
const gravity_window = @import("screens/gravity_window.zig");
const editor_screen = @import("screens/editor/root.zig");

const types = gravity_sniper.types;
const RenderSnapshot = gravity_sniper.RenderSnapshot;

pub const screens = struct {
    pub const hud = @import("screens/hud.zig");
    pub const title = @import("screens/title.zig");
    pub const practice_select = @import("screens/practice_select.zig");
    pub const leaderboard = @import("screens/leaderboard.zig");
    pub const pause = @import("screens/pause.zig");
    pub const settings = @import("screens/settings/root.zig");
    pub const summary = @import("screens/summary.zig");
    pub const editor = @import("screens/editor/root.zig");
};

pub const GameAction = contract.GameAction;
pub const ActionKeyNames = contract.ActionKeyNames;
pub const NavInput = contract.NavInput;
pub const UiInput = contract.UiInput;
pub const EditorView = contract.EditorView;
pub const EditorEvent = contract.EditorEvent;
pub const SettingsTab = contract.SettingsTab;
pub const AudioVolumeChange = contract.AudioVolumeChange;
pub const UiFeedback = contract.UiFeedback;
pub const DisplayConfirmView = contract.DisplayConfirmView;
pub const LayoutSurface = contract.LayoutSurface;
pub const HintMode = contract.HintMode;
pub const FloatingView = contract.FloatingView;
pub const UiEvent = contract.UiEvent;
pub const UiSpriteId = contract.UiSpriteId;
pub const UiCustomPayload = contract.UiCustomPayload;
pub const UiView = contract.UiView;
pub const FocusOpts = contract.FocusOpts;
pub const Interaction = contract.Interaction;
pub const FloatingWindowState = contract.FloatingWindowState;
pub const FocusNavigator = focus_mod.FocusNavigator;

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

    // Per-frame backing storage for dynamic Clay strings (valid until next `beginFrame`).
    text_scratch: [16384]u8 = undefined,
    text_used: usize = 0,

    // Per-frame backing storage for typed Clay `.custom` payloads (e.g. UI sprites).
    custom_scratch: [if (app_build_options.enable_editor) 320 else 96]UiCustomPayload = undefined,
    custom_used: usize = 0,

    // Current-frame logical screen and pointer state captured before `beginLayout()` so widgets
    // detect clicks and drags inline in logical UI space.
    screen_dims: clay.Dimensions = .{ .width = 1280, .height = 800 },
    ui_scale: f32 = 1.0,
    mouse_pos: clay.Vector2 = .{ .x = 0, .y = 0 },
    mouse_pressed: bool = false,
    mouse_down: bool = false,
    mouse_released: bool = false,
    right_pressed: bool = false,
    wheel_y: f32 = 0,

    text_input: @import("input.zig").TextFrame = .{},
    field: @import("widgets.zig").TextField = .{},
    field_alive_this_frame: bool = false,
    keyboard_claimed: bool = false,
    text_field_ids: [8]clay.ElementId = undefined,
    text_field_id_count: usize = 0,
    last_text_field_boxes: [8]clay.BoundingBox = undefined,
    last_text_field_ids: [8]u32 = undefined,
    last_text_field_count: usize = 0,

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

    // Spatial keyboard focus & per-scope focus memory.
    focus: FocusNavigator = .{},
    frame_focus_start: FocusNavigator.FrameStart = .{ .prev_focused_id = 0, .scope_changed = false },
    // Read-only hover/focus transition tracking exposed via `feedback()`.
    last_hovered_id: u32 = 0,
    prev_hovered_id: u32 = 0,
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
    perf_window: FloatingWindowState = .{},
    gravity_window: FloatingWindowState = .{},
    /// Editor workspace layout for the current editor session.
    chrome: editor_screen.ChromeState = .{},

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
        if (comptime app_build_options.enable_editor) {
            self.chrome.deinit(self.allocator);
        }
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

    /// Copies a transient string into per-frame scratch memory valid until the next `beginFrame`.
    pub fn copyText(self: *UiShell, s: []const u8) []const u8 {
        if (s.len == 0) return "";
        const remaining = self.text_scratch[self.text_used..];
        if (s.len > remaining.len) return "";
        @memcpy(remaining[0..s.len], s);
        self.text_used += s.len;
        return remaining[0..s.len];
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
        if (comptime app_build_options.enable_editor) {
            if (self.editor_event_count >= self.editor_events.len) return;
            var owned = ev;
            switch (owned) {
                .file => |*f| {
                    f.path = self.copyText(f.path);
                    f.value = self.copyText(f.value);
                },
                .metadata => |*m| {
                    m.value = self.copyText(m.value);
                },
                else => {},
            }
            self.editor_events[self.editor_event_count] = owned;
            self.editor_event_count += 1;
        }
    }

    pub fn capturesKeyboard(self: *const UiShell) bool {
        return self.field.id != 0 or self.keyboard_claimed;
    }

    pub fn noteTextField(self: *UiShell, id: clay.ElementId) void {
        if (self.field.id != 0 and self.field.id == id.id) self.field_alive_this_frame = true;
        if (self.text_field_id_count < self.text_field_ids.len) {
            self.text_field_ids[self.text_field_id_count] = id;
            self.text_field_id_count += 1;
        }
    }

    pub fn isOverAnyTextField(self: *const UiShell, mouse_phys: clay.Vector2) bool {
        const s: f32 = if (std.math.isFinite(self.ui_scale) and self.ui_scale > 1e-3) self.ui_scale else 1.0;
        const p: clay.Vector2 = .{ .x = mouse_phys.x / s, .y = mouse_phys.y / s };
        for (self.last_text_field_boxes[0..self.last_text_field_count]) |box| {
            if (p.x >= box.x and p.x <= box.x + box.width and
                p.y >= box.y and p.y <= box.y + box.height)
            {
                return true;
            }
        }
        return false;
    }

    pub fn isOverActiveTextField(self: *const UiShell, mouse_phys: clay.Vector2) bool {
        if (self.field.id == 0) return false;
        const s: f32 = if (std.math.isFinite(self.ui_scale) and self.ui_scale > 1e-3) self.ui_scale else 1.0;
        const p: clay.Vector2 = .{ .x = mouse_phys.x / s, .y = mouse_phys.y / s };
        for (self.last_text_field_ids[0..self.last_text_field_count], self.last_text_field_boxes[0..self.last_text_field_count]) |fid, box| {
            if (fid != self.field.id) continue;
            return p.x >= box.x and p.x <= box.x + box.width and
                p.y >= box.y and p.y <= box.y + box.height;
        }
        return false;
    }

    pub fn isLogicalOverFloatingWindow(self: *const UiShell, p: clay.Vector2) bool {
        for (self.last_floating_occluders[0..self.last_floating_occluder_count]) |box| {
            if (p.x >= box.x and p.x <= box.x + box.width and
                p.y >= box.y and p.y <= box.y + box.height)
            {
                return true;
            }
        }
        return false;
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

    /// Registers `id` for keyboard focus (unless `opts.focusable == false` or the current
    /// layer is suppressed) and reports its hover / focus / activation / picker step.
    pub fn interact(self: *UiShell, id: clay.ElementId, opts: FocusOpts) Interaction {
        const pointer_ok = !self.isPointerOccluded();
        var result: Interaction = .{
            .hovered = pointer_ok and clay.pointerOver(id),
            .activated = pointer_ok and self.wasClicked(id),
        };
        if (result.hovered) {
            self.frame_hovered_id = id.id;
        }
        if (!self.pointer_suppressed) {
            self.focus.registerAndEval(id, opts, self.nav, &result);
        }
        return result;
    }

    pub fn isFocused(self: *const UiShell, id: clay.ElementId) bool {
        return self.focus.isFocused(id);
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

    fn resolveSurface(surface: LayoutSurface) struct { scale: f32, dims: clay.Dimensions } {
        const s: f32 = if (std.math.isFinite(surface.scale) and surface.scale > 1e-3) surface.scale else 1.0;
        return .{
            .scale = s,
            .dims = .{
                .width = @max(1.0, surface.width / s),
                .height = @max(1.0, surface.height / s),
            },
        };
    }

    /// Returns `true` when the logical canvas dimensions or UI scale changed since the last
    /// completed layout and no pointer drag is currently active. Callers should execute a
    /// zero-input refresh pass before the interactive pass so Clay hit-tests fresh boxes.
    pub fn needsResizeRefresh(self: *const UiShell, surface: LayoutSurface) bool {
        if (self.active_drag_id != 0) return false;
        const resolved = resolveSurface(surface);
        return resolved.dims.width != self.screen_dims.width or
            resolved.dims.height != self.screen_dims.height or
            resolved.scale != self.ui_scale;
    }

    /// Starts a layered Clay layout frame in logical UI space (`surface / surface.scale`).
    /// Pair with per-scene screen builds (setting `setPointerSuppressed(!is_top)` for
    /// underlying visible layers) and finish with `endFrame(floating)`.
    pub fn beginFrame(
        self: *UiShell,
        surface: LayoutSurface,
        input: UiInput,
        focus_key: u32,
    ) void {
        const resolved = resolveSurface(surface);
        self.ui_scale = resolved.scale;
        const logical_dims = resolved.dims;
        const logical_mouse: clay.Vector2 = .{
            .x = input.mouse_pos.x / self.ui_scale,
            .y = input.mouse_pos.y / self.ui_scale,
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
        self.right_pressed = input.right_pressed;
        self.text_used = 0;
        self.custom_used = 0;
        self.event_count = 0;
        self.editor_event_count = 0;
        self.mouse_released = input.mouse_released and !had_active_drag;
        self.wheel_y = input.wheel_y;
        self.text_input = input.text;
        self.field_alive_this_frame = false;
        self.text_field_id_count = 0;
        self.keyboard_claimed = false;
        self.nav = if (self.field.id != 0) .{} else input.nav;
        self.prev_hovered_id = self.last_hovered_id;
        self.frame_hovered_id = 0;

        self.frame_focus_start = self.focus.beginFrame(focus_key, self.nav.pointer_moved, had_active_drag);

        clay.beginLayout();
    }

    /// Finalizes a layered UI frame: builds optional global floating tool windows in reverse
    /// z-order (`z=41 -> z=40`), ends Clay layout, updates `playfieldBox` and `wantsPointer`
    /// bounds, resolves keyboard focus, and records `feedback()`.
    pub fn endFrame(self: *UiShell, floating: FloatingView) void {
        // Floating tool windows ignore suppression from an underlying scene layer. Only an
        // open editor menu, or the press that dismissed one, outranks them.
        self.pointer_suppressed = editor_screen.ownsPointer(self);

        // Optional floating tool windows evaluated in reverse z-order (z=41 -> z=40) so
        // topmost windows exclusively claim drags and occlude pointer hits on lower windows.
        if (floating.show_gravity_window) {
            gravity_window.build(self, floating.gravity, floating.perf_metrics != null);
            self.recordFloatingOccluder(clay.ElementId.initStatic(gravity_window.WINDOW_ID));
        }
        if (floating.perf_metrics) |pm| {
            perf_window.build(self, pm);
            self.recordFloatingOccluder(clay.ElementId.initStatic(perf_window.WINDOW_ID));
        }
        self.floating_occluder_count = 0;

        // Release drag if the dragged widget or floating window was not rendered this frame.
        if (!self.drag_alive_this_frame) {
            self.active_drag_id = 0;
        }
        if (self.field.id != 0 and !self.field_alive_this_frame) {
            self.field = .{};
        }

        self.last_commands = clay.endLayout();
        editor_screen.finishLayout(self);

        // Capture fresh text-field bounds for pre-layout focus acquisition & outside-click checks.
        self.last_text_field_count = 0;
        for (self.text_field_ids[0..self.text_field_id_count]) |tid| {
            const data = clay.getElementData(tid);
            if (data.found) {
                self.last_text_field_ids[self.last_text_field_count] = tid.id;
                self.last_text_field_boxes[self.last_text_field_count] = data.bounding_box;
                self.last_text_field_count += 1;
            }
        }

        // Capture fresh floating window bounds after endLayout for `wantsPointer`.
        self.last_floating_occluder_count = 0;
        if (floating.show_gravity_window) self.recordCompletedFloating(clay.ElementId.initStatic(gravity_window.WINDOW_ID));
        if (floating.perf_metrics != null) self.recordCompletedFloating(clay.ElementId.initStatic(perf_window.WINDOW_ID));

        const pf_data = clay.getElementData(clay.ElementId.initStatic(hud.PLAYFIELD_SLOT_ID));
        self.playfield_found = pf_data.found;
        if (pf_data.found) {
            self.playfield_box = pf_data.bounding_box;
        }

        self.focus.resolve(self.nav);

        self.last_feedback = .{
            .focus_changed = !self.frame_focus_start.scope_changed and
                self.frame_focus_start.prev_focused_id != 0 and
                self.focus.focused_id != 0 and
                self.focus.focused_id != self.frame_focus_start.prev_focused_id,
            .hover_changed = !self.frame_focus_start.scope_changed and
                self.frame_hovered_id != 0 and
                self.frame_hovered_id != self.prev_hovered_id,
        };
        self.last_hovered_id = self.frame_hovered_id;
    }

    /// Convenience helper that runs `beginFrame` -> `build_layers` -> `endFrame`, automatically
    /// performing a zero-input layout refresh pass first when logical dimensions or UI scale changed.
    pub fn runFrame(
        self: *UiShell,
        surface: LayoutSurface,
        input: UiInput,
        focus_key: u32,
        floating: FloatingView,
        ctx: anytype,
        comptime build_layers: fn (*UiShell, @TypeOf(ctx)) void,
    ) void {
        if (self.needsResizeRefresh(surface)) {
            self.beginFrame(surface, .{}, focus_key);
            build_layers(self, ctx);
            self.endFrame(floating);
        }
        self.beginFrame(surface, input, focus_key);
        build_layers(self, ctx);
        self.endFrame(floating);
    }

    fn recordCompletedFloating(self: *UiShell, id: clay.ElementId) void {
        if (self.last_floating_occluder_count >= self.last_floating_occluders.len) return;
        const data = clay.getElementData(id);
        if (data.found) {
            self.last_floating_occluders[self.last_floating_occluder_count] = data.bounding_box;
            self.last_floating_occluder_count += 1;
        }
    }
};

// ====================================================================
// HEADLESS CLAY LAYOUT TESTS
// ====================================================================

const testing = std.testing;

const TestScreen = enum(u32) {
    title = 1,
    practice_select = 2,
    leaderboard = 3,
    playing = 4,
    hole_clear = 5,
    course_complete = 6,
    paused = 7,
    settings = 8,

    fn hintMode(self: TestScreen) HintMode {
        return switch (self) {
            .playing => .gameplay,
            .title, .practice_select, .leaderboard => .menu,
            .paused => .pause,
            .settings => .settings,
            .hole_clear, .course_complete => .summary,
        };
    }

    fn buildLayers(self: TestScreen, ui: *UiShell, view: UiView) void {
        const has_modal = self != .playing;
        ui.setPointerSuppressed(has_modal and self != .title and self != .hole_clear and self != .course_complete);
        hud.build(ui, view);
        ui.setPointerSuppressed(false);
        switch (self) {
            .playing => {},
            .title => title.build(ui, view),
            .practice_select => practice_select.build(ui, view),
            .leaderboard => leaderboard_screen.build(ui, view),
            .paused => pause.build(ui, view),
            .settings => settings_screen.build(ui, view),
            .hole_clear, .course_complete => summary.build(ui, view),
        }
    }
};

fn runTestScreen(ui: *UiShell, surface: LayoutSurface, input: UiInput, screen: TestScreen, view_in: UiView) void {
    var view = view_in;
    view.hint_mode = screen.hintMode();
    const Ctx = struct { screen: TestScreen, view: UiView };
    ui.runFrame(surface, input, @backingInt(screen), view.floatingView(), Ctx{ .screen = screen, .view = view }, struct {
        fn layers(u: *UiShell, c: Ctx) void {
            c.screen.buildLayers(u, c.view);
        }
    }.layers);
}

test "UiShell - lays out every screen layer cleanly with zero Clay errors and valid playfield_slot" {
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

    const all_screens = [_]TestScreen{
        .title,
        .practice_select,
        .leaderboard,
        .playing,
        .hole_clear,
        .course_complete,
        .paused,
        .settings,
    };

    for (all_screens) |scr| {
        snap.phase = switch (scr) {
            .hole_clear => .hole_clear,
            .course_complete => .course_complete,
            .playing, .paused => .playing,
            else => .idle,
        };
        runTestScreen(&ui, .{ .width = 1280, .height = 720 }, .{}, scr, .{
            .snapshot = &snap,
            .bindings = &kb,
            .packs = &packs,
            .leaderboard = &lb,
            .settings_tab = if (scr == .settings) .display else .controls,
            .capturing_action = if (scr == .settings) .fire else null,
            .fps = 60,
        });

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
        .phase = .idle,
        .pack_id = test_pack.id,
        .pack_name = test_pack.name,
        .hole_count = test_pack.holeCount(),
    };

    runTestScreen(&ui, .{ .width = 1280, .height = 800 }, .{}, .title, .{
        .snapshot = &snap,
        .bindings = &kb,
        .packs = &packs,
    });
    const start_box = clay.getElementData(clay.ElementId.initStatic("title_play_course")).bounding_box;
    try testing.expect(start_box.width > 100.0 and start_box.height >= 30.0);

    runTestScreen(&ui, .{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{ .x = start_box.x + start_box.width * 0.5, .y = start_box.y + start_box.height * 0.5 },
        .mouse_released = true,
    }, .title, .{ .snapshot = &snap, .bindings = &kb, .packs = &packs });
    try testing.expectEqual(@as(usize, 1), ui.eventsSlice().len);
    try testing.expectEqual(UiEvent.start_course, ui.eventsSlice()[0]);

    snap.phase = .playing;
    for ([_]LayoutSurface{
        .{ .width = 1920, .height = 1080 },
        .{ .width = 960, .height = 600 },
    }) |dims| {
        runTestScreen(&ui, dims, .{}, .playing, .{ .snapshot = &snap, .bindings = &kb });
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
    screen: TestScreen = .title,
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
                .phase = .idle,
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
        runTestScreen(&self.ui, .{ .width = 1280, .height = 800 }, input, self.screen, .{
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
    runTestScreen(&h.ui, .{ .width = 1280, .height = 800, .scale = 1.0 }, .{}, .title, .{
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
    h.screen = .paused;
    h.snap.phase = .playing;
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

    h.screen = .hole_clear;
    h.snap.phase = .hole_clear;
    h.snap.play_mode = .course;
    _ = h.nav(.{});
    try h.expectFocus("summary_next");
    try testing.expect(!clay.getElementData(clay.ElementId.initStatic("summary_replay")).found);

    const next_evs = h.nav(.{ .activate = true });
    try testing.expectEqual(@as(usize, 1), next_evs.len);
    try testing.expectEqual(UiEvent.continue_summary, next_evs[0]);

    h.snap.play_mode = .practice;
    h.ui.focus.focused_id = 0;
    _ = h.nav(.{});
    try h.expectFocus("summary_replay");
    const replay_evs = h.nav(.{ .activate = true });
    try testing.expectEqual(@as(usize, 1), replay_evs.len);
    try testing.expectEqual(UiEvent.replay_hole, replay_evs[0]);
}

test "Nav - focus is remembered per opaque focus scope" {
    var h = try NavHarness.init();
    defer h.deinit();

    _ = h.nav(.{});
    _ = h.nav(.{ .down = true });
    _ = h.nav(.{});
    try h.expectFocus("title_practice");

    h.screen = .settings;
    h.settings_tab = .controls;
    _ = h.nav(.{});
    _ = h.nav(.{});
    try testing.expect(h.ui.isFocused(clay.ElementId.initStatic("settings_tab_display")) or
        h.ui.isFocused(clay.ElementId.initIndex("keybind_row", 0)));

    h.screen = .title;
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

    h.screen = .playing;
    h.snap.phase = .playing;
    try testing.expectEqual(@as(usize, 0), h.nav(.{ .activate = true, .down = true }).len);
    try testing.expectEqual(@as(usize, 0), h.ui.focus.count);
}

test {
    _ = focus_mod;
    _ = summary;
    _ = editor_screen;
}
