//! Session-scoped Edit workspace layout and the input policy that depends on it.
//!
//! Lives in `UiShell` beside other widget state, never in settings or document history.
//! `routeInput` runs before the scene update so text fields, menus and focused tree
//! shortcuts claim their input before the canvas sees it.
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
pub const CONTEXT_MENU_ID = "ed_ex_ctx_menu";
pub const LEFT_PANEL_ID = "ed_left_panel";
pub const BUILD_SCROLL_ID = "ed_build_scroll";
pub const INSPECTOR_SCROLL_ID = "ed_inspector_scroll";
pub const EXPLORER_DRAG_ID = "ed_ex_drag";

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

/// Fixed-capacity owned mount-relative path stored inside UI chrome without per-frame heap churn.
pub const PathBuf = struct {
    bytes: [512]u8 = undefined,
    len: usize = 0,

    pub fn fromSlice(s: []const u8) PathBuf {
        var out: PathBuf = .{};
        out.set(s);
        return out;
    }

    pub fn slice(self: *const PathBuf) []const u8 {
        return self.bytes[0..self.len];
    }

    pub fn isEmpty(self: *const PathBuf) bool {
        return self.len == 0;
    }

    pub fn clear(self: *PathBuf) void {
        self.len = 0;
    }

    pub fn set(self: *PathBuf, s: []const u8) void {
        const n = @min(s.len, self.bytes.len);
        @memcpy(self.bytes[0..n], s[0..n]);
        self.len = n;
    }

    pub fn eql(self: *const PathBuf, other: []const u8) bool {
        return std.mem.eql(u8, self.slice(), other);
    }
};

pub const InlineKind = enum { new_level, new_folder, rename, save_as };

pub const InlineEdit = struct {
    kind: InlineKind,
    target: PathBuf = .{},
    focused: bool = false,
};

pub const ContextKind = enum { file, folder, root };

pub const ContextMenu = struct {
    kind: ContextKind,
    target: PathBuf = .{},
    x: f32 = 0,
    y: f32 = 0,
};

pub const TreeKey = enum { rename, delete, copy, cut, paste };

pub const ExplorerDrag = struct {
    active: bool = false,
    source: PathBuf = .{},
    source_folder: bool = false,
    press_pos: clay.Vector2 = .{ .x = 0, .y = 0 },
    exceeded_threshold: bool = false,
};

pub const ExplorerState = struct {
    expanded: std.StringHashMapUnmanaged(void) = .empty,
    selected: PathBuf = .{},
    selected_folder: bool = false,
    tree_focused: bool = false,
    last_change_serial: u64 = 0,
    inline_edit: ?InlineEdit = null,
    context_menu: ?ContextMenu = null,
    drag: ExplorerDrag = .{},
    pending_tree_key: ?TreeKey = null,
    cancel_naming_save: bool = false,

    pub fn deinit(self: *ExplorerState, a: std.mem.Allocator) void {
        var it = self.expanded.keyIterator();
        while (it.next()) |key| a.free(key.*);
        self.expanded.deinit(a);
        self.* = .{};
    }

    pub fn isExpanded(self: *const ExplorerState, path: []const u8) bool {
        return self.expanded.contains(path);
    }

    pub fn expand(self: *ExplorerState, a: std.mem.Allocator, path: []const u8) void {
        if (path.len == 0 or self.expanded.contains(path)) return;
        const owned = a.dupe(u8, path) catch return;
        self.expanded.put(a, owned, {}) catch a.free(owned);
    }

    pub fn expandAncestors(self: *ExplorerState, a: std.mem.Allocator, path: []const u8) void {
        var cur = parentDir(path);
        while (cur.len > 0) : (cur = parentDir(cur)) {
            self.expand(a, cur);
        }
    }

    pub fn toggleExpanded(self: *ExplorerState, a: std.mem.Allocator, path: []const u8) void {
        if (self.expanded.fetchRemove(path)) |entry| {
            a.free(entry.key);
        } else {
            self.expand(a, path);
        }
    }

    pub fn collapseAll(self: *ExplorerState, a: std.mem.Allocator) void {
        var it = self.expanded.keyIterator();
        while (it.next()) |key| a.free(key.*);
        self.expanded.clearRetainingCapacity();
    }

    pub fn select(self: *ExplorerState, path: []const u8, folder: bool) void {
        self.selected.set(path);
        self.selected_folder = folder;
    }

    /// Target folder for header creation and keyboard paste: selected folder, selected file's parent, or root.
    pub fn targetFolder(self: *const ExplorerState) []const u8 {
        if (self.selected.isEmpty()) return "";
        if (self.selected_folder) return self.selected.slice();
        return parentDir(self.selected.slice());
    }

    pub fn clearTransient(self: *ExplorerState) void {
        self.context_menu = null;
        self.drag = .{};
        self.pending_tree_key = null;
        self.inline_edit = null;
    }
};

