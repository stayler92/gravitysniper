//! Activity Bar and the left sidebar it switches between Explorer and Build.
const clay = @import("clay");
const theme = @import("../../theme.zig");
const shell = @import("../../shell.zig");
const contract = @import("../../editor_contract.zig");
const chrome = @import("chrome.zig");
const ew = @import("widgets.zig");
const explorer = @import("explorer.zig");
const palette = @import("palette.zig");
const toolbar = @import("toolbar.zig");
const status_bar = @import("status_bar.zig");

const UiShell = shell.UiShell;
const EditorView = contract.EditorView;
const colors = theme.colors;

pub const ACTIVITY_BAR_WIDTH: f32 = 38.0;
pub const PANEL_WIDTH: f32 = 224.0;
pub const PANEL_PADDING: u16 = 8;
pub const HEADER_HEIGHT: f32 = 34.0;

pub fn buildActivityBar(ui: *UiShell) void {
    clay.open(clay.ElementId.initStatic("ed_activity_bar"), .{
        .layout = .{
            .layout_direction = .top_to_bottom,
            .sizing = .{ .width = clay.SizingAxis.fixed(ACTIVITY_BAR_WIDTH), .height = clay.SizingAxis.grow(.{}) },
            .padding = clay.Padding.axes(5, 6),
            .child_gap = 6,
        },
        .background_color = colors.bar_bg,
        .border = .{ .color = colors.border_subtle, .width = .{ .right = 1 } },
    });
    defer clay.close();

    activityIcon(ui, "ed_act_explorer", .explorer, .explorer, "Explorer (Ctrl+O)");
    activityIcon(ui, "ed_act_build", .build, .build, "Build");
}

fn activityIcon(ui: *UiShell, comptime id_label: []const u8, view: chrome.LeftView, icon: ew.UiIconId, hint: []const u8) void {
    const state = &ui.chrome;
    if (ew.iconButton(ui, clay.ElementId.initStatic(id_label), .{
        .icon = icon,
        .hint = hint,
        .hint_side = .right,
        .active = state.left_visible and state.left_view == view,
    })) state.activateLeft(view);
}

pub fn build(ui: *UiShell, view: EditorView) void {
    clay.open(clay.ElementId.initStatic("ed_left_panel"), .{
        .layout = .{
            .layout_direction = .top_to_bottom,
            .sizing = .{ .width = clay.SizingAxis.fixed(PANEL_WIDTH), .height = clay.SizingAxis.grow(.{}) },
            .padding = .{ .left = PANEL_PADDING, .right = PANEL_PADDING, .bottom = PANEL_PADDING },
        },
        .background_color = colors.bar_bg,
        .border = .{ .color = colors.border_subtle, .width = .{ .right = 1 } },
    });
    defer clay.close();

    switch (ui.chrome.left_view) {
        .explorer => explorer.build(ui, view),
        .build => palette.build(ui, view),
    }
}

/// Fixed heading row above a sidebar body. Pair with `defer clay.close();`.
pub fn openHeader(title: []const u8) void {
    clay.openAuto(.{ .layout = .{
        .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(HEADER_HEIGHT) },
        .child_gap = 2,
        .child_alignment = .{ .x = .left, .y = .center },
    } });
    clay.text(title, theme.strongText(theme.font.small, colors.text_muted));
    ew.spacer();
}

/// Height left for a sidebar body below its heading. Row lists need it before layout runs.
pub fn bodyHeight(ui: *const UiShell) f32 {
    const chrome_height = toolbar.height(ui.screen_dims.width) + status_bar.BOTTOM_BAR_HEIGHT + HEADER_HEIGHT + @as(f32, PANEL_PADDING);
    return @max(1.0, ui.screen_dims.height - chrome_height);
}
