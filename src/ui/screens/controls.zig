//! Interactive keybinding editor screen accessible from both Title and Pause.
const clay = @import("clay");
const ui_input = @import("../input.zig");
const theme = @import("../theme.zig");
const widgets = @import("../widgets.zig");
const shell = @import("../shell.zig");

const GameAction = ui_input.GameAction;
const UiShell = shell.UiShell;
const UiView = shell.UiView;
const colors = theme.colors;
const space = theme.space;

pub fn build(ui: *UiShell, view: UiView) void {
    widgets.openModalBackdrop("controls_backdrop");
    defer clay.close();

    widgets.openCard("controls_card", 480);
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

        clay.textStatic("CONTROLS", theme.strongText(theme.font.heading, colors.accent_cyan));
        if (view.capturing_action) |act| {
            clay.text(
                ui.fmt("Press a new key for '{s}' (ESC to cancel)", .{act.label()}),
                theme.coloredText(theme.font.small, colors.accent_gold),
            );
        } else {
            clay.textStatic("Select an action and press Enter (or click) to rebind its key.", theme.mutedText());
        }
    }

    widgets.divider();

    // Action list
    {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .top_to_bottom,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .child_gap = 6,
            },
        });
        defer clay.close();

        for (GameAction.all, 0..) |action, idx| {
            const is_capturing = (view.capturing_action != null and view.capturing_action.? == action);
            if (widgets.keybindRow(
                ui,
                @intCast(idx),
                action.label(),
                view.bindings.keyName(action),
                is_capturing,
            )) {
                ui.emit(.{ .begin_rebind = action });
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

        if (widgets.fullButton(ui, "controls_reset", "Reset Defaults", .secondary, .{})) {
            ui.emit(.reset_bindings);
        }
        if (widgets.fullButton(ui, "controls_back", "Back", .primary, .{})) {
            ui.emit(.close_controls);
        }
    }
}
