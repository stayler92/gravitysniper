//! Unified tabbed Settings modal (`Display` | `Audio` | `Controls`) styled as a clean
//! PC-game two-column horizontal settings panel (`Label | Control`) with shared chrome
//! helpers and a 10-second `Keep / Revert` display confirmation overlay.
const clay = @import("clay");
const contract = @import("../../contract.zig");
const theme = @import("../../theme.zig");
const widgets = @import("../../widgets.zig");
const shell = @import("../../shell.zig");
const display_tab = @import("display.zig");
const audio_tab = @import("audio.zig");
const controls_tab = @import("controls.zig");

pub const UiShell = shell.UiShell;
pub const UiView = contract.UiView;
const colors = theme.colors;
const space = theme.space;
const radius = theme.radius;

pub const CARD_WIDTH: f32 = 680.0;
// Leave the modal backdrop margin even on the minimum logical canvas.
const CARD_HEIGHT = @import("../../display.zig").MIN_LOGICAL_UI_HEIGHT - 2 * space.lg;
pub const CONTROL_COL_WIDTH: f32 = 380.0;

pub fn build(ui: *UiShell, view: UiView) void {
    widgets.openModalBackdrop("settings_backdrop");
    defer clay.close();

    if (view.display_confirm) |confirm| {
        buildDisplayConfirmCard(ui, confirm, view.fullscreen_native);
        return;
    }

    clay.open(clay.ElementId.initStatic("settings_card"), .{
        .layout = .{
            .layout_direction = .top_to_bottom,
            .sizing = clay.Sizing.fixed(CARD_WIDTH, CARD_HEIGHT),
            .padding = clay.Padding.axes(24, 16),
            .child_gap = 10,
        },
        .background_color = colors.card_bg,
        .corner_radius = clay.CornerRadius.all(radius.lg),
        .border = .{ .color = colors.border_accent, .width = clay.BorderWidth.outside(2) },
    });
    defer clay.close();

    // Header row: SETTINGS title on the left, inline tab buttons on the right.
    {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .left_to_right,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .child_gap = space.sm,
                .child_alignment = .{ .x = .left, .y = .center },
            },
        });
        defer clay.close();

        clay.textStatic("SETTINGS", theme.strongText(theme.font.heading, colors.accent_cyan));
        widgets.spacer();

        if (tabButton(ui, "settings_tab_display", "Display", view.settings_tab == .display)) {
            ui.emit(.{ .select_settings_tab = .display });
        }
        if (tabButton(ui, "settings_tab_audio", "Audio", view.settings_tab == .audio)) {
            ui.emit(.{ .select_settings_tab = .audio });
        }
        if (tabButton(ui, "settings_tab_controls", "Controls", view.settings_tab == .controls)) {
            ui.emit(.{ .select_settings_tab = .controls });
        }
    }

    widgets.divider();

    {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .top_to_bottom,
                .sizing = clay.Sizing.grow_both,
                .child_gap = space.sm,
            },
        });
        defer clay.close();

        switch (view.settings_tab) {
            .display => display_tab.build(ui, view),
            .audio => audio_tab.build(ui, view),
            .controls => controls_tab.build(ui, view),
        }
    }

    widgets.divider();
    buildFooter(ui, view);
}

fn buildFooter(ui: *UiShell, view: UiView) void {
    const pending = view.settings_tab == .display and display_tab.hasPendingChanges(view);
    clay.openAuto(.{
        .layout = .{
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(38) },
            .child_gap = space.sm,
            .child_alignment = .{ .y = .center },
        },
    });
    defer clay.close();

    if (view.settings_tab == .controls and widgets.sizedButton(ui, "controls_reset", "Reset Defaults", 140, 38, .secondary, .{})) {
        ui.emit(.reset_bindings);
    }

    widgets.spacer();
    if (view.settings_tab == .display and widgets.styledButton(ui, "settings_apply_display", "Apply Changes", .{
        .width = 176,
        .height = 38,
        .variant = .primary,
        .focus = .{ .focusable = pending, .preferred = pending },
        .enabled = pending,
    })) {
        ui.emit(.apply_display_mode);
    }
    if (widgets.sizedButton(ui, "settings_back", "Back", 140, 38, if (pending) .secondary else .primary, .{
        .preferred = !pending and view.settings_tab != .controls,
    })) {
        ui.emit(.close_settings);
    }
}

