//! Session-scoped Edit workspace layout and the input policy that depends on it.
//!
//! Lives in `UiShell` beside other widget state, never in settings or document history.
//! `routeInput` runs before the scene update so an open menu can claim canvas input.
const std = @import("std");
const clay = @import("clay");
const shell = @import("../../shell.zig");
const ui_input = @import("../../input.zig");
const commands = @import("commands.zig");
const scroll = @import("scroll.zig");

const UiShell = shell.UiShell;
const EditorInput = ui_input.EditorInput;

pub const MENU_BAR_ID = "ed_menu_bar";
pub const MENU_PANEL_ID = "ed_menu_panel";
pub const BUILD_SCROLL_ID = "ed_build_scroll";
pub const INSPECTOR_SCROLL_ID = "ed_inspector_scroll";

pub const LeftView = enum { explorer, build };

/// Accordion sections. A choice belongs to the section's meaning, not to the selected entity.
pub const Section = enum {
    palette,
    entities,
    pinned_shot,
    level_settings,
    transform,
    shape,
    properties,
    motion,
    selection,
    alignment,
};

pub const State = struct {
    left_view: LeftView = .build,
    left_visible: bool = true,
    right_visible: bool = true,
    collapsed: std.EnumSet(Section) = .empty,

    explorer_list: scroll.RowList = .{},
    entity_list: scroll.RowList = .{},
    build_area: scroll.Area = .{},
    inspector_area: scroll.Area = .{},

    open_menu: ?commands.Menu = null,
    /// A press dismissed a menu; nothing else may react until every button is up again.
    dismissal: enum { none, held, released } = .none,
    /// Only use a slot measured for Edit, never stale Playtest or title geometry.
    edit_layout: bool = false,
    /// Menu geometry from the last completed layout.
    menu_bar_box: clay.BoundingBox = .{},
    menu_panel_box: clay.BoundingBox = .{},
    /// The editor screen was laid out this frame.
    built: bool = false,

    /// Shows `view`, revealing the sidebar if needed.
    pub fn showLeft(self: *State, view: LeftView) void {
        self.left_view = view;
        self.left_visible = true;
    }

    /// Activity Bar click: the visible active icon hides the sidebar, any other choice shows it.
    pub fn activateLeft(self: *State, view: LeftView) void {
        if (self.left_visible and self.left_view == view) {
            self.left_visible = false;
        } else self.showLeft(view);
    }

    /// Menus outrank the canvas and every widget beneath them, including while a dismissing
    /// press is still held.
    pub fn ownsPointer(self: *const State) bool {
        return self.open_menu != null or self.dismissal != .none;
    }

    pub fn clearTransient(self: *State) void {
        self.open_menu = null;
        self.dismissal = .none;
    }
};

/// Records fresh menu bounds and scroll limits once Clay finishes a frame. A frame without
/// the editor means its session ended, which restores the defaults.
pub fn finishLayout(ui: *UiShell) void {
    const state = &ui.chrome;
    if (!state.built) {
        state.* = .{};
        return;
    }
    state.built = false;
    if (state.open_menu != null) {
        state.menu_bar_box = clay.getElementData(clay.ElementId.initStatic(MENU_BAR_ID)).bounding_box;
        state.menu_panel_box = clay.getElementData(clay.ElementId.initStatic(MENU_PANEL_ID)).bounding_box;
    }
    state.build_area.finishLayout(BUILD_SCROLL_ID);
    state.inspector_area.finishLayout(INSPECTOR_SCROLL_ID);
}

pub const RouteContext = struct {
    surface: shell.LayoutSurface,
    /// An editor modal is open and handles its own input.
    modal_open: bool,
    /// A canvas gesture owns the pointer and must receive its release.
    canvas_capturing: bool,
};

pub const RoutedInput = struct {
    input: EditorInput,
    /// Chrome owns the pointer, so the canvas must ignore it.
    ui_blocked: bool,
};

/// Decides what the scene may see of one raw input frame, using the last completed layout.
/// Shared by the desktop loop and debug replay.
pub fn routeInput(ui: *UiShell, raw: EditorInput, ctx: RouteContext) RoutedInput {
    const state = &ui.chrome;
    if (ctx.modal_open) state.clearTransient();
    if (state.dismissal == .released or !raw.usesMouseButton()) state.dismissal = .none;
    if (state.dismissal == .held and !raw.hasActiveMouseButton()) state.dismissal = .released;

    if (state.open_menu != null) {
        // A resize leaves the recorded geometry stale, so the menu closes with it.
        const pressed_outside = raw.pressedMouseButton() and !overMenu(ui, raw.mouse_pos);
        if (raw.key_escape or pressed_outside or ui.needsResizeRefresh(ctx.surface)) {
            state.open_menu = null;
            state.dismissal = if (raw.hasActiveMouseButton() or raw.pressedMouseButton()) .held else .released;
        }
        return consumed(raw);
    }
    if (state.dismissal != .none) return consumed(raw);

    var input = raw;
    if (ui.isAnyDragging()) {
        // Whoever owns the pointer owns the keyboard. Escape still reaches the host.
        input.key_new_level = false;
        input.key_save = false;
        input.key_toggle_playtest = false;
    } else if (!ctx.modal_open and !ctx.canvas_capturing) {
        if (raw.key_open_explorer) commands.Command.open_explorer.run(ui);
        if (raw.key_toggle_left_sidebar) commands.Command.toggle_left_sidebar.run(ui);
        if (raw.key_toggle_right_sidebar) commands.Command.toggle_right_sidebar.run(ui);
    }
    input.key_open_explorer = false;
    input.key_toggle_left_sidebar = false;
    input.key_toggle_right_sidebar = false;
    // Never start a gesture or zoom using the previous surface's playfield.
    // Existing gestures must still receive their release.
    const stale = !state.edit_layout or ui.needsResizeRefresh(ctx.surface);
    if (stale and !ctx.canvas_capturing) {
        input.left_pressed = false;
        input.middle_pressed = false;
        input.right_pressed = false;
        input.wheel_y = 0;
    }
    return .{ .input = input, .ui_blocked = ui.wantsPointer(raw.mouse_pos) };
}

fn consumed(raw: EditorInput) RoutedInput {
    return .{ .input = .{ .mouse_pos = raw.mouse_pos }, .ui_blocked = true };
}

fn overMenu(ui: *const UiShell, mouse_phys: clay.Vector2) bool {
    const p: clay.Vector2 = .{ .x = mouse_phys.x / ui.ui_scale, .y = mouse_phys.y / ui.ui_scale };
    return contains(ui.chrome.menu_bar_box, p) or contains(ui.chrome.menu_panel_box, p);
}

fn contains(box: clay.BoundingBox, p: clay.Vector2) bool {
    return p.x >= box.x and p.x <= box.x + box.width and p.y >= box.y and p.y <= box.y + box.height;
}