pub fn parentDir(path: []const u8) []const u8 {
    if (std.mem.lastIndexOfScalar(u8, path, '/')) |idx| return path[0..idx];
    return "";
}

pub fn withinPath(root: []const u8, key: []const u8) bool {
    if (root.len == 0) return key.len > 0;
    return std.mem.eql(u8, root, key) or (key.len > root.len and key[root.len] == '/' and std.mem.startsWith(u8, key, root));
}

pub const State = struct {
    left_view: LeftView = .build,
    left_visible: bool = true,
    right_visible: bool = true,
    collapsed: std.EnumSet(Section) = .empty,

    explorer_list: scroll.RowList = .{},
    entity_list: scroll.RowList = .{},
    build_area: scroll.Area = .{},
    inspector_area: scroll.Area = .{},
    explorer: ExplorerState = .{},

    open_menu: ?commands.Menu = null,
    /// A press dismissed a menu or text field; nothing else may react until every button is up again.
    dismissal: enum { none, held, released } = .none,
    /// Only use a slot measured for Edit, never stale Playtest or title geometry.
    edit_layout: bool = false,
    /// Geometry from the last completed layout.
    menu_bar_box: clay.BoundingBox = .{},
    menu_panel_box: clay.BoundingBox = .{},
    context_menu_box: clay.BoundingBox = .{},
    explorer_panel_box: clay.BoundingBox = .{},
    /// The editor screen was laid out this frame.
    built: bool = false,

    pub fn deinit(self: *State, a: std.mem.Allocator) void {
        self.explorer.deinit(a);
    }

    pub fn reset(self: *State, a: std.mem.Allocator) void {
        self.deinit(a);
        self.* = .{};
    }

    /// Shows `view`, revealing the sidebar if needed and focusing Explorer when shown.
    pub fn showLeft(self: *State, view: LeftView) void {
        self.left_view = view;
        self.left_visible = true;
        if (view == .explorer) {
            self.explorer.tree_focused = true;
        } else {
            self.explorer.tree_focused = false;
            self.explorer.clearTransient();
        }
    }

    /// Activity Bar click: the visible active icon hides the sidebar, any other choice shows it.
    pub fn activateLeft(self: *State, view: LeftView) void {
        if (self.left_visible and self.left_view == view) {
            self.left_visible = false;
            self.explorer.tree_focused = false;
            self.explorer.clearTransient();
        } else self.showLeft(view);
    }

    pub fn toggleLeft(self: *State) void {
        self.left_visible = !self.left_visible;
        if (!self.left_visible) {
            self.explorer.tree_focused = false;
            self.explorer.clearTransient();
        }
    }

    pub fn startInlineCreate(self: *State, a: std.mem.Allocator, kind: InlineKind, parent: ?[]const u8) void {
        self.showLeft(.explorer);
        const target = PathBuf.fromSlice(parent orelse self.explorer.targetFolder());
        if (!target.isEmpty()) {
            self.explorer.expandAncestors(a, target.slice());
            self.explorer.expand(a, target.slice());
        }
        self.explorer.context_menu = null;
        self.explorer.drag = .{};
        self.explorer.inline_edit = .{
            .kind = kind,
            .target = target,
            .focused = false,
        };
    }

    pub fn startInlineRename(self: *State, a: std.mem.Allocator, path: []const u8) void {
        if (path.len == 0) return;
        self.showLeft(.explorer);
        const target = PathBuf.fromSlice(path);
        self.explorer.expandAncestors(a, target.slice());
        self.explorer.context_menu = null;
        self.explorer.drag = .{};
        self.explorer.inline_edit = .{
            .kind = .rename,
            .target = target,
            .focused = false,
        };
    }

    /// Popups outrank the canvas and every widget beneath them, including while a dismissing
    /// press is still held.
    pub fn ownsPointer(self: *const State) bool {
        return self.open_menu != null or self.explorer.context_menu != null or self.dismissal != .none;
    }

    pub fn clearTransient(self: *State) void {
        self.open_menu = null;
        self.dismissal = .none;
        self.explorer.clearTransient();
    }
};

