//! Clay Level Editor workspace screen surrounding `playfield_slot`.
//!
//! Strictly read-only against `EditorView` and emits typed `EditorEvent` intents
//! via `UiShell.emitEditor`; never imports `src/editor/` or mutates simulation state.
const app_build_options = @import("app_build_options");
const clay = @import("clay");
const theme = @import("../../theme.zig");
const shell = @import("../../shell.zig");
const hud = @import("../hud.zig");
const contract = @import("../../editor_contract.zig");
const chrome = @import("chrome.zig");
const toolbar = @import("toolbar.zig");
const sidebar = @import("sidebar.zig");
const inspector = @import("inspector.zig");
const status_bar = @import("status_bar.zig");
const browser = @import("browser.zig");
const menu = @import("menu.zig");

const UiShell = shell.UiShell;
const EditorView = contract.EditorView;
const colors = theme.colors;

pub const BrowserState = if (app_build_options.enable_editor) browser.State else struct {};
pub const ChromeState = if (app_build_options.enable_editor) chrome.State else struct {};
pub const RouteContext = chrome.RouteContext;
pub const RoutedInput = chrome.RoutedInput;
pub const TOP_BAR_HEIGHT = toolbar.TOP_BAR_HEIGHT;
pub const BOTTOM_BAR_HEIGHT = status_bar.BOTTOM_BAR_HEIGHT;

/// Applies workspace input policy to one raw frame before the scene sees it.
pub const routeInput = chrome.routeInput;

/// Whether an editor menu currently outranks every other pointer consumer.
pub fn ownsPointer(ui: *const UiShell) bool {
    if (comptime !app_build_options.enable_editor) return false;
    return ui.chrome.ownsPointer();
}

/// Refreshes geometry-dependent chrome state after Clay finishes a frame.
pub fn finishLayout(ui: *UiShell) void {
    if (comptime !app_build_options.enable_editor) return;
    chrome.finishLayout(ui);
}

pub fn build(ui: *UiShell, view: EditorView) void {
    if (comptime !app_build_options.enable_editor) return;

    const externally_suppressed = ui.pointer_suppressed;
    defer ui.setPointerSuppressed(externally_suppressed);

    var tracker: inspector.DragTracker = .{
        .was_dragging = view.inspector_dragging,
    };
    const local_overlay: contract.EditorOverlay = if (view.submode == .edit and !externally_suppressed)
        view.overlay
    else
        .none;
    const modal_open = externally_suppressed or local_overlay != .none;
    // A canvas gesture released over chrome must not also click the widget beneath it.
    const canvas_captured = view.submode == .edit and view.canvas_captured;

    const state = &ui.chrome;
    state.built = true;
    if (modal_open or view.submode == .playtest) state.clearTransient();
    // Read once: a menu closing on this release must still shield the widgets below it.
    const menu_owned = state.ownsPointer();
    const menu_suppressed = modal_open or canvas_captured or state.release_captured;

    clay.open(clay.ElementId.initStatic("editor_root"), .{
        .layout = .{
            .layout_direction = .top_to_bottom,
            .sizing = clay.Sizing.grow_both,
        },
        .background_color = colors.transparent,
    });
    defer clay.close();

    // Suppress workspace chrome beneath a modal overlay, open menu or canvas gesture.
    ui.setPointerSuppressed(modal_open or canvas_captured or menu_owned);

    // 1. Top Toolbar
    toolbar.build(ui, view, menu_suppressed);

    // 2. Middle Row: [Activity Bar] [Left Sidebar] [playfield_slot] [Right Inspector]
    {
        clay.open(clay.ElementId.initStatic("ed_mid_row"), .{
            .layout = .{
                .layout_direction = .left_to_right,
                .sizing = clay.Sizing.grow_both,
            },
            .background_color = colors.transparent,
        });
        defer clay.close();

        if (view.submode == .edit) {
            sidebar.buildActivityBar(ui);
            if (state.left_visible) sidebar.build(ui, view);
        }

        // Transparent center viewport slot sharing `hud.PLAYFIELD_SLOT_ID`
        {
            clay.open(clay.ElementId.initStatic(hud.PLAYFIELD_SLOT_ID), .{
                .layout = .{ .sizing = clay.Sizing.grow_both },
                .background_color = colors.transparent,
            });
            defer clay.close();
        }

        if (view.submode == .edit and state.right_visible) {
            inspector.build(ui, view, &tracker);
        }
    }

    // 3. Bottom Status Bar
    status_bar.build(ui, view);

    // 4. Optional Editor Modal Overlay (Menu or File Browser)
    ui.setPointerSuppressed(externally_suppressed);
    if (local_overlay != .browser) ui.browser = .{};
    switch (local_overlay) {
        .none => {},
        .menu => menu.build(ui, view),
        .browser => browser.build(ui, view),
    }

    // Finalize coalesced inspector slider Undo/Redo transaction on drag release
    if (!modal_open and !tracker.any_dragging and view.inspector_dragging) {
        ui.emitEditor(.{ .inspector_drag_state = false });
    }
}

