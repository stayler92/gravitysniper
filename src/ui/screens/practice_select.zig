//! Unranked Practice Mode data-driven level selector overlay (supports variable hole counts per pack).
const clay = @import("clay");
const theme = @import("../theme.zig");
const widgets = @import("../widgets.zig");
const shell = @import("../shell.zig");

const UiShell = shell.UiShell;
const UiView = shell.UiView;
const colors = theme.colors;
const space = theme.space;

pub fn build(ui: *UiShell, view: UiView) void {
    widgets.openModalBackdrop("practice_backdrop");
    defer clay.close();

    widgets.openCard("practice_card", 620);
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

        clay.textStatic("PRACTICE MODE", theme.strongText(theme.font.heading, colors.accent_gold));
        clay.textStatic("Pick any hole in the selected pack to practice freely (unranked — never posts to leaderboards).", theme.mutedText());
    }

    {
        const pack_opt = view.activePack();
        const title_txt: ?[]const u8 = if (pack_opt) |p|
            ui.fmt("{s}  ({d} Holes, Par {d})", .{ p.nameSlice(), p.holeCount(), p.totalPar() })
        else
            null;
        const sub_txt: ?[]const u8 = if (view.packs.len > 1)
            ui.fmt("Pack {d}/{d}", .{ @min(view.selected_pack_index, view.packs.len - 1) + 1, view.packs.len })
        else
            null;
        const delta = widgets.cyclePicker(
            ui,
            "practice_pack_picker",
            title_txt,
            sub_txt,
            "Campaign unavailable. Check levels/campaign.json and its listed levels.",
            view.packs.len > 1,
        );
        if (delta != 0) ui.emit(.{ .step_pack = delta });
    }

    widgets.divider();

    if (view.activePack()) |pack| {
        const holes = pack.holeSlice();
        if (holes.len == 0) {
            clay.textStatic("This pack contains no playable holes.", theme.mutedText());
        } else {
            const cols: usize = if (holes.len > 1) 2 else 1;
            const rows_per_col: usize = (holes.len + cols - 1) / cols;

            clay.openAuto(.{
                .layout = .{
                    .layout_direction = .left_to_right,
                    .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                    .child_gap = space.sm,
                },
            });
            defer clay.close();

            for (0..cols) |col| {
                clay.openAuto(.{
                    .layout = .{
                        .layout_direction = .top_to_bottom,
                        .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                        .child_gap = space.xs,
                    },
                });
                defer clay.close();

                for (0..rows_per_col) |row| {
                    const idx = col * rows_per_col + row;
                    if (idx >= holes.len) break;
                    const hole = holes[idx];
                    const btn_label = ui.fmt("{d}. {s}  (Par {d})", .{ hole.hole_index, hole.nameSlice(), hole.par });
                    const btn_id = clay.ElementId.initIndex("practice_hole_btn", @intCast(idx));
                    const inter = ui.interact(btn_id, .{ .preferred = (idx == 0) });

                    clay.open(btn_id, .{
                        .layout = .{
                            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                            .padding = clay.Padding.axes(space.md, 8),
                            .child_alignment = .{ .x = .left, .y = .center },
                        },
                        .background_color = if (inter.hovered or inter.focused) colors.surface_hover else colors.surface,
                        .corner_radius = clay.CornerRadius.all(theme.radius.md),
                        .border = .{
                            .color = if (inter.focused) colors.focus_ring else colors.border_subtle,
                            .width = clay.BorderWidth.outside(if (inter.focused) 2 else 1),
                        },
                    });
                    defer clay.close();
                    clay.text(btn_label, theme.bodyText());

                    if (inter.activated) {
                        ui.emit(.{ .start_practice = hole.hole_index });
                    }
                }
            }
        }
    }

    widgets.divider();

    if (widgets.fullButton(ui, "practice_back", "Back to Main Menu", .secondary, .{ .preferred = view.activePack() == null })) {
        ui.emit(.return_to_title);
    }
}
