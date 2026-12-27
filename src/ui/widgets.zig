//! Small, reusable immediate-mode Clay UI widgets.
//! Interactive widgets return `bool` (`clicked` or keyboard-activated) directly at the
//! declaration site, eliminating manual central ID tables and multi-file button wiring.
//! Focusable widgets register with `UiShell.interact` and draw a focus ring when focused.
const std = @import("std");
const clay = @import("clay");
const contract = @import("contract.zig");
const theme = @import("theme.zig");
const shell = @import("shell.zig");

const UiShell = shell.UiShell;
const FocusOpts = contract.FocusOpts;
pub const FloatingWindowState = contract.FloatingWindowState;
const Interaction = contract.Interaction;
const colors = theme.colors;
const space = theme.space;
const radius = theme.radius;

pub const ButtonVariant = enum {
    primary,
    secondary,
    danger,
    ghost,
};

pub const StyledButtonOpts = struct {
    width: f32,
    height: f32,
    variant: ButtonVariant = .secondary,
    focus: FocusOpts = .{},
    enabled: bool = true,
    active: bool = false,
    muted_when_inactive: bool = false,
    corner_radius: f32 = radius.md,
};

const ButtonStyle = struct {
    bg: clay.Color,
    border: clay.Color,
    border_w: u16,
    text: clay.TextElementConfig,
};

fn resolveButtonStyle(
    variant: ButtonVariant,
    it: Interaction,
    focus: FocusOpts,
    enabled: bool,
    active: bool,
    muted_when_inactive: bool,
) ButtonStyle {
    if (!enabled) {
        return .{
            .bg = colors.bar_bg,
            .border = colors.border_subtle,
            .border_w = 1,
            .text = theme.coloredText(theme.font.body, colors.text_muted),
        };
    }

    // Focusable widgets highlight on focus only (mouse hover moves focus), so there is
    // never more than one highlighted item. Non-focusable widgets highlight on hover.
    const lit = if (focus.focusable) it.focused else it.hovered;
    const eff_variant: ButtonVariant = if (active and variant == .secondary) .primary else variant;

    const bg = switch (eff_variant) {
        .primary => if (lit) colors.primary_hover else colors.primary,
        .secondary => if (lit) colors.surface_hover else colors.surface,
        .danger => if (lit) colors.danger_hover else colors.danger,
        .ghost => if (lit) colors.surface else colors.transparent,
    };
    var text_cfg = if (muted_when_inactive and !active)
        theme.coloredText(theme.font.body, colors.text_muted)
    else
        theme.labelText();

    if (eff_variant == .danger) text_cfg.text_color = colors.accent_coral;
    if (it.focused) {
        if (eff_variant != .danger) text_cfg.text_color = colors.focus_ring;
        return .{ .bg = bg, .border = colors.focus_ring, .border_w = 1, .text = text_cfg };
    }
    const border = switch (eff_variant) {
        .primary => colors.border_accent,
        .danger => if (lit) colors.accent_coral else colors.border_subtle,
        else => if (lit) colors.border_accent else colors.border_subtle,
    };
    return .{ .bg = bg, .border = border, .border_w = 1, .text = text_cfg };
}

fn buttonImpl(
    ui: *UiShell,
    elem_id: clay.ElementId,
    label: []const u8,
    sizing: clay.Sizing,
    padding: clay.Padding,
    corner_radius: f32,
    variant: ButtonVariant,
    focus: FocusOpts,
    enabled: bool,
    active: bool,
    muted_when_inactive: bool,
) bool {
    const eff_focus: FocusOpts = if (enabled) focus else .{ .focusable = false };
    const it = ui.interact(elem_id, eff_focus);
    const style = resolveButtonStyle(variant, it, eff_focus, enabled, active, muted_when_inactive);

    clay.open(elem_id, .{
        .layout = .{
            .sizing = sizing,
            .padding = padding,
            .child_alignment = .{ .x = .center, .y = .center },
        },
        .background_color = style.bg,
        .corner_radius = clay.CornerRadius.all(corner_radius),
        .border = .{ .color = style.border, .width = clay.BorderWidth.outside(style.border_w) },
    });
    defer clay.close();

    clay.text(label, style.text);
    return enabled and it.activated;
}

