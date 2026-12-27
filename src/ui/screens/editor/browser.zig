//! Only visible files enter Clay. Events retain the original discovery indices.
const std = @import("std");
const clay = @import("clay");
const theme = @import("../../theme.zig");
const fonts = @import("../../fonts.zig");
const widgets = @import("../../widgets.zig");
const shell = @import("../../shell.zig");
const contract = @import("../../editor_contract.zig");
const ew = @import("widgets.zig");

const UiShell = shell.UiShell;
const EditorView = contract.EditorView;
const colors = theme.colors;
const space = theme.space;
const radius = theme.radius;

const row_height = 46;
const row_pitch = row_height + space.xs;
const header_height = 38;
const column_header = 32;
const pager_height = 30;

pub const State = struct {
    initialized: bool = false,
    files: usize = 0,
};

pub fn build(ui: *UiShell, view: EditorView) void {
    widgets.openModalBackdrop("ed_browser_backdrop");
    defer clay.close();

    widgets.openCard("ed_browser_card", 860);
    defer clay.close();

    // Account for both backdrop and card padding, header, divider, and list chrome.
    const chrome = 4 * space.lg + header_height + 2 * space.md + 1 +
        column_header + pager_height + 2 * space.sm;
    const height: usize = @intFromFloat(ui.screen_dims.height);
    const rows = std.math.clamp((height -| chrome) / row_pitch, 1, 8);
    const files = view.browser_levels;
    const state = &ui.browser;
    if (!state.initialized) {
        state.initialized = true;
        if (view.active_file_path) |path| {
            for (files, 0..) |file, i| {
                if (std.mem.eql(u8, file.path, path)) {
                    state.files = i / rows * rows;
                    break;
                }
            }
        }
    }

    {
        openRow(header_height);
        defer clay.close();
        {
            clay.openAuto(.{ .layout = .{ .layout_direction = .top_to_bottom, .child_gap = 2 } });
            defer clay.close();
            clay.textStatic("LEVEL BROWSER", theme.strongText(theme.font.heading, colors.accent_cyan));
            if (view.active_file_path) |path| {
                line(ui, ui.fmt("Open: {s}", .{path}), 550, theme.coloredText(theme.font.small, colors.accent_gold));
            } else {
                clay.textStatic("Open: Unsaved level", theme.mutedText());
            }
        }
        widgets.spacer();
        if (ew.toolBtn(ui, "ed_br_refresh", "REFRESH", false, .secondary)) ui.emitEditor(.refresh_library);
        if (ew.toolBtn(ui, "ed_br_close", "CLOSE (ESC)", false, .secondary)) ui.emitEditor(.close_browser);
    }
    widgets.divider();

    const list = List.open(ui, &state.files, files.len, rows);
    defer list.close(ui);
    {
        openRow(column_header);
        defer clay.close();
        clay.textStatic("Files in levels/", theme.labelText());
        widgets.spacer();
        if (ew.toolBtn(ui, "ed_br_new", "+ NEW LEVEL", true, .primary)) ui.emitEditor(.create_level);
    }
    list.openRows();
    defer clay.close();
    if (files.len == 0) clay.textStatic("No .level.json files found.", theme.mutedText());
    for (list.first..list.end) |idx| {
        const file = files[idx];
        const is_open = if (view.active_file_path) |path| std.mem.eql(u8, path, file.path) else false;
        if (openItem(ui, clay.ElementId.initIndex("ed_br_open", @intCast(idx)), is_open)) {
            ui.emitEditor(.{ .open_level = idx });
        }
        defer clay.close();
        itemText(ui, file.name, file.path, 710);
        widgets.spacer();
        if (file.valid) {
            clay.text(ui.fmt("Par {d}", .{file.par}), theme.coloredText(theme.font.small, colors.accent_green));
        } else {
            clay.textStatic("Error", theme.strongText(theme.font.small, colors.accent_coral));
        }
    }
}

