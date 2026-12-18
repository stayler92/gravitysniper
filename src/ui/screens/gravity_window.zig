//! Draggable floating gravity tuning pop-out window (toggled with F4 or the HUD Gravity button).
//! Exposes live sliders for `GravityParams` (gravity constant, max acceleration cap, core
//! softening radius, distant cutoff, and well mass scale) plus quick presets and Reset.
const std = @import("std");
const clay = @import("clay");
const gravity_sniper = @import("gravity_sniper");
const theme = @import("../theme.zig");
const widgets = @import("../widgets.zig");
const shell = @import("../shell.zig");

const types = gravity_sniper.types;
const GravityParams = types.GravityParams;
const UiShell = shell.UiShell;
const colors = theme.colors;
const space = theme.space;
const radius = theme.radius;

pub const WINDOW_ID = "gravity_window";
pub const TITLE_BAR_ID = "gravity_title_bar";
pub const CLOSE_BTN_ID = "gravity_close_btn";
pub const SLIDER_GRAVITY_G_ID = "gravity_slider_g";
pub const SLIDER_MAX_ACCEL_ID = "gravity_slider_max_accel";
pub const SLIDER_SOFTENING_ID = "gravity_slider_softening";
pub const SLIDER_MIN_ACCEL_ID = "gravity_slider_min_accel";
pub const SLIDER_MASS_SCALE_ID = "gravity_slider_mass_scale";
pub const PRESET_1X_ID = "gravity_preset_1x";
pub const PRESET_2X_ID = "gravity_preset_2x";
pub const PRESET_3X_ID = "gravity_preset_3x";
pub const RESET_BTN_ID = "gravity_reset_btn";

pub const WINDOW_WIDTH: f32 = 316.0;
const INITIAL_MARGIN_RIGHT: f32 = 14.0;
const INITIAL_TOP_Y: f32 = 66.0;
const DEFAULT_ESTIMATED_HEIGHT: f32 = 350.0;

fn isAnySliderDragging(ui: *const UiShell) bool {
    const slider_ids = [_][]const u8{
        SLIDER_GRAVITY_G_ID,
        SLIDER_MAX_ACCEL_ID,
        SLIDER_SOFTENING_ID,
        SLIDER_MIN_ACCEL_ID,
        SLIDER_MASS_SCALE_ID,
    };
    inline for (slider_ids) |sid| {
        if (ui.isDraggingElement(clay.ElementId.initStatic(sid))) return true;
    }
    return false;
}

