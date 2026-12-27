//! Workspace commands shared by the File/Edit/View menus, toolbar icons and shortcuts.
//!
//! Layout commands change the UI session's own chrome. Document commands become
//! `EditorEvent`s that `EditorHost` runs through the same operations as its shortcuts.
const std = @import("std");
const batch = @import("zlevel_editor").core.batch;
const shell = @import("../../shell.zig");
const contract = @import("../../editor_contract.zig");

const UiShell = shell.UiShell;
const EditorView = contract.EditorView;

/// Check the same batch plans as the canvas, including required pairs, protected
/// survivors and shared insertion limits. Only an open Edit menu needs these plans.
pub const EditAvailability = struct {
    copy: bool = false,
    remove: bool = false,
    duplicate: bool = false,
    paste: bool = false,

    pub fn resolve(view: EditorView, fallback: std.mem.Allocator) EditAvailability {
        var scratch: [16 * 1024]u8 = undefined;
        var buffer = std.heap.FixedBufferAllocator.init(&scratch);
        return plan(view, buffer.allocator()) catch plan(view, fallback) catch .{};
    }

    fn plan(view: EditorView, alloc: std.mem.Allocator) !EditAvailability {
        const entities = view.level.entities.items;
        var result: EditAvailability = .{ .paste = try canInsert(view, alloc, view.clipboard) };
        if (view.selected_ids.len == 0) return result;
        const removable = try batch.planRemoval(alloc, view.schema, entities, view.selected_ids);
        defer alloc.free(removable);
        result.remove = batch.acceptedCount(removable) > 0;

        const mask = try batch.planCopy(alloc, view.schema, entities, view.selected_ids);
        defer alloc.free(mask);
        // Shallow references suffice for planning. Only an actual command clones data.
        const copies = try alloc.alloc(batch.Entity, batch.acceptedCount(mask));
        defer alloc.free(copies);
        var i: usize = 0;
        for (entities, mask) |entity, include| {
            if (!include) continue;
            copies[i] = entity;
            i += 1;
        }
        result.copy = copies.len > 0;
        result.duplicate = try canInsert(view, alloc, copies);
        return result;
    }

    fn canInsert(view: EditorView, alloc: std.mem.Allocator, source: []const batch.Entity) !bool {
        if (source.len == 0) return false;
        const accepted = try batch.planInsertion(alloc, view.schema, view.shared_capacities, view.level.entities.items, source);
        defer alloc.free(accepted);
        return batch.acceptedCount(accepted) > 0;
    }
};

pub const Command = enum {
    new_level,
    open_explorer,
    save,
    refresh_library,
    exit_to_title,
    undo,
    redo,
    cut,
    copy,
    paste,
    duplicate,
    select_all,
    delete,
    toggle_left_sidebar,
    toggle_right_sidebar,
    toggle_grid,
    toggle_snap,
    fit_view,

    pub fn label(self: Command) []const u8 {
        return switch (self) {
            .new_level => "New Level",
            .open_explorer => "Open / Focus Explorer",
            .save => "Save",
            .refresh_library => "Refresh Library",
            .exit_to_title => "Exit to Title",
            .undo => "Undo",
            .redo => "Redo",
            .cut => "Cut",
            .copy => "Copy",
            .paste => "Paste",
            .duplicate => "Duplicate",
            .select_all => "Select All",
            .delete => "Delete",
            .toggle_left_sidebar => "Toggle Left Sidebar",
            .toggle_right_sidebar => "Toggle Right Sidebar",
            .toggle_grid => "Toggle Grid",
            .toggle_snap => "Toggle Snap",
            .fit_view => "Fit View",
        };
    }

    /// Default chord from `platform/controls.zig`, or empty when the command has none.
    pub fn hint(self: Command) []const u8 {
        return switch (self) {
            .new_level => "Ctrl+N",
            .open_explorer => "Ctrl+O",
            .save => "Ctrl+S",
            .refresh_library, .exit_to_title => "",
            .undo => "Ctrl+Z",
            .redo => "Ctrl+Y",
            .cut => "Ctrl+X",
            .copy => "Ctrl+C",
            .paste => "Ctrl+V",
            .duplicate => "Ctrl+D",
            .select_all => "Ctrl+A",
            .delete => "Del",
            .toggle_left_sidebar => "Ctrl+B",
            .toggle_right_sidebar => "Ctrl+Alt+B",
            .toggle_grid => "G",
            .toggle_snap => "X",
            .fit_view => "F",
        };
    }

    pub fn isAvailable(self: Command, view: EditorView, edit: EditAvailability) bool {
        return switch (self) {
            .undo => view.can_undo,
            .redo => view.can_redo,
            .cut, .delete => edit.remove,
            .copy => edit.copy,
            .duplicate => edit.duplicate,
            .paste => edit.paste,
            .select_all => view.level.entities.items.len > 0,
            else => true,
        };
    }

    pub fn run(self: Command, ui: *UiShell) void {
        const chrome = &ui.chrome;
        switch (self) {
            .open_explorer => chrome.showLeft(.explorer),
            .toggle_left_sidebar => chrome.toggleLeft(),
            .toggle_right_sidebar => chrome.right_visible = !chrome.right_visible,

            .new_level => chrome.startInlineCreate(ui.allocator, .new_level, null),
            .save => ui.emitEditor(.save_level),
            .refresh_library => ui.emitEditor(.refresh_library),
            .exit_to_title => ui.emitEditor(.exit_editor),
            .undo => ui.emitEditor(.undo),
            .redo => ui.emitEditor(.redo),
            .cut => ui.emitEditor(.cut_selected),
            .copy => ui.emitEditor(.copy_selected),
            .paste => ui.emitEditor(.paste_clipboard),
            .duplicate => ui.emitEditor(.duplicate_selected),
            .select_all => ui.emitEditor(.select_all),
            .delete => ui.emitEditor(.delete_selected),
            .toggle_grid => ui.emitEditor(.toggle_grid),
            .toggle_snap => ui.emitEditor(.toggle_snap),
            .fit_view => ui.emitEditor(.fit_view),
        }
    }
};

pub const Menu = enum {
    file,
    edit,
    view,

    pub fn title(self: Menu) []const u8 {
        return switch (self) {
            .file => "File",
            .edit => "Edit",
            .view => "View",
        };
    }

    /// Rows top to bottom, with `null` for a separator.
    pub fn rows(self: Menu) []const ?Command {
        return switch (self) {
            .file => &.{ .new_level, .open_explorer, .save, null, .refresh_library, null, .exit_to_title },
            .edit => &.{ .undo, .redo, null, .cut, .copy, .paste, .duplicate, null, .select_all, .delete },
            .view => &.{ .toggle_left_sidebar, .toggle_right_sidebar, null, .toggle_grid, .toggle_snap, .fit_view },
        };
    }
};
