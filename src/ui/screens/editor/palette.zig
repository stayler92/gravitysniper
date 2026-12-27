//! Left panel: schema-driven entity palette and level entity outliner.
const std = @import("std");
const clay = @import("clay");
const theme = @import("../../theme.zig");
const widgets = @import("../../widgets.zig");
const shell = @import("../../shell.zig");
const contract = @import("../../editor_contract.zig");
const ew = @import("widgets.zig");

const UiShell = shell.UiShell;
const EditorView = contract.EditorView;
const colors = theme.colors;
const radius = theme.radius;

pub const LEFT_PANEL_WIDTH: f32 = 204.0;

pub fn build(ui: *UiShell, view: EditorView) void {
    clay.open(clay.ElementId.initStatic("ed_left_panel"), .{
        .layout = .{
            .layout_direction = .top_to_bottom,
            .sizing = .{ .width = clay.SizingAxis.fixed(LEFT_PANEL_WIDTH), .height = clay.SizingAxis.grow(.{}) },
            .padding = clay.Padding.all(8),
            .child_gap = 5,
        },
        .background_color = colors.bar_bg,
        .border = .{ .color = colors.border_subtle, .width = .{ .right = 1 } },
    });
    defer clay.close();

    clay.textStatic("PALETTE", theme.strongText(theme.font.small, colors.accent_cyan));

    const is_select = view.tool == .select;
    if (ew.paletteItem(ui, clay.ElementId.initStatic("ed_tool_select"), "Select / Handles", colors.accent_gold, is_select)) {
        ui.emitEditor(.set_select_tool);
    }

    for (view.schema.entity_kinds, 0..) |kdef, idx| {
        const active = switch (view.tool) {
            .place => |k| std.mem.eql(u8, k, kdef.kind),
            .select => false,
        };
        const swatch = clay.Color.rgba(kdef.color_hint.r, kdef.color_hint.g, kdef.color_hint.b, kdef.color_hint.a);
        if (ew.paletteItem(ui, clay.ElementId.initIndex("ed_pal", @intCast(idx)), kdef.label, swatch, active)) {
            ui.emitEditor(.{ .set_place_tool = kdef.kind });
        }
    }

    widgets.divider();

    clay.text(
        ui.fmt("ENTITIES ({d})", .{view.level.entities.items.len}),
        theme.strongText(theme.font.small, colors.accent_cyan),
    );

    const max_rows: usize = 12;
    const total = view.level.entities.items.len;
    const show_count = @min(total, max_rows);
    for (view.level.entities.items[0..show_count], 0..) |*ent, idx| {
        const selected = view.isSelected(ent.id);
        const is_primary = view.selected_id == ent.id;
        const label = if (view.schema.findKind(ent.kind)) |kd| kd.label else ent.kind;
        const row_id = clay.ElementId.initIndex("ed_out", @intCast(idx));
        const it = ui.interact(row_id, .{ .focusable = false });

        clay.open(row_id, .{
            .layout = .{
                .layout_direction = .left_to_right,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(22) },
                .padding = clay.Padding.axes(6, 2),
                .child_gap = 6,
                .child_alignment = .{ .x = .left, .y = .center },
            },
            .background_color = if (selected) colors.primary else if (it.hovered) colors.surface_hover else colors.surface,
            .corner_radius = clay.CornerRadius.all(radius.sm),
            .border = .{
                .color = if (selected) colors.border_accent else colors.border_subtle,
                .width = clay.BorderWidth.outside(if (is_primary and view.selected_ids.len > 1) 2 else 1),
            },
        });
        defer clay.close();

        clay.text(ui.fmt("#{d} {s}", .{ ent.id, label }), theme.coloredText(theme.font.small, if (selected) colors.text_primary else colors.text_muted));

        if (it.activated) {
            ui.emitEditor(.{ .select_entity = ent.id });
        }
    }
    if (total > max_rows) {
        clay.text(ui.fmt("+{d} more...", .{total - max_rows}), theme.mutedText());
    }
}