/// Fit-width button. Returns `true` when clicked or activated with Enter while focused.
pub fn button(ui: *UiShell, comptime id_label: []const u8, label: []const u8, variant: ButtonVariant, opts: FocusOpts) bool {
    return buttonImpl(
        ui,
        clay.ElementId.initStatic(id_label),
        label,
        .{ .width = clay.SizingAxis.fit(.{}), .height = clay.SizingAxis.fit(.{}) },
        clay.Padding.axes(16, 9),
        radius.md,
        variant,
        opts,
        true,
        false,
        false,
    );
}

/// Full-width menu button for modal cards (Pause, Title, Summary).
pub fn fullButton(ui: *UiShell, comptime id_label: []const u8, label: []const u8, variant: ButtonVariant, opts: FocusOpts) bool {
    return buttonImpl(
        ui,
        clay.ElementId.initStatic(id_label),
        label,
        .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(40) },
        clay.Padding.axes(16, 8),
        radius.md,
        variant,
        opts,
        true,
        false,
        false,
    );
}

/// Fixed-size button for modal footers and toolbars sharing the canonical button styling.
pub fn sizedButton(
    ui: *UiShell,
    comptime id_label: []const u8,
    label: []const u8,
    width: f32,
    height: f32,
    variant: ButtonVariant,
    opts: FocusOpts,
) bool {
    return styledButton(ui, id_label, label, .{
        .width = width,
        .height = height,
        .variant = variant,
        .focus = opts,
    });
}

/// Fixed-size button supporting disabled, active/toggled, and muted-inactive states.
pub fn styledButton(
    ui: *UiShell,
    comptime id_label: []const u8,
    label: []const u8,
    opts: StyledButtonOpts,
) bool {
    return buttonImpl(
        ui,
        clay.ElementId.initStatic(id_label),
        label,
        clay.Sizing.fixed(opts.width, opts.height),
        .{},
        opts.corner_radius,
        opts.variant,
        opts.focus,
        opts.enabled,
        opts.active,
        opts.muted_when_inactive,
    );
}

/// Flexible horizontal spacer pushing subsequent row siblings to the right edge.
pub fn spacer() void {
    clay.openAuto(.{
        .layout = .{ .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(1) } },
    });
    defer clay.close();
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
    return segmentedOptionById(ui, clay.ElementId.initStatic(id_label), label, selected, false);
}

/// Indexed selectable segmented pill for dynamic tab/option lists inside pickers.
pub fn segmentedOptionIndexed(
    ui: *UiShell,
    comptime id_label: []const u8,
    index: u32,
    label: []const u8,
    selected: bool,
) bool {
    return segmentedOptionById(ui, clay.ElementId.initIndex(id_label, index), label, selected, true);
}

fn segmentedOptionById(
    ui: *UiShell,
    elem_id: clay.ElementId,
    label: []const u8,
    selected: bool,
    compact: bool,
) bool {
    const it = ui.interact(elem_id, .{ .focusable = false });

    const bg = if (selected)
        colors.primary
    else if (it.hovered)
        colors.surface_hover
    else if (compact)
        colors.transparent
    else
        colors.surface;

    const border_col = if (selected) colors.border_accent else colors.border_subtle;

    clay.open(elem_id, .{
        .layout = .{
            .sizing = .{
                .width = clay.SizingAxis.grow(.{}),
                .height = if (compact) clay.SizingAxis.fit(.{}) else clay.SizingAxis.fixed(36),
            },
            .padding = if (compact) clay.Padding.axes(4, 6) else clay.Padding.axes(12, 6),
            .child_alignment = .{ .x = .center, .y = .center },
        },
        .background_color = bg,
        .corner_radius = clay.CornerRadius.all(radius.sm),
        .border = if (compact) .{} else .{
            .color = border_col,
            .width = clay.BorderWidth.outside(if (selected) 2 else 1),
        },
    });
    defer clay.close();

    clay.text(
        label,
        if (compact)
            theme.coloredText(theme.font.small, colors.text_primary)
        else if (selected)
            theme.labelText()
        else
            theme.coloredText(theme.font.body, colors.text_muted),
    );
    return it.activated;
}

