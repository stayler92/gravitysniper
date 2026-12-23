//! Small, reusable immediate-mode Clay UI widgets.
//! Interactive widgets return `bool` (`clicked` or keyboard-activated) directly at the
//! declaration site, eliminating manual central ID tables and multi-file button wiring.
//! Focusable widgets register with `UiShell.interact` and draw a focus ring when focused.
const std = @import("std");
const clay = @import("clay");
const gravity_sniper = @import("gravity_sniper");
const theme = @import("theme.zig");
const shell = @import("shell.zig");

const UiShell = shell.UiShell;
const FocusOpts = shell.FocusOpts;
const Interaction = shell.Interaction;
const colors = theme.colors;
const space = theme.space;
const radius = theme.radius;

pub const ButtonVariant = enum {
    primary,
    secondary,
    danger,
    ghost,
};

const ButtonStyle = struct {
    bg: clay.Color,
    border: clay.Color,
    border_w: u16,
};

fn buttonStyle(variant: ButtonVariant, it: Interaction, opts: FocusOpts) ButtonStyle {
    // Focusable widgets highlight on focus only (mouse hover moves focus), so there is
    // never more than one highlighted item. Non-focusable widgets highlight on hover.
    const lit = if (opts.focusable) it.focused else it.hovered;

    const bg = switch (variant) {
        .primary => if (lit) colors.primary_hover else colors.primary,
        .secondary => if (lit) colors.surface_hover else colors.surface,
        .danger => if (lit) colors.danger_hover else colors.danger,
        .ghost => if (lit) colors.surface else colors.transparent,
    };
    if (it.focused) {
        return .{ .bg = bg, .border = colors.focus_ring, .border_w = 2 };
    }
    const border = switch (variant) {
        .primary => colors.border_accent,
        .danger => colors.accent_coral,
        else => if (lit) colors.border_accent else colors.border_subtle,
    };
    return .{ .bg = bg, .border = border, .border_w = 1 };
}

/// Fit-width button. Returns `true` when clicked or activated with Enter while focused.
pub fn button(ui: *UiShell, comptime id_label: []const u8, label: []const u8, variant: ButtonVariant, opts: FocusOpts) bool {
    const elem_id = clay.ElementId.initStatic(id_label);
    const it = ui.interact(elem_id, opts);
    const style = buttonStyle(variant, it, opts);

    clay.open(elem_id, .{
        .layout = .{
            .sizing = .{ .width = clay.SizingAxis.fit(.{}), .height = clay.SizingAxis.fit(.{}) },
            .padding = clay.Padding.axes(16, 9),
            .child_alignment = .{ .x = .center, .y = .center },
        },
        .background_color = style.bg,
        .corner_radius = clay.CornerRadius.all(radius.md),
        .border = .{ .color = style.border, .width = clay.BorderWidth.outside(style.border_w) },
    });
    defer clay.close();

    clay.text(label, theme.labelText());
    return it.activated;
}

/// Full-width menu button for modal cards (Pause, Title, Summary).
pub fn fullButton(ui: *UiShell, comptime id_label: []const u8, label: []const u8, variant: ButtonVariant, opts: FocusOpts) bool {
    const elem_id = clay.ElementId.initStatic(id_label);
    const it = ui.interact(elem_id, opts);
    const style = buttonStyle(variant, it, opts);

    clay.open(elem_id, .{
        .layout = .{
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(40) },
            .padding = clay.Padding.axes(16, 8),
            .child_alignment = .{ .x = .center, .y = .center },
        },
        .background_color = style.bg,
        .corner_radius = clay.CornerRadius.all(radius.md),
        .border = .{ .color = style.border, .width = clay.BorderWidth.outside(style.border_w) },
    });
    defer clay.close();

    clay.text(label, theme.labelText());
    return it.activated;
}