const List = struct {
    offset: *usize,
    first: usize,
    end: usize,
    count: usize,
    rows: usize,

    fn open(ui: *UiShell, offset: *usize, count: usize, rows: usize) List {
        const id = clay.ElementId.initStatic("ed_br_files");
        if (count <= rows) offset.* = 0;
        if (offset.* >= count) offset.* = (count -| 1) / rows * rows;
        if (clay.pointerOver(id) and !ui.isPointerOccluded()) {
            if (ui.wheel_y > 0) offset.* -|= 1;
            if (ui.wheel_y < 0 and offset.* + rows < count) offset.* += 1;
        }
        clay.open(id, .{ .layout = .{
            .layout_direction = .top_to_bottom,
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
            .child_gap = space.sm,
        } });
        return .{ .offset = offset, .first = offset.*, .end = @min(offset.* + rows, count), .count = count, .rows = rows };
    }

    fn openRows(self: List) void {
        clay.openAuto(.{ .layout = .{
            .layout_direction = .top_to_bottom,
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(@floatFromInt(self.rows * row_pitch - space.xs)) },
            .child_gap = space.xs,
        } });
    }

    fn close(self: List, ui: *UiShell) void {
        defer clay.close();
        openRow(pager_height);
        defer clay.close();
        if (self.count == 0) return;
        clay.text(ui.fmt("{d}–{d} of {d}", .{ self.first + 1, self.end, self.count }), theme.mutedText());
        widgets.spacer();
        if (self.count <= self.rows) return;
        if (pageButton(ui, "ed_br_files_prev", "Prev", self.first > 0)) self.offset.* -|= self.rows;
        if (pageButton(ui, "ed_br_files_next", "Next", self.end < self.count)) self.offset.* = self.end;
    }
};

fn pageButton(ui: *UiShell, comptime id: []const u8, label: []const u8, enabled: bool) bool {
    return widgets.styledButton(ui, id, label, .{
        .width = 62,
        .height = pager_height,
        .enabled = enabled,
        .focus = .{ .focusable = false },
        .corner_radius = radius.sm,
    });
}

fn openRow(height: f32) void {
    clay.openAuto(.{ .layout = .{
        .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(height) },
        .child_gap = space.sm,
        .child_alignment = .{ .y = .center },
    } });
}

fn openItem(ui: *UiShell, id: clay.ElementId, active: bool) bool {
    const it = ui.interact(id, .{ .focusable = false });
    clay.open(id, .{
        .layout = .{
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(row_height) },
            .padding = clay.Padding.axes(10, 4),
            .child_alignment = .{ .y = .center },
        },
        .background_color = if (active) colors.primary else if (it.hovered) colors.surface_hover else colors.surface,
        .corner_radius = clay.CornerRadius.all(radius.sm),
        .border = .{
            .color = if (active) colors.border_accent else colors.border_subtle,
            .width = clay.BorderWidth.outside(1),
        },
    });
    return it.activated;
}

fn itemText(ui: *UiShell, title: []const u8, detail: []const u8, width: f32) void {
    clay.openAuto(.{ .layout = .{ .layout_direction = .top_to_bottom, .child_gap = 2 } });
    defer clay.close();
    line(ui, title, width, theme.labelText());
    line(ui, detail, width, theme.mutedText());
}

// Keep long user-authored names on one line without splitting UTF-8 characters.
fn line(ui: *UiShell, text: []const u8, width: f32, style: clay.TextElementConfig) void {
    var config = style;
    config.wrap_mode = .none;
    const first_line = std.mem.sliceTo(text, '\n');
    // Dispatch can refresh the library before the renderer consumes the text.
    if (first_line.len == text.len and fonts.clayMeasureText(text, &config).width <= width) {
        return clay.text(ui.fmt("{s}", .{text}), config);
    }
    const available = width - fonts.clayMeasureText("…", &config).width;
    var end: usize = 0;
    var used: f32 = 0;
    while (end < first_line.len) {
        const size = std.unicode.utf8ByteSequenceLength(text[end]) catch 1;
        const next = @min(end + size, first_line.len);
        used += fonts.clayMeasureText(text[end..next], &config).width;
        if (used > available) break;
        end = next;
    }
    clay.text(ui.fmt("{s}…", .{text[0..end]}), config);
}

