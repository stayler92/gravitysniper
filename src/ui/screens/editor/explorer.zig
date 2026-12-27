//! Clipped, scrollable Explorer tree with inline naming, right-click context menus,
//! tree-focused shortcuts, and exclusive drag-and-drop move handling.
//!
//! Strictly read-only over `EditorView`; emits typed `EditorEvent` intents only.
const std = @import("std");
const clay = @import("clay");
const theme = @import("../../theme.zig");
const widgets = @import("../../widgets.zig");
const shell = @import("../../shell.zig");
const contract = @import("../../editor_contract.zig");
const chrome = @import("chrome.zig");
const commands = @import("commands.zig");
const ew = @import("widgets.zig");
const scroll = @import("scroll.zig");
const sidebar = @import("sidebar.zig");

const UiShell = shell.UiShell;
const EditorView = contract.EditorView;
const ExplorerItem = contract.ExplorerItem;
const colors = theme.colors;
const radius = theme.radius;

const ROW_HEIGHT: f32 = 26.0;
const ROW_GAP: u16 = 2;
const INDENT_STEP: u16 = 12;
const DRAG_THRESHOLD: f32 = 6.0;
const LEVEL_SUFFIX = ".level.json";
const CONTEXT_WIDTH: f32 = 196.0;
const CONTEXT_Z: i16 = 45;

pub const INLINE_FIELD_ID = "ed_ex_inline";
pub const ROOT_DROP_ID = "ed_ex_root_drop";
pub const LIST_ID = "ed_ex_list";

const VisibleRow = union(enum) {
    entry: usize,
    inline_create: struct {
        kind: chrome.InlineKind,
        depth: usize,
    },
};

/// Stable Clay ElementId for a canonical relative path (survives sorting and refreshes).
pub fn pathId(path: []const u8) clay.ElementId {
    return clay.ElementId.initIndex("ed_ex_row", pathHash(path));
}

pub fn contextRowId(action: ContextAction) clay.ElementId {
    return clay.ElementId.initIndex("ed_ex_ctx", @backingInt(action));
}

fn pathHash(path: []const u8) u32 {
    const h = std.hash.Wyhash.hash(0x5a17e3c9, path);
    const id: u32 = @truncate(h);
    return if (id == 0) 1 else id;
}

pub const ContextAction = enum {
    open,
    new_level,
    new_folder,
    rename,
    copy,
    cut,
    paste,
    duplicate,
    delete,

    fn label(self: ContextAction) []const u8 {
        return switch (self) {
            .open => "Open",
            .new_level => "New Level",
            .new_folder => "New Folder",
            .rename => "Rename",
            .copy => "Copy",
            .cut => "Cut",
            .paste => "Paste",
            .duplicate => "Duplicate",
            .delete => "Delete",
        };
    }

    fn hint(self: ContextAction) []const u8 {
        return switch (self) {
            .rename => "F2",
            .copy => "Ctrl+C",
            .cut => "Ctrl+X",
            .paste => "Ctrl+V",
            .delete => "Del",
            else => "",
        };
    }
};

/// Reconciles tree selection, expansion, and inline edit state with the latest `EditorView`.
pub fn syncState(ui: *UiShell, view: EditorView) void {
    const ex = &ui.chrome.explorer;
    const a = ui.allocator;

    if (ex.cancel_naming_save) {
        ex.cancel_naming_save = false;
        ui.emitEditor(.{ .respond = .cancel });
    }

    // Apply TreeChange (create, rename, move, delete) once per serial.
    if (view.tree_change.serial != ex.last_change_serial) {
        ex.last_change_serial = view.tree_change.serial;
        applyTreeChange(ex, a, view.tree_change);
    }

    // Keep selection valid if the backing entry vanished on an external refresh.
    if (!ex.selected.isEmpty()) {
        if (findEntry(view.entries, ex.selected.slice())) |item| {
            ex.selected_folder = item.folder;
        } else {
            ex.selected.clear();
            ex.selected_folder = false;
        }
    }

    // Host requested inline first-save naming for a pathless document.
    if (view.naming_save) {
        if (ex.inline_edit == null or ex.inline_edit.?.kind != .save_as) {
            ui.chrome.startInlineCreate(a, .save_as, null);
        }
    } else if (ex.inline_edit) |*ie| {
        if (ie.kind == .save_as) {
            ex.inline_edit = null;
            if (ui.field.id == clay.ElementId.initStatic(INLINE_FIELD_ID).id) ui.field = .{};
        }
    }
}