/// Fixed-size button for modal footers and toolbars sharing the canonical `buttonStyle`.
pub fn sizedButton(
    ui: *UiShell,
    comptime id_label: []const u8,
    label: []const u8,
    width: f32,
    height: f32,
    variant: ButtonVariant,
    opts: FocusOpts,
) bool {
    const elem_id = clay.ElementId.initStatic(id_label);
    const it = ui.interact(elem_id, opts);
    const style = buttonStyle(variant, it, opts);

    clay.open(elem_id, .{
        .layout = .{
            .sizing = clay.Sizing.fixed(width, height),
            .child_alignment = .{ .x = .center, .y = .center },
        },
        .background_color = style.bg,
        .corner_radius = clay.CornerRadius.all(radius.md),
        .border = .{ .color = style.border, .width = clay.BorderWidth.outside(style.border_w) },
    });
    defer clay.close();

    clay.text(label, theme.labelText());
    return it.activated;
}

/// Opens a focusable picker row containing `segmentedOption` pills. While focused,
/// Left/Right are reported via the returned `Interaction.delta`. Pair with `closePicker`.
pub fn openPicker(ui: *UiShell, comptime id_label: []const u8) Interaction {
    const elem_id = clay.ElementId.initStatic(id_label);
    const it = ui.interact(elem_id, .{ .picker = true });

    clay.open(elem_id, .{
        .layout = .{
            .layout_direction = .left_to_right,
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
            .padding = clay.Padding.all(3),
            .child_gap = space.sm,
            .child_alignment = .{ .x = .left, .y = .center },
        },
        .corner_radius = clay.CornerRadius.all(radius.md),
        .border = .{
            .color = if (it.focused) colors.focus_ring else colors.transparent,
            .width = clay.BorderWidth.outside(2),
        },
    });
    // Chevrons are always laid out (transparent when unfocused) to avoid layout shift.
    clay.textStatic("\u{2039}", chevronText(it.focused));
    return it;
}

/// Closes a picker opened with `openPicker`.
pub fn closePicker(it: Interaction) void {
    clay.textStatic("\u{203A}", chevronText(it.focused));
    clay.close();
}

fn chevronText(focused: bool) clay.TextElementConfig {
    return theme.strongText(theme.font.heading, if (focused) colors.focus_ring else colors.transparent);
}

/// Steps an enum value by `delta`, clamping at the first/last value (no wrap).
pub fn stepEnum(comptime T: type, value: T, delta: i32) T {
    const vals = comptime std.enums.values(T);
    const idx = std.mem.indexOfScalar(T, vals, value) orelse 0;
    const max_i: i64 = @intCast(vals.len - 1);
    const new_i = std.math.clamp(@as(i64, @intCast(idx)) + delta, 0, max_i);
    return vals[@intCast(new_i)];
}

/// Selectable segmented pill used inside pickers. Clickable; not individually focusable.
pub fn segmentedOption(ui: *UiShell, comptime id_label: []const u8, label: []const u8, selected: bool) bool {
    const elem_id = clay.ElementId.initStatic(id_label);
    const it = ui.interact(elem_id, .{ .focusable = false });

    const bg = if (selected)
        colors.primary
    else if (it.hovered)
        colors.surface_hover
    else
        colors.surface;

    const border_col = if (selected) colors.border_accent else colors.border_subtle;

    clay.open(elem_id, .{
        .layout = .{
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(36) },
            .padding = clay.Padding.axes(12, 6),
            .child_alignment = .{ .x = .center, .y = .center },
        },
        .background_color = bg,
        .corner_radius = clay.CornerRadius.all(radius.sm),
        .border = .{ .color = border_col, .width = clay.BorderWidth.outside(if (selected) 2 else 1) },
    });
    defer clay.close();

    clay.text(label, if (selected) theme.labelText() else theme.coloredText(theme.font.body, colors.text_muted));
    return it.activated;
}