test "browser scrolling keeps discovery indices on short, scaled screens" {
    if (comptime !contract.ENABLED) return;
    const testing = std.testing;
    const game = @import("gravity_sniper");
    const zlevel = @import("zlevel_editor");
    const surface: shell.LayoutSurface = .{ .width = 1920, .height = 1080, .scale = 2 };
    const Input = struct {
        fn over(id: clay.ElementId, wheel: f32) !shell.UiInput {
            const data = clay.getElementData(id);
            try testing.expect(data.found);
            const b = data.bounding_box;
            try testing.expect(b.y > 0 and b.y + b.height < surface.height / surface.scale);
            return .{
                .mouse_pos = .{ .x = (b.x + b.width / 2) * surface.scale, .y = (b.y + b.height / 2) * surface.scale },
                .mouse_released = wheel == 0,
                .wheel_y = wheel,
            };
        }
    };
    var ui = try UiShell.init(testing.allocator, .{ .width = 960, .height = 540 }, fonts.clayMeasureText);
    defer ui.deinit();
    var level = try game.level_adapter.createStarterLevel(testing.allocator);
    defer level.deinit(testing.allocator);
    const kb = shell.ActionKeyNames.defaults();
    const snap: game.RenderSnapshot = .{};
    const files: [15]contract.BrowserLevelItem = @splat(.{
        .name = "Étoile très longue avec de nombreux caractères pour dépasser la largeur de la ligne",
        .id = "test",
        .path = "levels/this_filename_is_much_too_long_for_the_column_to_fit_on_one_line.level.json",
    });
    var view: shell.UiView = .{
        .snapshot = &snap,
        .bindings = &kb,
        .editor = .{
            .level = &level,
            .schema = &game.level_adapter.SCHEMA,
            .camera = zlevel.core.Camera.initForBounds(level.bounds),
            .submode = .edit,
            .tool = .select,
            .selected_id = null,
            .preview_time = 0,
            .preview_playing = false,
            .cursor_world = .{},
            .is_dirty = false,
            .can_undo = false,
            .can_redo = false,
            .playtest_strokes = 0,
            .playtest_par = 3,
            .playtest_cleared = false,
            .overlay = .browser,
            .browser_levels = &files,
            .pinned_shot = .{},
            .pinned_outcome = .in_flight,
            .pinned_bounces = 0,
            .pinned_warps = 0,
            .solver_summary = .unchecked,
            .solver_progress_pct = 0,
            .validation_errors = 0,
            .status_text = "",
            .status_is_error = false,
            .inspector_dragging = false,
        },
    };
    const runBrowser = struct {
        fn frame(u: *shell.UiShell, surf: shell.LayoutSurface, inp: shell.UiInput, v: shell.UiView) void {
            u.runFrame(surf, inp, 1, v.floatingView(), v, struct {
                fn layers(inner_u: *shell.UiShell, inner_v: shell.UiView) void {
                    shell.screens.editor.build(inner_u, inner_v.editor.?);
                }
            }.layers);
        }
    }.frame;

    runBrowser(&ui, surface, .{}, view);
    const card = clay.getElementData(clay.ElementId.initStatic("ed_browser_card")).bounding_box;
    try testing.expect(card.y > 0 and card.y + card.height < 540);
    try testing.expect(!view.editor.?.isSaved());
    _ = try Input.over(clay.ElementId.initStatic("ed_br_close"), 0);

    runBrowser(&ui, surface, try Input.over(clay.ElementId.initStatic("ed_br_files"), -1), view);
    try testing.expectEqual(1, ui.browser.files);
    runBrowser(&ui, surface, try Input.over(clay.ElementId.initStatic("ed_br_files"), 1), view);
    try testing.expectEqual(0, ui.browser.files);
    for (0..2) |_| runBrowser(&ui, surface, try Input.over(clay.ElementId.initStatic("ed_br_files_next"), 0), view);
    runBrowser(&ui, surface, .{}, view);
    runBrowser(&ui, surface, try Input.over(clay.ElementId.initIndex("ed_br_open", 14), 0), view);
    try testing.expectEqual(14, ui.editorEventsSlice()[0].open_level);
    runBrowser(&ui, surface, try Input.over(clay.ElementId.initStatic("ed_br_new"), 0), view);
    try testing.expect(ui.editorEventsSlice()[0] == .create_level);
    runBrowser(&ui, surface, try Input.over(clay.ElementId.initStatic("ed_br_refresh"), 0), view);
    try testing.expect(ui.editorEventsSlice()[0] == .refresh_library);
    view.editor.?.browser_levels = &.{};
    runBrowser(&ui, surface, .{}, view);
    try testing.expectEqual(0, ui.browser.files);
    try testing.expectEqual(card, clay.getElementData(clay.ElementId.initStatic("ed_browser_card")).bounding_box);
    view.editor.?.active_file_path = "levels/test.level.json";
    try testing.expect(view.editor.?.isSaved());
    view.editor.?.is_dirty = true;
    try testing.expect(!view.editor.?.isSaved());
    try testing.expectEqual(0, ui.errorCount());
}