pub fn build(ui: *UiShell, current: GravityParams, perf_open: bool) void {
    var next = current;
    var changed = false;

    const right_offset: f32 = if (perf_open)
        WINDOW_WIDTH * 2.0 + INITIAL_MARGIN_RIGHT * 2.0
    else
        WINDOW_WIDTH + INITIAL_MARGIN_RIGHT;

    const close_clicked = widgets.openFloatingWindow(ui, &ui.gravity_window, .{
        .window_id = clay.ElementId.initStatic(WINDOW_ID),
        .title_bar_id = clay.ElementId.initStatic(TITLE_BAR_ID),
        .close_btn_id = clay.ElementId.initStatic(CLOSE_BTN_ID),
        .title = "GRAVITY LAB",
        .shortcut = "F4",
        .accent = colors.accent_violet,
        .border_active_color = colors.accent_violet,
        .width = WINDOW_WIDTH,
        .estimated_height = DEFAULT_ESTIMATED_HEIGHT,
        .initial_x = @max(0.0, ui.screen_dims.width - right_offset),
        .initial_y = INITIAL_TOP_Y,
        .z_index = 41,
        .highlight_border = isAnySliderDragging(ui),
    });
    defer clay.close();

    if (close_clicked) {
        ui.emit(.toggle_gravity);
    }

    // Window body
    {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .top_to_bottom,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .padding = clay.Padding.all(10),
                .child_gap = space.sm,
            },
        });
        defer clay.close();

        // 1. Gravity Strength (GRAVITY_G)
        {
            const res = widgets.slider(ui, SLIDER_GRAVITY_G_ID, next.gravity_g, .{
                .label = "GRAVITY G",
                .value_text = ui.fmt("{d:.0}", .{next.gravity_g}),
                .min = GravityParams.MIN_GRAVITY_G,
                .max = GravityParams.MAX_GRAVITY_G,
                .default = GravityParams.defaults.gravity_g,
                .step = 50.0,
                .accent = colors.accent_violet,
            });
            if (res.changed) {
                next.gravity_g = res.value;
                changed = true;
            }
        }

        // 2. Max Acceleration Clamp (GRAVITY_MAX_ACCEL)
        {
            const res = widgets.slider(ui, SLIDER_MAX_ACCEL_ID, next.max_accel, .{
                .label = "MAX PULL",
                .value_text = ui.fmt("{d:.0}", .{next.max_accel}),
                .min = GravityParams.MIN_CAP_ACCEL,
                .max = GravityParams.MAX_CAP_ACCEL,
                .default = GravityParams.defaults.max_accel,
                .step = 100.0,
                .accent = colors.accent_cyan,
            });
            if (res.changed) {
                next.max_accel = res.value;
                changed = true;
            }
        }

        // 3. Core Softening Radius (sqrt(GRAVITY_SOFTENING_SQ))
        {
            const res = widgets.slider(ui, SLIDER_SOFTENING_ID, next.softening_radius, .{
                .label = "CORE SOFTENING",
                .value_text = ui.fmt("{d:.0} px", .{next.softening_radius}),
                .min = GravityParams.MIN_SOFTENING,
                .max = GravityParams.MAX_SOFTENING,
                .default = GravityParams.defaults.softening_radius,
                .step = 1.0,
                .accent = colors.accent_green,
            });
            if (res.changed) {
                next.softening_radius = res.value;
                changed = true;
            }
        }

        // 4. Distant Pull Cutoff (GRAVITY_MIN_ACCEL)
        {
            const res = widgets.slider(ui, SLIDER_MIN_ACCEL_ID, next.min_accel, .{
                .label = "MIN CUTOFF",
                .value_text = ui.fmt("{d:.1}", .{next.min_accel}),
                .min = GravityParams.MIN_CUTOFF_ACCEL,
                .max = GravityParams.MAX_CUTOFF_ACCEL,
                .default = GravityParams.defaults.min_accel,
                .step = 0.5,
                .accent = colors.accent_gold,
            });
            if (res.changed) {
                next.min_accel = res.value;
                changed = true;
            }
        }

        // 5. Well Mass Multiplier (affects physics + shader + grid warp)
        {
            const res = widgets.slider(ui, SLIDER_MASS_SCALE_ID, next.mass_scale, .{
                .label = "WELL MASS",
                .value_text = ui.fmt("{d:.2}x", .{next.mass_scale}),
                .min = GravityParams.MIN_MASS_SCALE,
                .max = GravityParams.MAX_MASS_SCALE,
                .default = GravityParams.defaults.mass_scale,
                .step = 0.05,
                .accent = colors.accent_coral,
            });
            if (res.changed) {
                next.mass_scale = res.value;
                changed = true;
            }
        }

        widgets.divider();

        // Quick preset buttons + Reset
        {
            clay.openAuto(.{
                .layout = .{
                    .layout_direction = .left_to_right,
                    .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                    .child_gap = 6,
                    .child_alignment = .{ .x = .center, .y = .center },
                },
            });
            defer clay.close();

            if (compactButton(ui, PRESET_1X_ID, "1x", GravityParams.approxEql(next, GravityParams.classic))) {
                next = GravityParams.classic;
                changed = true;
            }
            if (compactButton(ui, PRESET_2X_ID, "2x", GravityParams.approxEql(next, GravityParams.defaults))) {
                next = GravityParams.defaults;
                changed = true;
            }
            if (compactButton(ui, PRESET_3X_ID, "Hyper", GravityParams.approxEql(next, GravityParams.hyper))) {
                next = GravityParams.hyper;
                changed = true;
            }
            if (compactButton(ui, RESET_BTN_ID, "Reset", false)) {
                next = GravityParams.defaults;
                changed = true;
            }
        }
    }

    if (changed) {
        ui.emit(.{ .set_gravity_params = next.clamped() });
    }
}

fn compactButton(ui: *UiShell, comptime id_label: []const u8, label: []const u8, active: bool) bool {
    const elem_id = clay.ElementId.initStatic(id_label);
    const it = ui.interact(elem_id, .{ .focusable = false });

    const bg = if (active)
        colors.primary
    else if (it.hovered)
        colors.surface_hover
    else
        colors.surface;

    const border_col = if (active or it.hovered) colors.border_accent else colors.border_subtle;

    clay.open(elem_id, .{
        .layout = .{
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(28) },
            .padding = clay.Padding.axes(6, 4),
            .child_alignment = .{ .x = .center, .y = .center },
        },
        .background_color = bg,
        .corner_radius = clay.CornerRadius.all(radius.sm),
        .border = .{ .color = border_col, .width = clay.BorderWidth.outside(1) },
    });
    defer clay.close();

    clay.text(
        label,
        if (active) theme.strongText(theme.font.small, colors.text_primary) else theme.coloredText(theme.font.small, colors.text_primary),
    );
    return it.activated;
}