/// Shared chapter/course pack selector bar used on Title, Practice Select, and Leaderboards.
/// Emits `.step_pack` via Left/Right keyboard picker navigation or `<` / `>` arrow buttons.
pub fn packPicker(
    ui: *UiShell,
    comptime id_label: []const u8,
    packs: []const gravity_sniper.CoursePack,
    selected_index: usize,
) void {
    if (packs.len == 0) {
        clay.openAuto(.{
            .layout = .{
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .padding = clay.Padding.axes(space.md, 8),
                .child_alignment = .{ .x = .center, .y = .center },
            },
            .background_color = colors.surface,
            .corner_radius = clay.CornerRadius.all(radius.md),
            .border = .{ .color = colors.border_subtle, .width = clay.BorderWidth.outside(1) },
        });
        defer clay.close();
        clay.textStatic("No level packs found in levels/ — create one in the Level Editor.", theme.coloredText(theme.font.small, colors.accent_coral));
        return;
    }

    const idx = @min(selected_index, packs.len - 1);
    const pack = &packs[idx];
    const summary_txt = ui.fmt("{s}  ({d} Holes, Par {d})", .{
        pack.nameSlice(),
        pack.holeCount(),
        pack.totalPar(),
    });

    if (packs.len == 1) {
        clay.openAuto(.{
            .layout = .{
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .padding = clay.Padding.axes(space.md, 8),
                .child_alignment = .{ .x = .center, .y = .center },
            },
            .background_color = colors.surface,
            .corner_radius = clay.CornerRadius.all(radius.md),
            .border = .{ .color = colors.border_accent, .width = clay.BorderWidth.outside(1) },
        });
        defer clay.close();
        clay.text(summary_txt, theme.strongText(theme.font.body, colors.accent_cyan));
        return;
    }

    const picker = openPicker(ui, id_label);
    defer closePicker(picker);

    if (picker.delta != 0) {
        ui.emit(.{ .step_pack = picker.delta });
    }

    if (button(ui, id_label ++ "_prev", "<", .secondary, .{ .focusable = false })) {
        ui.emit(.{ .step_pack = -1 });
    }

    {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .top_to_bottom,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .child_alignment = .{ .x = .center, .y = .center },
                .child_gap = 2,
            },
        });
        defer clay.close();
        clay.text(summary_txt, theme.strongText(theme.font.body, colors.accent_cyan));
        clay.text(
            ui.fmt("Pack {d}/{d}", .{ idx + 1, packs.len }),
            theme.coloredText(theme.font.small, colors.text_muted),
        );
    }

    if (button(ui, id_label ++ "_next", ">", .secondary, .{ .focusable = false })) {
        ui.emit(.{ .step_pack = 1 });
    }
}

/// Compact HUD metric pill with muted caption and colored value.
pub fn statBadge(label: []const u8, value: []const u8, value_color: clay.Color) void {
    clay.openAuto(.{
        .layout = .{
            .sizing = .{ .width = clay.SizingAxis.fit(.{}), .height = clay.SizingAxis.fit(.{}) },
            .padding = clay.Padding.axes(10, 5),
            .child_gap = 6,
            .child_alignment = .{ .x = .left, .y = .center },
        },
        .background_color = colors.surface,
        .corner_radius = clay.CornerRadius.all(radius.sm),
        .border = .{ .color = colors.border_subtle, .width = clay.BorderWidth.outside(1) },
    });
    defer clay.close();

    clay.text(label, theme.strongText(theme.font.small, colors.text_muted));
    clay.text(value, theme.strongText(theme.font.body, value_color));
}

/// Labeled horizontal progress bar used for pre-set shot launch power.
pub fn powerBar(ui: *UiShell, ratio: f32) void {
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
        .corner_radius = clay.CornerRadius.all(radius.sm),
        .border = .{
            .color = colors.border_subtle,
            .width = clay.BorderWidth.outside(1),
        },
    });
    defer clay.close();

    clay.textStatic("PWR", theme.strongText(theme.font.small, colors.text_muted));

    // Bar track
    {
        clay.openAuto(.{
            .layout = .{
                .sizing = clay.Sizing.fixed(track_w, 12),
                .child_alignment = .{ .x = .left, .y = .center },
            },
            .background_color = colors.perf_graph_bg,
            .corner_radius = clay.CornerRadius.all(radius.sm),
            .border = .{ .color = colors.border_subtle, .width = clay.BorderWidth.outside(1) },
        });
        defer clay.close();

        clay.openAuto(.{
            .layout = .{ .sizing = clay.Sizing.fixed(fill_w, 10) },
            .background_color = colors.accent_gold,
            .corner_radius = clay.CornerRadius.all(radius.sm),
        });
        defer clay.close();
    }

    clay.text(ui.fmt("{d}%", .{pct}), theme.strongText(theme.font.small, colors.accent_gold));
}