fn applyTreeChange(ex: *chrome.ExplorerState, a: std.mem.Allocator, change: contract.TreeChange) void {
    const from = change.from;
    const to = change.to;
    if (from.len > 0 and to.len > 0) {
        // Rename or move: rebase selected and expanded keys by whole path segments.
        if (!ex.selected.isEmpty() and chrome.withinPath(from, ex.selected.slice())) {
            var buf: [512]u8 = undefined;
            const tail = ex.selected.slice()[from.len..];
            if (to.len + tail.len <= buf.len) {
                @memcpy(buf[0..to.len], to);
                @memcpy(buf[to.len..][0..tail.len], tail);
                ex.selected.set(buf[0 .. to.len + tail.len]);
            }
        }
        var next: std.StringHashMapUnmanaged(void) = .empty;
        var it = ex.expanded.keyIterator();
        while (it.next()) |key_ptr| {
            const old_key = key_ptr.*;
            const replacement = if (chrome.withinPath(from, old_key))
                std.mem.concat(a, u8, &.{ to, old_key[from.len..] }) catch null
            else
                a.dupe(u8, old_key) catch null;
            if (replacement) |rep| {
                next.put(a, rep, {}) catch a.free(rep);
            }
        }
        var old_it = ex.expanded.keyIterator();
        while (old_it.next()) |k| a.free(k.*);
        ex.expanded.deinit(a);
        ex.expanded = next;
        ex.expandAncestors(a, to);
        ex.select(to, change.folder);
    } else if (to.len > 0) {
        // Created file or folder: expand ancestors and select it.
        ex.expandAncestors(a, to);
        ex.select(to, change.folder);
    } else if (from.len > 0) {
        // Deleted file or folder: prune selection and expanded subtrees.
        if (!ex.selected.isEmpty() and chrome.withinPath(from, ex.selected.slice())) {
            ex.selected.clear();
            ex.selected_folder = false;
        }
        var to_remove: std.ArrayList([]const u8) = .empty;
        defer to_remove.deinit(a);
        var it = ex.expanded.keyIterator();
        while (it.next()) |key_ptr| {
            if (chrome.withinPath(from, key_ptr.*)) to_remove.append(a, key_ptr.*) catch {};
        }
        for (to_remove.items) |k| {
            if (ex.expanded.fetchRemove(k)) |removed| a.free(removed.key);
        }
    }
}

