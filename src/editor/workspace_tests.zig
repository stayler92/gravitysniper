//! Exercise the same input, Clay layout and typed dispatch order as the desktop editor.
const std = @import("std");
const t = std.testing;
const clay = @import("clay");
const game = @import("gravity_sniper");
const z = @import("zstorage");
const app = @import("../app_shell.zig");
const shell = @import("../ui/shell.zig");
const input = @import("../ui/input.zig");
const display = @import("../ui/display.zig");
const fonts = @import("../ui/fonts.zig");
const theme = @import("../ui/theme.zig");
const widgets = @import("../ui/screens/editor/widgets.zig");
const palette = @import("../ui/screens/editor/palette.zig");
const explorer = @import("../ui/screens/editor/explorer.zig");
const menus = @import("../ui/screens/editor/menu_bar.zig");
const host = @import("host.zig");

const id = clay.ElementId.initStatic;
const a = t.allocator;

const Workspace = struct {
    mem: z.MemoryBackend,
    app: app.AppHost,
    ui: shell.UiShell,
    surface: shell.LayoutSurface = .{ .width = 1200, .height = 675, .scale = 1.25 },

    fn init(w: *Workspace) !void {
        w.* = .{ .mem = z.MemoryBackend.init(a), .app = undefined, .ui = undefined };
        errdefer w.mem.deinit();
        w.app = try app.AppHost.init(a, .{ .start_in_editor = true, .content_store = .{
            .allocator = a,
            .io = t.io,
            .backend = z.backend(&w.mem),
        } });
        errdefer w.app.deinit();
        w.ui = try shell.UiShell.init(a, .{ .width = 960, .height = 540 }, fonts.clayMeasureText);
        errdefer w.ui.deinit();
        try w.frame(.{});
    }

    fn deinit(w: *Workspace) void {
        w.ui.deinit();
        w.app.deinit();
        w.mem.deinit();
    }

    fn editor(w: *Workspace) *host.EditorHost {
        return w.app.stack.top().?.editor.host;
    }

    fn frame(w: *Workspace, raw: input.EditorInput) !void {
        const f: app.FrameInput = if (w.app.isEditorEditActive())
            w.app.editorFrameInput(&w.ui, raw, w.surface)
        else
            .{ .playtest_action = raw.playtestAction() };
        try w.app.stepFrame(f, game.types.FIXED_DT);
        const names = w.app.services.bindings.keyNames();
        const width: u32 = @intFromFloat(w.surface.width);
        const height: u32 = @intFromFloat(w.surface.height);
        w.app.buildUi(&w.ui, w.surface, .{
            .mouse_pos = raw.mouse_pos,
            .mouse_down = raw.left_down,
            .mouse_pressed = raw.left_pressed,
            .mouse_released = raw.left_released,
            .wheel_y = raw.wheel_y,
        }, .{
            .snapshot = w.app.activeSnapshot(),
            .bindings = &names,
            .display_metrics = display.resolveDisplayMetrics(width, height, 1, .{}),
            .monitor_resolution = .{ .width = width, .height = height },
            .available_resolutions = &.{},
            .allow_gravity_window = true,
        });
        try t.expectEqual(0, w.ui.errorCount());
        try w.app.dispatchEvents(w.ui.eventsSlice(), w.ui.editorEventsSlice());
    }

    fn center(w: *Workspace, element: clay.ElementId) !clay.Vector2 {
        const data = clay.getElementData(element);
        try t.expect(data.found);
        const b = data.bounding_box;
        return .{ .x = (b.x + b.width / 2) * w.surface.scale, .y = (b.y + b.height / 2) * w.surface.scale };
    }

    fn click(w: *Workspace, element: clay.ElementId) !void {
        const p = try w.center(element);
        try w.frame(.{ .mouse_pos = p, .left_pressed = true, .left_down = true });
        try w.frame(.{ .mouse_pos = p, .left_released = true });
    }

    fn scroll(w: *Workspace, element: clay.ElementId, amount: f32) !void {
        try w.frame(.{ .mouse_pos = try w.center(element), .wheel_y = amount });
        try t.expectEqual(0, w.ui.wheel_y);
    }

    fn hasText(w: *Workspace, text: []const u8) bool {
        for (w.ui.renderCommands()) |cmd| switch (cmd.payload()) {
            .text => |data| if (std.mem.eql(u8, data.slice(), text)) return true,
            else => {},
        };
        return false;
    }
};