/// Interactive two-column row for the Controls screen. Returns `true` when clicked or
/// activated with Enter to start key capture.
pub fn keybindRow(
    ui: *UiShell,
    index: u32,
    action_label: []const u8,
    key_label: []const u8,
    is_capturing: bool,
) bool {
    const elem_id = clay.ElementId.initIndex("keybind_row", index);
    const it = ui.interact(elem_id, .{});

    const bg = if (is_capturing)
        colors.primary
    else if (it.focused)
        colors.surface_hover
    else
        colors.surface;

    const border_col = if (is_capturing)
        colors.accent_gold
    else if (it.focused)
        colors.focus_ring
    else
        colors.border_subtle;

    clay.open(elem_id, .{
        .layout = .{
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(36) },
            .padding = clay.Padding.axes(14, 6),
            .child_alignment = .{ .x = .left, .y = .center },
        },
        .background_color = bg,
        .corner_radius = clay.CornerRadius.all(radius.sm),
        .border = .{
            .color = border_col,
            .width = clay.BorderWidth.outside(if (it.focused or is_capturing) 2 else 1),
        },
    });
    defer clay.close();

    clay.text(action_label, theme.bodyText());

    // Flex spacer pushing the key badge to the right edge.
    {
        clay.openAuto(.{ .layout = .{ .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(1) } } });
        defer clay.close();
    }

    if (is_capturing) {
        clay.textStatic("Press key...", theme.strongText(theme.font.body, colors.accent_gold));
    } else {
        clay.text(key_label, theme.strongText(theme.font.body, colors.accent_cyan));
    }

    return it.activated;
}

/// Key-cap badge followed by a muted action label, used in hint bars.
pub fn keyHint(key: []const u8, label: []const u8) void {
    clay.openAuto(.{
        .layout = .{
            .layout_direction = .left_to_right,
            .sizing = .{ .width = clay.SizingAxis.fit(.{}), .height = clay.SizingAxis.fit(.{}) },
            .child_gap = 6,
            .child_alignment = .{ .x = .left, .y = .center },
        },
    });
    defer clay.close();

    {
        clay.openAuto(.{
            .layout = .{
                .sizing = .{ .width = clay.SizingAxis.fit(.{}), .height = clay.SizingAxis.fit(.{}) },
                .padding = clay.Padding.axes(6, 1),
                .child_alignment = .{ .x = .center, .y = .center },
            },
            .background_color = colors.keycap_bg,
            .corner_radius = clay.CornerRadius.all(radius.sm),
            .border = .{ .color = colors.border_subtle, .width = clay.BorderWidth.outside(1) },
        });
        defer clay.close();
        clay.text(key, theme.strongText(theme.font.small, colors.text_primary));
    }

    clay.text(label, theme.mutedText());
}

/// Horizontal thin rule inside modal cards.
pub fn divider() void {
    clay.openAuto(.{
        .layout = .{ .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(1) } },
        .background_color = colors.border_subtle,
    });
    defer clay.close();
}

/// Horizontal padding between the slider element edge and track endpoints (shared with `ClayUiPass`).
pub const SLIDER_PAD_X: f32 = 7.0;
/// Minimum slider element width required for pointer hit-testing and track rendering (shared with `ClayUiPass`).
pub const SLIDER_MIN_WIDTH: f32 = 16.0;

pub const SliderConfig = struct {
    label: []const u8,
    value_text: []const u8,
    min: f32,
    max: f32,
    default: f32,
    step: f32 = 0.0,
    accent: clay.Color = colors.accent_cyan,
};

pub const SliderResult = struct {
    value: f32,
    changed: bool,
    dragging: bool = false,
};

/// Draggable horizontal slider with label, live value readout, default tick mark,
/// and smooth click-and-drag tracking across frames via `UiShell.active_drag_id`.
pub fn slider(
    ui: *UiShell,
    comptime id_label: []const u8,
    value: f32,
    cfg: SliderConfig,
) SliderResult {
    return sliderById(ui, clay.ElementId.initStatic(id_label), value, cfg);
}