pub fn build(ui: *UiShell, view: EditorView) void {
    const ex = &ui.chrome.explorer;
    const a = ui.allocator;

    // Handle any pending tree keyboard shortcut captured by `routeInput`.
    if (ex.pending_tree_key) |key| {
        ex.pending_tree_key = null;
        handleTreeKey(ui, view, key);
    }

    // Track active drag threshold and determine hovered drop destination.
    const drag_id = clay.ElementId.initStatic(chrome.EXPLORER_DRAG_ID);
    const pointer_blocked = ui.isPointerOccluded() or ui.isLogicalOverFloatingWindow(ui.mouse_pos);
    var active_drop_target: ?[]const u8 = null;
    if (ex.drag.active) {
        if (ui.mouse_down) {
            _ = ui.continueDrag(drag_id);
            const dx = ui.mouse_pos.x - ex.drag.press_pos.x;
            const dy = ui.mouse_pos.y - ex.drag.press_pos.y;
            if (dx * dx + dy * dy >= DRAG_THRESHOLD * DRAG_THRESHOLD) {
                ex.drag.exceeded_threshold = true;
            }
        }
        if (ex.drag.exceeded_threshold and !pointer_blocked) {
            active_drop_target = resolveDropTarget(view, ex);
        }
    }

    // 1. EXPLORER icon header (also serves as root drop zone when dragging).
    const root_drop_lit = ex.drag.active and ex.drag.exceeded_threshold and
        active_drop_target != null and active_drop_target.?.len == 0;
    {
        clay.open(clay.ElementId.initStatic(ROOT_DROP_ID), .{
            .layout = .{
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(sidebar.HEADER_HEIGHT) },
                .padding = clay.Padding.axes(2, 0),
                .child_gap = 2,
                .child_alignment = .{ .x = .left, .y = .center },
            },
            .background_color = if (root_drop_lit) colors.primary else colors.transparent,
            .corner_radius = clay.CornerRadius.all(radius.sm),
            .border = if (root_drop_lit) .{
                .color = colors.accent_cyan,
                .width = clay.BorderWidth.outside(1),
            } else .{},
        });
        defer clay.close();

        var header_style = theme.strongText(theme.font.small, if (root_drop_lit) colors.accent_cyan else colors.text_muted);
        header_style.wrap_mode = .none;
        if (root_drop_lit) {
            ew.spacer();
            clay.textStatic("MOVE TO ROOT", header_style);
            ew.spacer();
        } else {
            clay.textStatic("EXPLORER", header_style);
            ew.spacer();

            if (ew.iconButton(ui, clay.ElementId.initStatic("ed_ex_new"), .{ .icon = .plus, .hint = "New Level (Ctrl+N)" })) {
                ui.chrome.startInlineCreate(a, .new_level, null);
            }
            if (ew.iconButton(ui, clay.ElementId.initStatic("ed_ex_new_folder"), .{ .icon = .folder_plus, .hint = "New Folder" })) {
                ui.chrome.startInlineCreate(a, .new_folder, null);
            }
            if (ew.iconButton(ui, clay.ElementId.initStatic("ed_ex_refresh"), .{ .icon = .refresh, .hint = "Refresh Explorer" })) {
                commands.Command.refresh_library.run(ui);
            }
            if (ew.iconButton(ui, clay.ElementId.initStatic("ed_ex_collapse"), .{ .icon = .collapse_all, .hint = "Collapse All" })) {
                ex.collapseAll(a);
            }
        }
    }

    // 2. Flatten visible tree rows in preorder.
    var rows: std.ArrayList(VisibleRow) = .empty;
    defer rows.deinit(a);

    var inline_row_index: ?usize = null;
    if (ex.inline_edit) |*ie| {
        if (ie.kind != .rename and ie.target.isEmpty()) {
            inline_row_index = rows.items.len;
            rows.append(a, .{ .inline_create = .{ .kind = ie.kind, .depth = 0 } }) catch {};
        }
    }

    var collapsed_prefix: ?[]const u8 = null;
    for (view.entries, 0..) |item, idx| {
        if (collapsed_prefix) |prefix| {
            if (chrome.withinPath(prefix, item.path)) continue;
            collapsed_prefix = null;
        }
        if (ex.inline_edit) |*ie| {
            if (ie.kind == .rename and ie.target.eql(item.path)) inline_row_index = rows.items.len;
        }
        rows.append(a, .{ .entry = idx }) catch {};

        if (item.folder) {
            if (!ex.isExpanded(item.path)) {
                collapsed_prefix = item.path;
            } else if (ex.inline_edit) |*ie| {
                if (ie.kind != .rename and ie.target.eql(item.path)) {
                    inline_row_index = rows.items.len;
                    const depth = std.mem.countScalar(u8, item.path, '/') + 1;
                    rows.append(a, .{ .inline_create = .{ .kind = ie.kind, .depth = depth } }) catch {};
                }
            }
        }
    }

    // Auto-scroll newly opened inline edit row into view.
    const body_h = sidebar.bodyHeight(ui);
    if (ex.inline_edit) |*ie| {
        if (!ie.focused) {
            if (inline_row_index) |ridx| {
                const pitch = ROW_HEIGHT + @as(f32, ROW_GAP);
                const visible: usize = @intFromFloat(@max(1.0, @floor((body_h + @as(f32, ROW_GAP)) / pitch)));
                const cur_first: usize = @intFromFloat(@floor(ui.chrome.explorer_list.offset));
                if (ridx < cur_first) {
                    ui.chrome.explorer_list.offset = @floatFromInt(ridx);
                } else if (ridx >= cur_first + visible) {
                    ui.chrome.explorer_list.offset = @floatFromInt(ridx + 1 - visible);
                }
            }
        }
    }

    // 3. Render clipped visible rows.
    const list_id = clay.ElementId.initStatic(LIST_ID);
    const window = ui.chrome.explorer_list.open(ui, list_id, rows.items.len, body_h, ROW_HEIGHT, ROW_GAP);
    defer scroll.RowList.close(window);

    var hovered_any_row = false;
    var started_drag_this_frame = false;

    if (rows.items.len == 0) {
        clay.textStatic("No .level.json files found.", theme.mutedText());
    }
    for (rows.items[window.first..window.end]) |row| {
        switch (row) {
            .inline_create => |ic| buildInlineCreateRow(ui, view, ic.kind, ic.depth),
            .entry => |entry_idx| {
                const item = &view.entries[entry_idx];
                const is_rename = if (ex.inline_edit) |*ie| ie.kind == .rename and ie.target.eql(item.path) else false;
                if (is_rename) {
                    buildInlineRenameRow(ui, view, item);
                    hovered_any_row = true;
                } else {
                    const row_hovered = buildEntryRow(ui, view, item, active_drop_target, &started_drag_this_frame);
                    if (row_hovered) hovered_any_row = true;
                }
            },
        }
    }

    // 4. Right-click on empty Explorer background opens background context menu.
    if (!pointer_blocked and ui.right_pressed and clay.pointerOver(list_id) and !hovered_any_row) {
        ex.tree_focused = true;
        openContextMenu(ui, .root, "");
    }

    // 5. Complete drag or delayed click on pointer release.
    if (ex.drag.active and !started_drag_this_frame and !ui.mouse_down) {
        finishDrag(ui, view, active_drop_target, pointer_blocked);
    }
}