test "maximum height Explorer, motion inspector and both floating windows fit the payload pool" {
    var w: Workspace = undefined;
    try w.init();
    defer w.deinit();
    const ed = w.editor();
    const target = ed.editor.level.entities.items[2].id;
    try ed.handleEvents(&.{ .{ .select_entity = target }, .{ .set_selected_motion_kind = .patrol } });
    const files: [150]host.ExplorerItem = @splat(.{ .name = "Duplicate", .id = "one", .path = "levels/a.level.json" });
    ed.library.entries = &files;
    w.surface = .{ .width = 7680, .height = 4320 };
    w.app.services.show_perf = true;
    w.app.services.show_gravity = true;
    try w.frame(.{ .key_open_explorer = true });
    try t.expect(w.ui.custom_used > 128 and w.ui.custom_used < w.ui.custom_scratch.len);
    for (w.ui.renderCommands()) |cmd| switch (cmd.payload()) {
        .custom => |data| try t.expect(data.custom_data != null),
        else => {},
    };
}

test "Activity Bar, shortcuts and Playtest preserve the measured slot and picking across layout changes" {
    var w: Workspace = undefined;
    try w.init();
    defer w.deinit();
    const ed = w.editor();
    const original = w.ui.playfieldBoxPhysical().?;
    const chrome = &w.ui.chrome;
    try t.expectEqual(38, clay.getElementData(id("ed_activity_bar")).bounding_box.width);
    try w.click(widgets.sectionId(.palette));
    try w.click(id("ed_act_build"));
    try t.expect(!chrome.left_visible and chrome.right_visible);
    try t.expect(w.ui.playfieldBoxPhysical().?.width > original.width);
    try w.click(id("ed_act_explorer"));
    try t.expect(chrome.left_visible and chrome.left_view == .explorer);
    try w.frame(.{ .key_toggle_left_sidebar = true });
    try w.frame(.{ .key_open_explorer = true });
    try w.frame(.{ .key_open_explorer = true });
    try t.expect(chrome.left_visible and chrome.left_view == .explorer);
    try w.click(id("ed_right_hide"));
    try w.frame(.{});
    try t.expect(chrome.left_visible and !chrome.right_visible);
    try w.click(id("ed_right_reopen"));
    try w.frame(.{ .key_toggle_right_sidebar = true });
    const slot = w.ui.playfieldBoxPhysical().?;
    try t.expect(slot.width > original.width and slot.x == original.x);
    const target = ed.editor.level.entities.items[2];
    const p = ed.editor.camera.worldToScreen(target.pos, .{
        .x = slot.x,
        .y = slot.y,
        .w = slot.width,
        .h = slot.height,
    }, ed.editor.level.bounds);
    try w.frame(.{ .mouse_pos = .{ .x = p.x, .y = p.y }, .left_pressed = true, .left_down = true });
    try w.frame(.{ .mouse_pos = .{ .x = p.x, .y = p.y }, .left_released = true });
    try t.expectEqual(target.id, ed.editor.selection.single().?);
    try w.frame(.{ .mouse_pos = try w.center(id("ed_playtest")) });
    try t.expect(w.hasText("Playtest (Tab)"));
    try w.frame(.{ .key_toggle_playtest = true });
    try t.expectEqual(w.surface.width, w.ui.playfieldBoxPhysical().?.width);
    try ed.updatePlaytest(.{ .fire = true }, .none, game.types.FIXED_DT);
    try t.expect(ed.activeSnapshot().projectile.active);
    try w.frame(.{ .key_replay = true });
    try t.expect(!ed.activeSnapshot().projectile.active);
    try w.click(id("ed_pt_replay"));
    try t.expect(w.ui.editorEventsSlice()[0] == .replay_playtest);
    try w.frame(.{ .key_toggle_playtest = true });
    try t.expectEqualDeep(slot, w.ui.playfieldBoxPhysical().?);
    try t.expect(chrome.collapsed.contains(.palette) and chrome.left_view == .explorer and !chrome.right_visible);
    try t.expect(!ed.editor.isDirty() and !ed.editor.canUndo());
    try w.app.dispatchEvents(&.{}, &.{.exit_editor});
    try w.frame(.{});
    try t.expect(chrome.left_view == .build and chrome.right_visible and !chrome.collapsed.contains(.palette));
}