/// Indexed variant of `slider` for dynamically generated inspector lists.
pub fn sliderIndexed(
    ui: *UiShell,
    comptime id_label: []const u8,
    index: u32,
    value: f32,
    cfg: SliderConfig,
) SliderResult {
    return sliderById(ui, clay.ElementId.initIndex(id_label, index), value, cfg);
}

fn sliderById(
    ui: *UiShell,
    track_id: clay.ElementId,
    value: f32,
    cfg: SliderConfig,
) SliderResult {
    const occluded = ui.isPointerOccluded();
    const hovered = !occluded and clay.pointerOver(track_id);

    var dragging = ui.continueDrag(track_id);
    if (!dragging and hovered) {
        dragging = ui.tryBeginDrag(track_id);
    }

    var out_val = std.math.clamp(value, cfg.min, cfg.max);
    var changed = false;

    if (dragging) {
        const data = clay.getElementData(track_id);
        if (data.found and data.bounding_box.width > SLIDER_MIN_WIDTH) {
            const inner_x = data.bounding_box.x + SLIDER_PAD_X;
            const inner_w = @max(@as(f32, 1.0), data.bounding_box.width - SLIDER_PAD_X * 2.0);
            const t = std.math.clamp((ui.mouse_pos.x - inner_x) / inner_w, 0.0, 1.0);
            var next = cfg.min + t * (cfg.max - cfg.min);
            if (cfg.step > 0.0) {
                next = cfg.min + @round((next - cfg.min) / cfg.step) * cfg.step;
            }
            next = std.math.clamp(next, cfg.min, cfg.max);
            if (@abs(next - out_val) > 1e-4) {
                out_val = next;
                changed = true;
            }
        }
    }

    const span = @max(@as(f32, 1e-5), cfg.max - cfg.min);
    const ratio = std.math.clamp((out_val - cfg.min) / span, 0.0, 1.0);
    const default_ratio = std.math.clamp((cfg.default - cfg.min) / span, 0.0, 1.0);

    clay.openAuto(.{
        .layout = .{
            .layout_direction = .top_to_bottom,
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
            .child_gap = 2,
        },
    });
    defer clay.close();

    // Label + value header row
    {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .left_to_right,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .child_alignment = .{ .x = .left, .y = .center },
            },
        });
        defer clay.close();

        clay.text(
            cfg.label,
            if (dragging) theme.strongText(theme.font.small, colors.text_primary) else theme.mutedText(),
        );
        {
            clay.openAuto(.{ .layout = .{ .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(1) } } });
            defer clay.close();
        }
        clay.text(
            cfg.value_text,
            theme.strongText(theme.font.small, if (dragging or hovered) cfg.accent else colors.text_primary),
        );
    }

    // Interactive track & thumb rendered via ClayUiPass `.slider` custom payload
    {
        clay.open(track_id, .{
            .layout = .{
                .sizing = .{
                    .width = clay.SizingAxis.grow(.{}),
                    .height = clay.SizingAxis.fixed(22),
                },
            },
            .custom = .{
                .custom_data = ui.allocCustom(.{
                    .slider = .{
                        .ratio = ratio,
                        .default_ratio = default_ratio,
                        .accent = cfg.accent,
                        .hovered = hovered,
                        .dragging = dragging,
                    },
                }),
            },
        });
        defer clay.close();
    }

    return .{ .value = out_val, .changed = changed, .dragging = dragging };
}

/// Position and drag offset state for a draggable floating tool window.
pub const FloatingWindowState = struct {
    initialized_pos: bool = false,
    x: f32 = 0.0,
    y: f32 = 66.0,
    drag_offset_x: f32 = 0.0,
    drag_offset_y: f32 = 0.0,
};

pub const FloatingWindowOpts = struct {
    window_id: clay.ElementId,
    title_bar_id: clay.ElementId,
    close_btn_id: clay.ElementId,
    title: []const u8,
    shortcut: []const u8,
    accent: clay.Color,
    border_active_color: clay.Color = colors.border_accent,
    width: f32 = 316.0,
    estimated_height: f32 = 300.0,
    initial_x: f32,
    initial_y: f32 = 66.0,
    z_index: i16 = 40,
    /// Highlight the outer window border when an interior widget (e.g. a slider) is dragging.
    highlight_border: bool = false,
};

