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
        ui.emitEditor(.toggle_browser);
    }
    if (widgets.fullButton(ui, "ed_menu_settings", "Settings", .secondary, .{})) {
        ui.emit(.open_settings);
    }
    if (widgets.fullButton(ui, "ed_menu_title", "Main Menu", .danger, .{})) {
        ui.emitEditor(.exit_editor);
    }
    if (widgets.fullButton(ui, "ed_menu_quit", "Quit", .danger, .{})) {
        ui.emit(.quit_game);
    }
}
