//! Flat, path-ordered level list. Only visible rows enter Clay, and `open_level` carries the
//! row's index in the borrowed list, so nothing here outlives a library refresh.
const std = @import("std");
const clay = @import("clay");
const theme = @import("../../theme.zig");
const shell = @import("../../shell.zig");
const contract = @import("../../editor_contract.zig");
const commands = @import("commands.zig");
const ew = @import("widgets.zig");
const scroll = @import("scroll.zig");
const sidebar = @import("sidebar.zig");

const UiShell = shell.UiShell;
const EditorView = contract.EditorView;
const colors = theme.colors;

const ROW_HEIGHT: f32 = 38.0;
const ROW_GAP: u16 = 2;
const TEXT_WIDTH: f32 = 170.0;
const ERROR_WIDTH: f32 = 40.0;
const LEVEL_SUFFIX = ".level.json";

pub fn build(ui: *UiShell, view: EditorView) void {
    {
        sidebar.openHeader("EXPLORER");
        defer clay.close();
        if (ew.iconButton(ui, clay.ElementId.initStatic("ed_ex_new"), .{ .icon = .plus, .hint = "New Level (Ctrl+N)" })) {
            commands.Command.new_level.run(ui);
        }
        if (ew.iconButton(ui, clay.ElementId.initStatic("ed_ex_refresh"), .{ .icon = .refresh, .hint = "Refresh Library" })) {
            commands.Command.refresh_library.run(ui);
        }
    }

    const levels = view.browser_levels;
    const window = ui.chrome.explorer_list.open(
        ui,
        clay.ElementId.initStatic("ed_ex_list"),
        levels.len,
        sidebar.bodyHeight(ui),
        ROW_HEIGHT,
        ROW_GAP,
    );
    defer scroll.RowList.close(window);
    if (levels.len == 0) clay.textStatic("No .level.json files found.", theme.mutedText());
    for (levels[window.first..window.end], window.first..) |*level, idx| buildRow(ui, view, level, idx);
}

pub fn rowId(idx: usize) clay.ElementId {
    return clay.ElementId.initIndex("ed_ex_row", @intCast(idx));
}

fn buildRow(ui: *UiShell, view: EditorView, level: *const contract.BrowserLevelItem, idx: usize) void {
    const id = rowId(idx);
    const it = ui.interact(id, .{ .focusable = false });
    const open = if (view.active_file_path) |path| std.mem.eql(u8, path, level.path) else false;
    if (it.activated and level.valid) ui.emitEditor(.{ .open_level = idx });

    clay.open(id, .{
        .layout = .{
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(ROW_HEIGHT) },
            .padding = clay.Padding.axes(6, 2),
            .child_gap = 6,
            .child_alignment = .{ .x = .left, .y = .center },
        },
        .background_color = if (open) colors.primary else if (it.hovered and level.valid) colors.surface_hover else colors.transparent,
        .corner_radius = clay.CornerRadius.all(theme.radius.sm),
    });
    defer clay.close();

    ew.icon(ui, .file, 14, if (!level.valid) colors.accent_coral else if (open) colors.accent_cyan else colors.text_muted);
    {
        clay.openAuto(.{ .layout = .{ .layout_direction = .top_to_bottom, .child_gap = 2 } });
        defer clay.close();
        const width = if (level.valid) TEXT_WIDTH else TEXT_WIDTH - ERROR_WIDTH;
        const name_color = if (level.valid) colors.text_primary else colors.text_disabled;
        const path = if (std.mem.endsWith(u8, level.path, LEVEL_SUFFIX))
            level.path[0 .. level.path.len - LEVEL_SUFFIX.len]
        else
            level.path;
        ew.fitText(ui, level.name, width, theme.strongText(theme.font.small, name_color), .end);
        ew.fitText(ui, path, width, theme.mutedText(), .middle);
    }
    if (!level.valid) {
        ew.spacer();
        clay.textStatic("Error", theme.strongText(theme.font.small, colors.accent_coral));
    }
    if (it.hovered) ew.tooltip(ui, id, level.path, .right);
}