test "Explorer refresh and open use original duplicate-name indices and ignore invalid files" {
    var w: Workspace = undefined;
    try w.init();
    defer w.deinit();
    const ed = w.editor();
    const store = ed.store;
    var level = try game.level_adapter.createStarterLevel(a);
    defer level.deinit(a);
    for (0..14) |i| {
        var buf: [48]u8 = undefined;
        const path = try std.fmt.bufPrint(&buf, "folder{d:0>2}/same.level.json", .{i});
        try store.saveLevelJson(path, &level, .{});
    }
    try store.backend.writeAtomic(t.io, a, "z.level.json", "bad");
    try w.frame(.{ .key_open_explorer = true });
    try w.click(id("ed_ex_refresh"));
    try w.frame(.{});
    try w.scroll(id("ed_ex_list"), -20);
    try w.click(explorer.rowId(14));
    try t.expect(ed.active_file_path == null and w.ui.editorEventsSlice().len == 0);
    try w.click(explorer.rowId(13));
    try t.expectEqualStrings("folder13/same.level.json", ed.active_file_path.?);
    try t.expectEqual(13, w.ui.editorEventsSlice()[0].open_level);
    ed.library.entries = ed.library.entries[0..1];
    try w.frame(.{});
    try t.expectEqual(0, w.ui.chrome.explorer_list.offset);
    try w.click(explorer.rowId(0));
    try t.expectEqualStrings("folder00/same.level.json", ed.active_file_path.?);
}

test "Build scrolls to entity 50, highlights selection, clamps on shrink and consumes boundary wheel" {
    var w: Workspace = undefined;
    try w.init();
    defer w.deinit();
    const ed = w.editor();
    const lvl = &ed.editor.level;
    while (lvl.entities.items.len < 50) _ = try lvl.addEntity(a, "target", .{}, .point);
    const first = lvl.entities.items[0].id;
    const last = lvl.entities.items[49].id;
    const zoom = ed.editor.camera.zoom;
    try w.frame(.{});
    try t.expect(w.hasText("ENTITIES (50)"));
    try w.scroll(id("ed_build_scroll"), -20);
    try w.click(palette.rowId(first));
    try t.expectEqual(first, ed.editor.selection.single().?);
    // Only two rows fit at this height. A notch may not skip entity three.
    try w.scroll(id("ed_out_list"), -1);
    try t.expect(w.hasText("#3 Target Goal"));
    try w.scroll(id("ed_out_list"), -30);
    try w.scroll(id("ed_out_list"), -30);
    try w.click(palette.rowId(last));
    try t.expectEqual(last, ed.editor.selection.single().?);
    try w.frame(.{});
    var lit = false;
    for (w.ui.renderCommands()) |cmd| {
        if (cmd.id == palette.rowId(last).id and cmd.payload() == .rectangle)
            lit = std.meta.eql(cmd.payload().rectangle.background_color, theme.colors.primary);
    }
    try t.expect(lit);
    try t.expectEqual(zoom, ed.editor.camera.zoom);
    try w.frame(.{ .key_new_level = true });
    // The starter has three entities and two visible slots, so the last page starts at one.
    try t.expectEqual(1, w.ui.chrome.entity_list.offset);
    try t.expect(w.hasText("#3 Target Goal"));
    try w.click(widgets.sectionId(.entities));
    try t.expect(w.ui.chrome.collapsed.contains(.entities) and !w.ui.chrome.collapsed.contains(.palette));
}

