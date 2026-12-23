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
const toolbar = @import("toolbar.zig");
const palette = @import("palette.zig");
const inspector = @import("inspector.zig");
const status_bar = @import("status_bar.zig");

const UiShell = shell.UiShell;
const EditorView = contract.EditorView;
const colors = theme.colors;

pub const TOP_BAR_HEIGHT = toolbar.TOP_BAR_HEIGHT;
pub const BOTTOM_BAR_HEIGHT = status_bar.BOTTOM_BAR_HEIGHT;
pub const LEFT_PANEL_WIDTH = palette.LEFT_PANEL_WIDTH;
pub const RIGHT_PANEL_WIDTH = inspector.RIGHT_PANEL_WIDTH;

pub fn build(ui: *UiShell, view: EditorView) void {
    if (comptime !app_build_options.enable_editor) return;

    var tracker: inspector.DragTracker = .{
        .was_dragging = view.inspector_dragging,
    };

    clay.open(clay.ElementId.initStatic("editor_root"), .{
        .layout = .{
            .layout_direction = .top_to_bottom,
            .sizing = clay.Sizing.grow_both,
        },
        .background_color = colors.transparent,
    });
    defer clay.close();

    // 1. Top Toolbar
    toolbar.build(ui, view);

    // 2. Middle Row: [Left Palette/Outliner] [playfield_slot] [Right Inspector]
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
            palette.build(ui, view);
        }

        // Transparent center viewport slot sharing `hud.PLAYFIELD_SLOT_ID`
        {
            clay.open(clay.ElementId.initStatic(hud.PLAYFIELD_SLOT_ID), .{
                .layout = .{ .sizing = clay.Sizing.grow_both },
                .background_color = colors.transparent,
            });
            defer clay.close();
        }

        if (view.submode == .edit) {
            inspector.build(ui, view, &tracker);
        }
    }

    // 3. Bottom Status Bar
    status_bar.build(ui, view);

    // Finalize coalesced inspector slider Undo/Redo transaction on drag release
    if (!tracker.any_dragging and view.inspector_dragging) {
        ui.emitEditor(.{ .inspector_drag_state = false });
    }
}

// ============================================================================
// Tests (strictly headless, zero src/editor/ import)
// ============================================================================

const std = @import("std");
const testing = std.testing;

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

    const hole10 = gravity_sniper.course.holeByIndex(10);
    var lvl = try gravity_sniper.level_adapter.holeSpecToLevel(alloc, &hole10);
    defer lvl.deinit(alloc);

    const snap: gravity_sniper.RenderSnapshot = .{};
    const kb = shell.ActionKeyNames.defaults();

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
        .template_hole_index = 10,
        .slot_index = 1,
        .pinned_shot = .{},
        .pinned_outcome = .in_flight,
        .pinned_bounces = 0,
        .pinned_warps = 0,
        .solver_summary = .unchecked,
        .validation_errors = 0,
        .status_text = "Ready",
        .status_is_error = false,
        .inspector_dragging = false,
    };

    // 1. Edit mode with no selection (Level Settings)
    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{}, .{
        .snapshot = &snap,
        .bindings = &kb,
        .editor = ed_view,
    });
    try testing.expectEqual(@as(usize, 0), ui.errorCount());
    try testing.expect(ui.playfieldBox() != null);
    const pf_edit = ui.playfieldBox().?;
    try testing.expect(pf_edit.width > 600.0 and pf_edit.height > 500.0);

    // 2. Edit mode with a moving target selected (Entity Inspector + Motion section)
    ed_view.selected_id = lvl.entities.items[lvl.entities.items.len - 1].id;
    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{}, .{
        .snapshot = &snap,
        .bindings = &kb,
        .editor = ed_view,
    });
    try testing.expectEqual(@as(usize, 0), ui.errorCount());

    // 3. Clicking the PLAYTEST toolbar button emits `.enter_playtest` without mutating state
    const pt_btn = clay.getElementData(clay.ElementId.initStatic("ed_playtest"));
    try testing.expect(pt_btn.found);
    const click_pos: clay.Vector2 = .{
        .x = pt_btn.bounding_box.x + pt_btn.bounding_box.width * 0.5,
        .y = pt_btn.bounding_box.y + pt_btn.bounding_box.height * 0.5,
    };
    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{ .mouse_pos = click_pos, .mouse_released = true }, .{
        .snapshot = &snap,
        .bindings = &kb,
        .editor = ed_view,
    });
    try testing.expectEqual(@as(usize, 1), ui.editorEventsSlice().len);
    try testing.expect(ui.editorEventsSlice()[0] == .enter_playtest);

    // 4. Playtest mode collapses side panels so playfield widens
    ed_view.submode = .playtest;
    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{}, .{
        .snapshot = &snap,
        .bindings = &kb,
        .editor = ed_view,
    });
    try testing.expectEqual(@as(usize, 0), ui.errorCount());
    const pf_play = ui.playfieldBox().?;
    try testing.expect(pf_play.width > pf_edit.width);

    // 5. Floating F3 Perf window on top of Editor mode emits `.toggle_perf` on close click
    const perf_mod = @import("../../perf.zig");
    const perf_win = @import("../perf_window.zig");
    var pm = perf_mod.PerfMetrics.init();
    ed_view.submode = .edit;
    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{}, .{
        .snapshot = &snap,
        .bindings = &kb,
        .perf_metrics = &pm,
        .editor = ed_view,
    });
    const close_btn = clay.getElementData(clay.ElementId.initStatic(perf_win.CLOSE_BTN_ID));
    try testing.expect(close_btn.found);
    const close_pos: clay.Vector2 = .{
        .x = close_btn.bounding_box.x + close_btn.bounding_box.width * 0.5,
        .y = close_btn.bounding_box.y + close_btn.bounding_box.height * 0.5,
    };
    try testing.expect(ui.wantsPointer(close_pos));
    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{ .mouse_pos = close_pos, .mouse_released = true }, .{
        .snapshot = &snap,
        .bindings = &kb,
        .perf_metrics = &pm,
        .editor = ed_view,
    });
    try testing.expectEqual(@as(usize, 1), ui.eventsSlice().len);
    try testing.expect(ui.eventsSlice()[0] == .toggle_perf);
}