fn buildEntryRow(
    ui: *UiShell,
    view: EditorView,
    item: *const ExplorerItem,
    active_drop_target: ?[]const u8,
    started_drag_this_frame: *bool,
) bool {
    const ex = &ui.chrome.explorer;
    const id = pathId(item.path);
    const pointer_blocked = ui.isPointerOccluded() or ui.isLogicalOverFloatingWindow(ui.mouse_pos);
    const hovered = !pointer_blocked and clay.pointerOver(id);

    const depth = std.mem.countScalar(u8, item.path, '/');
    const selected = ex.selected.eql(item.path);
    const active_open = if (view.active_file_path) |p| std.mem.eql(u8, p, item.path) else false;
    const drop_lit = item.folder and ex.drag.active and ex.drag.exceeded_threshold and
        active_drop_target != null and std.mem.eql(u8, active_drop_target.?, item.path);

    // Handle left press: select row and claim exclusive drag ownership (activation waits for release).
    if (hovered and ui.mouse_pressed and !ui.isAnyDragging() and ex.inline_edit == null) {
        ex.tree_focused = true;
        ex.select(item.path, item.folder);
        if (ui.tryBeginDrag(clay.ElementId.initStatic(chrome.EXPLORER_DRAG_ID))) {
            ex.drag = .{
                .active = true,
                .source = chrome.PathBuf.fromSlice(item.path),
                .source_folder = item.folder,
                .press_pos = ui.mouse_pos,
                .exceeded_threshold = false,
            };
            started_drag_this_frame.* = true;
        }
    } else if (hovered and !ex.drag.active and ui.mouse_released and !ui.isAnyDragging() and ex.inline_edit == null) {
        // Supports synthetic single-frame mouse_released clicks without a prior mouse_pressed frame.
        ex.tree_focused = true;
        ex.select(item.path, item.folder);
        activateItem(ui, view, item);
    }

    // Handle right-click: select row and open target-specific context menu.
    if (hovered and ui.right_pressed and !ui.isAnyDragging() and ex.inline_edit == null) {
        ex.tree_focused = true;
        ex.select(item.path, item.folder);
        openContextMenu(ui, if (item.folder) .folder else .file, item.path);
    }

    const bg = if (drop_lit)
        colors.primary_hover
    else if (selected and active_open)
        colors.primary
    else if (selected)
        (if (ex.tree_focused) colors.primary else colors.surface_hover)
    else if (active_open)
        colors.surface_hover
    else if (hovered)
        colors.surface
    else
        colors.transparent;

    const border_col = if (drop_lit)
        colors.accent_cyan
    else if (active_open)
        (if (view.is_dirty) colors.accent_gold else colors.accent_cyan)
    else if (selected)
        colors.border_accent
    else
        colors.transparent;

    const left_pad: u16 = @intCast(@min(96, 6 + depth * INDENT_STEP));
    const inner_w = @max(48.0, sidebar.PANEL_WIDTH - 2.0 * @as(f32, sidebar.PANEL_PADDING) - @as(f32, @floatFromInt(left_pad)) - 42.0);

    clay.open(id, .{
        .layout = .{
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(ROW_HEIGHT) },
            .padding = .{ .left = left_pad, .right = 6, .top = 2, .bottom = 2 },
            .child_gap = 5,
            .child_alignment = .{ .x = .left, .y = .center },
        },
        .background_color = bg,
        .corner_radius = clay.CornerRadius.all(radius.sm),
        .border = if (border_col.a > 0) .{
            .color = border_col,
            .width = clay.BorderWidth.outside(1),
        } else .{},
    });
    defer clay.close();

    if (item.folder) {
        const expanded = ex.isExpanded(item.path);
        ew.icon(ui, if (expanded) .chevron_down else .chevron_right, 10, colors.text_muted);
        ew.icon(ui, if (expanded) .folder_open else .folder, 14, if (drop_lit or selected) colors.accent_cyan else colors.accent_gold);
        ew.fitText(
            ui,
            item.name,
            inner_w,
            theme.strongText(theme.font.small, if (selected or drop_lit) colors.text_primary else colors.text_muted),
            .end,
        );
    } else {
        // Align file icon with folder icons.
        clay.openAuto(.{ .layout = .{ .sizing = clay.Sizing.fixed(10, 10) } });
        clay.close();

        const icon_col = if (!item.valid)
            colors.accent_coral
        else if (active_open)
            (if (view.is_dirty) colors.accent_gold else colors.accent_cyan)
        else
            colors.text_muted;
        ew.icon(ui, .file, 14, icon_col);

        const base = std.fs.path.basenamePosix(item.path);
        const label = if (active_open and view.is_dirty) ui.fmt("{s}*", .{base}) else base;
        const text_col = if (!item.valid)
            colors.accent_coral
        else if (active_open)
            (if (view.is_dirty) colors.accent_gold else colors.accent_cyan)
        else if (selected)
            colors.text_primary
        else
            colors.text_muted;

        ew.fitText(
            ui,
            label,
            if (item.valid) inner_w else @max(32.0, inner_w - 28.0),
            if (active_open or selected) theme.strongText(theme.font.small, text_col) else theme.coloredText(theme.font.small, text_col),
            .end,
        );
        if (!item.valid) {
            ew.spacer();
            clay.textStatic("Err", theme.strongText(theme.font.small, colors.accent_coral));
        }
    }

    if (hovered and !ex.drag.active) {
        const tip = if (item.diagnostic.len > 0)
            ui.fmt("{s} — {s}", .{ item.path, item.diagnostic })
        else
            item.path;
        ew.tooltip(ui, id, tip, .right);
    }
    return hovered;
}

