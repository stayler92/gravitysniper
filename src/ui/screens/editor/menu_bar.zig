//! File, Edit and View headings with their floating command panel.
const clay = @import("clay");
const theme = @import("../../theme.zig");
const widgets = @import("../../widgets.zig");
const shell = @import("../../shell.zig");
const contract = @import("../../editor_contract.zig");
const chrome = @import("chrome.zig");
const commands = @import("commands.zig");

const UiShell = shell.UiShell;
const EditorView = contract.EditorView;
const Command = commands.Command;
const Menu = commands.Menu;
const colors = theme.colors;
const radius = theme.radius;

const HEADING_WIDTH: f32 = 46.0;
const HEADING_GAP: u16 = 2;
const PANEL_WIDTH: f32 = 264.0;
/// Above floating tool windows, so a menu is never half hidden by one.
const PANEL_Z: i16 = 45;

const HEADINGS = [_]Menu{ .file, .edit, .view };
pub const WIDTH: f32 = HEADING_WIDTH * HEADINGS.len + @as(f32, HEADING_GAP) * (HEADINGS.len - 1);

pub fn build(ui: *UiShell, view: EditorView) void {
    const state = &ui.chrome;
    clay.open(clay.ElementId.initStatic(chrome.MENU_BAR_ID), .{ .layout = .{
        .sizing = clay.Sizing.fixed(WIDTH, 28),
        .child_gap = HEADING_GAP,
    } });
    defer clay.close();

    for (HEADINGS) |menu| {
        const id = clay.ElementId.initIndex("ed_menu_heading", @backingInt(menu));
        const it = ui.interact(id, .{ .focusable = false });
        if (it.activated) {
            state.open_menu = if (state.open_menu == menu) null else menu;
        } else if (it.hovered and state.open_menu != null) {
            state.open_menu = menu;
        }
    }
    for (HEADINGS) |menu| {
        const id = clay.ElementId.initIndex("ed_menu_heading", @backingInt(menu));
        const open = state.open_menu == menu;
        const hovered = !ui.isPointerOccluded() and clay.pointerOver(id);
        clay.open(id, .{
            .layout = .{
                .sizing = clay.Sizing.fixed(HEADING_WIDTH, 28),
                .child_alignment = .{ .x = .center, .y = .center },
            },
            .background_color = if (open) colors.surface_hover else if (hovered) colors.surface else colors.transparent,
            .corner_radius = clay.CornerRadius.all(radius.sm),
        });
        defer clay.close();
        clay.text(menu.title(), theme.strongText(theme.font.small, if (open or hovered) colors.text_primary else colors.text_muted));
        if (open) buildPanel(ui, view, menu);
    }
}

fn buildPanel(ui: *UiShell, view: EditorView, menu: Menu) void {
    clay.open(clay.ElementId.initStatic(chrome.MENU_PANEL_ID), .{
        .layout = .{
            .layout_direction = .top_to_bottom,
            .sizing = .{ .width = clay.SizingAxis.fixed(PANEL_WIDTH), .height = clay.SizingAxis.fit(.{}) },
            .padding = clay.Padding.all(5),
            .child_gap = 2,
        },
        .background_color = colors.card_bg,
        .corner_radius = clay.CornerRadius.all(radius.sm),
        .border = .{ .color = colors.border_accent, .width = clay.BorderWidth.outside(1) },
        .floating = .{
            .attach_to = .parent,
            .attach_points = .{ .element = .left_top, .parent = .left_bottom },
            .offset = .{ .x = 0, .y = 4 },
            .z_index = PANEL_Z,
        },
    });
    defer clay.close();

    const edit: commands.EditAvailability = if (menu == .edit) commands.EditAvailability.resolve(view, ui.allocator) else .{};
    for (menu.rows()) |row| {
        const command = row orelse {
            widgets.divider();
            continue;
        };
        if (buildRow(ui, command, command.isAvailable(view, edit))) {
            ui.chrome.open_menu = null;
            command.run(ui);
        }
    }
}

pub fn rowId(command: Command) clay.ElementId {
    return clay.ElementId.initIndex("ed_menu_row", @backingInt(command));
}

fn buildRow(ui: *UiShell, command: Command, available: bool) bool {
    const id = rowId(command);
    const it = ui.interact(id, .{ .focusable = false });
    clay.open(id, .{
        .layout = .{
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(26) },
            .padding = clay.Padding.axes(8, 3),
            .child_alignment = .{ .x = .left, .y = .center },
        },
        .background_color = if (available and it.hovered) colors.primary else colors.transparent,
        .corner_radius = clay.CornerRadius.all(radius.sm),
    });
    defer clay.close();
    clay.text(command.label(), theme.coloredText(theme.font.small, if (available) colors.text_primary else colors.text_disabled));
    widgets.spacer();
    clay.text(command.hint(), theme.coloredText(theme.font.small, if (available) colors.text_muted else colors.text_disabled));
    return available and it.activated;
}
