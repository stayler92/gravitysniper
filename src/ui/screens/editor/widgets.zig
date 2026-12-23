//! Compact Clay widgets shared across the Level Editor workspace panels.
const clay = @import("clay");
const theme = @import("../../theme.zig");
const widgets = @import("../../widgets.zig");
const shell = @import("../../shell.zig");

const UiShell = shell.UiShell;
const colors = theme.colors;
const radius = theme.radius;

pub fn toolBtn(
    ui: *UiShell,
    comptime id_label: []const u8,
    label: []const u8,
    active: bool,
    variant: widgets.ButtonVariant,
) bool {
    const id = clay.ElementId.initStatic(id_label);
    const it = ui.interact(id, .{ .focusable = false });

    const bg = switch (variant) {
        .primary => if (it.hovered) colors.primary_hover else colors.primary,
        .danger => if (it.hovered) colors.danger_hover else colors.danger,
        .secondary => if (active) colors.primary else if (it.hovered) colors.surface_hover else colors.surface,
        .ghost => if (active) colors.surface_hover else if (it.hovered) colors.surface else colors.transparent,
    };
    const border_col = if (active or it.hovered) colors.border_accent else colors.border_subtle;

    clay.open(id, .{
        .layout = .{
            .sizing = .{ .width = clay.SizingAxis.fit(.{}), .height = clay.SizingAxis.fixed(28) },
            .padding = clay.Padding.axes(8, 3),
            .child_alignment = .{ .x = .center, .y = .center },
        },
        .background_color = bg,
        .corner_radius = clay.CornerRadius.all(radius.sm),
        .border = .{ .color = border_col, .width = clay.BorderWidth.outside(1) },
    });
    defer clay.close();

    clay.text(label, theme.strongText(theme.font.small, if (active or variant == .primary or variant == .danger) colors.text_primary else colors.text_muted));
    return it.activated;
}

pub fn paletteItem(ui: *UiShell, id: clay.ElementId, label: []const u8, swatch: clay.Color, active: bool) bool {
    const it = ui.interact(id, .{ .focusable = false });

    clay.open(id, .{
        .layout = .{
            .layout_direction = .left_to_right,
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(26) },
            .padding = clay.Padding.axes(8, 3),
            .child_gap = 8,
            .child_alignment = .{ .x = .left, .y = .center },
        },
        .background_color = if (active) colors.primary else if (it.hovered) colors.surface_hover else colors.surface,
        .corner_radius = clay.CornerRadius.all(radius.sm),
        .border = .{
            .color = if (active) colors.border_accent else colors.border_subtle,
            .width = clay.BorderWidth.outside(if (active) 2 else 1),
        },
    });
    defer clay.close();

    {
        clay.openAuto(.{
            .layout = .{ .sizing = clay.Sizing.fixed(9, 9) },
            .background_color = swatch,
            .corner_radius = clay.CornerRadius.all(radius.sm),
        });
        defer clay.close();
    }

    clay.text(label, theme.strongText(theme.font.small, if (active) colors.text_primary else colors.text_muted));
    return it.activated;
}

pub fn stepperRow(ui: *UiShell, comptime id_base: []const u8, label: []const u8, val_text: []const u8) ?i64 {
    return stepperRowIds(
        ui,
        clay.ElementId.initStatic(id_base ++ "_dec"),
        clay.ElementId.initStatic(id_base ++ "_inc"),
        label,
        val_text,
    );
}

pub fn stepperRowIndexed(ui: *UiShell, comptime id_base: []const u8, index: u32, label: []const u8, val_text: []const u8) ?i64 {
    return stepperRowIds(
        ui,
        clay.ElementId.initIndex(id_base ++ "_dec", index),
        clay.ElementId.initIndex(id_base ++ "_inc", index),
        label,
        val_text,
    );
}

fn stepperRowIds(
    ui: *UiShell,
    dec_id: clay.ElementId,
    inc_id: clay.ElementId,
    label: []const u8,
    val_text: []const u8,
) ?i64 {
    clay.openAuto(.{
        .layout = .{
            .layout_direction = .left_to_right,
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(26) },
            .child_gap = 6,
            .child_alignment = .{ .x = .left, .y = .center },
        },
    });
    defer clay.close();

    clay.text(label, theme.mutedText());
    spacer();

    var delta: ?i64 = null;

    const dec_it = ui.interact(dec_id, .{ .focusable = false });
    {
        clay.open(dec_id, .{
            .layout = .{ .sizing = clay.Sizing.fixed(24, 22), .child_alignment = .{ .x = .center, .y = .center } },
            .background_color = if (dec_it.hovered) colors.surface_hover else colors.surface,
            .border = .{ .color = colors.border_subtle, .width = clay.BorderWidth.outside(1) },
        });
        defer clay.close();
        clay.textStatic("-", theme.strongText(theme.font.small, colors.text_primary));
    }
    if (dec_it.activated) delta = -1;

    clay.text(val_text, theme.strongText(theme.font.small, colors.accent_cyan));

    const inc_it = ui.interact(inc_id, .{ .focusable = false });
    {
        clay.open(inc_id, .{
            .layout = .{ .sizing = clay.Sizing.fixed(24, 22), .child_alignment = .{ .x = .center, .y = .center } },
            .background_color = if (inc_it.hovered) colors.surface_hover else colors.surface,
            .border = .{ .color = colors.border_subtle, .width = clay.BorderWidth.outside(1) },
        });
        defer clay.close();
        clay.textStatic("+", theme.strongText(theme.font.small, colors.text_primary));
    }
    if (inc_it.activated) delta = 1;

    return delta;
}

pub fn barSep() void {
    clay.openAuto(.{
        .layout = .{ .sizing = clay.Sizing.fixed(1, 22) },
        .background_color = colors.border_subtle,
    });
    defer clay.close();
}

pub fn spacer() void {
    clay.openAuto(.{
        .layout = .{ .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(1) } },
    });
    defer clay.close();
}
