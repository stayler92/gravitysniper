//! Bottom status bar for Level Editor workspace.
const clay = @import("clay");
const theme = @import("../../theme.zig");
const shell = @import("../../shell.zig");
const contract = @import("../../editor_contract.zig");

const UiShell = shell.UiShell;
const EditorView = contract.EditorView;
const colors = theme.colors;

pub const BOTTOM_BAR_HEIGHT: f32 = 28.0;

pub fn build(ui: *UiShell, view: EditorView) void {
    clay.open(clay.ElementId.initStatic("ed_status_bar"), .{
        .layout = .{
            .layout_direction = .left_to_right,
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(BOTTOM_BAR_HEIGHT) },
            .padding = clay.Padding.axes(10, 3),
            .child_gap = 12,
            .child_alignment = .{ .x = .left, .y = .center },
        },
        .background_color = colors.bar_bg,
        .border = .{ .color = colors.border_subtle, .width = .{ .top = 1 } },
    });
    defer clay.close();

    clay.text(
        if (view.isSaved()) "SAVED" else if (view.is_dirty) "UNSAVED*" else "UNSAVED",
        theme.strongText(theme.font.small, if (view.isSaved()) colors.accent_green else colors.accent_gold),
    );

    clay.text(
        ui.fmt("{d} ERR", .{view.validation_errors}),
        theme.strongText(theme.font.small, if (view.validation_errors == 0) colors.accent_green else colors.accent_coral),
    );

    const solver_label: []const u8 = switch (view.solver_summary) {
        .unchecked => "SOLVER: --",
        .solving => ui.fmt("SOLVING {d}%...", .{view.solver_progress_pct}),
        .solvable_fresh => "SOLVABLE",
        .solvable_stale => "SOLVABLE (stale)",
        .unsolvable_fresh => "UNSOLVABLE",
        .unsolvable_stale => "UNSOLVABLE (stale)",
    };
    const solver_col = switch (view.solver_summary) {
        .unchecked => colors.text_muted,
        .solving => colors.accent_cyan,
        .solvable_fresh => colors.accent_green,
        .solvable_stale => colors.accent_gold,
        .unsolvable_fresh, .unsolvable_stale => colors.accent_coral,
    };
    clay.text(solver_label, theme.strongText(theme.font.small, solver_col));

    clay.text(
        ui.fmt("{d:.0}%", .{view.camera.zoom * 100.0}),
        theme.coloredText(theme.font.small, colors.accent_cyan),
    );

    clay.text(
        ui.fmt("({d:.0}, {d:.0})", .{ view.cursor_world.x, view.cursor_world.y }),
        theme.mutedText(),
    );

    // Messages quote whole paths, so long ones are cut at the edge instead of wrapping.
    clay.openAuto(.{
        .layout = .{ .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) } },
        .clip = .{ .horizontal = true },
    });
    defer clay.close();
    var style = theme.coloredText(theme.font.small, if (view.status_is_error) colors.accent_coral else colors.text_primary);
    style.wrap_mode = .none;
    clay.text(ui.fmt("{s}", .{view.status_text}), style);
}
