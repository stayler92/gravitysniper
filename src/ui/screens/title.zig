//! Title screen overlay: difficulty picker, Start, Controls, and Quit.
const clay = @import("clay");
const zrend = @import("zrend");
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
                                .tint = zrend.Color.rgb(92, 222, 255),
                            },
                        }),
                    },
                });
                defer clay.close();
            }

            clay.textStatic("GRAVITY SNIPER", theme.strongText(theme.font.title, colors.accent_cyan));
        }
        clay.textStatic("Bend every shot through live gravity wells and burrow through armored targets.", theme.mutedText());
    }

    widgets.divider();

    // Difficulty Selector (Left/Right while focused changes the difficulty)
    clay.textStatic("DIFFICULTY & TRAJECTORY ASSIST", theme.mutedText());
    {
        const picker = widgets.openPicker(ui, "diff_picker");
        defer widgets.closePicker(picker);

        if (picker.delta != 0) {
            const next = widgets.stepEnum(types.Difficulty, snap.difficulty, picker.delta);
            if (next != snap.difficulty) ui.emit(.{ .select_difficulty = next });
        }

        if (widgets.segmentedOption(ui, "diff_cadet", "Cadet", snap.difficulty == .cadet)) {
            ui.emit(.{ .select_difficulty = .cadet });
        }
        if (widgets.segmentedOption(ui, "diff_sniper", "Sniper", snap.difficulty == .sniper)) {
            ui.emit(.{ .select_difficulty = .sniper });
        }
        if (widgets.segmentedOption(ui, "diff_master", "Master", snap.difficulty == .master)) {
            ui.emit(.{ .select_difficulty = .master });
        }
        if (widgets.segmentedOption(ui, "diff_blind", "Blind", snap.difficulty == .blind)) {
            ui.emit(.{ .select_difficulty = .blind });
        }
    }
    clay.text(snap.difficulty.description(), theme.coloredText(theme.font.small, colors.accent_gold));

    widgets.divider();

    // Primary Actions
    if (widgets.fullButton(ui, "title_start", "Start Game", .primary, .{ .preferred = true })) {
        ui.emit(.start_match);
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

        if (widgets.fullButton(ui, "title_controls", "Controls", .secondary, .{})) {
            ui.emit(.open_controls);
        }
        if (widgets.fullButton(ui, "title_quit", "Quit", .danger, .{})) {
            ui.emit(.quit_game);
        }
    }
}
