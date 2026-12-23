//! Per-Pack Course & Per-Stage High Score Leaderboard viewer overlay.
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
    const active_pack = view.activePack();
    const hole_count: u32 = if (active_pack) |p| p.holeCount() else 0;
    const tab = @min(view.leaderboard_tab, hole_count);

    widgets.openModalBackdrop("leaderboard_backdrop");
    defer clay.close();

    widgets.openCard("leaderboard_card", 640);
    defer clay.close();

    // Header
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

        clay.textStatic("LEADERBOARDS", theme.strongText(theme.font.heading, colors.accent_cyan));
        if (active_pack) |pack| {
            if (tab == 0) {
                clay.text(
                    ui.fmt("{d}-Hole Course Totals  (Course Par {d})  |  Ranked Runs Only", .{
                        pack.holeCount(),
                        pack.totalPar(),
                    }),
                    theme.coloredText(theme.font.small, colors.accent_gold),
                );
            } else if (pack.holeByIndex(tab)) |hole| {
                clay.text(
                    ui.fmt("Hole {d}: {s}  (Par {d})  |  Per-Stage Best Scores", .{
                        hole.hole_index,
                        hole.nameSlice(),
                        hole.par,
                    }),
                    theme.coloredText(theme.font.small, colors.accent_gold),
                );
            }
        }
    }

    widgets.packPicker(ui, "lb_pack_picker", view.packs, view.selected_pack_index);

    // Board selector picker (Left/Right steps across Course + Holes 1..N)
    if (hole_count > 0) {
        const picker = widgets.openPicker(ui, "lb_board_picker");
        defer widgets.closePicker(picker);

        if (picker.delta != 0) {
            const total_tabs: i32 = @intCast(hole_count + 1);
            const cur: i32 = @intCast(tab);
            const next: u32 = @intCast(@mod(cur + picker.delta, total_tabs));
            if (next != tab) ui.emit(.{ .select_leaderboard_tab = next });
        }

        if (widgets.segmentedOption(ui, "lb_tab_course", "Course", tab == 0)) {
            ui.emit(.{ .select_leaderboard_tab = 0 });
        }
        var h: u32 = 1;
        while (h <= hole_count) : (h += 1) {
            const opt_id = clay.ElementId.initIndex("lb_tab_hole", h);
            const selected = (tab == h);
            const hov = !ui.isPointerOccluded() and clay.pointerOver(opt_id);
            clay.open(opt_id, .{
                .layout = .{
                    .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                    .padding = clay.Padding.axes(4, 6),
                    .child_alignment = .{ .x = .center, .y = .center },
                },
                .background_color = if (selected) colors.primary else if (hov) colors.surface_hover else colors.transparent,
                .corner_radius = clay.CornerRadius.all(theme.radius.sm),
            });
            defer clay.close();
            clay.text(ui.fmt("{d}", .{h}), theme.coloredText(theme.font.small, colors.text_primary));
            if (ui.wasClicked(opt_id)) {
                ui.emit(.{ .select_leaderboard_tab = h });
            }
        }
    }

    widgets.divider();

    // Score Table scoped to the active pack
    const pack_board = if (active_pack) |pack|
        if (view.leaderboard) |lb| lb.findPack(pack.idSlice()) else null
    else
        null;

    const entries = if (pack_board) |pb|
        if (tab == 0)
            pb.course_board.slice()
        else if (pb.stageBoard(tab)) |sb|
            sb.slice()
        else
            &[_]gravity_sniper.leaderboard.ScoreEntry{}
    else
        &[_]gravity_sniper.leaderboard.ScoreEntry{};

    {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .top_to_bottom,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .child_gap = 4,
            },
        });
        defer clay.close();

        if (entries.len == 0) {
            clay.textStatic("No ranked scores recorded for this pack yet. Complete a Course run to post!", theme.mutedText());
        } else {
            for (entries, 0..) |entry, idx| {
                var delta_buf: [16]u8 = undefined;
                const delta = entry.parDelta();
                const delta_txt = types.formatParDelta(&delta_buf, delta);
                const delta_col = if (delta < 0) colors.accent_green else if (delta == 0) colors.accent_cyan else colors.accent_gold;

                clay.openAuto(.{
                    .layout = .{
                        .layout_direction = .left_to_right,
                        .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                        .padding = clay.Padding.axes(space.sm, 5),
                        .child_gap = space.md,
                        .child_alignment = .{ .x = .left, .y = .center },
                    },
                    .background_color = if (idx == 0) colors.surface_hover else colors.surface,
                    .corner_radius = clay.CornerRadius.all(theme.radius.sm),
                });
                defer clay.close();

                clay.text(ui.fmt("#{d}", .{idx + 1}), theme.coloredText(theme.font.small, if (idx == 0) colors.accent_gold else colors.text_muted));
                clay.text(ui.fmt("{s}", .{entry.name.slice()}), theme.bodyText());
                {
                    clay.openAuto(.{ .layout = .{ .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(1) } } });
                    defer clay.close();
                }
                clay.text(ui.fmt("{d} strokes", .{entry.strokes}), theme.bodyText());
                clay.text(ui.fmt("({s})", .{delta_txt}), theme.coloredText(theme.font.body, delta_col));
            }
        }
    }

    widgets.divider();

    if (widgets.fullButton(ui, "lb_back", "Back to Main Menu", .primary, .{ .preferred = true })) {
        ui.emit(.return_to_title);
    }
}
