//! Settings -> Controls tab (rebindable keyboard actions and Reset Defaults).
const clay = @import("clay");
const ui_input = @import("../../input.zig");
const theme = @import("../../theme.zig");
const widgets = @import("../../widgets.zig");
const root = @import("root.zig");

const GameAction = ui_input.GameAction;
const UiShell = root.UiShell;
const UiView = root.UiView;
const colors = theme.colors;
const radius = theme.radius;

pub fn build(ui: *UiShell, view: UiView) void {
    if (view.capturing_action) |act| {
        clay.text(
            ui.fmt("Press a new key for '{s}' (ESC to cancel)", .{act.label()}),
            theme.coloredText(theme.font.small, colors.accent_gold),
        );
    } else {
        clay.textStatic("Select an action and press Enter (or click) to rebind its key.", theme.mutedText());
    }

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
            if (keybindRow(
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
        root.openFooterBar();
        defer clay.close();

        if (root.footerButton(ui, "controls_reset", "Reset Defaults", .secondary, .{})) {
            ui.emit(.reset_bindings);
        }

        widgets.spacer();

        if (root.footerButton(ui, "settings_back", "Back", .primary, .{})) {
            ui.emit(.close_settings);
        }
    }
}

/// Interactive two-column row for the Controls tab. Returns `true` when clicked or
/// activated with Enter to start key capture.
fn keybindRow(
    ui: *UiShell,
    index: u32,
    action_label: []const u8,
    key_label: []const u8,
    is_capturing: bool,
) bool {
    const elem_id = clay.ElementId.initIndex("keybind_row", index);
    const it = ui.interact(elem_id, .{});

    const bg = if (is_capturing)
        colors.primary
    else if (it.focused)
        colors.surface_hover
    else
        colors.surface;

    const border_col = if (is_capturing)
        colors.accent_gold
    else if (it.focused)
        colors.focus_ring
    else
        colors.border_subtle;

    clay.open(elem_id, .{
        .layout = .{
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(36) },
            .padding = clay.Padding.axes(14, 6),
            .child_alignment = .{ .x = .left, .y = .center },
        },
        .background_color = bg,
        .corner_radius = clay.CornerRadius.all(radius.sm),
        .border = .{
            .color = border_col,
            .width = clay.BorderWidth.outside(if (it.focused or is_capturing) 2 else 1),
        },
    });
    defer clay.close();

    clay.text(action_label, theme.bodyText());
    widgets.spacer();

    if (is_capturing) {
        clay.textStatic("Press key...", theme.strongText(theme.font.body, colors.accent_gold));
    } else {
        clay.text(key_label, theme.strongText(theme.font.body, colors.accent_cyan));
    }

    return it.activated;
}
