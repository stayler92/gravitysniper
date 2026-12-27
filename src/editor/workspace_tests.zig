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
        return w.frameText(raw, .{});
    }

    fn frameText(w: *Workspace, raw: input.EditorInput, text: input.TextFrame) !void {
        const f: app.FrameInput = if (w.app.isEditorEditActive())
            w.app.editorFrameInput(&w.ui, raw, w.surface)
        else
            .{ .playtest_action = raw.playtestAction() };
        try w.app.stepFrame(f, game.types.FIXED_DT);
        const names = w.app.services.bindings.keyNames();
        const width: u32 = @intFromFloat(w.surface.width);
        const height: u32 = @intFromFloat(w.surface.height);
        w.app.buildUi(&w.ui, w.surface, .{
            .text = text,
            .mouse_pos = raw.mouse_pos,
            .mouse_down = raw.left_down,
            .mouse_pressed = raw.left_pressed,
            .mouse_released = raw.left_released,
            .right_pressed = raw.right_pressed,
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

    fn typeAndCommit(w: *Workspace, s: []const u8) !void {
        var tf: input.TextFrame = .{ .enter = true };
        tf.insert(s);
        try w.frameText(.{}, tf);
        try w.frame(.{});
    }

    fn rightClick(w: *Workspace, element: clay.ElementId) !void {
        const p = try w.center(element);
        try w.frame(.{ .mouse_pos = p, .right_pressed = true, .right_down = true });
        try w.frame(.{ .mouse_pos = p, .right_released = true });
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
    var path_bufs: [150][32]u8 = undefined;
    var files: [150]host.ExplorerItem = undefined;
    for (0..150) |i| {
        const is_folder = i < 75;
        const p = if (is_folder)
            try std.fmt.bufPrint(&path_bufs[i], "dir_{d:0>3}", .{i})
        else
            try std.fmt.bufPrint(&path_bufs[i], "lvl_{d:0>3}.level.json", .{i});
        files[i] = .{ .name = p, .id = "one", .path = p, .folder = is_folder };
    }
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

test "Explorer tree refresh, expand, open by canonical path, collapse all and ignore invalid files" {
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
    // Clicking malformed z.level.json reports an error without replacing active document.
    try w.click(explorer.pathId("z.level.json"));
    try t.expect(ed.active_file_path == null and ed.status_is_error);
    // Expanding folder13 reveals folder13/same.level.json and clicking opens it by canonical path.
    try w.click(explorer.pathId("folder13"));
    try w.frame(.{});
    try w.scroll(id("ed_ex_list"), -20);
    try w.click(explorer.pathId("folder13/same.level.json"));
    try t.expectEqualStrings("folder13/same.level.json", ed.active_file_path.?);
    try t.expectEqual(host.EditorEvent.file, std.meta.activeTag(w.ui.editorEventsSlice()[0]));
    try t.expectEqualStrings("folder13/same.level.json", w.ui.editorEventsSlice()[0].file.path);
    // Collapse All closes expanded folders and clamps scroll cleanly.
    try w.click(id("ed_ex_collapse"));
    try w.frame(.{});
    try t.expect(!w.ui.chrome.explorer.isExpanded("folder13"));
    try w.scroll(id("ed_ex_list"), 30);
    try w.click(explorer.pathId("folder00"));
    try w.frame(.{});
    try w.click(explorer.pathId("folder00/same.level.json"));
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
    try ed.loadStarter();
    try w.frame(.{});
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
    try w.frame(.{});
    try t.expect(ed.files.naming_save);
    try w.typeAndCommit("saved_one");
    try t.expectEqualStrings("saved_one.level.json", ed.active_file_path.?);
    try t.expectEqual(@as(usize, 1), ed.library.entries.len);
    try w.click(file);
    try w.click(menus.rowId(.new_level));
    try w.frame(.{});
    try w.typeAndCommit("fresh_two");
    try t.expectEqualStrings("fresh_two.level.json", ed.active_file_path.?);
    try t.expectEqual(@as(usize, 2), ed.library.entries.len);
    try t.expect(!ed.editor.canUndo());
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

test "TextField focus acquisition, error retention, outside-click release consumption and inspector metadata" {
    var w: Workspace = undefined;
    try w.init();
    defer w.deinit();
    const ed = w.editor();

    // Seed an existing level so duplicate ID rejection can be exercised in the inspector.
    var other = try game.level_adapter.createStarterLevel(a);
    defer other.deinit(a);
    try other.setId(a, "taken_id");
    try ed.store.saveLevelJson("other.level.json", &other, .{});
    try ed.refreshLibrary();
    try w.frame(.{});

    // Click Level Name while simultaneously firing canvas/global shortcut flags -> suppressed on acquisition!
    const name_pos = try w.center(id("ed_name"));
    const grid_before = ed.editor.camera.grid_visible;
    try w.frame(.{
        .mouse_pos = name_pos,
        .left_pressed = true,
        .left_down = true,
        .key_toggle_grid = true,
        .key_toggle_playtest = true,
    });
    try t.expect(w.ui.capturesKeyboard());
    try t.expectEqual(grid_before, ed.editor.camera.grid_visible);
    try t.expectEqual(host.SubMode.edit, ed.submode);
    try w.frame(.{ .mouse_pos = name_pos, .left_released = true });
    try t.expect(w.ui.capturesKeyboard());

    // Clear draft to blank and press Enter -> error retained, field stays focused, shortcuts remain suppressed.
    for (0..32) |_| try w.frameText(.{ .key_toggle_grid = true, .key_toggle_playtest = true }, .{ .backspace = true });
    try w.frameText(.{}, .{ .enter = true });
    try w.frame(.{ .key_toggle_grid = true });
    try t.expect(w.ui.capturesKeyboard());
    try t.expect(w.ui.field.message.len > 0);
    try t.expectEqual(grid_before, ed.editor.camera.grid_visible);

    // Type a valid name and press Enter -> commits, marks dirty, normal routing resumes!
    try w.typeAndCommit("Nebula Run");
    try t.expect(!w.ui.capturesKeyboard());
    try t.expectEqualStrings("Nebula Run", ed.editor.level.name);
    try t.expect(ed.editor.isDirty());
    try w.frame(.{ .key_toggle_grid = true });
    try t.expect(ed.editor.camera.grid_visible != grid_before);

    // Click Level ID, enter duplicate ID -> rejected and retained; then outside-click over PLAYTEST
    // cancels and consumes the release so Playtest does NOT trigger!
    const id_pos = try w.center(id("ed_id"));
    try w.click(id("ed_id"));
    for (0..32) |_| try w.frameText(.{}, .{ .backspace = true });
    try w.typeAndCommit("taken_id");
    try t.expect(w.ui.capturesKeyboard());
    try t.expect(w.ui.field.message.len > 0);

    const pt_pos = try w.center(id("ed_playtest"));
    try w.frame(.{ .mouse_pos = pt_pos, .left_pressed = true, .left_down = true });
    try w.frame(.{ .mouse_pos = pt_pos, .left_released = true });
    try t.expectEqual(host.SubMode.edit, ed.submode);
    try t.expect(!w.ui.capturesKeyboard());
    try t.expectEqualStrings("custom_01", ed.editor.level.id);

    // Click Level ID again, commit unused ID -> undoable & dirty.
    try w.click(id("ed_id"));
    for (0..32) |_| try w.frameText(.{}, .{ .backspace = true });
    try w.typeAndCommit("nebula_01");
    try t.expect(!w.ui.capturesKeyboard());
    try t.expectEqualStrings("nebula_01", ed.editor.level.id);
    try w.frame(.{ .key_undo = true });
    try t.expectEqualStrings("custom_01", ed.editor.level.id);
    _ = id_pos;
}

test "Explorer inline create, context menus, tree focus shortcuts, dirty browsing and confirmations" {
    var w: Workspace = undefined;
    try w.init();
    defer w.deinit();
    const ed = w.editor();

    // Ctrl+O from collapsed Build sidebar reveals and focuses Explorer without a modal or replacing draft.
    try w.frame(.{ .key_toggle_left_sidebar = true });
    try t.expect(!w.ui.chrome.left_visible);
    try w.frame(.{ .key_open_explorer = true });
    try t.expect(w.ui.chrome.left_visible and w.ui.chrome.left_view == .explorer and w.ui.chrome.explorer.tree_focused);
    try t.expectEqual(host.EditorOverlay.none, ed.overlay);

    // Create folder "alpha" via header New Folder, then create level "shot_one" inside it via header New Level.
    try w.click(id("ed_ex_new_folder"));
    try w.typeAndCommit("alpha");
    try t.expect(try ed.store.backend.exists(t.io, "alpha"));
    try t.expectEqualStrings("alpha", w.ui.chrome.explorer.selected.slice());

    try w.click(id("ed_ex_new"));
    try w.typeAndCommit("shot_one");
    try t.expectEqualStrings("alpha/shot_one.level.json", ed.active_file_path.?);
    try t.expect(w.ui.chrome.explorer.isExpanded("alpha"));
    try t.expectEqualStrings("shot_one", ed.editor.level.id);
    try t.expectEqualStrings("shot_one", ed.editor.level.name);

    // Dirty the open level, then select a sibling folder "beta" -> folder selected, open file retains star!
    try ed.handleEvents(&.{.{ .set_par = 5 }});
    try w.frame(.{});
    try ed.store.createDir("beta");
    try w.click(id("ed_ex_refresh"));
    try w.frame(.{});
    try w.click(explorer.pathId("beta"));
    try w.frame(.{});
    try t.expectEqualStrings("beta", w.ui.chrome.explorer.selected.slice());
    try t.expect(w.hasText("shot_one.level.json*"));

    // Right-click empty background: offers New Level, New Folder; Paste hidden when clipboard empty.
    const list_box = clay.getElementData(id(explorer.LIST_ID)).bounding_box;
    const empty_bg: clay.Vector2 = .{
        .x = (list_box.x + list_box.width * 0.5) * w.surface.scale,
        .y = (list_box.y + list_box.height - 20.0) * w.surface.scale,
    };
    try w.frame(.{ .mouse_pos = empty_bg, .right_pressed = true, .right_down = true });
    try w.frame(.{ .mouse_pos = empty_bg, .right_released = true });
    try t.expect(w.ui.chrome.explorer.context_menu != null);
    try t.expect(w.hasText("New Level") and w.hasText("New Folder") and !w.hasText("Paste") and !w.hasText("Rename"));
    // Escape closes context menu without opening Editor Menu.
    try w.frame(.{ .key_escape = true });
    try t.expect(w.ui.chrome.explorer.context_menu == null and ed.overlay == .none);

    // Right-click file -> offers Open, Rename, Copy, Cut, Duplicate, Delete; click Copy then right-click beta -> shows Paste!
    try w.rightClick(explorer.pathId("alpha/shot_one.level.json"));
    try t.expect(w.hasText("Open") and w.hasText("Rename") and w.hasText("Copy") and w.hasText("Cut") and w.hasText("Duplicate") and w.hasText("Delete"));
    try w.click(explorer.contextRowId(.copy));
    try t.expect(ed.files.clipboard != null);
    try w.frame(.{});

    try w.rightClick(explorer.pathId("beta"));
    try t.expect(w.ui.chrome.explorer.context_menu != null);
    try t.expectEqual(.folder, w.ui.chrome.explorer.context_menu.?.kind);
    try t.expect(w.hasText("New Level"));
    try t.expect(w.hasText("New Folder"));
    try t.expect(w.hasText("Paste"));
    try t.expect(w.hasText("Rename"));
    try t.expect(w.hasText("Delete"));
    try w.click(explorer.contextRowId(.paste));
    try t.expect(try ed.store.backend.exists(t.io, "beta/shot_one.level.json"));
    try w.frame(.{});

    // Tree shortcuts with focus: F2 renames selected file, Ctrl+C / Ctrl+V copies without touching canvas selection.
    const entities_before = ed.editor.level.entities.items.len;
    ed.editor.selectEntity(2);
    try w.click(explorer.pathId("beta/shot_one.level.json"));
    // Clicking beta/shot_one.level.json while dirty triggers the Unsaved Changes modal!
    try t.expectEqual(host.EditorOverlay.unsaved, ed.overlay);
    try w.frame(.{});
    try t.expect(w.hasText("Save") and w.hasText("Don't Save") and w.hasText("Cancel"));
    try w.click(id("ed_confirm_cancel"));
    try t.expectEqual(host.EditorOverlay.none, ed.overlay);
    try t.expectEqualStrings("alpha/shot_one.level.json", ed.active_file_path.?);
    try w.frame(.{});

    // Select folder "alpha" (does not trigger unsaved modal), press F2 to rename ancestor folder -> active path rebases!
    try w.click(explorer.pathId("alpha"));
    try w.frame(.{ .key_rename = true });
    for (0..10) |_| try w.frameText(.{}, .{ .backspace = true });
    try w.typeAndCommit("alpha_moved");
    try t.expectEqualStrings("alpha_moved/shot_one.level.json", ed.active_file_path.?);
    try t.expectEqual(entities_before, ed.editor.level.entities.items.len);

    // Del with tree focus deletes selected folder via confirmation modal (not canvas entity #2!).
    try w.frame(.{ .key_delete = true });
    try t.expectEqual(host.EditorOverlay.deletion, ed.overlay);
    try t.expectEqual(entities_before, ed.editor.level.entities.items.len);
    try w.frame(.{});
    try w.click(id("ed_confirm_delete"));
    try t.expectEqual(host.EditorOverlay.none, ed.overlay);
    try t.expect(!try ed.store.backend.exists(t.io, "alpha_moved"));
    try t.expect(ed.active_file_path == null and !ed.editor.isDirty() and !ed.editor.canUndo());

    // Clicking canvas blurs tree focus so Del deletes canvas entity #2!
    const canvas_pt: clay.Vector2 = .{ .x = 500, .y = 310 };
    ed.editor.selectEntity(2);
    try w.frame(.{ .mouse_pos = canvas_pt, .left_pressed = true, .left_down = true });
    try w.frame(.{ .mouse_pos = canvas_pt, .left_released = true });
    try t.expect(!w.ui.chrome.explorer.tree_focused);
    ed.editor.selectEntity(2);
    try w.frame(.{ .key_delete = true });
    try t.expectEqual(@as(usize, 2), ed.editor.level.entities.items.len);
}

test "Explorer drag-and-drop: threshold, folder & root drops, invalid drops, floating occlusion, Playtest and teardown" {
    var w: Workspace = undefined;
    try w.init();
    defer w.deinit();
    const ed = w.editor();

    var lvl = try game.level_adapter.createStarterLevel(a);
    defer lvl.deinit(a);
    try lvl.setId(a, "drag_id");
    try ed.store.saveLevelJson("src_dir/nested/hero.level.json", &lvl, .{});
    try ed.store.createDir("dst_dir");
    try ed.refreshLibrary();
    try w.frame(.{ .key_open_explorer = true });

    // Expand src_dir -> nested and open hero.level.json via below-threshold click.
    try w.click(explorer.pathId("src_dir"));
    try w.frame(.{});
    try w.click(explorer.pathId("src_dir/nested"));
    try w.frame(.{});
    const hero_pos = try w.center(explorer.pathId("src_dir/nested/hero.level.json"));
    try w.frame(.{ .mouse_pos = hero_pos, .left_pressed = true, .left_down = true });
    try w.frame(.{ .mouse_pos = .{ .x = hero_pos.x + 2.0, .y = hero_pos.y + 1.0 }, .left_down = true });
    try w.frame(.{ .mouse_pos = .{ .x = hero_pos.x + 2.0, .y = hero_pos.y + 1.0 }, .left_released = true });
    try t.expectEqualStrings("src_dir/nested/hero.level.json", ed.active_file_path.?);
    try ed.handleEvents(&.{.{ .set_par = 6 }});

    // Invalid drop: dragging folder src_dir onto its own descendant src_dir/nested does NOT move!
    const src_pos = try w.center(explorer.pathId("src_dir"));
    const nested_pos = try w.center(explorer.pathId("src_dir/nested"));
    try w.frame(.{ .mouse_pos = src_pos, .left_pressed = true, .left_down = true });
    try w.frame(.{ .mouse_pos = nested_pos, .left_down = true });
    try w.frame(.{ .mouse_pos = nested_pos, .left_released = true });
    try t.expectEqualStrings("src_dir/nested/hero.level.json", ed.active_file_path.?);

    // Valid folder drop: drag src_dir onto dst_dir -> active path rebases & ID/dirty preserved!
    const dst_pos = try w.center(explorer.pathId("dst_dir"));
    try w.frame(.{ .mouse_pos = src_pos, .left_pressed = true, .left_down = true });
    try w.frame(.{ .mouse_pos = dst_pos, .left_down = true });
    try t.expect(w.ui.isAnyDragging() and w.ui.chrome.explorer.drag.exceeded_threshold);
    try w.frame(.{ .mouse_pos = dst_pos, .left_released = true });
    try t.expectEqualStrings("dst_dir/src_dir/nested/hero.level.json", ed.active_file_path.?);
    try t.expectEqualStrings("drag_id", ed.editor.level.id);
    try t.expect(ed.editor.isDirty());

    // Valid root drop: drag hero.level.json onto EXPLORER root drop header -> moves to root!
    try w.frame(.{});
    const moved_hero_pos = try w.center(explorer.pathId("dst_dir/src_dir/nested/hero.level.json"));
    const root_pos = try w.center(id(explorer.ROOT_DROP_ID));
    try w.frame(.{ .mouse_pos = moved_hero_pos, .left_pressed = true, .left_down = true });
    try w.frame(.{ .mouse_pos = root_pos, .left_down = true });
    try t.expect(w.hasText("MOVE TO ROOT"));
    try w.frame(.{ .mouse_pos = root_pos, .left_released = true });
    try t.expectEqualStrings("hero.level.json", ed.active_file_path.?);

    // Floating window occlusion: position Perf window over dst_dir; drop over it is blocked!
    try w.frame(.{});
    const dst_box = clay.getElementData(explorer.pathId("dst_dir")).bounding_box;
    w.app.services.show_perf = true;
    w.ui.perf_window = .{ .initialized_pos = true, .x = dst_box.x, .y = dst_box.y };
    try w.frame(.{});
    const root_hero_pos = try w.center(explorer.pathId("hero.level.json"));
    const occluded_dst = try w.center(explorer.pathId("dst_dir"));
    try w.frame(.{ .mouse_pos = root_hero_pos, .left_pressed = true, .left_down = true });
    try w.frame(.{ .mouse_pos = occluded_dst, .left_down = true });
    try w.frame(.{ .mouse_pos = occluded_dst, .left_released = true });
    try t.expectEqualStrings("hero.level.json", ed.active_file_path.?);
    w.app.services.show_perf = false;
    try w.frame(.{});

    // Entering Playtest mid-drag clears transient drag ownership cleanly.
    const hpos = try w.center(explorer.pathId("hero.level.json"));
    try w.frame(.{ .mouse_pos = hpos, .left_pressed = true, .left_down = true });
    try t.expect(w.ui.chrome.explorer.drag.active);
    try ed.enterPlaytest();
    try w.frame(.{});
    try t.expect(!w.ui.chrome.explorer.drag.active and !w.ui.isAnyDragging());
    try ed.exitPlaytest();
    try w.frame(.{});

    // Session teardown resets Explorer state cleanly with zero leaks.
    try ed.handleEvents(&.{.save_level});
    try w.app.dispatchEvents(&.{}, &.{.exit_editor});
    try w.frame(.{});
    try t.expect(w.ui.chrome.explorer.selected.isEmpty() and !w.ui.chrome.explorer.tree_focused and w.ui.chrome.explorer.expanded.count() == 0);
}

test "nested filesystem workspace exercise: both sidebar states, unchanged campaign/clears, move IDs and copy IDs" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();

    var disk: z.FsBackend = .{ .dir = tmp.dir };
    const store: @import("../platform/content_storage.zig").Store = .{
        .allocator = a,
        .io = t.io,
        .backend = z.backend(&disk),
    };

    const campaign_bytes =
        \\{"schema_version":1,"chapters":[{"id":"c1","name":"Ch 1","levels":["world_1/stage_a.level.json"]}]}
    ;
    const clears_bytes =
        \\{"schema_version":1,"holes":{"stage_a_id":[{"angle_deg":0.0,"power":0.5}]}}
    ;
    try store.backend.writeAtomic(t.io, a, "campaign.json", campaign_bytes);
    try store.backend.writeAtomic(t.io, a, "reference_clears.json", clears_bytes);

    var starter = try game.level_adapter.createStarterLevel(a);
    defer starter.deinit(a);
    try starter.setId(a, "stage_a_id");
    try starter.setName(a, "Stage A");
    try store.saveLevelJson("world_1/stage_a.level.json", &starter, .{});

    var app_host = try app.AppHost.init(a, .{ .start_in_editor = true, .content_store = store });
    defer app_host.deinit();
    var ui = try shell.UiShell.init(a, .{ .width = 960, .height = 540 }, fonts.clayMeasureText);
    defer ui.deinit();

    const surface: shell.LayoutSurface = .{ .width = 1200, .height = 675, .scale = 1.25 };
    const step = struct {
        fn run(ah: *app.AppHost, u: *shell.UiShell, surf: shell.LayoutSurface, raw: input.EditorInput, text: input.TextFrame) !void {
            const f = ah.editorFrameInput(u, raw, surf);
            try ah.stepFrame(f, game.types.FIXED_DT);
            const names = ah.services.bindings.keyNames();
            ah.buildUi(u, surf, .{
                .text = text,
                .mouse_pos = raw.mouse_pos,
                .mouse_down = raw.left_down,
                .mouse_pressed = raw.left_pressed,
                .mouse_released = raw.left_released,
                .right_pressed = raw.right_pressed,
                .wheel_y = raw.wheel_y,
            }, .{
                .snapshot = ah.activeSnapshot(),
                .bindings = &names,
                .display_metrics = display.resolveDisplayMetrics(1200, 675, 1, .{}),
                .monitor_resolution = .{ .width = 1200, .height = 675 },
                .available_resolutions = &.{},
            });
            try t.expectEqual(0, u.errorCount());
            try ah.dispatchEvents(u.eventsSlice(), u.editorEventsSlice());
        }
    }.run;

    const ed = app_host.stack.top().?.editor.host;
    // Initial state: Build sidebar visible; collapse it, then Ctrl+O reveals & focuses Explorer.
    try step(&app_host, &ui, surface, .{}, .{});
    try step(&app_host, &ui, surface, .{ .key_toggle_left_sidebar = true }, .{});
    try t.expect(!ui.chrome.left_visible);
    try step(&app_host, &ui, surface, .{ .key_open_explorer = true }, .{});
    try t.expect(ui.chrome.left_visible and ui.chrome.left_view == .explorer);
    try t.expect(!std.mem.eql(u8, ed.library.entries[0].path, "campaign.json"));

    // Open world_1/stage_a.level.json, copy twice in world_1, then move world_1 -> world_2, edit and save!
    try ed.handleEvents(&.{.{ .file = .{ .action = .open, .generation = ed.library.generation, .path = "world_1/stage_a.level.json" } }});
    try ed.handleEvents(&.{.{ .file = .{ .action = .copy, .generation = ed.library.generation, .path = "world_1/stage_a.level.json" } }});
    try ed.handleEvents(&.{.{ .file = .{ .action = .paste, .generation = ed.library.generation, .path = "world_1" } }});
    try ed.handleEvents(&.{.{ .file = .{ .action = .paste, .generation = ed.library.generation, .path = "world_1" } }});
    try ed.handleEvents(&.{.{ .set_par = 7 }});
    try ed.handleEvents(&.{.{ .file = .{ .action = .rename, .generation = ed.library.generation, .path = "world_1", .value = "world_2" } }});
    try t.expectEqualStrings("world_2/stage_a.level.json", ed.active_file_path.?);
    try t.expectEqualStrings("stage_a_id", ed.editor.level.id);

    // Save writes to the moved destination on real disk!
    try ed.handleEvents(&.{.save_level});
    try t.expect(!try store.backend.exists(t.io, "world_1/stage_a.level.json"));
    var moved = try store.loadLevelJson("world_2/stage_a.level.json");
    defer moved.deinit(a);
    try t.expectEqualStrings("stage_a_id", moved.id);
    try t.expectEqual(@as(i64, 7), moved.getIntMeta("par", 0));

    // Copies have distinct unique IDs different from original.
    var cp1 = try store.loadLevelJson("world_2/stage_a_copy.level.json");
    defer cp1.deinit(a);
    var cp2 = try store.loadLevelJson("world_2/stage_a_copy_2.level.json");
    defer cp2.deinit(a);
    try t.expect(!std.mem.eql(u8, cp1.id, "stage_a_id"));
    try t.expect(!std.mem.eql(u8, cp2.id, "stage_a_id"));
    try t.expect(!std.mem.eql(u8, cp1.id, cp2.id));

    // Verify campaign.json and reference_clears.json were never touched!
    const got_campaign = try store.backend.readAll(t.io, a, "campaign.json", .{});
    defer a.free(got_campaign);
    const got_clears = try store.backend.readAll(t.io, a, "reference_clears.json", .{});
    defer a.free(got_clears);
    try t.expectEqualStrings(campaign_bytes, got_campaign);
    try t.expectEqualStrings(clears_bytes, got_clears);
}
