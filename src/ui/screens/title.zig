//! Cosmic Golf title screen overlay: Pack selection, Course Mode, Practice, Leaderboard, Settings, and Quit.
const app_build_options = @import("app_build_options");
const clay = @import("clay");
const zrend = @import("zrend");
const theme = @import("../theme.zig");
const widgets = @import("../widgets.zig");
const shell = @import("../shell.zig");

const UiShell = shell.UiShell;
const UiView = shell.UiView;
const colors = theme.colors;
const space = theme.space;

pub fn build(ui: *UiShell, view: UiView) void {
    widgets.openModalBackdrop("title_backdrop");
    defer clay.close();

    widgets.openCard("title_card", 540);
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

        {
            clay.openAuto(.{
                .layout = .{
                    .layout_direction = .left_to_right,
                    .sizing = .{ .width = clay.SizingAxis.fit(.{}), .height = clay.SizingAxis.fit(.{}) },
                    .child_gap = space.sm,
                    .child_alignment = .{ .x = .center, .y = .center },
                },
            });
            defer clay.close();

            {
                clay.open(clay.ElementId.initStatic("title_emblem"), .{
                    .layout = .{ .sizing = clay.Sizing.fixed(28, 28) },
                    .custom = .{
                        .custom_data = ui.allocCustom(.{
                            .sprite = .{
                                .id = .title_emblem,
                                .anim_time = view.ui_time,
                                .tint = zrend.Color.rgb(0, 232, 255),
                            },
                        }),
                    },
                });
                defer clay.close();
            }

            clay.textStatic("GRAVITY SNIPER", theme.strongText(theme.font.title, colors.accent_cyan));
        }
        clay.textStatic("COSMIC GOLF  |  CHAPTER PACKS  |  NO HANDICAPS", theme.coloredText(theme.font.small, colors.accent_gold));
        clay.textStatic("Read the spacetime warp, dial in angle & power, and sink every hole under par.", theme.mutedText());
    }

    widgets.divider();

    // Active Chapter / Course Pack Selector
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
            "title_pack_picker",
            title_txt,
            sub_txt,
            "No level packs found in levels/ — create one in the Level Editor.",
            view.packs.len > 1,
        );
        if (delta != 0) ui.emit(.{ .step_pack = delta });
    }

    // Primary Course & Practice actions
    if (view.activePack()) |pack| {
        const play_label = ui.fmt("Play {d}-Hole Course (Ranked)", .{pack.holeCount()});
        if (widgets.fullButton(ui, "title_play_course", play_label, .primary, .{ .preferred = true })) {
            ui.emit(.start_course);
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

            if (widgets.fullButton(ui, "title_practice", "Practice Mode", .secondary, .{})) {
                ui.emit(.open_practice_select);
            }
            if (widgets.fullButton(ui, "title_leaderboard", "Leaderboards", .secondary, .{})) {
                ui.emit(.open_leaderboard);
            }
        }
    }

    widgets.divider();

    {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .left_to_right,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .child_gap = space.sm,
            },
        });
        defer clay.close();

        if (widgets.fullButton(ui, "title_settings", "Settings", .secondary, .{ .preferred = view.activePack() == null })) {
            ui.emit(.open_settings);
        }
        if (widgets.fullButton(ui, "title_quit", "Quit", .danger, .{})) {
            ui.emit(.quit_game);
        }
    }

    if (comptime app_build_options.enable_editor) {
        widgets.divider();
        if (widgets.fullButton(ui, "title_level_editor", "Level Editor", .secondary, .{})) {
            ui.emit(.open_editor);
        }
    }
}