fn buildInlineCreateRow(ui: *UiShell, view: EditorView, kind: chrome.InlineKind, depth: usize) void {
    const ex = &ui.chrome.explorer;
    const id = clay.ElementId.initStatic(INLINE_FIELD_ID);
    const left_pad: u16 = @intCast(@min(96, 6 + depth * INDENT_STEP));

    clay.openAuto(.{
        .layout = .{
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(ROW_HEIGHT) },
            .padding = .{ .left = left_pad, .right = 4, .top = 1, .bottom = 1 },
            .child_gap = 5,
            .child_alignment = .{ .x = .left, .y = .center },
        },
        .background_color = colors.surface,
        .corner_radius = clay.CornerRadius.all(radius.sm),
    });
    defer clay.close();

    ew.icon(ui, if (kind == .new_folder) .folder else .file, 14, colors.accent_cyan);
    const res = drawInlineField(ui, id, "");
    switch (res) {
        .commit => {
            const action: contract.FileAction = switch (kind) {
                .new_level => .new_level,
                .new_folder => .new_folder,
                .save_as => .save_as,
                .rename => unreachable,
            };
            const target = if (ex.inline_edit) |*ie| ie.target.slice() else "";
            emitFile(ui, view, action, target, ui.field.text());
        },
        .cancel => {
            ex.inline_edit = null;
            if (kind == .save_as) ui.emitEditor(.{ .respond = .cancel });
        },
        else => {},
    }
}

