//! Hole Scorecard (`.hole_clear`) and Variable-Length Course Complete (`.course_complete`) overlays.
const clay = @import("clay");
const gravity_sniper = @import("gravity_sniper");
const theme = @import("../theme.zig");
const widgets = @import("../widgets.zig");
const shell = @import("../shell.zig");

const types = gravity_sniper.types;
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
        const total_holes = @max(snap.hole_count, 1);
        clay.text(
            ui.fmt("{s}: {d} strokes ({s}) through {d}/{d} holes", .{
                snap.packNameSlice(),
                snap.total_strokes,
                c_txt,
                snap.holes_completed,
                total_holes,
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
        ui.fmt("{s}", .{snap.packNameSlice()}),
        theme.strongText(theme.font.body, colors.accent_cyan),
    );
    clay.text(
        ui.fmt("Final Score: {d} strokes  ({s} vs Par {d})", .{ snap.total_strokes, delta_txt, snap.course_total_par }),
        theme.coloredText(theme.font.body, head_col),
    );

    widgets.divider();

    // Dynamic 2-column scorecard matching the played pack's hole count
    const played_pack: ?*const gravity_sniper.CoursePack = blk: {
        if (!snap.pack_id.isEmpty()) {
            for (view.packs) |*p| {
                if (p.id.eql(&snap.pack_id)) break :blk p;
            }
        }
        break :blk view.activePack();
    };
    const total_holes: usize = @min(@as(usize, snap.hole_count), types.MAX_COURSE_HOLES);
    if (total_holes > 0) {
        const cols: usize = if (total_holes > 1) 2 else 1;
        const rows_per_col: usize = (total_holes + cols - 1) / cols;

        clay.openAuto(.{
            .layout = .{
                .layout_direction = .left_to_right,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .child_gap = space.md,
            },
        });
        defer clay.close();

        for (0..cols) |col| {
            clay.openAuto(.{
                .layout = .{
                    .layout_direction = .top_to_bottom,
                    .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                    .child_gap = 4,
                },
            });
            defer clay.close();

            for (0..rows_per_col) |row| {
                const idx = col * rows_per_col + row;
                if (idx >= total_holes) break;
                const hole_num: u32 = @intCast(idx + 1);
                const s = snap.hole_strokes[idx];
                const hole_par = if (played_pack) |p|
                    if (idx < p.holeSlice().len) p.holeSlice()[idx].par else snap.hole_pars[idx]
                else
                    snap.hole_pars[idx];
                const hole_name: []const u8 = if (played_pack) |p|
                    if (idx < p.holeSlice().len) p.holeSlice()[idx].nameSlice() else "Hole"
                else
                    "Hole";

                var h_buf: [16]u8 = undefined;
                const h_txt = types.formatParDelta(&h_buf, types.parDelta(s, hole_par));
                clay.text(
                    ui.fmt("H{d} {s}: {d} (Par {d}, {s})", .{ hole_num, hole_name, s, hole_par, h_txt }),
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

const std = @import("std");
const testing = std.testing;

test "buildCourseComplete matches snap.pack_id instead of selected_pack_index" {
    const ui_fonts = @import("../fonts.zig");
    const alloc = testing.allocator;

    var ui = try UiShell.init(alloc, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    var hole_a = gravity_sniper.test_fixtures.holeByIndex(1);
    hole_a.name = types.HoleName.fromSlice("Alpha Orbit");
    hole_a.par = 2;

    var hole_b = gravity_sniper.test_fixtures.holeByIndex(2);
    hole_b.name = types.HoleName.fromSlice("Beta Drift");
    hole_b.par = 5;

    var pack_a = try gravity_sniper.CoursePack.init(alloc, "pack_alpha", "Alpha Pack", 1, &.{hole_a});
    defer pack_a.deinit(alloc);
    var pack_b = try gravity_sniper.CoursePack.init(alloc, "pack_beta", "Beta Pack", 2, &.{hole_b});
    defer pack_b.deinit(alloc);

    const packs = [_]gravity_sniper.CoursePack{ pack_a, pack_b };
    var snap: gravity_sniper.RenderSnapshot = .{
        .phase = .course_complete,
        .pack_id = types.PackId.fromSlice("pack_alpha"),
        .pack_name = types.PackName.fromSlice("Alpha Pack"),
        .hole_count = 1,
        .course_total_par = 2,
        .total_strokes = 2,
    };
    snap.hole_strokes[0] = 2;
    snap.hole_pars[0] = 2;

    const kb = shell.ActionKeyNames.defaults();
    const view: UiView = .{
        .snapshot = &snap,
        .bindings = &kb,
        .packs = &packs,
        .selected_pack_index = 1, // Deliberately points at Beta Pack while snap played Alpha Pack
        .hint_mode = .summary,
    };
    ui.beginFrame(.{ .width = 1280, .height = 800 }, .{}, 1);
    shell.screens.hud.build(&ui, view);
    build(&ui, view);
    ui.endFrame(view.floatingView());

    try testing.expectEqual(@as(usize, 0), ui.errorCount());

    var saw_alpha_hole = false;
    var saw_beta_hole = false;
    for (ui.renderCommands()) |*cmd| {
        switch (cmd.payload()) {
            .text => |td| {
                const txt = td.slice();
                if (std.mem.indexOf(u8, txt, "Alpha Orbit") != null) saw_alpha_hole = true;
                if (std.mem.indexOf(u8, txt, "Beta Drift") != null) saw_beta_hole = true;
            },
            else => {},
        }
    }
    try testing.expect(saw_alpha_hole);
    try testing.expect(!saw_beta_hole);
}
