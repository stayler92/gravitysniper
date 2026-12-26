//! Screen-level headless Clay integration tests (floating tool windows,
//! logical-to-physical scaling, Settings tabs, and `UiFeedback`).
const std = @import("std");
const clay = @import("clay");
const gravity_sniper = @import("gravity_sniper");

const ui_audio = @import("audio.zig");
const ui_display = @import("display.zig");
const ui_fonts = @import("fonts.zig");
const perf = @import("perf.zig");
const shell = @import("shell.zig");
const widgets = @import("widgets.zig");
const gravity_window = @import("screens/gravity_window.zig");
const perf_window = @import("screens/perf_window.zig");

const types = gravity_sniper.types;
const RenderSnapshot = gravity_sniper.RenderSnapshot;
const UiShell = shell.UiShell;
const UiEvent = shell.UiEvent;
const ActionKeyNames = shell.ActionKeyNames;

const testing = std.testing;

const LayerKind = enum(u32) {
    hud_only = 1,
    title = 2,
    settings = 3,
    pause_over_hud = 4,
};

fn runLayerFrame(
    ui: *UiShell,
    surface: shell.LayoutSurface,
    input: shell.UiInput,
    kind: LayerKind,
    view: shell.UiView,
) void {
    const Ctx = struct { kind: LayerKind, view: shell.UiView };
    ui.runFrame(surface, input, @intFromEnum(kind), view.floatingView(), Ctx{
        .kind = kind,
        .view = view,
    }, struct {
        fn build(u: *UiShell, c: Ctx) void {
            switch (c.kind) {
                .hud_only => shell.screens.hud.build(u, c.view),
                .title => {
                    shell.screens.hud.build(u, c.view);
                    shell.screens.title.build(u, c.view);
                },
                .settings => {
                    u.setPointerSuppressed(true);
                    shell.screens.hud.build(u, c.view);
                    u.setPointerSuppressed(false);
                    shell.screens.settings.build(u, c.view);
                },
                .pause_over_hud => {
                    u.setPointerSuppressed(true);
                    shell.screens.hud.build(u, c.view);
                    u.setPointerSuppressed(false);
                    shell.screens.pause.build(u, c.view);
                },
            }
        }
    }.build);
}