test "short inspector clips input, reaches the last slider and finalizes a disappearing drag" {
    var w: Workspace = undefined;
    try w.init();
    defer w.deinit();
    w.surface = .{ .width = 640, .height = 480 };
    const ed = w.editor();
    try ed.handleEvents(&.{ .{ .select_entity = 2 }, .{ .set_selected_motion_kind = .patrol } });
    try w.frame(.{});
    const zoom = ed.editor.camera.zoom;
    const phase = id("ed_mot_phase");
    const region = id("ed_inspector_scroll");
    // A clipped rail remains geometrically inside the window, behind the header.
    const angle = id("ed_pin_ang");
    w.ui.chrome.inspector_area.offset = (try w.center(angle)).y - 90;
    try w.frame(.{});
    const hidden = try w.center(angle);
    try t.expect(hidden.y > 72 and hidden.y < clay.getElementData(region).bounding_box.y);
    try w.frame(.{ .mouse_pos = hidden, .left_pressed = true, .left_down = true });
    try t.expect(!w.ui.isAnyDragging());
    try w.frame(.{ .mouse_pos = hidden, .left_released = true });
    try w.scroll(region, 30);
    const offscreen = try w.center(phase);
    try t.expect(offscreen.y > w.surface.height);
    try w.frame(.{ .mouse_pos = offscreen, .left_pressed = true, .left_down = true });
    try t.expect(!w.ui.isAnyDragging());
    try w.frame(.{ .mouse_pos = offscreen, .left_released = true });
    try w.scroll(region, -30);
    const pos = try w.center(phase);
    try t.expect(pos.y < w.surface.height - 28);
    try w.frame(.{ .mouse_pos = pos, .left_pressed = true, .left_down = true });
    try t.expect(ed.buildUiView().inspector_dragging);
    w.ui.chrome.collapsed.insert(.motion);
    try w.frame(.{ .mouse_pos = pos, .left_down = true });
    try t.expect(!ed.buildUiView().inspector_dragging and !w.ui.isAnyDragging());
    try w.scroll(region, 30);
    try t.expectEqual(zoom, ed.editor.camera.zoom);
    try w.click(widgets.sectionId(.pinned_shot));
    try t.expect(w.ui.chrome.collapsed.contains(.pinned_shot));
    const before = ed.pinned_shot.enabled;
    try w.click(id("ed_pin_tog"));
    try t.expect(ed.pinned_shot.enabled != before);
    try t.expect(w.ui.chrome.collapsed.contains(.pinned_shot) and w.ui.chrome.collapsed.contains(.motion));
    try t.expect(!w.ui.chrome.collapsed.contains(.transform));
}