fn buildInlineRenameRow(ui: *UiShell, view: EditorView, item: *const ExplorerItem) void {
    const ex = &ui.chrome.explorer;
    const id = clay.ElementId.initStatic(INLINE_FIELD_ID);
    const depth = std.mem.countScalar(u8, item.path, '/');
    const left_pad: u16 = @intCast(@min(96, 6 + depth * INDENT_STEP));
    const initial = if (item.folder) item.name else stripLevelSuffix(std.fs.path.basenamePosix(item.path));

    clay.openAuto(.{
        .layout = .{
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(ROW_HEIGHT) },
            .padding = .{ .left = left_pad, .right = 4, .top = 1, .bottom = 1 },
            .child_gap = 5,
            .child_alignment = .{ .x = .left, .y = .center },
        },
        .background_color = colors.surface,
        .corner_radius = clay.CornerRadius.all(radius.sm),
    });
    defer clay.close();

    ew.icon(ui, if (item.folder) .folder else .file, 14, colors.accent_cyan);
    const res = drawInlineField(ui, id, initial);
    switch (res) {
        .commit => emitFile(ui, view, .rename, item.path, ui.field.text()),
        .cancel => ex.inline_edit = null,
        else => {},
    }
}

/// Renders the shared `TextField` for inline tree rows, avoiding spurious cancellation on the
/// trigger frame that first opens the field.
fn drawInlineField(ui: *UiShell, id: clay.ElementId, initial: []const u8) widgets.TextField.Result {
    const ex = &ui.chrome.explorer;
    const just_opened = if (ex.inline_edit) |*ie| blk: {
        if (!ie.focused) {
            ie.focused = true;
            ui.field.focus(id.id, initial);
            ui.keyboard_claimed = true;
            break :blk true;
        }
        break :blk false;
    } else false;

    if (just_opened) {
        // Suppress outside-click cancellation on the opening frame (box wasn't laid out yet).
        const saved_pressed = ui.mouse_pressed;
        ui.mouse_pressed = false;
        defer ui.mouse_pressed = saved_pressed;
        return widgets.TextField.draw(ui, id, initial);
    }
    return widgets.TextField.draw(ui, id, initial);
}

