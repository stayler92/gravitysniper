//! Stage Clear overlay offering Next Stage and Replay Stage.
const clay = @import("clay");
const gravity_sniper = @import("gravity_sniper");
const theme = @import("../theme.zig");
const widgets = @import("../widgets.zig");
const shell = @import("../shell.zig");

const UiShell = shell.UiShell;
const UiView = shell.UiView;
const colors = theme.colors;

pub fn build(ui: *UiShell, view: UiView) void {
    const snap = view.snapshot;
    if (snap.phase != .stage_clear) return;

    widgets.openModalBackdrop("stage_clear_backdrop");
    defer clay.close();

    widgets.openCard("stage_clear_card", 420);
    defer clay.close();

    const headline = if (snap.shots_this_stage == 1) "ONE-SHOT CLEAR!" else "STAGE CLEARED";
    clay.textStatic(headline, theme.strongText(theme.font.heading, colors.accent_green));
    clay.text(
        ui.fmt("Stage {d} ({s}) cleared in {d} shot(s)", .{
            snap.stage_index,
            snap.template_kind.label(),
            snap.shots_this_stage,
        }),
        theme.bodyText(),
    );
    clay.text(
        ui.fmt("Stages Cleared: {d}   |   Difficulty: {s}", .{
            snap.stages_cleared,
            snap.difficulty.label(),
        }),
        theme.mutedText(),
    );

    widgets.divider();

    if (widgets.fullButton(ui, "summary_next", "Next Stage", .primary, .{ .preferred = true })) {
        ui.emit(.continue_summary);
    }
    if (widgets.fullButton(ui, "summary_replay", "Replay Stage", .secondary, .{})) {
        ui.emit(.replay_stage);
    }
}