test "menus switch on hover, block canvas and host commands, and consume dismissal through release" {
    var w: Workspace = undefined;
    try w.init();
    defer w.deinit();
    const ed = w.editor();
    const chrome = &w.ui.chrome;
    const file = clay.ElementId.initIndex("ed_menu_heading", 0);
    const edit = clay.ElementId.initIndex("ed_menu_heading", 1);
    try w.click(file);
    try t.expect(chrome.open_menu == .file);
    try w.frame(.{ .mouse_pos = try w.center(edit) });
    try t.expect(chrome.open_menu == .edit);
    try w.click(menus.rowId(.paste));
    try t.expect(chrome.open_menu == .edit and w.ui.editorEventsSlice().len == 0);
    const zoom = ed.editor.camera.zoom;
    const canvas: clay.Vector2 = .{ .x = 500, .y = 310 };
    try w.frame(.{ .mouse_pos = canvas, .wheel_y = 3, .key_save = true, .key_toggle_playtest = true, .key_select_all = true, .key_toggle_left_sidebar = true });
    try t.expect(ed.submode == .edit and ed.active_file_path == null and ed.editor.selection.count() == 0);
    try t.expect(chrome.left_visible and chrome.open_menu == .edit);
    try t.expectEqual(zoom, ed.editor.camera.zoom);
    try w.click(menus.rowId(.select_all));
    try t.expectEqual(1, w.ui.editorEventsSlice().len);
    try t.expectEqual(3, ed.editor.selection.count());
    try t.expect(chrome.open_menu == null and !ed.editor.isCapturing());
    try w.click(file);
    try w.frame(.{ .key_escape = true });
    try t.expect(chrome.open_menu == null and ed.overlay == .none and ed.editor.selection.count() == 3);
    try w.click(file);
    try w.frame(.{ .mouse_pos = canvas, .left_pressed = true, .left_down = true });
    try t.expect(!ed.editor.isCapturing() and chrome.open_menu == null);
    try w.frame(.{ .mouse_pos = try w.center(id("ed_playtest")), .left_released = true });
    try t.expect(ed.submode == .edit and w.ui.editorEventsSlice().len == 0);
    try w.click(file);
    try t.expect(chrome.open_menu == .file);
    // Synthetic replay can report a press separately from the held state.
    try w.frame(.{ .mouse_pos = canvas, .left_pressed = true });
    try w.frame(.{ .mouse_pos = try w.center(id("ed_playtest")), .left_released = true });
    try t.expect(ed.submode == .edit);
    try w.click(file);
    try ed.openMenu();
    try w.frame(.{ .key_toggle_right_sidebar = true });
    try t.expect(ed.overlay == .menu and chrome.open_menu == null and chrome.right_visible);
    try w.frame(.{ .key_escape = true });
    try w.frame(.{ .mouse_pos = canvas, .left_down = true, .left_pressed = true });
    try t.expect(ed.editor.isCapturing());
    try w.frame(.{ .mouse_pos = try w.center(file), .left_released = true });
    try t.expect(!ed.editor.isCapturing() and chrome.open_menu == null);
}

test "menu and shortcut operations share clipboard, undo history, view and starter lifecycle" {
    var w: Workspace = undefined;
    try w.init();
    defer w.deinit();
    const ed = w.editor();
    const file = clay.ElementId.initIndex("ed_menu_heading", 0);
    const edit = clay.ElementId.initIndex("ed_menu_heading", 1);
    const view = clay.ElementId.initIndex("ed_menu_heading", 2);
    ed.editor.selectEntity(2);
    const snap = ed.editor.camera.grid_snap;
    try w.click(edit);
    try w.click(menus.rowId(.cut));
    try t.expectEqual(2, ed.editor.level.entities.items.len);
    try w.frame(.{ .key_paste = true });
    try t.expectEqual(3, ed.editor.level.entities.items.len);
    try w.frame(.{ .key_cut = true });
    try w.click(edit);
    try w.click(menus.rowId(.paste));
    try t.expectEqual(3, ed.editor.level.entities.items.len);
    try t.expectEqual(snap, ed.editor.camera.grid_snap);
    try w.click(edit);
    try w.click(menus.rowId(.undo));
    try t.expectEqual(2, ed.editor.level.entities.items.len);
    try w.frame(.{ .key_redo = true });
    try t.expectEqual(3, ed.editor.level.entities.items.len);
    try w.click(view);
    try w.click(menus.rowId(.toggle_snap));
    try t.expect(ed.editor.camera.grid_snap != snap);
    try w.frame(.{ .key_toggle_snap = true });
    try t.expectEqual(snap, ed.editor.camera.grid_snap);
    try w.click(file);
    try w.click(menus.rowId(.save));
    try t.expect(ed.active_file_path != null and ed.library.entries.len == 1);
    try w.click(file);
    try w.click(menus.rowId(.new_level));
    try t.expect(ed.active_file_path == null and ed.library.entries.len == 1 and !ed.editor.canUndo());
}