/// Focusable horizontal stepper row with Left/Right keyboard stepping and clickable `-` / `+` buttons.
pub fn stepperRow(
    ui: *UiShell,
    comptime picker_id: []const u8,
    comptime prev_id: []const u8,
    comptime next_id: []const u8,
    value_label: []const u8,
    can_prev: bool,
    can_next: bool,
) i32 {
    const it = openPicker(ui, picker_id);
    defer closePicker(it);

    var delta: i32 = it.delta;

    if (styledButton(ui, prev_id, "-", .{
        .width = 38,
        .height = 34,
        .variant = .secondary,
        .focus = .{ .focusable = false },
        .enabled = can_prev,
        .corner_radius = radius.sm,
    })) {
        delta -= 1;
    }

    {
        clay.openAuto(.{
            .layout = .{
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(34) },
                .child_alignment = .{ .x = .center, .y = .center },
            },
            .background_color = colors.surface,
            .corner_radius = clay.CornerRadius.all(radius.sm),
            .border = .{
                .color = if (it.focused) colors.border_accent else colors.border_subtle,
                .width = clay.BorderWidth.outside(1),
            },
        });
        defer clay.close();

        clay.text(value_label, theme.labelText());
    }

    if (styledButton(ui, next_id, "+", .{
        .width = 38,
        .height = 34,
        .variant = .secondary,
        .focus = .{ .focusable = false },
        .enabled = can_next,
        .corner_radius = radius.sm,
    })) {
        delta += 1;
    }

    return delta;
}

/// Generic cycling selector bar displaying a title + optional subtitle with `<` / `>` buttons
/// and Left/Right keyboard picker stepping. Returns the requested step delta (`-1`, `0`, `+1`).
pub fn cyclePicker(
    ui: *UiShell,
    comptime id_label: []const u8,
    title: ?[]const u8,
    subtitle: ?[]const u8,
    empty_message: []const u8,
    can_cycle: bool,
) i32 {
    const title_txt = title orelse {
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
        clay.text(empty_message, theme.coloredText(theme.font.small, colors.accent_coral));
        return 0;
    };

    if (!can_cycle) {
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
        clay.text(title_txt, theme.strongText(theme.font.body, colors.accent_cyan));
        return 0;
    }

    const picker = openPicker(ui, id_label);
    defer closePicker(picker);

    var delta: i32 = picker.delta;
    if (button(ui, id_label ++ "_prev", "<", .secondary, .{ .focusable = false })) {
        delta -= 1;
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
        clay.text(title_txt, theme.strongText(theme.font.body, colors.accent_cyan));
        if (subtitle) |sub| {
            clay.text(sub, theme.coloredText(theme.font.small, colors.text_muted));
        }
    }

    if (button(ui, id_label ++ "_next", ">", .secondary, .{ .focusable = false })) {
        delta += 1;
    }

    return delta;
}

/// Inline label and value share a baseline without a separate panel per metric.
pub fn hudMetric(label: []const u8, value: []const u8, value_color: clay.Color) void {
    clay.openAuto(.{
        .layout = .{
            .sizing = .{ .width = clay.SizingAxis.fit(.{}), .height = clay.SizingAxis.fit(.{}) },
            .child_gap = 6,
            .child_alignment = .{ .x = .left, .y = .center },
        },
    });
    defer clay.close();

    clay.text(label, theme.coloredText(theme.font.body, colors.text_muted));
    clay.text(value, theme.strongText(theme.font.body, value_color));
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
    hovered: bool = false,
};

/// Range and look of a slider rail without its label row.
pub const TrackConfig = struct {
    min: f32,
    max: f32,
    default: f32,
    step: f32 = 0.0,
    accent: clay.Color = colors.accent_cyan,
    /// A disabled track keeps its size but ignores the pointer.
    enabled: bool = true,
};

/// Slider rail alone, for toolbars. Values beyond the range pin the thumb at that end.
pub fn sliderTrack(ui: *UiShell, comptime id_label: []const u8, value: f32, width: clay.SizingAxis, cfg: TrackConfig) SliderResult {
    const id = clay.ElementId.initStatic(id_label);
    const result = trackInput(ui, id, value, cfg);
    drawTrack(ui, id, result, width, cfg);
    return result;
}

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
    const track: TrackConfig = .{
        .min = cfg.min,
        .max = cfg.max,
        .default = cfg.default,
        .step = cfg.step,
        .accent = cfg.accent,
    };
    const result = trackInput(ui, track_id, value, track);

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
            if (result.dragging) theme.strongText(theme.font.small, colors.text_primary) else theme.mutedText(),
        );
        spacer();
        clay.text(
            cfg.value_text,
            theme.strongText(theme.font.small, if (result.dragging or result.hovered) cfg.accent else colors.text_primary),
        );
    }

    drawTrack(ui, track_id, result, clay.SizingAxis.grow(.{}), track);
    return result;
}

