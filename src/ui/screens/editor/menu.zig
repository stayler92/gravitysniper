//! Editor Escape/Pause menu overlay card.
//! Emits typed `EditorEvent` and `UiEvent` intents; never mutates editor or app state.
const std = @import("std");
const clay = @import("clay");
const theme = @import("../../theme.zig");
const ew = @import("widgets.zig");
const widgets = @import("../../widgets.zig");
const shell = @import("../../shell.zig");
const contract = @import("../../editor_contract.zig");

const UiShell = shell.UiShell;
const EditorView = contract.EditorView;
const colors = theme.colors;
const space = theme.space;

pub fn build(ui: *UiShell, view: EditorView) void {
    widgets.openModalBackdrop("ed_menu_backdrop");
    defer clay.close();

    widgets.openCard("ed_menu_card", 380);
    defer clay.close();

    {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .top_to_bottom,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .child_gap = space.xs,
                .child_alignment = .{ .x = .center, .y = .top },
            },
        });
        defer clay.close();

        clay.textStatic("EDITOR MENU", theme.strongText(theme.font.heading, colors.accent_cyan));
        const file_label: []const u8 = if (view.active_file_path) |p| std.fs.path.basename(p) else "New level";
        const state_label: []const u8 = if (view.isSaved()) "Saved" else "Unsaved changes";
        ew.fitText(
            ui,
            ui.fmt("{s}  |  {s}", .{ file_label, state_label }),
            330,
            theme.coloredText(theme.font.small, if (view.isSaved()) colors.text_muted else colors.accent_gold),
            .middle,
        );
        if (view.status_is_error and view.status_text.len > 0) {
            ew.fitText(ui, view.status_text, 330, theme.coloredText(theme.font.small, colors.accent_coral), .middle);
        }
    }

    widgets.divider();

    if (widgets.fullButton(ui, "ed_menu_resume", "Resume", .primary, .{ .preferred = true })) {
        ui.emitEditor(.close_menu);
    }
    if (widgets.fullButton(
        ui,
        "ed_menu_save",
        if (view.is_dirty) "Save Level*" else "Save Level",
        .secondary,
        .{},
    )) {
        ui.emitEditor(.save_level);
    }
    if (widgets.fullButton(ui, "ed_menu_files", "Files", .secondary, .{})) {
        @import("commands.zig").Command.open_explorer.run(ui);
        ui.emitEditor(.close_menu);
    }
    if (widgets.fullButton(ui, "ed_menu_settings", "Settings", .secondary, .{})) {
        ui.emit(.open_settings);
    }
    if (widgets.fullButton(ui, "ed_menu_title", "Main Menu", .danger, .{})) {
        ui.emitEditor(.exit_editor);
    }
    if (widgets.fullButton(ui, "ed_menu_quit", "Quit", .danger, .{})) {
        ui.emitEditor(.quit_editor);
    }
}

pub fn confirm(ui: *UiShell, view: EditorView) void {
    widgets.openModalBackdrop("ed_confirm_backdrop");
    defer clay.close();
    widgets.openCard("ed_confirm", 410);
    defer clay.close();
    if (view.deletion) |d| {
        clay.text(ui.fmt("Delete \"{s}\"?", .{std.fs.path.basenamePosix(d.path)}), theme.strongText(theme.font.body, colors.accent_coral));
        if (d.folder) clay.text(ui.fmt("{d} files including hidden and nested files.", .{d.count}), theme.bodyText());
        if (d.dirty) clay.textStatic("Unsaved changes to the open level will be lost.", theme.coloredText(theme.font.small, colors.accent_coral));
        clay.textStatic("Published campaign paths may need manual repair.", theme.mutedText());
    } else {
        clay.text(ui.fmt("Unsaved changes in {s}", .{std.fs.path.basenamePosix(view.active_file_path orelse "Untitled")}), theme.strongText(theme.font.body, colors.accent_gold));
        if (widgets.fullButton(ui, "ed_confirm_save", "Save", .primary, .{})) ui.emitEditor(.{ .respond = .save });
        if (widgets.fullButton(ui, "ed_confirm_discard", "Don't Save", .secondary, .{})) ui.emitEditor(.{ .respond = .discard });
    }
    if (view.status_is_error) clay.text(ui.fmt("{s}", .{view.status_text}), theme.coloredText(theme.font.small, colors.accent_coral));
    if (widgets.fullButton(ui, "ed_confirm_cancel", "Cancel", .secondary, .{ .preferred = true })) ui.emitEditor(.{ .respond = .cancel });
    if (view.deletion != null and widgets.fullButton(ui, "ed_confirm_delete", "Delete", .danger, .{})) ui.emitEditor(.{ .respond = .delete });
}
