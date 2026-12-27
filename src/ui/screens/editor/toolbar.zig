//! Top toolbar for Level Editor Edit and Playtest modes.
const std = @import("std");
const clay = @import("clay");
const theme = @import("../../theme.zig");
const shell = @import("../../shell.zig");
const contract = @import("../../editor_contract.zig");
const ew = @import("widgets.zig");

const UiShell = shell.UiShell;
const EditorView = contract.EditorView;
const colors = theme.colors;

pub const TOP_BAR_HEIGHT: f32 = 44.0;

pub fn build(ui: *UiShell, view: EditorView) void {
    clay.open(clay.ElementId.initStatic("ed_top_bar"), .{
        .layout = .{
            .layout_direction = .left_to_right,
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(TOP_BAR_HEIGHT) },
            .padding = clay.Padding.axes(8, 5),
            .child_gap = 6,
            .child_alignment = .{ .x = .left, .y = .center },
        },
        .background_color = colors.bar_bg,
        .border = .{ .color = colors.border_accent, .width = .{ .bottom = 1 } },
    });
    defer clay.close();

    if (view.submode == .playtest) {
        clay.textStatic("PLAYTEST MODE", theme.strongText(theme.font.body, colors.accent_green));
        clay.text(
            ui.fmt("Strokes: {d}  |  Par {d}", .{ view.playtest_strokes, view.playtest_par }),
            theme.coloredText(theme.font.small, colors.accent_gold),
        );
        if (view.playtest_cleared) {
            clay.textStatic("HOLE CLEARED!", theme.strongText(theme.font.body, colors.accent_green));
        }

        ew.spacer();

        if (view.playtest_cleared and view.active_pack_path != null and view.active_file_path != null) {
            const label: []const u8 = if (view.playtest_clear_saved) "SAVED" else "SAVE CLEAR";
            const active = view.playtest_clear_saved or view.playtest_can_save_clear;
            if (ew.toolBtn(
                ui,
                "ed_pt_save_clear",
                label,
                active,
                if (view.playtest_can_save_clear and !view.playtest_clear_saved) .primary else .secondary,
            )) {
                ui.emitEditor(.save_reference_clear);
            }
        }
        if (ew.toolBtn(ui, "ed_pt_replay", "REPLAY (R)", false, .secondary)) {
            ui.emitEditor(.replay_playtest);
        }
        if (ew.toolBtn(ui, "ed_pt_back", "BACK TO EDIT (TAB)", true, .primary)) {
            ui.emitEditor(.exit_playtest);
        }
        return;
    }

    // Left: Exit, File/Pack Browser, New, Save
    if (ew.toolBtn(ui, "ed_exit", "TITLE", false, .danger)) {
        ui.emitEditor(.exit_editor);
    }
    if (ew.toolBtn(ui, "ed_files", "FILES", view.overlay == .browser, .secondary)) {
        ui.emitEditor(.toggle_browser);
    }
    if (ew.toolBtn(ui, "ed_new", "NEW", false, .secondary)) {
        ui.emitEditor(.load_starter);
    }
    if (ew.toolBtn(ui, "ed_save", if (view.is_dirty) "SAVE*" else "SAVE", view.is_dirty, .secondary)) {
        ui.emitEditor(.save_level);
    }

    const file_label: []const u8 = if (view.active_file_path) |p| std.fs.path.basename(p) else "Unsaved";
    clay.text(
        ui.fmt("{s}", .{file_label}),
        theme.coloredText(theme.font.small, if (view.active_file_path != null) colors.accent_cyan else colors.text_muted),
    );

    ew.barSep();

    // Undo / Redo / Grid / Snap / Fit
    if (ew.toolBtn(ui, "ed_undo", "UNDO", view.can_undo, .ghost)) {
        ui.emitEditor(.undo);
    }
    if (ew.toolBtn(ui, "ed_redo", "REDO", view.can_redo, .ghost)) {
        ui.emitEditor(.redo);
    }
    if (ew.toolBtn(ui, "ed_grid", "GRID", view.camera.grid_visible, .ghost)) {
        ui.emitEditor(.toggle_grid);
    }
    if (ew.toolBtn(ui, "ed_snap", "SNAP", view.camera.grid_snap, .ghost)) {
        ui.emitEditor(.toggle_snap);
    }
    if (ew.toolBtn(ui, "ed_fit", "FIT", false, .ghost)) {
        ui.emitEditor(.fit_view);
    }

    ew.barSep();

    // Motion Time Scrubber compact controls
    if (ew.toolBtn(ui, "ed_t_play", if (view.preview_playing) "PAUSE" else "PLAY t", view.preview_playing, .ghost)) {
        ui.emitEditor(.toggle_preview_playing);
    }
    clay.text(ui.fmt("t={d:.1}s", .{view.preview_time}), theme.strongText(theme.font.small, colors.accent_gold));
    if (ew.toolBtn(ui, "ed_t_rst", "0", false, .ghost)) {
        ui.emitEditor(.reset_preview_time);
    }

    ew.spacer();

    // Tier 3 Solvability + Tier 1 Playtest
    if (view.solver_summary == .solving) {
        if (ew.toolBtn(ui, "ed_solve", "CANCEL", true, .danger)) {
            ui.emitEditor(.cancel_solvable);
        }
    } else {
        if (ew.toolBtn(ui, "ed_solve", "SOLVE?", false, .secondary)) {
            ui.emitEditor(.check_solvable);
        }
    }
    if (view.solver_summary == .solvable_fresh or view.solver_summary == .solvable_stale) {
        if (ew.toolBtn(ui, "ed_pin_win", "PIN WIN", false, .secondary)) {
            ui.emitEditor(.pin_solver_winning_shot);
        }
    }
    if (ew.toolBtn(ui, "ed_playtest", "PLAYTEST", true, .primary)) {
        ui.emitEditor(.enter_playtest);
    }
}