test "narrow toolbar keeps preview bounds, live seek and history across motion removal and undo" {
    var w: Workspace = undefined;
    try w.init();
    defer w.deinit();
    const ed = w.editor();
    w.surface = .{ .width = 640, .height = 480 };
    ed.solver_status = .{ .solvable = .{ .angle = 0, .power = 0.5, .start_t = 0, .bounces = 0, .warps = 0 } };
    try w.frame(.{ .key_toggle_right_sidebar = true });
    const scrub = id("ed_t_scrub");
    const track = clay.getElementData(scrub).bounding_box;
    const playtest = clay.getElementData(id("ed_playtest")).bounding_box;
    try t.expect(playtest.x + playtest.width <= 640 and w.hasText("PIN WIN"));
    try w.click(id("ed_t_play"));
    try w.click(scrub);
    try w.click(id("ed_t_rst"));
    try t.expect(!ed.editor.preview_playing and !w.ui.isAnyDragging() and w.ui.editorEventsSlice().len == 0);
    try ed.handleEvents(&.{ .{ .select_entity = 2 }, .{ .set_selected_motion_kind = .patrol } });
    try w.frame(.{});
    try t.expect(ed.buildUiView().has_motion);
    try t.expectEqualDeep(track, clay.getElementData(scrub).bounding_box);
    try t.expectEqualDeep(playtest, clay.getElementData(id("ed_playtest")).bounding_box);
    ed.editor.markSaved();
    const revision = ed.editor.revision;
    try w.click(id("ed_t_play"));
    try t.expect(ed.editor.preview_playing);
    ed.editor.setPreviewTime(12.25);
    try w.frame(.{});
    try t.expect(w.hasText("t=12.3s"));
    var mouse = try w.center(scrub);
    mouse.x = track.x + track.width;
    try w.frame(.{ .mouse_pos = mouse, .left_down = true, .left_pressed = true });
    try t.expect(!ed.editor.preview_playing and w.ui.isDraggingElement(scrub));
    try t.expectEqual(10, ed.editor.preview_time);
    mouse.x = track.x;
    try w.frame(.{ .mouse_pos = mouse, .left_down = true, .key_toggle_playtest = true, .key_delete = true });
    try t.expectEqual(0, ed.editor.preview_time);
    try t.expect(ed.submode == .edit and ed.editor.selection.single() == 2);
    try w.frame(.{ .mouse_pos = try w.center(scrub), .left_down = true });
    try t.expectEqual(5, ed.editor.preview_time);
    try t.expectEqual(5, ed.synced_preview_time);
    try w.frame(.{ .mouse_pos = try w.center(id("ed_playtest")), .left_released = true });
    try t.expect(ed.submode == .edit and !ed.buildUiView().inspector_dragging);
    try w.click(id("ed_t_rst"));
    try t.expectEqual(0, ed.editor.preview_time);
    try t.expectEqual(revision, ed.editor.revision);
    try t.expect(!ed.editor.isDirty());
    try w.click(id("ed_t_play"));
    try w.frame(.{ .key_delete = true });
    try t.expect(!ed.buildUiView().has_motion and !ed.editor.preview_playing);
    try t.expectEqualDeep(track, clay.getElementData(scrub).bounding_box);
    try w.frame(.{ .key_undo = true });
    try t.expect(ed.buildUiView().has_motion and !ed.editor.isDirty());
    try w.click(id("ed_t_play"));
    try t.expect(ed.editor.preview_playing);
}

test "Edit menu disables no-op commands for a protected tee and a full clipboard destination" {
    var w: Workspace = undefined;
    try w.init();
    defer w.deinit();
    const ed = w.editor();
    ed.editor.selectEntity(1);
    try w.frame(.{ .key_copy = true });
    try t.expect(!ed.editor.clipboard.isEmpty());
    try w.click(clay.ElementId.initIndex("ed_menu_heading", 1));
    for ([_]@import("../ui/screens/editor/commands.zig").Command{ .undo, .redo, .cut, .paste, .duplicate, .delete }) |command| {
        try w.click(menus.rowId(command));
        try t.expect(w.ui.chrome.open_menu == .edit and w.ui.editorEventsSlice().len == 0);
    }
    try w.click(menus.rowId(.copy));
    try t.expect(w.ui.chrome.open_menu == null and w.ui.editorEventsSlice()[0] == .copy_selected);
}