/// Builds the floating right-click context menu above workspace chrome.
pub fn buildContextMenu(ui: *UiShell, view: EditorView) void {
    const ex = &ui.chrome.explorer;
    const ctx = &(ex.context_menu orelse return);
    const kind = ctx.kind;
    const target = ui.copyText(ctx.target.slice());

    const est_h: f32 = switch (kind) {
        .file => 176.0,
        .folder => if (view.has_file_clipboard) 152.0 else 124.0,
        .root => if (view.has_file_clipboard) 94.0 else 66.0,
    };
    const menu_x = std.math.clamp(ctx.x, 4.0, @max(4.0, ui.screen_dims.width - CONTEXT_WIDTH - 4.0));
    const menu_y = std.math.clamp(ctx.y, 4.0, @max(4.0, ui.screen_dims.height - est_h - 4.0));

    clay.open(clay.ElementId.initStatic(chrome.CONTEXT_MENU_ID), .{
        .layout = .{
            .layout_direction = .top_to_bottom,
            .sizing = .{ .width = clay.SizingAxis.fixed(CONTEXT_WIDTH), .height = clay.SizingAxis.fit(.{}) },
            .padding = clay.Padding.all(5),
            .child_gap = 2,
        },
        .background_color = colors.card_bg,
        .corner_radius = clay.CornerRadius.all(radius.sm),
        .border = .{ .color = colors.border_accent, .width = clay.BorderWidth.outside(1) },
        .floating = .{
            .attach_to = .root,
            .attach_points = .{ .element = .left_top, .parent = .left_top },
            .offset = .{ .x = menu_x, .y = menu_y },
            .z_index = CONTEXT_Z,
        },
    });
    defer clay.close();

    switch (kind) {
        .file => {
            if (buildContextRow(ui, .open, false)) {
                ex.context_menu = null;
                emitFile(ui, view, .open, target, "");
            }
            widgets.divider();
            if (buildContextRow(ui, .rename, false)) {
                ui.chrome.startInlineRename(ui.allocator, target);
            }
            if (buildContextRow(ui, .copy, false)) {
                ex.context_menu = null;
                emitFile(ui, view, .copy, target, "");
            }
            if (buildContextRow(ui, .cut, false)) {
                ex.context_menu = null;
                emitFile(ui, view, .cut, target, "");
            }
            if (buildContextRow(ui, .duplicate, false)) {
                ex.context_menu = null;
                emitFile(ui, view, .duplicate, target, "");
            }
            widgets.divider();
            if (buildContextRow(ui, .delete, true)) {
                ex.context_menu = null;
                emitFile(ui, view, .delete, target, "");
            }
        },
        .folder => {
            if (buildContextRow(ui, .new_level, false)) ui.chrome.startInlineCreate(ui.allocator, .new_level, target);
            if (buildContextRow(ui, .new_folder, false)) ui.chrome.startInlineCreate(ui.allocator, .new_folder, target);
            if (view.has_file_clipboard and buildContextRow(ui, .paste, false)) {
                ex.context_menu = null;
                emitFile(ui, view, .paste, target, "");
            }
            widgets.divider();
            if (buildContextRow(ui, .rename, false)) {
                ui.chrome.startInlineRename(ui.allocator, target);
            }
            if (buildContextRow(ui, .delete, true)) {
                ex.context_menu = null;
                emitFile(ui, view, .delete, target, "");
            }
        },
        .root => {
            if (buildContextRow(ui, .new_level, false)) ui.chrome.startInlineCreate(ui.allocator, .new_level, "");
            if (buildContextRow(ui, .new_folder, false)) ui.chrome.startInlineCreate(ui.allocator, .new_folder, "");
            if (view.has_file_clipboard and buildContextRow(ui, .paste, false)) {
                ex.context_menu = null;
                emitFile(ui, view, .paste, "", "");
            }
        },
    }
}

fn buildContextRow(ui: *UiShell, action: ContextAction, danger: bool) bool {
    const id = contextRowId(action);
    const it = ui.interact(id, .{ .focusable = false });
    clay.open(id, .{
        .layout = .{
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(25) },
            .padding = clay.Padding.axes(8, 3),
            .child_alignment = .{ .x = .left, .y = .center },
        },
        .background_color = if (it.hovered) (if (danger) colors.danger else colors.primary) else colors.transparent,
        .corner_radius = clay.CornerRadius.all(radius.sm),
    });
    defer clay.close();
    const label_col = if (danger) colors.accent_coral else colors.text_primary;
    clay.text(action.label(), theme.coloredText(theme.font.small, label_col));
    widgets.spacer();
    const hint = action.hint();
    if (hint.len > 0) clay.text(hint, theme.coloredText(theme.font.small, colors.text_muted));
    return it.activated;
}

fn openContextMenu(ui: *UiShell, kind: chrome.ContextKind, target: []const u8) void {
    ui.chrome.open_menu = null;
    ui.chrome.explorer.context_menu = .{
        .kind = kind,
        .target = chrome.PathBuf.fromSlice(target),
        .x = ui.mouse_pos.x,
        .y = ui.mouse_pos.y,
    };
}

