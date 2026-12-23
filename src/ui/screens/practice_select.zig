//! Unranked Practice Mode 10-hole level selector overlay.
const clay = @import("clay");
const gravity_sniper = @import("gravity_sniper");
const theme = @import("../theme.zig");
const widgets = @import("../widgets.zig");
const shell = @import("../shell.zig");

const course = gravity_sniper.course;
const UiShell = shell.UiShell;
const UiView = shell.UiView;
const colors = theme.colors;
const space = theme.space;

pub fn build(ui: *UiShell, view: UiView) void {
    _ = view;

    widgets.openModalBackdrop("practice_backdrop");
    defer clay.close();

    widgets.openCard("practice_card", 600);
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
        clay.textStatic("Pick any of the 10 shipped holes to practice freely (unranked — never posts to leaderboards).", theme.mutedText());
    }

    widgets.divider();

    // 2 columns x 5 rows for Holes 1..10
    {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .left_to_right,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .child_gap = space.sm,
            },
        });
        defer clay.close();

        for (0..2) |col| {
            clay.openAuto(.{
                .layout = .{
                    .layout_direction = .top_to_bottom,
                    .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                    .child_gap = space.xs,
                },
            });
            defer clay.close();

            for (0..5) |row| {
                const idx = col * 5 + row;
                const hole = course.COURSE_HOLES[idx];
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

    widgets.divider();

    if (widgets.fullButton(ui, "practice_back", "Back to Main Menu", .secondary, .{})) {
        ui.emit(.return_to_title);
    }
}