/// Opens a draggable, screen-clamped floating tool window with a shared title bar and close button.
/// Uses `UiShell.active_drag_id` and floating occlusion so overlapping windows only drag the topmost
/// window. Returns `true` when the close button was clicked. Pair with `defer clay.close();`.
pub fn openFloatingWindow(ui: *UiShell, state: *FloatingWindowState, opts: FloatingWindowOpts) bool {
    if (!state.initialized_pos) {
        state.x = opts.initial_x;
        state.y = opts.initial_y;
        state.initialized_pos = true;
    }

    const occluded = ui.isPointerOccluded();
    var dragging = ui.continueDrag(opts.title_bar_id);
    if (dragging) {
        state.x = ui.mouse_pos.x - state.drag_offset_x;
        state.y = ui.mouse_pos.y - state.drag_offset_y;
    } else if (!occluded and clay.pointerOver(opts.title_bar_id) and !clay.pointerOver(opts.close_btn_id)) {
        if (ui.tryBeginDrag(opts.title_bar_id)) {
            dragging = true;
            state.drag_offset_x = ui.mouse_pos.x - state.x;
            state.drag_offset_y = ui.mouse_pos.y - state.y;
        }
    }

    // Clamp within screen bounds so the window can never be dragged off-screen or lost on resize.
    const prev_box = clay.getElementData(opts.window_id);
    const win_h: f32 = if (prev_box.found and prev_box.bounding_box.height > 1.0)
        prev_box.bounding_box.height
    else
        opts.estimated_height;

    const max_x = @max(0.0, ui.screen_dims.width - opts.width);
    const max_y = @max(0.0, ui.screen_dims.height - @min(win_h, ui.screen_dims.height));
    state.x = std.math.clamp(state.x, 0.0, max_x);
    state.y = std.math.clamp(state.y, 0.0, max_y);

    const active_border = dragging or opts.highlight_border;
    clay.open(opts.window_id, .{
        .layout = .{
            .layout_direction = .top_to_bottom,
            .sizing = .{
                .width = clay.SizingAxis.fixed(opts.width),
                .height = clay.SizingAxis.fit(.{}),
            },
        },
        .background_color = colors.perf_window_bg,
        .corner_radius = clay.CornerRadius.all(radius.md),
        .border = .{
            .color = if (active_border) opts.border_active_color else colors.border_subtle,
            .width = clay.BorderWidth.outside(if (active_border) 2 else 1),
        },
        .floating = .{
            .offset = .{ .x = state.x, .y = state.y },
            .attach_to = .root,
            .attach_points = .{ .element = .left_top, .parent = .left_top },
            .z_index = opts.z_index,
        },
    });

    // Shared title bar chrome (status dot, title, shortcut hint, close button)
    const title_hovered = !occluded and clay.pointerOver(opts.title_bar_id);
    const bar_bg = if (dragging or title_hovered) colors.surface else colors.bar_bg;
    {
        clay.open(opts.title_bar_id, .{
            .layout = .{
                .layout_direction = .left_to_right,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(30) },
                .padding = clay.Padding.axes(10, 4),
                .child_gap = 6,
                .child_alignment = .{ .x = .left, .y = .center },
            },
            .background_color = bar_bg,
            .corner_radius = .{
                .top_left = radius.md,
                .top_right = radius.md,
                .bottom_left = 0,
                .bottom_right = 0,
            },
            .border = .{
                .color = colors.border_accent,
                .width = .{ .bottom = 1 },
            },
        });
        defer clay.close();

        {
            clay.openAuto(.{
                .layout = .{ .sizing = clay.Sizing.fixed(7, 7) },
                .background_color = opts.accent,
                .corner_radius = clay.CornerRadius.all(radius.sm),
            });
            defer clay.close();
        }

        clay.text(opts.title, theme.strongText(theme.font.small, opts.accent));
        clay.text(opts.shortcut, theme.mutedText());

        {
            clay.openAuto(.{ .layout = .{ .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(1) } } });
            defer clay.close();
        }

        const close_it = ui.interact(opts.close_btn_id, .{ .focusable = false });
        {
            clay.open(opts.close_btn_id, .{
                .layout = .{
                    .sizing = clay.Sizing.fixed(20, 20),
                    .child_alignment = .{ .x = .center, .y = .center },
                },
                .background_color = if (close_it.hovered) colors.danger else colors.transparent,
                .corner_radius = clay.CornerRadius.all(radius.sm),
                .border = .{
                    .color = if (close_it.hovered) colors.accent_coral else colors.border_subtle,
                    .width = clay.BorderWidth.outside(1),
                },
            });
            defer clay.close();

            clay.textStatic(
                "\u{00D7}",
                theme.strongText(theme.font.body, if (close_it.hovered) colors.text_primary else colors.text_muted),
            );
        }
        return close_it.activated;
    }
}