fn handleTreeKey(ui: *UiShell, view: EditorView, key: chrome.TreeKey) void {
    const ex = &ui.chrome.explorer;
    const selected = ex.selected.slice();
    switch (key) {
        .rename => {
            if (selected.len == 0) return;
            if (findEntry(view.entries, selected) == null) return;
            ui.chrome.startInlineRename(ui.allocator, selected);
        },
        .delete => {
            if (selected.len == 0) return;
            if (findEntry(view.entries, selected) == null) return;
            emitFile(ui, view, .delete, selected, "");
        },
        .copy => {
            if (selected.len == 0 or ex.selected_folder) return;
            if (findEntry(view.entries, selected) == null) return;
            emitFile(ui, view, .copy, selected, "");
        },
        .cut => {
            if (selected.len == 0) return;
            if (findEntry(view.entries, selected) == null) return;
            emitFile(ui, view, .cut, selected, "");
        },
        .paste => {
            if (!view.has_file_clipboard) return;
            emitFile(ui, view, .paste, ex.targetFolder(), "");
        },
    }
}

fn activateItem(ui: *UiShell, view: EditorView, item: *const ExplorerItem) void {
    if (item.folder) {
        ui.chrome.explorer.toggleExpanded(ui.allocator, item.path);
    } else {
        emitFile(ui, view, .open, item.path, "");
    }
}

/// Returns the valid drop destination folder (`""` for root) under the pointer, or `null` if invalid/outside.
fn resolveDropTarget(view: EditorView, ex: *const chrome.ExplorerState) ?[]const u8 {
    const src = ex.drag.source.slice();
    if (src.len == 0) return null;

    // 1. Check hovered visible folder rows first.
    var over_any_row = false;
    for (view.entries) |*item| {
        if (!clay.pointerOver(pathId(item.path))) continue;
        over_any_row = true;
        if (item.folder) {
            return if (isValidDrop(view.entries, src, ex.drag.source_folder, item.path)) item.path else null;
        }
        return null;
    }

    // 2. Check root drop zone (EXPLORER header or empty Explorer list background).
    if (clay.pointerOver(clay.ElementId.initStatic(ROOT_DROP_ID)) or
        (!over_any_row and clay.pointerOver(clay.ElementId.initStatic(LIST_ID))))
    {
        return if (isValidDrop(view.entries, src, ex.drag.source_folder, "")) "" else null;
    }
    return null;
}

fn isValidDrop(entries: []const ExplorerItem, src: []const u8, src_folder: bool, dest_dir: []const u8) bool {
    if (std.mem.eql(u8, chrome.parentDir(src), dest_dir)) return false;
    if (src_folder and chrome.withinPath(src, dest_dir)) return false;
    const base = std.fs.path.basenamePosix(src);
    for (entries) |item| {
        if (std.mem.eql(u8, chrome.parentDir(item.path), dest_dir) and
            std.mem.eql(u8, std.fs.path.basenamePosix(item.path), base))
        {
            return false;
        }
    }
    return true;
}

fn finishDrag(ui: *UiShell, view: EditorView, drop_target: ?[]const u8, pointer_blocked: bool) void {
    const ex = &ui.chrome.explorer;
    const exceeded = ex.drag.exceeded_threshold;
    const src = ui.copyText(ex.drag.source.slice());
    ex.drag = .{};
    if (pointer_blocked) return;

    if (!exceeded) {
        if (clay.pointerOver(pathId(src))) {
            if (findEntry(view.entries, src)) |item| activateItem(ui, view, item);
        }
        return;
    }

    if (drop_target) |dest_dir| {
        emitFile(ui, view, .move, src, dest_dir);
    }
}

fn emitFile(ui: *UiShell, view: EditorView, action: contract.FileAction, path: []const u8, value: []const u8) void {
    ui.emitEditor(.{ .file = .{
        .action = action,
        .generation = view.generation,
        .path = path,
        .value = value,
    } });
}

fn findEntry(entries: []const ExplorerItem, path: []const u8) ?*const ExplorerItem {
    for (entries) |*item| {
        if (std.mem.eql(u8, item.path, path)) return item;
    }
    return null;
}

fn stripLevelSuffix(base: []const u8) []const u8 {
    return if (std.mem.endsWith(u8, base, LEVEL_SUFFIX))
        base[0 .. base.len - LEVEL_SUFFIX.len]
    else
        base;
}
