//! Main Cosmic Golf HUD chrome: top telemetry bar, open playfield viewport slot, and bottom control hints.
const std = @import("std");
const clay = @import("clay");
const gravity_sniper = @import("gravity_sniper");
const theme = @import("../theme.zig");
const widgets = @import("../widgets.zig");
const shell = @import("../shell.zig");

const types = gravity_sniper.types;
const UiShell = shell.UiShell;
const UiView = shell.UiView;
const colors = theme.colors;
const space = theme.space;

pub const PLAYFIELD_SLOT_ID = "playfield_slot";
pub const TOP_BAR_HEIGHT: f32 = 54.0;
pub const BOTTOM_BAR_HEIGHT: f32 = 36.0;

pub fn build(ui: *UiShell, view: UiView) void {
    const snap = view.snapshot;

    clay.open(clay.ElementId.initStatic("app_root"), .{
        .layout = .{
            .layout_direction = .top_to_bottom,
            .sizing = clay.Sizing.grow_both,
        },
        .background_color = colors.transparent,
    });
    defer clay.close();

    buildTopBar(ui, view);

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
            .color = colors.border_accent,
            .width = .{ .bottom = 1 },
        },
    });
    defer clay.close();

    const mode_col = if (snap.play_mode == .course) colors.accent_cyan else colors.accent_gold;
    const total_holes = @max(snap.hole_count, 1);
    widgets.statBadge("MODE", snap.play_mode.label(), mode_col);
    widgets.statBadge("HOLE", ui.fmt("{d}/{d}", .{ snap.hole_index, total_holes }), colors.accent_cyan);
    widgets.statBadge("PAR", ui.fmt("{d}", .{snap.hole_par}), colors.accent_green);
    widgets.statBadge("STROKES", ui.fmt("{d}", .{snap.strokes_this_hole}), colors.text_primary);

    if (snap.play_mode == .course and snap.holes_completed > 0) {
        var par_buf: [16]u8 = undefined;
        const completed_strokes = snap.total_strokes - snap.strokes_this_hole;
        const delta = types.parDelta(completed_strokes, snap.course_par_completed);
        const delta_txt = types.formatParDelta(&par_buf, delta);
        const delta_col = if (delta < 0) colors.accent_green else if (delta == 0) colors.accent_cyan else colors.accent_gold;
        widgets.statBadge("COURSE", ui.fmt("{s}", .{delta_txt}), delta_col);
    }

    const deg: i32 = @intFromFloat(@round(std.math.radiansToDegrees(snap.sniper.aim_angle)));
    widgets.statBadge("ANG", ui.fmt("{d} deg", .{deg}), colors.text_primary);
    powerBar(ui, snap.sniper.power);

    widgets.spacer();

    if (snap.phase == .playing) {
        if (widgets.button(ui, "hud_btn_settings", "Settings", .secondary, .{ .focusable = false })) {
            ui.emit(.open_settings);
        }
        if (widgets.button(ui, "hud_btn_pause", "Pause", .secondary, .{ .focusable = false })) {
            ui.emit(.toggle_pause);
        }
    }
}

fn buildBottomBar(ui: *UiShell, view: UiView, snap: *const gravity_sniper.RenderSnapshot) void {
    const kb = view.bindings;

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
            .color = colors.border_accent,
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
            widgets.keyHint(ui.fmt("{s}/{s}", .{ kb.keyName(.aim_ccw), kb.keyName(.aim_cw) }), "Aim");
            widgets.keyHint(ui.fmt("{s}/{s}", .{ kb.keyName(.power_down), kb.keyName(.power_up) }), "Power");
            widgets.keyHint(kb.keyName(.fire), "Fire");
            widgets.keyHint(kb.keyName(.abort_shot), "Abort");
            widgets.keyHint(kb.keyName(.pause), "Pause");
        },
        .title, .practice_select, .leaderboard => {
            widgets.keyHint("UP/DOWN", "Navigate");
            widgets.keyHint("LEFT/RIGHT", "Switch");
            widgets.keyHint("ENTER", "Select");
            widgets.keyHint("ESC", "Back");
        },
        .paused => {
            widgets.keyHint("UP/DOWN", "Navigate");
            widgets.keyHint("ENTER", "Select");
            widgets.keyHint("ESC", "Resume");
        },
        .settings => {
            if (view.display_confirm != null) {
                widgets.keyHint("ENTER", "Keep");
                widgets.keyHint("ESC", "Revert");
            } else if (view.capturing_action != null) {
                widgets.keyHint("ANY KEY", "Bind");
                widgets.keyHint("ESC", "Cancel");
            } else {
                widgets.keyHint("UP/DOWN", "Navigate");
                widgets.keyHint("LEFT/RIGHT", "Adjust");
                widgets.keyHint("ENTER", "Select");
                widgets.keyHint("ESC", "Back");
            }
        },
        .hole_clear, .course_complete => {
            widgets.keyHint("UP/DOWN", "Navigate");
            widgets.keyHint("ENTER", "Select");
        },
    }

    widgets.spacer();

    clay.text(ui.fmt("{s}", .{snap.holeNameSlice()}), theme.mutedText());

    if (widgets.statusTogglePill(ui, "hud_perf_toggle", .{
        .label = ui.fmt("{d} FPS", .{view.fps}),
        .shortcut = "F3",
        .active = view.perf_metrics != null,
        .active_color = colors.accent_cyan,
    })) {
        ui.emit(.toggle_perf);
    }
}

/// Labeled horizontal progress bar used for pre-set shot launch power.
fn powerBar(ui: *UiShell, ratio: f32) void {
    const clamped = std.math.clamp(ratio, 0.0, 1.0);
    const pct: u32 = @intFromFloat(@round(clamped * 100.0));
    const track_w: f32 = 110.0;
    const fill_w: f32 = @max(@as(f32, 2.0), track_w * clamped);

    clay.openAuto(.{
        .layout = .{
            .sizing = .{ .width = clay.SizingAxis.fit(.{}), .height = clay.SizingAxis.fit(.{}) },
            .padding = clay.Padding.axes(10, 5),
            .child_gap = 8,
            .child_alignment = .{ .x = .left, .y = .center },
        },
        .background_color = colors.surface,
        .corner_radius = clay.CornerRadius.all(theme.radius.sm),
        .border = .{
            .color = colors.border_subtle,
            .width = clay.BorderWidth.outside(1),
        },
    });
    defer clay.close();

    clay.textStatic("PWR", theme.strongText(theme.font.small, colors.text_muted));

    {
        clay.openAuto(.{
            .layout = .{
                .sizing = clay.Sizing.fixed(track_w, 12),
                .child_alignment = .{ .x = .left, .y = .center },
            },
            .background_color = colors.perf_graph_bg,
            .corner_radius = clay.CornerRadius.all(theme.radius.sm),
            .border = .{ .color = colors.border_subtle, .width = clay.BorderWidth.outside(1) },
        });
        defer clay.close();

        clay.openAuto(.{
            .layout = .{ .sizing = clay.Sizing.fixed(fill_w, 10) },
            .background_color = colors.accent_gold,
            .corner_radius = clay.CornerRadius.all(theme.radius.sm),
        });
        defer clay.close();
    }

    clay.text(ui.fmt("{d}%", .{pct}), theme.strongText(theme.font.small, colors.accent_gold));
}