/// Records fresh menu bounds and scroll limits once Clay finishes a frame. A frame without
/// the editor means its session ended, which restores the defaults.
pub fn finishLayout(ui: *UiShell) void {
    const state = &ui.chrome;
    if (!state.built) {
        state.reset(ui.allocator);
        return;
    }
    state.built = false;
    if (state.open_menu != null) {
        state.menu_bar_box = clay.getElementData(clay.ElementId.initStatic(MENU_BAR_ID)).bounding_box;
        state.menu_panel_box = clay.getElementData(clay.ElementId.initStatic(MENU_PANEL_ID)).bounding_box;
    }
    if (state.explorer.context_menu != null) {
        state.context_menu_box = clay.getElementData(clay.ElementId.initStatic(CONTEXT_MENU_ID)).bounding_box;
    }
    if (state.left_visible and state.left_view == .explorer) {
        state.explorer_panel_box = clay.getElementData(clay.ElementId.initStatic(LEFT_PANEL_ID)).bounding_box;
    } else {
        state.explorer_panel_box = .{};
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
    /// Host is waiting on inline first-save naming.
    naming_save: bool = false,
    /// Latest host validation error for an in-flight text field commit.
    field_error: ?[]const u8 = null,
};

pub const RoutedInput = struct {
    input: EditorInput,
    /// Chrome owns the pointer, so the canvas must ignore it.
    ui_blocked: bool,
};

/// Decides what the scene may see of one raw input frame, using the last completed layout.
/// Priority: modal > text > popup > focused tree > canvas.
/// Shared by the desktop loop and debug replay.
pub fn routeInput(ui: *UiShell, raw: EditorInput, ctx: RouteContext) RoutedInput {
    const state = &ui.chrome;

    // 1. Acknowledge any submitted TextField from the previous frame's dispatch before routing.
    if (ui.field.submitted) {
        ui.field.acknowledge(ctx.field_error);
        if (ui.field.id == 0) state.explorer.inline_edit = null;
    }

    // 2. Modal overlays clear transient chrome and outrank text/popups/tree/canvas.
    if (ctx.modal_open) {
        state.clearTransient();
        state.explorer.tree_focused = false;
        ui.field = .{};
    }

    if (state.dismissal == .released or !raw.usesMouseButton()) state.dismissal = .none;
    if (state.dismissal == .held and !raw.hasActiveMouseButton()) state.dismissal = .released;

    // 3. Text capture (focused field, pending save-as naming, or pointer-down acquiring a field).
    if (!ctx.modal_open) {
        const inline_pending = state.explorer.inline_edit != null;
        if (ui.field.id != 0 or ctx.naming_save or inline_pending) {
            ui.keyboard_claimed = true;
            if (ui.field.id != 0 and raw.pressedMouseButton() and !ui.isOverActiveTextField(raw.mouse_pos)) {
                state.dismissal = if (raw.hasActiveMouseButton() or raw.pressedMouseButton()) .held else .released;
                if (raw.right_pressed or raw.middle_pressed) {
                    const was_save_as = if (state.explorer.inline_edit) |ie| ie.kind == .save_as else false;
                    ui.field = .{};
                    state.explorer.inline_edit = null;
                    if (was_save_as or ctx.naming_save) state.explorer.cancel_naming_save = true;
                }
            }
            return consumed(raw);
        }
        if (!ctx.canvas_capturing and !ui.isAnyDragging() and !state.ownsPointer() and
            raw.left_pressed and ui.isOverAnyTextField(raw.mouse_pos) and !ui.isLogicalOverFloatingWindow(.{ .x = raw.mouse_pos.x / ui.ui_scale, .y = raw.mouse_pos.y / ui.ui_scale }))
        {
            ui.keyboard_claimed = true;
            state.explorer.tree_focused = false;
            return consumed(raw);
        }
    }

    // 4. Popup menus (menu bar dropdown or Explorer context menu).
    if (state.open_menu != null) {
        const pressed_outside = raw.pressedMouseButton() and !overMenu(ui, raw.mouse_pos);
        if (raw.key_escape or pressed_outside or ui.needsResizeRefresh(ctx.surface)) {
            state.open_menu = null;
            state.dismissal = if (raw.hasActiveMouseButton() or raw.pressedMouseButton()) .held else .released;
        }
        return consumed(raw);
    }
    if (state.explorer.context_menu != null) {
        const pressed_outside = raw.pressedMouseButton() and !overBox(ui, state.context_menu_box, raw.mouse_pos);
        if (raw.key_escape or pressed_outside or ui.needsResizeRefresh(ctx.surface)) {
            state.explorer.context_menu = null;
            state.dismissal = if (raw.hasActiveMouseButton() or raw.pressedMouseButton()) .held else .released;
        }
        return consumed(raw);
    }
    if (state.dismissal != .none) return consumed(raw);

    // Active Explorer drag: Escape cancels drag without opening Editor Menu.
    if (state.explorer.drag.active) {
        if (raw.key_escape) {
            state.explorer.drag = .{};
            ui.active_drag_id = 0;
            return consumed(raw);
        }
        return consumed(raw);
    }

    // Update Explorer tree focus on pointer press.
    if (!ctx.modal_open and !ctx.canvas_capturing and !ui.isAnyDragging() and raw.pressedMouseButton()) {
        const logical: clay.Vector2 = .{ .x = raw.mouse_pos.x / ui.ui_scale, .y = raw.mouse_pos.y / ui.ui_scale };
        const in_explorer = state.left_visible and state.left_view == .explorer and
            contains(state.explorer_panel_box, logical) and !ui.isLogicalOverFloatingWindow(logical);
        state.explorer.tree_focused = in_explorer;
    }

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
        if (raw.key_new_level) {
            state.startInlineCreate(ui.allocator, .new_level, null);
            ui.keyboard_claimed = true;
            return consumed(raw);
        }
        if (state.explorer.tree_focused and state.left_visible and state.left_view == .explorer) {
            // 5. Focused tree shortcuts take precedence over canvas entity shortcuts.
            const tree_key: ?TreeKey = if (raw.key_rename)
                .rename
            else if (raw.key_delete)
                .delete
            else if (raw.key_copy)
                .copy
            else if (raw.key_cut)
                .cut
            else if (raw.key_paste)
                .paste
            else
                null;
            if (tree_key) |key| {
                state.explorer.pending_tree_key = key;
                if (key == .rename) ui.keyboard_claimed = true;
                return consumed(raw);
            }
        }
    }
    input.key_open_explorer = false;
    input.key_toggle_left_sidebar = false;
    input.key_toggle_right_sidebar = false;
    input.key_new_level = false;
    input.key_rename = false;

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

fn overBox(ui: *const UiShell, box: clay.BoundingBox, mouse_phys: clay.Vector2) bool {
    const p: clay.Vector2 = .{ .x = mouse_phys.x / ui.ui_scale, .y = mouse_phys.y / ui.ui_scale };
    return contains(box, p);
}

fn contains(box: clay.BoundingBox, p: clay.Vector2) bool {
    return box.width > 0 and box.height > 0 and
        p.x >= box.x and p.x <= box.x + box.width and
        p.y >= box.y and p.y <= box.y + box.height;
}