fn buildDisplayConfirmCard(ui: *UiShell, confirm: contract.DisplayConfirmView, fullscreen_native: bool) void {
    widgets.openCard("confirm_display_card", 460);
    defer clay.close();

    const secs_left: u32 = @intFromFloat(@ceil(@max(0.0, confirm.remaining_sec)));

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

        clay.textStatic("KEEP DISPLAY SETTINGS?", theme.strongText(theme.font.heading, colors.accent_gold));
        const previous = if (confirm.previous_mode.usesNativeResolution(fullscreen_native))
            confirm.previous_mode.label()
        else
            ui.fmt("{s} ({d}x{d})", .{
                confirm.previous_mode.label(),
                confirm.previous_resolution.width,
                confirm.previous_resolution.height,
            });
        clay.text(ui.fmt("Reverting to {s} in {d}s...", .{ previous, secs_left }), theme.bodyText());
        clay.textStatic("Press ESC or click Revert if the display looks wrong.", theme.mutedText());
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

        if (widgets.fullButton(ui, "confirm_display_keep", "Keep Changes", .primary, .{ .preferred = true })) {
            ui.emit(.confirm_display_mode);
        }
        if (widgets.fullButton(ui, "confirm_display_revert", "Revert Now", .danger, .{})) {
            ui.emit(.revert_display_mode);
        }
    }
}

/// Center the short Display and Audio lists above their status strip.
pub fn openSettingList() void {
    clay.openAuto(.{
        .layout = .{
            .layout_direction = .top_to_bottom,
            .sizing = clay.Sizing.grow_both,
            .child_alignment = .{ .y = .center },
            .child_gap = space.lg,
        },
    });
}

/// Opens a two-column horizontal setting row: left label + fixed-width right control column.
/// Pair with `closeSettingRow()`.
pub fn openSettingRow(label: []const u8) void {
    clay.openAuto(.{
        .layout = .{
            .layout_direction = .left_to_right,
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(44) },
            .child_gap = space.md,
            .child_alignment = .{ .x = .left, .y = .center },
        },
    });
    clay.text(label, theme.labelText());
    widgets.spacer();

    clay.openAuto(.{
        .layout = .{
            .layout_direction = .left_to_right,
            .sizing = .{ .width = clay.SizingAxis.fixed(CONTROL_COL_WIDTH), .height = clay.SizingAxis.fit(.{}) },
            .child_alignment = .{ .x = .left, .y = .center },
        },
    });
}

pub fn closeSettingRow() void {
    clay.close();
    clay.close();
}

/// Opens a subtle bordered info strip above the footer divider. Pair with `defer clay.close();`.
pub fn openInfoStrip() void {
    clay.openAuto(.{
        .layout = .{
            .layout_direction = .top_to_bottom,
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
            .padding = clay.Padding.axes(12, 8),
            .child_gap = 2,
        },
        .background_color = colors.bar_bg,
        .corner_radius = clay.CornerRadius.all(radius.sm),
        .border = .{ .color = colors.border_subtle, .width = clay.BorderWidth.outside(1) },
    });
}

fn tabButton(ui: *UiShell, comptime id_label: []const u8, label: []const u8, active: bool) bool {
    return widgets.styledButton(ui, id_label, label, .{
        .width = 102,
        .height = 34,
        .variant = .secondary,
        .active = active,
        .muted_when_inactive = true,
        .corner_radius = radius.sm,
    });
}