pub const StatusTogglePillOpts = struct {
    label: []const u8,
    shortcut: []const u8,
    active: bool,
    active_color: clay.Color,
    inactive_text_color: clay.Color = colors.text_muted,
    active_border_color: clay.Color = colors.border_accent,
    inactive_border_color: clay.Color = colors.border_subtle,
};

/// Compact bottom-bar toggle pill with label + hotkey hint (e.g. `GRAVITY F4`, `60 FPS F3`).
/// Returns `true` when clicked.
pub fn statusTogglePill(ui: *UiShell, comptime id_label: []const u8, opts: StatusTogglePillOpts) bool {
    const btn_id = clay.ElementId.initStatic(id_label);
    const it = ui.interact(btn_id, .{ .focusable = false });
    {
        clay.open(btn_id, .{
            .layout = .{
                .layout_direction = .left_to_right,
                .sizing = .{ .width = clay.SizingAxis.fit(.{}), .height = clay.SizingAxis.fit(.{}) },
                .padding = clay.Padding.axes(8, 2),
                .child_gap = 6,
                .child_alignment = .{ .x = .center, .y = .center },
            },
            .background_color = if (opts.active)
                colors.surface_hover
            else if (it.hovered)
                colors.surface
            else
                colors.transparent,
            .corner_radius = clay.CornerRadius.all(radius.sm),
            .border = .{
                .color = if (opts.active)
                    opts.active_border_color
                else if (it.hovered)
                    colors.border_accent
                else
                    opts.inactive_border_color,
                .width = clay.BorderWidth.outside(1),
            },
        });
        defer clay.close();

        clay.text(
            opts.label,
            if (opts.active)
                theme.strongText(theme.font.small, opts.active_color)
            else
                theme.coloredText(theme.font.small, opts.inactive_text_color),
        );
        clay.text(opts.shortcut, theme.mutedText());
    }
    return it.activated;
}

/// Opens a full-screen dimmed floating modal backdrop centered on screen. Pair with `defer clay.close();`.
pub fn openModalBackdrop(comptime id_label: []const u8) void {
    clay.open(clay.ElementId.initStatic(id_label), .{
        .layout = .{
            .sizing = clay.Sizing.grow_both,
            .child_alignment = .{ .x = .center, .y = .center },
            .padding = clay.Padding.all(space.lg),
        },
        .background_color = colors.bg_backdrop,
        .floating = .{
            .attach_to = .root,
            .z_index = 20,
        },
    });
}

/// Opens a styled centered modal card container. Pair with `defer clay.close();`.
pub fn openCard(comptime id_label: []const u8, width: f32) void {
    clay.open(clay.ElementId.initStatic(id_label), .{
        .layout = .{
            .layout_direction = .top_to_bottom,
            .sizing = .{ .width = clay.SizingAxis.fixed(width), .height = clay.SizingAxis.fit(.{}) },
            .padding = clay.Padding.all(space.lg),
            .child_gap = space.md,
        },
        .background_color = colors.card_bg,
        .corner_radius = clay.CornerRadius.all(radius.lg),
        .border = .{ .color = colors.border_accent, .width = clay.BorderWidth.outside(2) },
    });
}

test "stepEnum - clamps at both ends" {
    const E = enum { a, b, c };
    try std.testing.expectEqual(E.b, stepEnum(E, .a, 1));
    try std.testing.expectEqual(E.a, stepEnum(E, .a, -1));
    try std.testing.expectEqual(E.c, stepEnum(E, .c, 1));
    try std.testing.expectEqual(E.b, stepEnum(E, .c, -1));
}
