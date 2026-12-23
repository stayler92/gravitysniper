//! Hole Scorecard (`.hole_clear`) and 10-Hole Course Complete (`.course_complete`) overlays.
const clay = @import("clay");
const gravity_sniper = @import("gravity_sniper");
const theme = @import("../theme.zig");
const widgets = @import("../widgets.zig");
const shell = @import("../shell.zig");

const types = gravity_sniper.types;
const course = gravity_sniper.course;
const UiShell = shell.UiShell;
const UiView = shell.UiView;
const colors = theme.colors;
const space = theme.space;

pub fn build(ui: *UiShell, view: UiView) void {
    const snap = view.snapshot;
    if (snap.phase == .hole_clear) {
        buildHoleClear(ui, view);
    } else if (snap.phase == .course_complete) {
        buildCourseComplete(ui, view);
    }
}

fn buildHoleClear(ui: *UiShell, view: UiView) void {
    const snap = view.snapshot;

    widgets.openModalBackdrop("hole_clear_backdrop");
    defer clay.close();

    widgets.openCard("hole_clear_card", 460);
    defer clay.close();

    const callout = types.parCallout(snap.strokes_this_hole, snap.hole_par);
    const delta = types.parDelta(snap.strokes_this_hole, snap.hole_par);
    var delta_buf: [16]u8 = undefined;
    const delta_txt = types.formatParDelta(&delta_buf, delta);
    const head_col = if (delta < 0) colors.accent_green else if (delta == 0) colors.accent_cyan else colors.accent_gold;

    clay.textStatic(callout, theme.strongText(theme.font.heading, head_col));
    clay.text(
        ui.fmt("Hole {d}: {s}  |  Par {d}", .{ snap.hole_index, snap.holeNameSlice(), snap.hole_par }),
        theme.bodyText(),
    );
    clay.text(
        ui.fmt("Sunk in {d} stroke(s)  ({s})", .{ snap.strokes_this_hole, delta_txt }),
        theme.coloredText(theme.font.body, head_col),
    );

    if (snap.play_mode == .course) {
        var c_buf: [16]u8 = undefined;
        const c_delta = types.parDelta(snap.total_strokes, snap.course_par_completed);
        const c_txt = types.formatParDelta(&c_buf, c_delta);
        clay.text(
            ui.fmt("Course Total: {d} strokes ({s}) through {d}/{d} holes", .{
                snap.total_strokes,
                c_txt,
                snap.holes_completed,
                types.COURSE_HOLE_COUNT,
            }),
            theme.mutedText(),
        );
    } else {
        clay.textStatic("Practice Mode (unranked)", theme.mutedText());
    }

    widgets.divider();

    if (snap.play_mode == .course) {
        if (widgets.fullButton(ui, "summary_next", "Next Hole", .primary, .{ .preferred = true })) {
            ui.emit(.continue_summary);
        }
    } else {
        if (widgets.fullButton(ui, "summary_replay", "Replay Hole", .primary, .{ .preferred = true })) {
            ui.emit(.replay_hole);
        }
        if (widgets.fullButton(ui, "summary_next", "Next Hole", .secondary, .{})) {
            ui.emit(.continue_summary);
        }
        if (widgets.fullButton(ui, "summary_pick_hole", "Choose Another Hole", .secondary, .{})) {
            ui.emit(.open_practice_select);
        }
    }
}

fn buildCourseComplete(ui: *UiShell, view: UiView) void {
    const snap = view.snapshot;

    widgets.openModalBackdrop("course_complete_backdrop");
    defer clay.close();

    widgets.openCard("course_complete_card", 580);
    defer clay.close();

    const c_delta = types.parDelta(snap.total_strokes, snap.course_total_par);
    var delta_buf: [16]u8 = undefined;
    const delta_txt = types.formatParDelta(&delta_buf, c_delta);
    const head_col = if (c_delta < 0) colors.accent_green else if (c_delta == 0) colors.accent_cyan else colors.accent_gold;

    clay.textStatic("COURSE COMPLETE!", theme.strongText(theme.font.heading, head_col));
    clay.text(
        ui.fmt("Final Score: {d} strokes  ({s} vs Par {d})", .{ snap.total_strokes, delta_txt, snap.course_total_par }),
        theme.coloredText(theme.font.body, head_col),
    );

    widgets.divider();

    // Compact 2-column 10-hole scorecard
    {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .left_to_right,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .child_gap = space.md,
            },
        });
        defer clay.close();

        for (0..2) |col| {
            clay.openAuto(.{
                .layout = .{
                    .layout_direction = .top_to_bottom,
                    .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                    .child_gap = 4,
                },
            });
            defer clay.close();

            for (0..5) |row| {
                const idx = col * 5 + row;
                const hole = course.COURSE_HOLES[idx];
                const s = snap.hole_strokes[idx];
                var h_buf: [16]u8 = undefined;
                const h_txt = types.formatParDelta(&h_buf, types.parDelta(s, hole.par));
                clay.text(
                    ui.fmt("H{d} {s}: {d} (Par {d}, {s})", .{ hole.hole_index, hole.nameSlice(), s, hole.par, h_txt }),
                    theme.mutedText(),
                );
            }
        }
    }

    widgets.divider();

    if (!snap.score_submitted) {
        clay.text(
            ui.fmt("PLAYER NAME (type A-Z / 0-9):  {s}_", .{view.player_name}),
            theme.coloredText(theme.font.body, colors.accent_cyan),
        );
        if (widgets.fullButton(ui, "course_submit_score", "Submit to Leaderboards", .primary, .{ .preferred = true })) {
            ui.emit(.submit_course_score);
        }
    } else {
        clay.textStatic("Score saved to Course & Per-Stage Leaderboards!", theme.coloredText(theme.font.small, colors.accent_green));
        if (widgets.fullButton(ui, "course_view_lb", "View Leaderboards", .primary, .{ .preferred = true })) {
            ui.emit(.open_leaderboard);
        }
    }

    {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .left_to_right,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .child_gap = space.sm,
            },
        });
        defer clay.close();

        if (widgets.fullButton(ui, "course_play_again", "Play Course Again", .secondary, .{})) {
            ui.emit(.start_course);
        }
        if (widgets.fullButton(ui, "course_title", "Main Menu", .secondary, .{})) {
            ui.emit(.return_to_title);
        }
    }
}
