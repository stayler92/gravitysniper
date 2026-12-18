//! Pause menu overlay card.
const clay = @import("clay");
const theme = @import("../theme.zig");
const widgets = @import("../widgets.zig");
const shell = @import("../shell.zig");

const UiShell = shell.UiShell;
const UiView = shell.UiView;
const colors = theme.colors;
const space = theme.space;

pub fn build(ui: *UiShell, view: UiView) void {
    const snap = view.snapshot;

    widgets.openModalBackdrop("pause_backdrop");
    defer clay.close();

    widgets.openCard("pause_card", 360);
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

        clay.textStatic("PAUSED", theme.strongText(theme.font.heading, colors.accent_cyan));
        clay.text(
            ui.fmt("Stage {d}  |  {s}  |  {s}", .{ snap.stage_index, snap.template_kind.label(), snap.difficulty.label() }),
            theme.mutedText(),
        );
    }

    widgets.divider();

    if (widgets.fullButton(ui, "pause_resume", "Resume", .primary, .{ .preferred = true })) {
        ui.emit(.toggle_pause);
    }
    if (widgets.fullButton(ui, "pause_replay", "Replay Stage", .secondary, .{})) {
        ui.emit(.replay_stage);
    }
    if (widgets.fullButton(ui, "pause_controls", "Controls", .secondary, .{})) {
        ui.emit(.open_controls);
    }
    if (widgets.fullButton(ui, "pause_restart", "Restart Run", .secondary, .{})) {
        ui.emit(.restart_match);
    }
    if (widgets.fullButton(ui, "pause_title", "Main Menu", .danger, .{})) {
        ui.emit(.return_to_title);
    }
}
