//! Mode-aware Pause menu overlay card.
//! Course Mode strictly omits "Replay Hole" to prevent free mid-hole resets.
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

    widgets.openCard("pause_card", 380);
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
            ui.fmt("{s}  |  Hole {d}: {s} (Par {d})", .{
                snap.play_mode.label(),
                snap.hole_index,
                snap.holeNameSlice(),
                snap.hole_par,
            }),
            theme.mutedText(),
        );
    }

    widgets.divider();

    if (widgets.fullButton(ui, "pause_resume", "Resume", .primary, .{ .preferred = true })) {
        ui.emit(.toggle_pause);
    }

    if (snap.play_mode == .practice) {
        if (widgets.fullButton(ui, "pause_replay", "Replay Hole", .secondary, .{})) {
            ui.emit(.replay_hole);
        }
        if (widgets.fullButton(ui, "pause_choose_hole", "Choose Hole", .secondary, .{})) {
            ui.emit(.open_practice_select);
        }
    } else {
        if (widgets.fullButton(ui, "pause_restart", "Restart Course (Hole 1)", .secondary, .{})) {
            ui.emit(.restart_course);
        }
    }

    if (widgets.fullButton(ui, "pause_settings", "Settings", .secondary, .{})) {
        ui.emit(.open_settings);
    }
    if (widgets.fullButton(ui, "pause_title", "Main Menu", .danger, .{})) {
        ui.emit(.return_to_title);
    }
}