fn trackInput(ui: *UiShell, track_id: clay.ElementId, value: f32, cfg: TrackConfig) SliderResult {
    var out_val = std.math.clamp(value, cfg.min, cfg.max);
    if (!cfg.enabled) return .{ .value = out_val, .changed = false };

    const hovered = !ui.isPointerOccluded() and clay.pointerOver(track_id);

    var dragging = ui.continueDrag(track_id);
    if (!dragging and hovered) {
        dragging = ui.tryBeginDrag(track_id);
    }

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

    return .{ .value = out_val, .changed = changed, .dragging = dragging, .hovered = hovered };
}

/// Interactive rail and thumb rendered via the ClayUiPass `.slider` custom payload.
fn drawTrack(ui: *UiShell, track_id: clay.ElementId, state: SliderResult, width: clay.SizingAxis, cfg: TrackConfig) void {
    const span = @max(@as(f32, 1e-5), cfg.max - cfg.min);
    clay.open(track_id, .{
        .layout = .{ .sizing = .{ .width = width, .height = clay.SizingAxis.fixed(22) } },
        .custom = .{
            .custom_data = ui.allocCustom(.{
                .slider = .{
                    .ratio = std.math.clamp((state.value - cfg.min) / span, 0.0, 1.0),
                    .default_ratio = std.math.clamp((cfg.default - cfg.min) / span, 0.0, 1.0),
                    .accent = if (cfg.enabled) cfg.accent else colors.text_disabled,
                    .hovered = state.hovered,
                    .dragging = state.dragging,
                    .enabled = cfg.enabled,
                },
            }),
        },
    });
    clay.close();
}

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
        .border = .{ .color = colors.border_subtle, .width = clay.BorderWidth.outside(1) },
    });
}

test "stepEnum - clamps at both ends" {
    const E = enum { a, b, c };
    try std.testing.expectEqual(E.b, stepEnum(E, .a, 1));
    try std.testing.expectEqual(E.a, stepEnum(E, .a, -1));
    try std.testing.expectEqual(E.c, stepEnum(E, .c, 1));
    try std.testing.expectEqual(E.b, stepEnum(E, .c, -1));
}