test "UiShell layered suppression blocks clicks on underlying HUD behind PauseOverlay" {
    var ui = try UiShell.init(testing.allocator, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    const kb = ActionKeyNames.defaults();
    const snap: RenderSnapshot = .{ .phase = .playing };
    const view: shell.UiView = .{ .snapshot = &snap, .bindings = &kb, .hint_mode = .pause };

    runLayerFrame(&ui, .{ .width = 1280, .height = 800 }, .{}, .pause_over_hud, view);
    try testing.expectEqual(@as(usize, 0), ui.errorCount());

    const hud_settings = clay.getElementData(clay.ElementId.initStatic("hud_btn_settings"));
    const hud_pause = clay.getElementData(clay.ElementId.initStatic("hud_btn_pause"));
    const pause_resume = clay.getElementData(clay.ElementId.initStatic("pause_resume"));
    try testing.expect(hud_settings.found and hud_pause.found and pause_resume.found);

    // Clicking directly over underlying HUD Settings button behind Pause emits nothing.
    runLayerFrame(&ui, .{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{
            .x = hud_settings.bounding_box.x + hud_settings.bounding_box.width * 0.5,
            .y = hud_settings.bounding_box.y + hud_settings.bounding_box.height * 0.5,
        },
        .mouse_released = true,
    }, .pause_over_hud, view);
    try testing.expectEqual(@as(usize, 0), ui.eventsSlice().len);

    // Clicking PauseOverlay's Resume button emits `.toggle_pause`.
    runLayerFrame(&ui, .{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{
            .x = pause_resume.bounding_box.x + pause_resume.bounding_box.width * 0.5,
            .y = pause_resume.bounding_box.y + pause_resume.bounding_box.height * 0.5,
        },
        .mouse_released = true,
    }, .pause_over_hud, view);
    try testing.expectEqual(@as(usize, 1), ui.eventsSlice().len);
    try testing.expectEqual(UiEvent.toggle_pause, ui.eventsSlice()[0]);
}

test "PerfWindow - lays out cleanly, drags via title bar, clamps on resize, and closes cleanly" {
    var ui = try UiShell.init(testing.allocator, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    const kb = ActionKeyNames.defaults();
    const snap: RenderSnapshot = .{
        .phase = .playing,
    };
    var pm = perf.PerfMetrics.init();
    for (0..40) |i| {
        pm.record(.{
            .frame_ms = 4.17 + @as(f32, @floatFromInt(i % 5)) * 0.5,
            .sim_ms = 0.25,
            .vfx_ms = 0.12,
            .ui_ms = 0.30,
            .render_ms = 0.85,
        });
    }

    // Pass 1: open perf window; verify layout, zero errors, and zero focusables stolen.
    runLayerFrame(&ui, .{ .width = 1280, .height = 800 }, .{}, .hud_only, .{
        .snapshot = &snap,
        .bindings = &kb,
        .fps = 240,
        .perf_metrics = &pm,
    });
    try testing.expectEqual(@as(usize, 0), ui.errorCount());
    try testing.expectEqual(@as(usize, 0), ui.focus.count);

    const win0 = clay.getElementData(clay.ElementId.initStatic(perf_window.WINDOW_ID));
    const title_bar = clay.getElementData(clay.ElementId.initStatic(perf_window.TITLE_BAR_ID));
    const close_btn = clay.getElementData(clay.ElementId.initStatic(perf_window.CLOSE_BTN_ID));
    const graph_box = clay.getElementData(clay.ElementId.initStatic(perf_window.GRAPH_ID));
    try testing.expect(win0.found and title_bar.found and close_btn.found and graph_box.found);
    try testing.expectApproxEqAbs(perf_window.WINDOW_WIDTH, win0.bounding_box.width, 1.0);
    try testing.expect(graph_box.bounding_box.height >= 70.0);

    // Pass 2: press on title bar (left side, away from close button) -> starts dragging.
    const grab_x = title_bar.bounding_box.x + 40.0;
    const grab_y = title_bar.bounding_box.y + title_bar.bounding_box.height * 0.5;
    runLayerFrame(&ui, .{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{ .x = grab_x, .y = grab_y },
        .mouse_pressed = true,
        .mouse_down = true,
    }, .hud_only, .{ .snapshot = &snap, .bindings = &kb, .perf_metrics = &pm });
    try testing.expect(ui.isDraggingElement(clay.ElementId.initStatic(perf_window.TITLE_BAR_ID)));

    // Pass 3: drag left by 200px and down by 120px.
    runLayerFrame(&ui, .{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{ .x = grab_x - 200.0, .y = grab_y + 120.0 },
        .mouse_down = true,
    }, .hud_only, .{ .snapshot = &snap, .bindings = &kb, .perf_metrics = &pm });
    const win1 = clay.getElementData(clay.ElementId.initStatic(perf_window.WINDOW_ID));
    try testing.expectApproxEqAbs(win0.bounding_box.x - 200.0, win1.bounding_box.x, 1.5);
    try testing.expectApproxEqAbs(win0.bounding_box.y + 120.0, win1.bounding_box.y, 1.5);

    // Pass 4: release mouse -> drag stops; resize smaller -> clamps inside screen.
    runLayerFrame(&ui, .{ .width = 640, .height = 480 }, .{
        .mouse_pos = .{ .x = grab_x - 200.0, .y = grab_y + 120.0 },
        .mouse_released = true,
    }, .hud_only, .{ .snapshot = &snap, .bindings = &kb, .perf_metrics = &pm });
    try testing.expect(!ui.isAnyDragging());
    const win2 = clay.getElementData(clay.ElementId.initStatic(perf_window.WINDOW_ID));
    try testing.expect(win2.bounding_box.x >= 0.0);
    try testing.expect(win2.bounding_box.x + win2.bounding_box.width <= 640.5);

    // Pass 5: click close button -> emits `.toggle_perf`.
    const close2 = clay.getElementData(clay.ElementId.initStatic(perf_window.CLOSE_BTN_ID)).bounding_box;
    runLayerFrame(&ui, .{ .width = 640, .height = 480 }, .{
        .mouse_pos = .{ .x = close2.x + close2.width * 0.5, .y = close2.y + close2.height * 0.5 },
        .mouse_released = true,
    }, .hud_only, .{ .snapshot = &snap, .bindings = &kb, .perf_metrics = &pm });
    try testing.expectEqual(@as(usize, 1), ui.eventsSlice().len);
    try testing.expectEqual(UiEvent.toggle_perf, ui.eventsSlice()[0]);

    // Pass 6: clicking HUD FPS pill also emits `.toggle_perf`.
    const hud_toggle = clay.getElementData(clay.ElementId.initStatic("hud_perf_toggle")).bounding_box;
    runLayerFrame(&ui, .{ .width = 640, .height = 480 }, .{
        .mouse_pos = .{ .x = hud_toggle.x + hud_toggle.width * 0.5, .y = hud_toggle.y + hud_toggle.height * 0.5 },
        .mouse_released = true,
    }, .hud_only, .{ .snapshot = &snap, .bindings = &kb, .perf_metrics = null });
    try testing.expectEqual(@as(usize, 1), ui.eventsSlice().len);
    try testing.expectEqual(UiEvent.toggle_perf, ui.eventsSlice()[0]);
}

test "GravityWindow - drags, updates sliders and presets, clamps on resize, and closes cleanly" {
    var ui = try UiShell.init(testing.allocator, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    const kb = ActionKeyNames.defaults();
    var snap: RenderSnapshot = .{
        .phase = .playing,
    };

    // Pass 1: open gravity pop-out window; verify layout, zero errors, and zero focusables stolen.
    runLayerFrame(&ui, .{ .width = 1280, .height = 800 }, .{}, .hud_only, .{
        .snapshot = &snap,
        .bindings = &kb,
        .show_gravity_window = true,
    });
    try testing.expectEqual(@as(usize, 0), ui.errorCount());
    try testing.expectEqual(@as(usize, 0), ui.focus.count);

    const win0 = clay.getElementData(clay.ElementId.initStatic(gravity_window.WINDOW_ID));
    const title_bar = clay.getElementData(clay.ElementId.initStatic(gravity_window.TITLE_BAR_ID));
    const slider_g = clay.getElementData(clay.ElementId.initStatic(gravity_window.SLIDER_GRAVITY_G_ID));
    try testing.expect(win0.found and title_bar.found and slider_g.found);
    try testing.expectApproxEqAbs(gravity_window.WINDOW_WIDTH, win0.bounding_box.width, 1.0);

    // Pass 2: drag the Gravity G slider near its right end -> emits updated `.set_gravity_params`.
    const near_right_x = slider_g.bounding_box.x + slider_g.bounding_box.width * 0.85;
    const slider_cy = slider_g.bounding_box.y + slider_g.bounding_box.height * 0.5;
    runLayerFrame(&ui, .{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{ .x = near_right_x, .y = slider_cy },
        .mouse_pressed = true,
        .mouse_down = true,
    }, .hud_only, .{ .snapshot = &snap, .bindings = &kb, .show_gravity_window = true });
    try testing.expect(ui.isDraggingElement(clay.ElementId.initStatic(gravity_window.SLIDER_GRAVITY_G_ID)));
    try testing.expectEqual(@as(usize, 1), ui.eventsSlice().len);
    switch (ui.eventsSlice()[0]) {
        .set_gravity_params => |p| {
            try testing.expect(p.gravity_g > types.GravityParams.defaults.gravity_g);
            snap.gravity = p;
        },
        else => return error.UnexpectedEvent,
    }

    // Release slider drag.
    runLayerFrame(&ui, .{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{ .x = near_right_x, .y = slider_cy },
        .mouse_released = true,
    }, .hud_only, .{ .snapshot = &snap, .bindings = &kb, .show_gravity_window = true });
    try testing.expect(!ui.isAnyDragging());

    // Pass 3: click 1x preset -> sets classic gravity_g = 1600.0.
    const preset_1x = clay.getElementData(clay.ElementId.initStatic(gravity_window.PRESET_1X_ID)).bounding_box;
    runLayerFrame(&ui, .{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{ .x = preset_1x.x + preset_1x.width * 0.5, .y = preset_1x.y + preset_1x.height * 0.5 },
        .mouse_released = true,
    }, .hud_only, .{ .snapshot = &snap, .bindings = &kb, .show_gravity_window = true });
    try testing.expectEqual(@as(usize, 1), ui.eventsSlice().len);
    switch (ui.eventsSlice()[0]) {
        .set_gravity_params => |p| {
            try testing.expectApproxEqAbs(@as(f32, 1600.0), p.gravity_g, 1e-3);
            snap.gravity = p;
        },
        else => return error.UnexpectedEvent,
    }

    // Pass 4: drag title bar left by 150px and down by 80px.
    const grab_x = title_bar.bounding_box.x + 30.0;
    const grab_y = title_bar.bounding_box.y + title_bar.bounding_box.height * 0.5;
    runLayerFrame(&ui, .{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{ .x = grab_x, .y = grab_y },
        .mouse_pressed = true,
        .mouse_down = true,
    }, .hud_only, .{ .snapshot = &snap, .bindings = &kb, .show_gravity_window = true });
    try testing.expect(ui.isDraggingElement(clay.ElementId.initStatic(gravity_window.TITLE_BAR_ID)));

    runLayerFrame(&ui, .{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{ .x = grab_x - 150.0, .y = grab_y + 80.0 },
        .mouse_down = true,
    }, .hud_only, .{ .snapshot = &snap, .bindings = &kb, .show_gravity_window = true });
    const win1 = clay.getElementData(clay.ElementId.initStatic(gravity_window.WINDOW_ID));
    try testing.expectApproxEqAbs(win0.bounding_box.x - 150.0, win1.bounding_box.x, 1.5);
    try testing.expectApproxEqAbs(win0.bounding_box.y + 80.0, win1.bounding_box.y, 1.5);

    // Pass 5: release & resize smaller -> clamps inside screen; then click close button -> `.toggle_gravity`.
    runLayerFrame(&ui, .{ .width = 640, .height = 480 }, .{
        .mouse_pos = .{ .x = grab_x - 150.0, .y = grab_y + 80.0 },
        .mouse_released = true,
    }, .hud_only, .{ .snapshot = &snap, .bindings = &kb, .show_gravity_window = true });
    try testing.expect(!ui.isAnyDragging());
    const win2 = clay.getElementData(clay.ElementId.initStatic(gravity_window.WINDOW_ID));
    try testing.expect(win2.bounding_box.x >= 0.0);
    try testing.expect(win2.bounding_box.x + win2.bounding_box.width <= 640.5);

    const close_box = clay.getElementData(clay.ElementId.initStatic(gravity_window.CLOSE_BTN_ID)).bounding_box;
    runLayerFrame(&ui, .{ .width = 640, .height = 480 }, .{
        .mouse_pos = .{ .x = close_box.x + close_box.width * 0.5, .y = close_box.y + close_box.height * 0.5 },
        .mouse_released = true,
    }, .hud_only, .{ .snapshot = &snap, .bindings = &kb, .show_gravity_window = true });
    try testing.expectEqual(@as(usize, 1), ui.eventsSlice().len);
    try testing.expectEqual(UiEvent.toggle_gravity, ui.eventsSlice()[0]);
}

test "FloatingWindows - overlapping windows only drag the topmost window" {
    var ui = try UiShell.init(testing.allocator, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    const kb = ActionKeyNames.defaults();
    const snap: RenderSnapshot = .{
        .phase = .playing,
    };
    const pm = perf.PerfMetrics.init();

    // Place both windows directly overlapping at the exact same coordinates.
    ui.perf_window = .{ .initialized_pos = true, .x = 500.0, .y = 120.0 };
    ui.gravity_window = .{ .initialized_pos = true, .x = 500.0, .y = 120.0 };

    // Pass 1: lay out both overlapping windows so Clay records identical bounding boxes.
    runLayerFrame(&ui, .{ .width = 1280, .height = 800 }, .{}, .hud_only, .{
        .snapshot = &snap,
        .bindings = &kb,
        .perf_metrics = &pm,
        .show_gravity_window = true,
    });
    const perf0 = clay.getElementData(clay.ElementId.initStatic(perf_window.WINDOW_ID)).bounding_box;
    const grav0 = clay.getElementData(clay.ElementId.initStatic(gravity_window.WINDOW_ID)).bounding_box;
    const grav_title = clay.getElementData(clay.ElementId.initStatic(gravity_window.TITLE_BAR_ID)).bounding_box;
    try testing.expectApproxEqAbs(perf0.x, grav0.x, 0.5);
    try testing.expectApproxEqAbs(perf0.y, grav0.y, 0.5);

    // Pass 2: press in the overlapping title-bar region -> only topmost Gravity Lab (z=41) captures drag.
    const grab_x = grav_title.x + 40.0;
    const grab_y = grav_title.y + grav_title.height * 0.5;
    runLayerFrame(&ui, .{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{ .x = grab_x, .y = grab_y },
        .mouse_pressed = true,
        .mouse_down = true,
    }, .hud_only, .{
        .snapshot = &snap,
        .bindings = &kb,
        .perf_metrics = &pm,
        .show_gravity_window = true,
    });
    try testing.expect(ui.isDraggingElement(clay.ElementId.initStatic(gravity_window.TITLE_BAR_ID)));
    try testing.expect(!ui.isDraggingElement(clay.ElementId.initStatic(perf_window.TITLE_BAR_ID)));

    // Pass 3: drag by (-140, +90) -> only Gravity Lab moves; Performance window stays fixed.
    runLayerFrame(&ui, .{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{ .x = grab_x - 140.0, .y = grab_y + 90.0 },
        .mouse_down = true,
    }, .hud_only, .{
        .snapshot = &snap,
        .bindings = &kb,
        .perf_metrics = &pm,
        .show_gravity_window = true,
    });
    const perf1 = clay.getElementData(clay.ElementId.initStatic(perf_window.WINDOW_ID)).bounding_box;
    const grav1 = clay.getElementData(clay.ElementId.initStatic(gravity_window.WINDOW_ID)).bounding_box;
    try testing.expectApproxEqAbs(grav0.x - 140.0, grav1.x, 1.5);
    try testing.expectApproxEqAbs(grav0.y + 90.0, grav1.y, 1.5);
    try testing.expectApproxEqAbs(perf0.x, perf1.x, 0.5);
    try testing.expectApproxEqAbs(perf0.y, perf1.y, 0.5);
}

test "GravityWindow - dragging slider across title bar retains slider drag without moving window" {
    var ui = try UiShell.init(testing.allocator, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    const kb = ActionKeyNames.defaults();
    const snap: RenderSnapshot = .{
        .phase = .playing,
    };

    // Pass 1: lay out Gravity Lab window.
    runLayerFrame(&ui, .{ .width = 1280, .height = 800 }, .{}, .hud_only, .{
        .snapshot = &snap,
        .bindings = &kb,
        .show_gravity_window = true,
    });
    const win0 = clay.getElementData(clay.ElementId.initStatic(gravity_window.WINDOW_ID)).bounding_box;
    const title_bar = clay.getElementData(clay.ElementId.initStatic(gravity_window.TITLE_BAR_ID)).bounding_box;
    const slider_g = clay.getElementData(clay.ElementId.initStatic(gravity_window.SLIDER_GRAVITY_G_ID)).bounding_box;

    // Pass 2: press on Gravity G slider.
    runLayerFrame(&ui, .{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{ .x = slider_g.x + slider_g.width * 0.6, .y = slider_g.y + slider_g.height * 0.5 },
        .mouse_pressed = true,
        .mouse_down = true,
    }, .hud_only, .{
        .snapshot = &snap,
        .bindings = &kb,
        .show_gravity_window = true,
    });
    const slider_id = clay.ElementId.initStatic(gravity_window.SLIDER_GRAVITY_G_ID);
    const title_id = clay.ElementId.initStatic(gravity_window.TITLE_BAR_ID);
    try testing.expect(ui.isDraggingElement(slider_id));

    // Pass 3: keep mouse held and drag directly over the title bar.
    runLayerFrame(&ui, .{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{ .x = title_bar.x + 30.0, .y = title_bar.y + title_bar.height * 0.5 },
        .mouse_down = true,
    }, .hud_only, .{
        .snapshot = &snap,
        .bindings = &kb,
        .show_gravity_window = true,
    });
    try testing.expect(ui.isDraggingElement(slider_id));
    try testing.expect(!ui.isDraggingElement(title_id));
    const win1 = clay.getElementData(clay.ElementId.initStatic(gravity_window.WINDOW_ID)).bounding_box;
    try testing.expectApproxEqAbs(win0.x, win1.x, 0.5);
    try testing.expectApproxEqAbs(win0.y, win1.y, 0.5);
}

test "UiShell - scaled logical layout maps physical clicks, slider drags, floating bounds, and playfieldBoxPhysical" {
    var ui = try UiShell.init(testing.allocator, .{ .width = 2560, .height = 1440 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    const kb = ActionKeyNames.defaults();
    var test_pack = try gravity_sniper.test_fixtures.createTestPack(testing.allocator);
    defer test_pack.deinit(testing.allocator);
    const packs = [_]gravity_sniper.CoursePack{test_pack};
    var snap: RenderSnapshot = .{
        .phase = .idle,
        .pack_id = test_pack.id,
        .pack_name = test_pack.name,
        .hole_count = test_pack.holeCount(),
    };
    const scale: f32 = 2.0;

    // 1. Physical click at (logical_center * scale) activates Title primary button cleanly.
    runLayerFrame(&ui, .{ .width = 2560, .height = 1440, .scale = scale }, .{}, .title, .{
        .snapshot = &snap,
        .bindings = &kb,
        .packs = &packs,
        .hint_mode = .menu,
    });
    try testing.expectEqual(@as(usize, 0), ui.errorCount());

    const pf_log = ui.playfieldBox() orelse return error.MissingPlayfieldSlot;
    const pf_phys = ui.playfieldBoxPhysical() orelse return error.MissingPlayfieldSlot;
    try testing.expectApproxEqAbs(pf_log.x * scale, pf_phys.x, 1e-3);
    try testing.expectApproxEqAbs(pf_log.y * scale, pf_phys.y, 1e-3);
    try testing.expectApproxEqAbs(pf_log.width * scale, pf_phys.width, 1e-3);
    try testing.expectApproxEqAbs(pf_log.height * scale, pf_phys.height, 1e-3);

    const start_box = clay.getElementData(clay.ElementId.initStatic("title_play_course")).bounding_box;
    runLayerFrame(&ui, .{ .width = 2560, .height = 1440, .scale = scale }, .{
        .mouse_pos = .{
            .x = (start_box.x + start_box.width * 0.5) * scale,
            .y = (start_box.y + start_box.height * 0.5) * scale,
        },
        .mouse_released = true,
    }, .title, .{ .snapshot = &snap, .bindings = &kb, .packs = &packs, .hint_mode = .menu });
    try testing.expectEqual(@as(usize, 1), ui.eventsSlice().len);
    try testing.expectEqual(UiEvent.start_course, ui.eventsSlice()[0]);

    // 2. Slider drag at 1.5x scale maps physical pointer into logical slider endpoints accurately.
    snap.phase = .playing;
    const scale15: f32 = 1.5;
    runLayerFrame(&ui, .{ .width = 1920, .height = 1080, .scale = scale15 }, .{}, .hud_only, .{
        .snapshot = &snap,
        .bindings = &kb,
        .show_gravity_window = true,
    });
    const slider_g = clay.getElementData(clay.ElementId.initStatic(gravity_window.SLIDER_GRAVITY_G_ID)).bounding_box;
    const right_end_phys_x = (slider_g.x + slider_g.width - widgets.SLIDER_PAD_X) * scale15;
    const slider_phys_y = (slider_g.y + slider_g.height * 0.5) * scale15;
    runLayerFrame(&ui, .{ .width = 1920, .height = 1080, .scale = scale15 }, .{
        .mouse_pos = .{ .x = right_end_phys_x, .y = slider_phys_y },
        .mouse_pressed = true,
        .mouse_down = true,
    }, .hud_only, .{ .snapshot = &snap, .bindings = &kb, .show_gravity_window = true });
    try testing.expect(ui.isDraggingElement(clay.ElementId.initStatic(gravity_window.SLIDER_GRAVITY_G_ID)));
    try testing.expectEqual(@as(usize, 1), ui.eventsSlice().len);
    switch (ui.eventsSlice()[0]) {
        .set_gravity_params => |p| try testing.expectApproxEqAbs(types.GravityParams.MAX_GRAVITY_G, p.gravity_g, 1.0),
        else => return error.UnexpectedEvent,
    }

    // 3. Settings screen renders both Display and Controls tabs plus Keep/Revert modal at 2.5x on 4K with zero errors.
    const cfg4k: ui_display.DisplayConfig = .{ .ui_scale = .p250 };
    const m4k = ui_display.resolveDisplayMetrics(3840, 2160, 1.0, cfg4k);
    runLayerFrame(&ui, .{ .width = 3840, .height = 2160, .scale = m4k.effective_ui_scale }, .{}, .settings, .{
        .snapshot = &snap,
        .bindings = &kb,
        .settings_tab = .display,
        .display_config = cfg4k,
        .display_draft = .{
            .window_mode = .fullscreen,
            .window_resolution = .{ .width = 2560, .height = 1440 },
            .ui_scale = .p250,
        },
        .display_metrics = m4k,
        .hint_mode = .settings,
    });
    try testing.expectEqual(@as(usize, 0), ui.errorCount());
    try testing.expect(clay.getElementData(clay.ElementId.initStatic("settings_apply_display")).found);
    const settings_card = clay.getElementData(clay.ElementId.initStatic("settings_card")).bounding_box;
    try testing.expect(settings_card.height <= ui_display.MIN_LOGICAL_UI_HEIGHT + 40.0);

    var saw_resolution_label = false;
    for (ui.renderCommands()) |*cmd| {
        switch (cmd.payload()) {
            .text => |td| {
                if (std.mem.eql(u8, td.slice(), "2560x1440")) {
                    saw_resolution_label = true;
                }
            },
            else => {},
        }
    }
    try testing.expect(saw_resolution_label);

    runLayerFrame(&ui, .{ .width = 3840, .height = 2160, .scale = m4k.effective_ui_scale }, .{}, .settings, .{
        .snapshot = &snap,
        .bindings = &kb,
        .display_confirm = .{
            .remaining_sec = 8.4,
            .previous_mode = .windowed,
            .previous_resolution = .{ .width = 1280, .height = 800 },
        },
        .hint_mode = .settings,
    });
    try testing.expectEqual(@as(usize, 0), ui.errorCount());
    try testing.expect(clay.getElementData(clay.ElementId.initStatic("confirm_display_keep")).found);
    try testing.expect(clay.getElementData(clay.ElementId.initStatic("confirm_display_revert")).found);
}

test "UiShell - Settings Audio tab renders cleanly, emits audio events, and reports UiFeedback" {
    var ui = try UiShell.init(testing.allocator, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    const kb = ActionKeyNames.defaults();
    const snap: RenderSnapshot = .{ .phase = .idle };
    const audio_cfg: ui_audio.AudioConfig = .{ .master_volume = 80, .music_volume = 70, .sfx_volume = 85 };

    runLayerFrame(&ui, .{ .width = 1280, .height = 800 }, .{}, .settings, .{
        .snapshot = &snap,
        .bindings = &kb,
        .settings_tab = .audio,
        .audio_config = audio_cfg,
        .hint_mode = .settings,
    });
    try testing.expectEqual(@as(usize, 0), ui.errorCount());
    try testing.expect(!ui.feedback().focus_changed);
    try testing.expect(!ui.feedback().hover_changed);
    try testing.expect(clay.getElementData(clay.ElementId.initStatic("settings_tab_audio")).found);
    try testing.expect(clay.getElementData(clay.ElementId.initStatic("audio_master_mute")).found);

    runLayerFrame(&ui, .{ .width = 1280, .height = 800 }, .{ .nav = .{ .down = true } }, .settings, .{
        .snapshot = &snap,
        .bindings = &kb,
        .settings_tab = .audio,
        .audio_config = audio_cfg,
        .hint_mode = .settings,
    });
    try testing.expect(ui.feedback().focus_changed);

    runLayerFrame(&ui, .{ .width = 1280, .height = 800 }, .{}, .settings, .{
        .snapshot = &snap,
        .bindings = &kb,
        .settings_tab = .audio,
        .audio_config = audio_cfg,
        .hint_mode = .settings,
    });
    try testing.expect(!ui.feedback().focus_changed);
    try testing.expect(!ui.feedback().hover_changed);

    const mute_box = clay.getElementData(clay.ElementId.initStatic("audio_master_mute")).bounding_box;
    runLayerFrame(&ui, .{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{ .x = mute_box.x + mute_box.width * 0.5, .y = mute_box.y + mute_box.height * 0.5 },
        .mouse_released = true,
    }, .settings, .{
        .snapshot = &snap,
        .bindings = &kb,
        .settings_tab = .audio,
        .audio_config = audio_cfg,
        .hint_mode = .settings,
    });
    try testing.expect(ui.feedback().hover_changed);
    try testing.expectEqual(@as(usize, 1), ui.eventsSlice().len);
    try testing.expectEqual(UiEvent{ .toggle_audio_mute = .master }, ui.eventsSlice()[0]);

    const plus_box = clay.getElementData(clay.ElementId.initStatic("audio_music_next")).bounding_box;
    runLayerFrame(&ui, .{ .width = 1280, .height = 800 }, .{
        .mouse_pos = .{ .x = plus_box.x + plus_box.width * 0.5, .y = plus_box.y + plus_box.height * 0.5 },
        .mouse_released = true,
    }, .settings, .{
        .snapshot = &snap,
        .bindings = &kb,
        .settings_tab = .audio,
        .audio_config = audio_cfg,
        .hint_mode = .settings,
    });
    try testing.expectEqual(@as(usize, 1), ui.eventsSlice().len);
    try testing.expectEqual(
        UiEvent{ .set_audio_volume = .{ .channel = .music, .percent = 75 } },
        ui.eventsSlice()[0],
    );
}

test "Display confirmation hit tests the newly rendered buttons on the first resized frame" {
    var ui = try UiShell.init(testing.allocator, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();
    const kb = ActionKeyNames.defaults();
    const snap: RenderSnapshot = .{ .phase = .idle };
    const small: shell.LayoutSurface = .{ .width = 1280, .height = 800 };
    const large: shell.LayoutSurface = .{ .width = 3840, .height = 2160, .scale = 2.5 };
    var view: shell.UiView = .{
        .snapshot = &snap,
        .bindings = &kb,
        .display_confirm = .{ .previous_mode = .windowed, .previous_resolution = .default, .remaining_sec = 10 },
        .hint_mode = .settings,
    };
    inline for (.{ "confirm_display_keep", "confirm_display_revert", "settings_back" }, .{
        UiEvent.confirm_display_mode, UiEvent.revert_display_mode, UiEvent.close_settings,
    }) |button, expected| {
        if (expected == .close_settings) view.display_confirm = null;
        // Measure the destination, then recreate the stale previous-frame geometry.
        runLayerFrame(&ui, large, .{}, .settings, view);
        const target = clay.getElementData(clay.ElementId.initStatic(button));
        try testing.expect(target.found);
        const box = target.bounding_box;
        runLayerFrame(&ui, small, .{}, .settings, view);
        runLayerFrame(&ui, large, .{
            .mouse_pos = .{
                .x = (box.x + box.width * 0.5) * large.scale,
                .y = (box.y + box.height * 0.5) * large.scale,
            },
            .mouse_released = true,
        }, .settings, view);
        try testing.expectEqual(1, ui.eventsSlice().len);
        try testing.expectEqual(expected, ui.eventsSlice()[0]);
    }
}

test "Display resolution picker reflects compositor control and the actual scaled desktop surface" {
    var ui = try UiShell.init(testing.allocator, .{ .width = 1280, .height = 720 }, ui_fonts.clayMeasureText);
    defer ui.deinit();
    const kb = ActionKeyNames.defaults();
    const snap: RenderSnapshot = .{ .phase = .idle };
    const cfg: ui_display.DisplayConfig = .{ .window_mode = .fullscreen, .ui_scale = .p200 };
    const surface: shell.LayoutSurface = .{ .width = 2560, .height = 1440, .scale = 2 };
    var view: shell.UiView = .{
        .snapshot = &snap,
        .bindings = &kb,
        .display_config = cfg,
        .display_draft = cfg,
        .display_metrics = ui_display.resolveDisplayMetrics(2560, 1440, 1, cfg),
        .monitor_resolution = .{ .width = 3840, .height = 2160 },
        .fullscreen_native = true,
        .hint_mode = .settings,
    };
    runLayerFrame(&ui, surface, .{}, .settings, view);
    try testing.expect(!clay.getElementData(clay.ElementId.initStatic("res_next")).found);
    for (ui.renderCommands()) |*cmd| {
        switch (cmd.payload()) {
            .text => |td| if (std.mem.eql(u8, td.slice(), "2560x1440 (Desktop)")) break,
            else => {},
        }
    } else return error.MissingDesktopSize;
    view.fullscreen_native = false;
    runLayerFrame(&ui, surface, .{}, .settings, view);
    try testing.expect(clay.getElementData(clay.ElementId.initStatic("res_next")).found);
}

test "Settings keeps its card, tabs and Back fixed during edits and tab changes" {
    var ui = try UiShell.init(testing.allocator, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();
    const kb = ActionKeyNames.defaults();
    const snap: RenderSnapshot = .{ .phase = .idle };
    const ids = .{ "settings_card", "settings_tab_display", "settings_tab_audio", "settings_tab_controls", "settings_back" };

    for ([_]shell.LayoutSurface{
        .{ .width = 1280, .height = 800 },
        .{ .width = 1920, .height = 1080, .scale = 2 },
    }) |surface| {
        var view: shell.UiView = .{ .snapshot = &snap, .bindings = &kb, .hint_mode = .settings };
        runLayerFrame(&ui, surface, .{}, .settings, view);
        var boxes: [ids.len]clay.BoundingBox = undefined;
        inline for (ids, 0..) |name, i| {
            const data = clay.getElementData(clay.ElementId.initStatic(name));
            try testing.expect(data.found);
            boxes[i] = data.bounding_box;
        }
        try testing.expect(boxes[0].y > 0 and boxes[0].y + boxes[0].height < ui.screen_dims.height);
        view.display_draft.window_mode = .borderless;
        view.audio_config.master_muted = true;
        for ([_]shell.SettingsTab{ .display, .audio, .controls, .controls }) |tab| {
            view.settings_tab = tab;
            runLayerFrame(&ui, surface, .{}, .settings, view);
            inline for (ids, 0..) |name, i| {
                const data = clay.getElementData(clay.ElementId.initStatic(name));
                try testing.expect(data.found);
                try testing.expectEqual(boxes[i], data.bounding_box);
            }
            if (tab == .controls) {
                const last = clay.getElementData(clay.ElementId.initIndex("keybind_row", shell.GameAction.all.len - 1));
                try testing.expect(last.found);
                try testing.expect(last.bounding_box.y + last.bounding_box.height < boxes[ids.len - 1].y);
                view.capturing_action = .fire;
            }
        }
        try testing.expectEqual(0, ui.errorCount());
    }
}
