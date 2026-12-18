//! Main HUD chrome: top telemetry bar, open playfield viewport slot, and bottom control hints.
const std = @import("std");
const clay = @import("clay");
const gravity_sniper = @import("gravity_sniper");
const theme = @import("../theme.zig");
const widgets = @import("../widgets.zig");
const shell = @import("../shell.zig");

const UiShell = shell.UiShell;
const UiView = shell.UiView;
const colors = theme.colors;
const space = theme.space;

pub const PLAYFIELD_SLOT_ID = "playfield_slot";
pub const TOP_BAR_HEIGHT: f32 = 54.0;
pub const BOTTOM_BAR_HEIGHT: f32 = 36.0;

pub fn build(ui: *UiShell, view: UiView) void {
    const snap = view.snapshot;

    // Root vertical container filling the entire window.
    clay.open(clay.ElementId.initStatic("app_root"), .{
        .layout = .{
            .layout_direction = .top_to_bottom,
            .sizing = clay.Sizing.grow_both,
        },
        .background_color = colors.transparent,
    });
    defer clay.close();

    buildTopBar(ui, view);

    // Open transparent viewport slot where `WorldPass` draws the gravity playfield.
    {
        clay.open(clay.ElementId.initStatic(PLAYFIELD_SLOT_ID), .{
            .layout = .{
                .sizing = clay.Sizing.grow_both,
            },
            .background_color = colors.transparent,
        });
        defer clay.close();
    }

    buildBottomBar(ui, view, snap);
}

fn buildTopBar(ui: *UiShell, view: UiView) void {
    const snap = view.snapshot;

    clay.open(clay.ElementId.initStatic("hud_top_bar"), .{
        .layout = .{
            .layout_direction = .left_to_right,
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(TOP_BAR_HEIGHT) },
            .padding = clay.Padding.axes(space.md, space.sm),
            .child_gap = space.sm,
            .child_alignment = .{ .x = .left, .y = .center },
        },
        .background_color = colors.bar_bg,
        .border = .{
            .color = colors.border_subtle,
            .width = .{ .bottom = 1 },
        },
    });
    defer clay.close();

    widgets.statBadge("STAGE", ui.fmt("{d}", .{snap.stage_index}), colors.accent_cyan);
    widgets.statBadge("TARGETS", ui.fmt("{d}", .{snap.remaining_objectives}), colors.accent_green);
    widgets.statBadge("SHOTS", ui.fmt("{d}", .{snap.shots_this_stage}), colors.text_primary);
    widgets.statBadge("DIFF", snap.difficulty.label(), colors.text_primary);

    // Aim angle & pre-set power gauge
    const deg: i32 = @intFromFloat(@round(std.math.radiansToDegrees(snap.sniper.aim_angle)));
    widgets.statBadge("ANG", ui.fmt("{d} deg", .{deg}), colors.text_primary);
    widgets.powerBar(ui, snap.sniper.power);

    // Push action buttons to the right edge.
    {
        clay.openAuto(.{ .layout = .{ .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(1) } } });
        defer clay.close();
    }

    if (snap.phase == .playing) {
        if (widgets.button(
            ui,
            "hud_btn_gravity",
            "Gravity",
            if (view.show_gravity_window) .primary else .secondary,
            .{ .focusable = false },
        )) {
            ui.emit(.toggle_gravity);
        }
        if (widgets.button(ui, "hud_btn_controls", "Controls", .secondary, .{ .focusable = false })) {
            ui.emit(.open_controls);
        }
        if (widgets.button(ui, "hud_btn_pause", "Pause", .secondary, .{ .focusable = false })) {
            ui.emit(.toggle_pause);
        }
    }
}

fn buildBottomBar(ui: *UiShell, view: UiView, snap: *const gravity_sniper.RenderSnapshot) void {
    const kb = view.bindings;

    // Reserve bottom bar height in `app_root` so `playfield_slot` excludes it, while the
    // visible bar floats at z=30 above modal backdrops (z=20) so menu hints stay readable.
    clay.open(clay.ElementId.initStatic("hud_bottom_slot"), .{
        .layout = .{
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(BOTTOM_BAR_HEIGHT) },
        },
        .background_color = colors.transparent,
    });
    defer clay.close();

    clay.open(clay.ElementId.initStatic("hud_bottom_bar"), .{
        .layout = .{
            .layout_direction = .left_to_right,
            .sizing = clay.Sizing.grow_both,
            .padding = clay.Padding.axes(space.md, 4),
            .child_gap = space.md,
            .child_alignment = .{ .x = .left, .y = .center },
        },
        .background_color = colors.bar_bg,
        .border = .{
            .color = colors.border_subtle,
            .width = .{ .top = 1 },
        },
        .floating = .{
            .attach_to = .parent,
            .attach_points = .{ .element = .left_top, .parent = .left_top },
            .z_index = 30,
        },
    });
    defer clay.close();

    switch (snap.phase) {
        .playing => {
            widgets.keyHint(ui.fmt("{s}/{s}", .{ kb.keyName(.move_up), kb.keyName(.move_down) }), "Move");
            widgets.keyHint(ui.fmt("{s}/{s}", .{ kb.keyName(.aim_ccw), kb.keyName(.aim_cw) }), "Aim");
            widgets.keyHint(ui.fmt("{s}/{s}", .{ kb.keyName(.power_down), kb.keyName(.power_up) }), "Power");
            widgets.keyHint(kb.keyName(.fire), "Fire");
            widgets.keyHint(kb.keyName(.abort_shot), "Abort");
            widgets.keyHint(kb.keyName(.pause), "Pause");
        },
        .title => {
            widgets.keyHint("UP/DOWN", "Navigate");
            widgets.keyHint("LEFT/RIGHT", "Change");
            widgets.keyHint("ENTER", "Select");
            widgets.keyHint("F11", "Fullscreen");
        },
        .paused => {
            widgets.keyHint("UP/DOWN", "Navigate");
            widgets.keyHint("ENTER", "Select");
            widgets.keyHint("ESC", "Resume");
        },
        .controls => {
            if (view.capturing_action != null) {
                widgets.keyHint("ANY KEY", "Bind");
                widgets.keyHint("ESC", "Cancel");
            } else {
                widgets.keyHint("UP/DOWN", "Navigate");
                widgets.keyHint("ENTER", "Rebind");
                widgets.keyHint("ESC", "Back");
            }
        },
        .stage_clear => {
            widgets.keyHint("UP/DOWN", "Navigate");
            widgets.keyHint("ENTER", "Select");
        },
    }

    {
        clay.openAuto(.{ .layout = .{ .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(1) } } });
        defer clay.close();
    }

    const seed_txt = ui.fmt("SEED {d}", .{snap.run_seed});
    clay.text(seed_txt, theme.mutedText());

    if (widgets.statusTogglePill(ui, "hud_gravity_toggle", .{
        .label = "GRAVITY",
        .shortcut = "F4",
        .active = view.show_gravity_window,
        .active_color = colors.accent_violet,
        .inactive_text_color = colors.accent_violet,
        .active_border_color = colors.accent_violet,
        .inactive_border_color = colors.transparent,
    })) {
        ui.emit(.toggle_gravity);
    }

    if (widgets.statusTogglePill(ui, "hud_perf_toggle", .{
        .label = ui.fmt("{d} FPS", .{view.fps}),
        .shortcut = "F3",
        .active = view.perf_metrics != null,
        .active_color = colors.accent_cyan,
    })) {
        ui.emit(.toggle_perf);
    }
}