/// One owned single-line draft per shell. A submit remains focused until the
/// owner acknowledges it on the following frame, possibly with an error.
pub const TextField = struct {
    const Frame = @import("input.zig").TextFrame;
    pub const Result = enum { none, changed, commit, cancel };
    id: u32 = 0,
    bytes: [512]u8 = undefined,
    len: usize = 0,
    caret: usize = 0,
    submitted: bool = false,
    message: []const u8 = "",

    pub fn text(self: *const TextField) []const u8 {
        return self.bytes[0..self.len];
    }
    pub fn focus(self: *TextField, id: u32, value: []const u8) void {
        if (value.len > self.bytes.len or !std.unicode.utf8ValidateSlice(value)) return;
        self.* = .{ .id = id, .caret = value.len, .len = value.len };
        @memcpy(self.bytes[0..value.len], value);
    }
    pub fn acknowledge(self: *TextField, err: ?[]const u8) void {
        if (!self.submitted) return;
        self.submitted = false;
        if (err) |msg| self.message = msg else self.* = .{};
    }
    fn previous(self: *const TextField) usize {
        var i = self.caret -| 1;
        while (i > 0 and self.bytes[i] & 0xc0 == 0x80) i -= 1;
        return i;
    }
    fn next(self: *const TextField) usize {
        var i = @min(self.caret + 1, self.len);
        while (i < self.len and self.bytes[i] & 0xc0 == 0x80) i += 1;
        return i;
    }
    pub fn edit(self: *TextField, frame: Frame, outside: bool) Result {
        if (outside or frame.escape) {
            self.* = .{};
            return .cancel;
        }
        if (frame.home) self.caret = 0;
        if (frame.end) self.caret = self.len;
        if (frame.left) self.caret = self.previous();
        if (frame.right) self.caret = self.next();
        const start = if (frame.backspace) self.previous() else self.caret;
        const end = if (frame.delete) self.next() else self.caret;
        @memmove(self.bytes[start..][0 .. self.len - end], self.bytes[end..self.len]);
        self.len -= end - start;
        self.caret = start;
        var n = @min(frame.len, self.bytes.len - self.len);
        while (n > 0 and n < frame.len and frame.bytes[n] & 0xc0 == 0x80) n -= 1;
        @memmove(self.bytes[self.caret + n ..][0 .. self.len - self.caret], self.bytes[self.caret..self.len]);
        @memcpy(self.bytes[self.caret..][0..n], frame.bytes[0..n]);
        self.len += n;
        self.caret += n;
        if (frame.enter) {
            self.submitted = true;
            return .commit;
        }
        if (n != 0 or start != end) {
            self.message = "";
            return .changed;
        }
        return .none;
    }

    pub fn draw(ui: *UiShell, id: clay.ElementId, value: []const u8) Result {
        const field = &ui.field;
        const over = clay.pointerOver(id);
        if (field.id == 0 and ui.mouse_pressed and over and !ui.isPointerOccluded() and !ui.isAnyDragging()) {
            field.focus(id.id, value);
            ui.keyboard_claimed = true;
        }
        ui.noteTextField(id);
        const focused = field.id == id.id;
        const result: Result = if (focused) blk: {
            ui.keyboard_claimed = true;
            break :blk field.edit(ui.text_input, ui.mouse_pressed and !over);
        } else .none;
        const active = field.id == id.id;
        const err = active and field.message.len > 0;
        clay.open(id, .{
            .layout = .{ .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(24) }, .padding = clay.Padding.axes(5, 2), .child_alignment = .{ .y = .center } },
            .background_color = colors.surface,
            .border = .{ .color = if (err) colors.accent_coral else if (active) colors.accent_cyan else colors.border_subtle, .width = clay.BorderWidth.outside(1) },
            .clip = .{ .horizontal = true },
        });
        defer clay.close();
        var style = theme.coloredText(theme.font.small, colors.text_primary);
        style.wrap_mode = .none;
        if (active) {
            const width = @max(35, clay.getElementData(id).bounding_box.width - 16);
            var start: usize = 0;
            while (start < field.caret and @import("fonts.zig").clayMeasureText(field.bytes[start..field.caret], &style).width > width) {
                start += 1;
                while (start < field.caret and field.bytes[start] & 0xc0 == 0x80) start += 1;
            }
            clay.text(ui.fmt("{s}|{s}", .{ field.bytes[start..field.caret], field.bytes[field.caret..field.len] }), style);
            if (err) {
                clay.openAuto(.{ .floating = .{ .attach_to = .parent, .attach_points = .{ .element = .left_top, .parent = .left_bottom }, .z_index = 46, .clip_to = .none }, .background_color = colors.card_bg, .layout = .{ .padding = clay.Padding.all(4) } });
                clay.text(field.message, theme.coloredText(theme.font.small, colors.accent_coral));
                clay.close();
            }
        } else clay.text(ui.fmt("{s}", .{value}), style);
        return result;
    }
};

test "TextField scalar edits, repeats, overflow, validation and dismissal" {
    const t = std.testing;
    var f: TextField = .{};
    f.focus(1, "aé界");
    _ = f.edit(.{ .left = true }, false);
    _ = f.edit(.{ .backspace = true }, false);
    try t.expectEqualStrings("a界", f.text());
    _ = f.edit(.{ .home = true }, false);
    _ = f.edit(.{ .right = true }, false);
    _ = f.edit(.{ .delete = true }, false);
    try t.expectEqualStrings("a", f.text());
    var frame: TextField.Frame = .{};
    frame.insert("🚀");
    for (0..150) |_| _ = f.edit(frame, false);
    try t.expectEqual(509, f.len);
    for (0..130) |_| _ = f.edit(.{ .left = true }, false);
    try t.expectEqual(0, f.caret);
    try t.expectEqual(.commit, f.edit(.{ .end = true, .enter = true }, false));
    f.acknowledge("Invalid");
    try t.expect(f.id == 1 and f.caret == 509 and f.message.len > 0);
    try t.expectEqual(.cancel, f.edit(.{ .escape = true }, false));
    f.focus(2, "draft");
    try t.expectEqual(.cancel, f.edit(.{}, true));
    try t.expectEqual(0, f.id);
}
