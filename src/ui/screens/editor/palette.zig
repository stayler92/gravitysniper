//! Build sidebar: schema-driven entity palette above the scrollable list of every entity.
const std = @import("std");
const clay = @import("clay");
const theme = @import("../../theme.zig");
const shell = @import("../../shell.zig");
const contract = @import("../../editor_contract.zig");
const chrome = @import("chrome.zig");
const ew = @import("widgets.zig");
const scroll = @import("scroll.zig");
const sidebar = @import("sidebar.zig");

const UiShell = shell.UiShell;
const EditorView = contract.EditorView;
const colors = theme.colors;
const radius = theme.radius;

const GAP: u16 = 4;
const ITEM_HEIGHT = ew.SECTION_HEADER_HEIGHT;
const ROW_HEIGHT: f32 = 22.0;
const ROW_GAP: u16 = 3;
/// If not even a single row fits, make the whole Build column scrollable.
const OVERFLOW_ROWS: f32 = 4.0;

pub fn build(ui: *UiShell, view: EditorView) void {
    {
        sidebar.openHeader("BUILD");
        clay.close();
    }

    const list_id = clay.ElementId.initStatic("ed_out_list");
    const area = &ui.chrome.build_area;
    area.open(ui, chrome.BUILD_SCROLL_ID, list_id, GAP);
    defer area.close(chrome.BUILD_SCROLL_ID);

    // Everything above the list has a fixed height, so the list can take exactly the rest.
    var above: usize = 2;
    if (ew.sectionHeader(ui, .palette, "PALETTE", colors.accent_cyan)) {
        buildPalette(ui, view);
        above += 1 + view.schema.entity_kinds.len;
    }

    const entities = view.level.entities.items;
    if (!ew.sectionHeader(ui, .entities, ui.fmt("ENTITIES ({d})", .{entities.len}), colors.accent_cyan)) return;
    const used = @as(f32, @floatFromInt(above)) * (ITEM_HEIGHT + @as(f32, GAP));
    const remaining = sidebar.bodyHeight(ui) - used;
    const height = if (remaining >= ROW_HEIGHT) remaining else OVERFLOW_ROWS * (ROW_HEIGHT + @as(f32, ROW_GAP));

    const window = ui.chrome.entity_list.open(ui, list_id, entities.len, height, ROW_HEIGHT, ROW_GAP);
    defer scroll.RowList.close(window);
    for (entities[window.first..window.end]) |*ent| buildEntityRow(ui, view, ent.id, ent.kind);
}

fn buildPalette(ui: *UiShell, view: EditorView) void {
    if (ew.paletteItem(ui, clay.ElementId.initStatic("ed_tool_select"), "Select / Handles", colors.accent_gold, view.tool == .select)) {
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
}

/// Rows are keyed by entity ID, so scrolling or deleting never changes which row is which.
pub fn rowId(entity_id: u32) clay.ElementId {
    return clay.ElementId.initIndex("ed_out", entity_id);
}

fn buildEntityRow(ui: *UiShell, view: EditorView, entity_id: u32, kind: []const u8) void {
    const selected = view.isSelected(entity_id);
    const is_primary = view.selected_id == entity_id;
    const label = if (view.schema.findKind(kind)) |kd| kd.label else kind;
    const id = rowId(entity_id);
    const it = ui.interact(id, .{ .focusable = false });
    if (it.activated) ui.emitEditor(.{ .select_entity = entity_id });

    clay.open(id, .{
        .layout = .{
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(ROW_HEIGHT) },
            .padding = clay.Padding.axes(6, 2),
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
    clay.text(ui.fmt("#{d} {s}", .{ entity_id, label }), theme.coloredText(theme.font.small, if (selected) colors.text_primary else colors.text_muted));
}