// ============================================================================
// Tests (strictly headless, zero src/editor/ import)
// ============================================================================

const std = @import("std");
const testing = std.testing;

fn runEditorTestFrame(
    ui: *UiShell,
    surface: shell.LayoutSurface,
    input: shell.UiInput,
    view: shell.UiView,
    ed_view: EditorView,
    settings_overlay: bool,
) void {
    const focus_key: u32 = if (settings_overlay)
        3
    else if (ed_view.submode == .edit and ed_view.overlay == .menu)
        2
    else
        1;
    const Ctx = struct { view: shell.UiView, ed_view: EditorView, settings_overlay: bool };
    ui.runFrame(surface, input, focus_key, view.floatingView(), Ctx{
        .view = view,
        .ed_view = ed_view,
        .settings_overlay = settings_overlay,
    }, struct {
        fn buildLayers(u: *UiShell, c: Ctx) void {
            u.setPointerSuppressed(c.settings_overlay);
            build(u, c.ed_view);
            if (c.settings_overlay) {
                u.setPointerSuppressed(false);
                shell.screens.settings.build(u, c.view);
            }
        }
    }.buildLayers);
}

test "editor screen builds Edit and Playtest Clay layouts from read-only EditorView and emits typed intents" {
    if (comptime !app_build_options.enable_editor) return;

    const ui_fonts = @import("../../fonts.zig");
    const zrend = @import("zrend");
    const zlevel = @import("zlevel_editor");
    const gravity_sniper = @import("gravity_sniper");
    const alloc = testing.allocator;

    var nb = zrend.NullBackend.init(alloc);
    defer nb.deinit();
    const font_tex = try nb.createTexture(.{ .width = 64, .height = 64, .pixels = &.{} });
    defer nb.destroyTexture(font_tex);

    var font_set = try ui_fonts.FontSet.initMonospace(alloc, font_tex, 1.0);
    defer font_set.deinit(alloc, null);
    ui_fonts.setActiveFonts(&font_set);
    defer ui_fonts.setActiveFonts(null);

    var ui = try UiShell.init(alloc, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    const hole10 = gravity_sniper.test_fixtures.holeByIndex(10);
    var lvl = try gravity_sniper.level_adapter.holeSpecToLevel(alloc, &hole10);
    defer lvl.deinit(alloc);

    const snap: gravity_sniper.RenderSnapshot = .{};
    const kb = shell.ActionKeyNames.defaults();

    const sample_levels = [_]contract.BrowserLevelItem{
        .{ .path = "01_black_hole/bh_01_first_pull.level.json", .id = "bh_01_first_pull", .name = "First Pull", .par = 2, .valid = true },
    };

    var ed_view: EditorView = .{
        .submode = .edit,
        .level = &lvl,
        .schema = &gravity_sniper.level_adapter.SCHEMA,
        .tool = .select,
        .selected_id = null,
        .camera = zlevel.core.Camera.initForBounds(lvl.bounds),
        .preview_time = 0.0,
        .preview_playing = false,
        .cursor_world = .{},
        .is_dirty = false,
        .can_undo = false,
        .can_redo = false,
        .playtest_strokes = 0,
        .playtest_par = 4,
        .playtest_cleared = false,
        .active_file_path = "01_black_hole/bh_01_first_pull.level.json",
        .overlay = .none,
        .browser_levels = &sample_levels,
        .pinned_shot = .{},
        .pinned_outcome = .in_flight,
        .pinned_bounces = 0,
        .pinned_warps = 0,
        .solver_summary = .unchecked,
        .solver_progress_pct = 0,
        .validation_errors = 0,
        .status_text = "Ready",
        .status_is_error = false,
        .inspector_dragging = false,
    };

    // 1. Edit mode with no selection (Level Settings)
    runEditorTestFrame(&ui, .{ .width = 1280, .height = 800 }, .{}, .{ .snapshot = &snap, .bindings = &kb }, ed_view, false);
    try testing.expectEqual(@as(usize, 0), ui.errorCount());
    try testing.expect(ui.playfieldBox() != null);
    const pf_edit = ui.playfieldBox().?;
    try testing.expect(pf_edit.width > 600.0 and pf_edit.height > 500.0);

    // 2. Edit mode with a moving target selected (Entity Inspector + Motion section)
    const last_id = lvl.entities.items[lvl.entities.items.len - 1].id;
    ed_view.selected_id = last_id;
    ed_view.selected_ids = &.{last_id};
    runEditorTestFrame(&ui, .{ .width = 1280, .height = 800 }, .{}, .{ .snapshot = &snap, .bindings = &kb }, ed_view, false);
    try testing.expectEqual(@as(usize, 0), ui.errorCount());

    // 3. Clicking the PLAYTEST toolbar button emits `.enter_playtest` without mutating state
    const pt_btn = clay.getElementData(clay.ElementId.initStatic("ed_playtest"));
    try testing.expect(pt_btn.found);
    const click_pos: clay.Vector2 = .{
        .x = pt_btn.bounding_box.x + pt_btn.bounding_box.width * 0.5,
        .y = pt_btn.bounding_box.y + pt_btn.bounding_box.height * 0.5,
    };
    runEditorTestFrame(&ui, .{ .width = 1280, .height = 800 }, .{ .mouse_pos = click_pos, .mouse_released = true }, .{ .snapshot = &snap, .bindings = &kb }, ed_view, false);
    try testing.expectEqual(@as(usize, 1), ui.editorEventsSlice().len);
    try testing.expect(ui.editorEventsSlice()[0] == .enter_playtest);

    // 4. Playtest mode collapses side panels so playfield widens, and shows SAVE CLEAR / SAVED on hole clear
    ed_view.submode = .playtest;
    runEditorTestFrame(&ui, .{ .width = 1280, .height = 800 }, .{}, .{ .snapshot = &snap, .bindings = &kb }, ed_view, false);
    try testing.expectEqual(@as(usize, 0), ui.errorCount());
    const pf_play = ui.playfieldBox().?;
    try testing.expect(pf_play.width > pf_edit.width);
    try testing.expect(!clay.getElementData(clay.ElementId.initStatic("ed_pt_save_clear")).found);

    // Once cleared on a saved level, SAVE CLEAR appears and emits `.save_reference_clear`.
    ed_view.playtest_cleared = true;
    ed_view.playtest_strokes = 1;
    runEditorTestFrame(&ui, .{ .width = 1280, .height = 800 }, .{}, .{ .snapshot = &snap, .bindings = &kb }, ed_view, false);
    try testing.expect(!clay.getElementData(clay.ElementId.initStatic("ed_pt_save_clear")).found);
    ed_view.playtest_can_save_clear = true;
    ed_view.playtest_clear_saved = false;
    runEditorTestFrame(&ui, .{ .width = 1280, .height = 800 }, .{}, .{ .snapshot = &snap, .bindings = &kb }, ed_view, false);
    try testing.expectEqual(@as(usize, 0), ui.errorCount());
    const save_clear_btn = clay.getElementData(clay.ElementId.initStatic("ed_pt_save_clear"));
    try testing.expect(save_clear_btn.found);
    runEditorTestFrame(&ui, .{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{
            .x = save_clear_btn.bounding_box.x + save_clear_btn.bounding_box.width * 0.5,
            .y = save_clear_btn.bounding_box.y + save_clear_btn.bounding_box.height * 0.5,
        },
        .mouse_released = true,
    }, .{ .snapshot = &snap, .bindings = &kb }, ed_view, false);
    try testing.expectEqual(@as(usize, 1), ui.editorEventsSlice().len);
    try testing.expect(ui.editorEventsSlice()[0] == .save_reference_clear);

    // After persistence, SAVED state lays out cleanly with zero errors.
    ed_view.playtest_clear_saved = true;
    runEditorTestFrame(&ui, .{ .width = 1280, .height = 800 }, .{}, .{ .snapshot = &snap, .bindings = &kb }, ed_view, false);
    try testing.expectEqual(@as(usize, 0), ui.errorCount());
    try testing.expect(clay.getElementData(clay.ElementId.initStatic("ed_pt_save_clear")).found);
    ed_view.playtest_cleared = false;
    ed_view.playtest_can_save_clear = false;
    ed_view.playtest_clear_saved = false;

    // 5. While solving, toolbar switches SOLVE? to CANCEL and emits `.cancel_solvable`
    ed_view.submode = .edit;
    ed_view.solver_summary = .solving;
    ed_view.solver_progress_pct = 42;
    runEditorTestFrame(&ui, .{ .width = 1280, .height = 800 }, .{}, .{ .snapshot = &snap, .bindings = &kb }, ed_view, false);
    try testing.expectEqual(@as(usize, 0), ui.errorCount());
    const cancel_btn = clay.getElementData(clay.ElementId.initStatic("ed_solve"));
    try testing.expect(cancel_btn.found);
    const cancel_pos: clay.Vector2 = .{
        .x = cancel_btn.bounding_box.x + cancel_btn.bounding_box.width * 0.5,
        .y = cancel_btn.bounding_box.y + cancel_btn.bounding_box.height * 0.5,
    };
    runEditorTestFrame(&ui, .{ .width = 1280, .height = 800 }, .{ .mouse_pos = cancel_pos, .mouse_released = true }, .{ .snapshot = &snap, .bindings = &kb }, ed_view, false);
    try testing.expectEqual(@as(usize, 1), ui.editorEventsSlice().len);
    try testing.expect(ui.editorEventsSlice()[0] == .cancel_solvable);
    ed_view.solver_summary = .unchecked;
    ed_view.solver_progress_pct = 0;

    // 6. File Browser modal lays out cleanly and clicking a file emits `.open_level`
    ed_view.overlay = .browser;
    runEditorTestFrame(&ui, .{ .width = 1280, .height = 800 }, .{}, .{ .snapshot = &snap, .bindings = &kb }, ed_view, false);
    try testing.expectEqual(@as(usize, 0), ui.errorCount());
    const open_btn = clay.getElementData(clay.ElementId.initIndex("ed_br_open", 0));
    try testing.expect(open_btn.found);
    runEditorTestFrame(&ui, .{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{
            .x = open_btn.bounding_box.x + open_btn.bounding_box.width * 0.5,
            .y = open_btn.bounding_box.y + open_btn.bounding_box.height * 0.5,
        },
        .mouse_released = true,
    }, .{ .snapshot = &snap, .bindings = &kb }, ed_view, false);
    try testing.expectEqual(@as(usize, 1), ui.editorEventsSlice().len);
    try testing.expect(ui.editorEventsSlice()[0] == .open_level);
    ed_view.overlay = .none;

    // 7. Floating F3 Perf window on top of Editor mode emits `.toggle_perf` on close click
    const perf_mod = @import("../../perf.zig");
    const perf_win = @import("../perf_window.zig");
    var pm = perf_mod.PerfMetrics.init();
    ed_view.submode = .edit;
    runEditorTestFrame(&ui, .{ .width = 1280, .height = 800 }, .{}, .{
        .snapshot = &snap,
        .bindings = &kb,
        .perf_metrics = &pm,
    }, ed_view, false);
    const close_btn = clay.getElementData(clay.ElementId.initStatic(perf_win.CLOSE_BTN_ID));
    try testing.expect(close_btn.found);
    const close_pos: clay.Vector2 = .{
        .x = close_btn.bounding_box.x + close_btn.bounding_box.width * 0.5,
        .y = close_btn.bounding_box.y + close_btn.bounding_box.height * 0.5,
    };
    try testing.expect(ui.wantsPointer(close_pos));
    runEditorTestFrame(&ui, .{ .width = 1280, .height = 800 }, .{ .mouse_pos = close_pos, .mouse_released = true }, .{
        .snapshot = &snap,
        .bindings = &kb,
        .perf_metrics = &pm,
    }, ed_view, false);
    try testing.expectEqual(@as(usize, 1), ui.eventsSlice().len);
    try testing.expect(ui.eventsSlice()[0] == .toggle_perf);
}

test "editor browser modal blocks click-through to underlying toolbar, palette, and inspector" {
    if (comptime !app_build_options.enable_editor) return;

    const ui_fonts = @import("../../fonts.zig");
    const zrend = @import("zrend");
    const zlevel = @import("zlevel_editor");
    const gravity_sniper = @import("gravity_sniper");
    const alloc = testing.allocator;

    var nb = zrend.NullBackend.init(alloc);
    defer nb.deinit();
    const font_tex = try nb.createTexture(.{ .width = 64, .height = 64, .pixels = &.{} });
    defer nb.destroyTexture(font_tex);

    var font_set = try ui_fonts.FontSet.initMonospace(alloc, font_tex, 1.0);
    defer font_set.deinit(alloc, null);
    ui_fonts.setActiveFonts(&font_set);
    defer ui_fonts.setActiveFonts(null);

    var ui = try UiShell.init(alloc, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    const hole10 = gravity_sniper.test_fixtures.holeByIndex(10);
    var lvl = try gravity_sniper.level_adapter.holeSpecToLevel(alloc, &hole10);
    defer lvl.deinit(alloc);

    const snap: gravity_sniper.RenderSnapshot = .{};
    const kb = shell.ActionKeyNames.defaults();

    const sample_levels = [_]contract.BrowserLevelItem{
        .{ .path = "01_black_hole/bh_01_first_pull.level.json", .id = "bh_01_first_pull", .name = "First Pull", .par = 2, .valid = true },
    };

    const ed_view: EditorView = .{
        .submode = .edit,
        .level = &lvl,
        .schema = &gravity_sniper.level_adapter.SCHEMA,
        .tool = .select,
        .selected_id = lvl.entities.items[0].id,
        .selected_ids = &.{lvl.entities.items[0].id},
        .camera = zlevel.core.Camera.initForBounds(lvl.bounds),
        .preview_time = 0.0,
        .preview_playing = false,
        .cursor_world = .{},
        .is_dirty = false,
        .can_undo = false,
        .can_redo = false,
        .playtest_strokes = 0,
        .playtest_par = 4,
        .playtest_cleared = false,
        .active_file_path = "01_black_hole/bh_01_first_pull.level.json",
        .overlay = .browser,
        .browser_levels = &sample_levels,
        .pinned_shot = .{},
        .pinned_outcome = .in_flight,
        .pinned_bounces = 0,
        .pinned_warps = 0,
        .solver_summary = .unchecked,
        .solver_progress_pct = 0,
        .validation_errors = 0,
        .status_text = "Ready",
        .status_is_error = false,
        .inspector_dragging = false,
    };

    // Frame 1: lay out editor workspace with browser modal open
    runEditorTestFrame(&ui, .{ .width = 1280, .height = 800 }, .{}, .{ .snapshot = &snap, .bindings = &kb }, ed_view, false);
    try testing.expectEqual(@as(usize, 0), ui.errorCount());

    const pt_btn = clay.getElementData(clay.ElementId.initStatic("ed_playtest"));
    const sel_btn = clay.getElementData(clay.ElementId.initStatic("ed_tool_select"));
    const pos_y_slider = clay.getElementData(clay.ElementId.initStatic("ed_pos_y"));
    const open_btn = clay.getElementData(clay.ElementId.initIndex("ed_br_open", 0));
    try testing.expect(pt_btn.found);
    try testing.expect(sel_btn.found);
    try testing.expect(pos_y_slider.found);
    try testing.expect(open_btn.found);

    // Clicking directly over underlying toolbar PLAYTEST emits no events
    runEditorTestFrame(&ui, .{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{
            .x = pt_btn.bounding_box.x + pt_btn.bounding_box.width * 0.5,
            .y = pt_btn.bounding_box.y + pt_btn.bounding_box.height * 0.5,
        },
        .mouse_released = true,
    }, .{ .snapshot = &snap, .bindings = &kb }, ed_view, false);
    try testing.expectEqual(@as(usize, 0), ui.editorEventsSlice().len);

    // Clicking directly over underlying palette Select emits no events
    runEditorTestFrame(&ui, .{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{
            .x = sel_btn.bounding_box.x + sel_btn.bounding_box.width * 0.5,
            .y = sel_btn.bounding_box.y + sel_btn.bounding_box.height * 0.5,
        },
        .mouse_released = true,
    }, .{ .snapshot = &snap, .bindings = &kb }, ed_view, false);
    try testing.expectEqual(@as(usize, 0), ui.editorEventsSlice().len);

    // Pressing directly over underlying inspector slider cannot start dragging or emit events
    runEditorTestFrame(&ui, .{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{
            .x = pos_y_slider.bounding_box.x + pos_y_slider.bounding_box.width * 0.5,
            .y = pos_y_slider.bounding_box.y + pos_y_slider.bounding_box.height * 0.5,
        },
        .mouse_pressed = true,
        .mouse_down = true,
    }, .{ .snapshot = &snap, .bindings = &kb }, ed_view, false);
    try testing.expect(!ui.isAnyDragging());
    try testing.expectEqual(@as(usize, 0), ui.editorEventsSlice().len);

    // Clicking inside the browser modal still emits `.open_level` cleanly
    runEditorTestFrame(&ui, .{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{
            .x = open_btn.bounding_box.x + open_btn.bounding_box.width * 0.5,
            .y = open_btn.bounding_box.y + open_btn.bounding_box.height * 0.5,
        },
        .mouse_released = true,
    }, .{ .snapshot = &snap, .bindings = &kb }, ed_view, false);
    try testing.expectEqual(@as(usize, 1), ui.editorEventsSlice().len);
    try testing.expect(ui.editorEventsSlice()[0] == .open_level);
}

test "editor menu modal blocks workspace click-through, supports keyboard focus, emits actions, and yields to Settings" {
    if (comptime !app_build_options.enable_editor) return;

    const ui_fonts = @import("../../fonts.zig");
    const zrend = @import("zrend");
    const zlevel = @import("zlevel_editor");
    const gravity_sniper = @import("gravity_sniper");
    const alloc = testing.allocator;

    var nb = zrend.NullBackend.init(alloc);
    defer nb.deinit();
    const font_tex = try nb.createTexture(.{ .width = 64, .height = 64, .pixels = &.{} });
    defer nb.destroyTexture(font_tex);

    var font_set = try ui_fonts.FontSet.initMonospace(alloc, font_tex, 1.0);
    defer font_set.deinit(alloc, null);
    ui_fonts.setActiveFonts(&font_set);
    defer ui_fonts.setActiveFonts(null);

    var ui = try UiShell.init(alloc, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    const hole10 = gravity_sniper.test_fixtures.holeByIndex(10);
    var lvl = try gravity_sniper.level_adapter.holeSpecToLevel(alloc, &hole10);
    defer lvl.deinit(alloc);

    const snap: gravity_sniper.RenderSnapshot = .{};
    const kb = shell.ActionKeyNames.defaults();

    const ed_view: EditorView = .{
        .submode = .edit,
        .level = &lvl,
        .schema = &gravity_sniper.level_adapter.SCHEMA,
        .tool = .select,
        .selected_id = null,
        .camera = zlevel.core.Camera.initForBounds(lvl.bounds),
        .preview_time = 0.0,
        .preview_playing = false,
        .cursor_world = .{},
        .is_dirty = true,
        .can_undo = false,
        .can_redo = false,
        .playtest_strokes = 0,
        .playtest_par = 4,
        .playtest_cleared = false,
        .active_file_path = "01_black_hole/bh_01_first_pull.level.json",
        .overlay = .menu,
        .pinned_shot = .{},
        .pinned_outcome = .in_flight,
        .pinned_bounces = 0,
        .pinned_warps = 0,
        .solver_summary = .unchecked,
        .solver_progress_pct = 0,
        .validation_errors = 0,
        .status_text = "Ready",
        .status_is_error = false,
        .inspector_dragging = false,
    };

    // Frame 1: Editor Menu lays out cleanly and focuses Resume by default
    runEditorTestFrame(&ui, .{ .width = 1280, .height = 800 }, .{}, .{ .snapshot = &snap, .bindings = &kb }, ed_view, false);
    try testing.expectEqual(@as(usize, 0), ui.errorCount());
    try testing.expect(clay.getElementData(clay.ElementId.initStatic("ed_menu_card")).found);
    try testing.expect(ui.isFocused(clay.ElementId.initStatic("ed_menu_resume")));

    // Click over underlying toolbar PLAYTEST is blocked
    const pt_btn = clay.getElementData(clay.ElementId.initStatic("ed_playtest"));
    try testing.expect(pt_btn.found);
    runEditorTestFrame(&ui, .{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{
            .x = pt_btn.bounding_box.x + pt_btn.bounding_box.width * 0.5,
            .y = pt_btn.bounding_box.y + pt_btn.bounding_box.height * 0.5,
        },
        .mouse_released = true,
    }, .{ .snapshot = &snap, .bindings = &kb }, ed_view, false);
    try testing.expectEqual(@as(usize, 0), ui.editorEventsSlice().len);
    try testing.expectEqual(@as(usize, 0), ui.eventsSlice().len);

    // Keyboard activation on focused Resume emits `.close_menu`
    runEditorTestFrame(&ui, .{ .width = 1280, .height = 800 }, .{ .nav = .{ .activate = true } }, .{ .snapshot = &snap, .bindings = &kb }, ed_view, false);
    try testing.expectEqual(@as(usize, 1), ui.editorEventsSlice().len);
    try testing.expect(ui.editorEventsSlice()[0] == .close_menu);

    // Clicking Save, Files, Main Menu emit EditorEvents; Settings and Quit emit UiEvents
    const ed_clicks = .{
        .{ "ed_menu_save", std.meta.Tag(contract.EditorEvent).save_level },
        .{ "ed_menu_files", std.meta.Tag(contract.EditorEvent).toggle_browser },
        .{ "ed_menu_title", std.meta.Tag(contract.EditorEvent).exit_editor },
    };
    inline for (ed_clicks) |pair| {
        const box = clay.getElementData(clay.ElementId.initStatic(pair[0])).bounding_box;
        runEditorTestFrame(&ui, .{ .width = 1280, .height = 800 }, .{
            .mouse_pos = .{ .x = box.x + box.width * 0.5, .y = box.y + box.height * 0.5 },
            .mouse_released = true,
        }, .{ .snapshot = &snap, .bindings = &kb }, ed_view, false);
        try testing.expectEqual(@as(usize, 1), ui.editorEventsSlice().len);
        try testing.expectEqual(pair[1], std.meta.activeTag(ui.editorEventsSlice()[0]));
    }

    const ui_clicks = .{
        .{ "ed_menu_settings", std.meta.Tag(shell.UiEvent).open_settings },
        .{ "ed_menu_quit", std.meta.Tag(shell.UiEvent).quit_game },
    };
    inline for (ui_clicks) |pair| {
        const box = clay.getElementData(clay.ElementId.initStatic(pair[0])).bounding_box;
        runEditorTestFrame(&ui, .{ .width = 1280, .height = 800 }, .{
            .mouse_pos = .{ .x = box.x + box.width * 0.5, .y = box.y + box.height * 0.5 },
            .mouse_released = true,
        }, .{ .snapshot = &snap, .bindings = &kb }, ed_view, false);
        try testing.expectEqual(@as(usize, 1), ui.eventsSlice().len);
        try testing.expectEqual(pair[1], std.meta.activeTag(ui.eventsSlice()[0]));
    }

    // When a Settings overlay layer is stacked above Editor, Settings renders cleanly and suppresses Editor Menu card
    runEditorTestFrame(&ui, .{ .width = 1280, .height = 800 }, .{}, .{ .snapshot = &snap, .bindings = &kb }, ed_view, true);
    try testing.expectEqual(@as(usize, 0), ui.errorCount());
    try testing.expect(clay.getElementData(clay.ElementId.initStatic("settings_card")).found);
    try testing.expect(!ui.isFocused(clay.ElementId.initStatic("ed_menu_resume")));
    const menu_card_id = clay.ElementId.initStatic("ed_menu_card").id;
    const menu_backdrop_id = clay.ElementId.initStatic("ed_menu_backdrop").id;
    for (ui.renderCommands()) |cmd| {
        try testing.expect(cmd.id != menu_card_id);
        try testing.expect(cmd.id != menu_backdrop_id);
    }

    const back_box = clay.getElementData(clay.ElementId.initStatic("settings_back")).bounding_box;
    runEditorTestFrame(&ui, .{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{ .x = back_box.x + back_box.width * 0.5, .y = back_box.y + back_box.height * 0.5 },
        .mouse_released = true,
    }, .{ .snapshot = &snap, .bindings = &kb }, ed_view, true);
    try testing.expectEqual(@as(usize, 1), ui.eventsSlice().len);
    try testing.expectEqual(shell.UiEvent.close_settings, ui.eventsSlice()[0]);
}

/// Checks the current frame's draw list for an element with a visible background or custom
/// payload. Clay element data outlives removed elements, so it cannot prove absence.
fn isRendered(ui: *const UiShell, comptime id_label: []const u8) bool {
    const id = clay.ElementId.initStatic(id_label).id;
    for (ui.renderCommands()) |cmd| {
        if (cmd.id == id) return true;
    }
    return false;
}

test "selection summary, alignment, start phase capture and canvas capture emit only typed intents" {
    if (comptime !app_build_options.enable_editor) return;

    const ui_fonts = @import("../../fonts.zig");
    const zrend = @import("zrend");
    const zlevel = @import("zlevel_editor");
    const gravity_sniper = @import("gravity_sniper");
    const alloc = testing.allocator;

    var nb = zrend.NullBackend.init(alloc);
    defer nb.deinit();
    const font_tex = try nb.createTexture(.{ .width = 64, .height = 64, .pixels = &.{} });
    defer nb.destroyTexture(font_tex);
    var font_set = try ui_fonts.FontSet.initMonospace(alloc, font_tex, 1.0);
    defer font_set.deinit(alloc, null);
    ui_fonts.setActiveFonts(&font_set);
    defer ui_fonts.setActiveFonts(null);
    var ui = try UiShell.init(alloc, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    const hole10 = gravity_sniper.test_fixtures.holeByIndex(10);
    var lvl = try gravity_sniper.level_adapter.holeSpecToLevel(alloc, &hole10);
    defer lvl.deinit(alloc);
    const snap: gravity_sniper.RenderSnapshot = .{};
    const kb = shell.ActionKeyNames.defaults();
    const view: shell.UiView = .{ .snapshot = &snap, .bindings = &kb };
    const surface: shell.LayoutSurface = .{ .width = 1280, .height = 800 };

    var all_ids: [64]zlevel.format.EntityId = undefined;
    for (lvl.entities.items, 0..) |*e, i| all_ids[i] = e.id;
    const count = lvl.entities.items.len;

    var ed_view: EditorView = .{
        .submode = .edit,
        .level = &lvl,
        .schema = &gravity_sniper.level_adapter.SCHEMA,
        .tool = .select,
        .selected_id = all_ids[count - 1],
        .selected_ids = all_ids[0..count],
        .camera = zlevel.core.Camera.initForBounds(lvl.bounds),
        .preview_time = 0.0,
        .preview_playing = false,
        .cursor_world = .{},
        .is_dirty = false,
        .can_undo = false,
        .can_redo = false,
        .playtest_strokes = 0,
        .playtest_par = 4,
        .playtest_cleared = false,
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
    };

    // Many selected: the summary replaces entity controls and each button emits one intent.
    runEditorTestFrame(&ui, surface, .{}, view, ed_view, false);
    try testing.expectEqual(@as(usize, 0), ui.errorCount());
    try testing.expect(isRendered(&ui, "ed_sel_del") and !isRendered(&ui, "ed_pos_y"));
    const panel = clay.getElementData(clay.ElementId.initStatic("ed_right_panel")).bounding_box;
    const Alignment = zlevel.core.Alignment;
    const buttons = .{
        .{ "ed_sel_copy", contract.EditorEvent{ .copy_selected = {} } },
        .{ "ed_sel_dup", contract.EditorEvent{ .duplicate_selected = {} } },
        .{ "ed_sel_del", contract.EditorEvent{ .delete_selected = {} } },
        .{ "ed_al_left", contract.EditorEvent{ .align_selected = Alignment.left } },
        .{ "ed_al_cx", contract.EditorEvent{ .align_selected = Alignment.center_x } },
        .{ "ed_al_right", contract.EditorEvent{ .align_selected = Alignment.right } },
        .{ "ed_al_top", contract.EditorEvent{ .align_selected = Alignment.top } },
        .{ "ed_al_cy", contract.EditorEvent{ .align_selected = Alignment.center_y } },
        .{ "ed_al_bottom", contract.EditorEvent{ .align_selected = Alignment.bottom } },
    };
    inline for (buttons) |pair| {
        const box = clay.getElementData(clay.ElementId.initStatic(pair[0])).bounding_box;
        try testing.expect(box.x >= panel.x and box.x + box.width <= panel.x + panel.width);
        const click: shell.UiInput = .{
            .mouse_pos = .{ .x = box.x + box.width * 0.5, .y = box.y + box.height * 0.5 },
            .mouse_released = true,
        };
        runEditorTestFrame(&ui, surface, click, view, ed_view, false);
        try testing.expectEqual(@as(usize, 1), ui.editorEventsSlice().len);
        try testing.expect(std.meta.eql(pair[1], ui.editorEventsSlice()[0]));

        // The same click ending a canvas gesture is ignored.
        ed_view.canvas_captured = true;
        runEditorTestFrame(&ui, surface, click, view, ed_view, false);
        try testing.expectEqual(@as(usize, 0), ui.editorEventsSlice().len);
        ed_view.canvas_captured = false;
    }

    // None selected: neither the summary nor the entity inspector is present.
    ed_view.selected_id = null;
    ed_view.selected_ids = &.{};
    runEditorTestFrame(&ui, surface, .{}, view, ed_view, false);
    try testing.expect(!isRendered(&ui, "ed_sel_del"));
    try testing.expect(isRendered(&ui, "ed_grid_step"));

    // One selected: the phase slider keeps one uninterrupted capture for either motion.
    ui.chrome.collapsed.insert(.pinned_shot);
    const target = &lvl.entities.items[count - 1];
    ed_view.selected_id = target.id;
    ed_view.selected_ids = all_ids[count - 1 .. count];
    runEditorTestFrame(&ui, surface, .{}, view, ed_view, false);
    try testing.expect(isRendered(&ui, "ed_pos_y") and !isRendered(&ui, "ed_sel_del"));
    for ([_]zlevel.format.MotionSpec{
        .{ .patrol = .{ .dx = 0.0, .dy = 80.0, .freq_hz = 0.2, .phase = 0.0 } },
        .{ .orbit = .{ .radius = 60.0, .angular_vel = 1.0, .phase = 0.0 } },
    }) |motion| {
        target.motion = motion;
        ed_view.inspector_dragging = false;
        runEditorTestFrame(&ui, surface, .{}, view, ed_view, false);
        const track = clay.getElementData(clay.ElementId.initStatic("ed_mot_phase"));
        try testing.expect(track.found);
        const box = track.bounding_box;
        const mid_y = box.y + box.height * 0.5;

        runEditorTestFrame(&ui, surface, .{
            .mouse_pos = .{ .x = box.x + box.width * 0.5, .y = mid_y },
            .mouse_pressed = true,
            .mouse_down = true,
        }, view, ed_view, false);
        try testing.expectEqual(@as(usize, 2), ui.editorEventsSlice().len);
        try testing.expect(ui.editorEventsSlice()[0].inspector_drag_state);
        try testing.expectApproxEqAbs(@as(f32, 180.0), ui.editorEventsSlice()[1].set_selected_start_phase_deg, 1e-2);

        // The far right reads 360 even though the stored phase normalizes back to zero.
        ed_view.inspector_dragging = true;
        for (0..2) |_| {
            runEditorTestFrame(&ui, surface, .{
                .mouse_pos = .{ .x = box.x + box.width + 40.0, .y = mid_y },
                .mouse_down = true,
            }, view, ed_view, false);
            try testing.expectEqual(@as(usize, 1), ui.editorEventsSlice().len);
            try testing.expectApproxEqAbs(@as(f32, 360.0), ui.editorEventsSlice()[0].set_selected_start_phase_deg, 1e-2);
        }
        runEditorTestFrame(&ui, surface, .{ .mouse_pos = .{ .x = box.x, .y = mid_y }, .mouse_released = true }, view, ed_view, false);
        try testing.expectEqual(@as(usize, 1), ui.editorEventsSlice().len);
        try testing.expect(!ui.editorEventsSlice()[0].inspector_drag_state);
    }
}
