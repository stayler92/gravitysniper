//! Compact Clay widgets shared across the Level Editor workspace panels.
const std = @import("std");
const clay = @import("clay");
const theme = @import("../../theme.zig");
const fonts = @import("../../fonts.zig");
const ui_contract = @import("../../contract.zig");
const widgets = @import("../../widgets.zig");
const shell = @import("../../shell.zig");

const chrome = @import("chrome.zig");

pub const UiIconId = ui_contract.UiIconId;
const UiShell = shell.UiShell;
const colors = theme.colors;
const radius = theme.radius;

pub fn toolBtn(
    ui: *UiShell,
    comptime id_label: []const u8,
    label: []const u8,
    active: bool,
    variant: widgets.ButtonVariant,
) bool {
    return toolBtnSized(ui, id_label, label, active, variant, clay.SizingAxis.fit(.{}));
}

pub fn toolBtnSized(
    ui: *UiShell,
    comptime id_label: []const u8,
    label: []const u8,
    active: bool,
    variant: widgets.ButtonVariant,
    width: clay.SizingAxis,
) bool {
    const id = clay.ElementId.initStatic(id_label);
    const it = ui.interact(id, .{ .focusable = false });

    const bg = switch (variant) {
        .primary => if (it.hovered) colors.primary_hover else colors.primary,
        .danger => if (it.hovered) colors.danger_hover else colors.danger,
        .secondary => if (active) colors.primary else if (it.hovered) colors.surface_hover else colors.surface,
        .ghost => if (active) colors.surface_hover else if (it.hovered) colors.surface else colors.transparent,
    };
    const border_col = if (active or it.hovered) colors.border_accent else colors.border_subtle;

    clay.open(id, .{
        .layout = .{
            .sizing = .{ .width = width, .height = clay.SizingAxis.fixed(28) },
            .padding = clay.Padding.axes(8, 3),
            .child_alignment = .{ .x = .center, .y = .center },
        },
        .background_color = bg,
        .corner_radius = clay.CornerRadius.all(radius.sm),
        .border = .{ .color = border_col, .width = clay.BorderWidth.outside(1) },
    });
    defer clay.close();

    clay.text(label, theme.strongText(theme.font.small, if (active or variant == .primary or variant == .danger) colors.text_primary else colors.text_muted));
    return it.activated;
}

pub const ICON_BUTTON_SIZE: f32 = 28.0;
const ICON_SIZE: f32 = 16.0;

/// Tooltip placement, chosen so the hint stays on screen.
pub const HintSide = enum { below, below_left, right };

pub const IconButtonOpts = struct {
    icon: UiIconId,
    hint: []const u8,
    hint_side: HintSide = .below,
    /// Optional text beside the icon.
    label: ?[]const u8 = null,
    width: f32 = ICON_BUTTON_SIZE,
    active: bool = false,
    enabled: bool = true,
    /// Emphasized primary action.
    accent: bool = false,
};

pub fn iconButton(ui: *UiShell, id: clay.ElementId, opts: IconButtonOpts) bool {
    const it = ui.interact(id, .{ .focusable = false });
    const lit = opts.enabled and it.hovered;
    clay.open(id, .{
        .layout = .{
            .sizing = clay.Sizing.fixed(opts.width, ICON_BUTTON_SIZE),
            .child_gap = 5,
            .child_alignment = .{ .x = .center, .y = .center },
        },
        .background_color = if (opts.accent)
            (if (lit) colors.primary_hover else colors.primary)
        else if (opts.enabled and opts.active)
            colors.surface_hover
        else if (lit) colors.surface else colors.transparent,
        .corner_radius = clay.CornerRadius.all(radius.sm),
        .border = if (opts.accent or lit) .{
            .color = colors.border_accent,
            .width = clay.BorderWidth.outside(1),
        } else .{},
    });
    defer clay.close();

    const tint = if (!opts.enabled)
        colors.text_disabled
    else if (opts.accent)
        colors.accent_green
    else if (opts.active)
        colors.accent_cyan
    else if (lit) colors.text_primary else colors.text_muted;
    icon(ui, opts.icon, ICON_SIZE, tint);
    if (opts.label) |label| clay.text(label, theme.strongText(theme.font.small, if (opts.active) colors.text_primary else colors.text_muted));
    if (it.hovered and !ui.isAnyDragging()) tooltip(ui, id, opts.hint, opts.hint_side);
    return opts.enabled and it.activated;
}

/// Vector icon scaled and tinted by `ClayUiPass`.
pub fn icon(ui: *UiShell, id: UiIconId, size: f32, tint: clay.Color) void {
    clay.openAuto(.{
        .layout = .{ .sizing = clay.Sizing.fixed(size, size) },
        .custom = .{ .custom_data = ui.allocCustom(.{ .icon = .{ .id = id, .tint = tint } }) },
    });
    clay.close();
}

/// Floating hint attached to the open element. It never intercepts the pointer.
pub fn tooltip(ui: *UiShell, id: clay.ElementId, text: []const u8, side: HintSide) void {
    const anchor = clay.getElementData(id).bounding_box;
    const above = anchor.y > ui.screen_dims.height / 2;
    const width = @max(1, ui.screen_dims.width - anchor.x - anchor.width - 30);
    clay.openAuto(.{
        .layout = .{ .layout_direction = .top_to_bottom, .padding = clay.Padding.axes(8, 4) },
        .background_color = colors.card_bg,
        .corner_radius = clay.CornerRadius.all(radius.sm),
        .border = .{ .color = colors.border_accent, .width = clay.BorderWidth.outside(1) },
        .floating = .{
            .attach_to = .parent,
            .attach_points = switch (side) {
                .below => .{ .element = .left_top, .parent = .left_bottom },
                .below_left => .{ .element = .right_top, .parent = .right_bottom },
                .right => if (above) .{ .element = .left_bottom, .parent = .right_bottom } else .{ .element = .left_top, .parent = .right_top },
            },
            .offset = if (side == .right) .{ .x = 6, .y = 0 } else .{ .x = 0, .y = 6 },
            .z_index = 30,
            .pointer_capture_mode = .passthrough,
        },
    });
    defer clay.close();
    var style = theme.coloredText(theme.font.small, colors.text_primary);
    style.wrap_mode = .none;
    // A path may contain no spaces. Break it on character boundaries so even a
    // distinguishing directory in the middle stays visible at the minimum width.
    if (side == .right and measure(text, &style) > width) {
        var start: usize = 0;
        var end: usize = 0;
        var used: f32 = 0;
        while (end < text.len) {
            const next = @min(text.len, end + (std.unicode.utf8ByteSequenceLength(text[end]) catch 1));
            const advance = measure(text[end..next], &style);
            if (used + advance > width and end > start) {
                clay.text(ui.fmt("{s}", .{text[start..end]}), style);
                start = end;
                used = 0;
            }
            used += advance;
            end = next;
        }
        clay.text(ui.fmt("{s}", .{text[start..]}), style);
    } else clay.text(ui.fmt("{s}", .{text}), style);
}

/// Accordion heading. Returns whether the section's body should be built. The heading fills
/// its row, so controls placed after it in the same row keep a separate hit region.
pub fn sectionHeader(ui: *UiShell, section: chrome.Section, title: []const u8, color: clay.Color) bool {
    const id = sectionId(section);
    const it = ui.interact(id, .{ .focusable = false });
    if (it.activated) ui.chrome.collapsed.toggle(section);
    const expanded = !ui.chrome.collapsed.contains(section);

    clay.open(id, .{
        .layout = .{
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(SECTION_HEADER_HEIGHT) },
            .child_gap = 5,
            .child_alignment = .{ .x = .left, .y = .center },
        },
        .background_color = if (it.hovered) colors.surface else colors.transparent,
        .corner_radius = clay.CornerRadius.all(radius.sm),
    });
    defer clay.close();
    icon(ui, if (expanded) .chevron_down else .chevron_right, 12, if (it.hovered) colors.text_primary else colors.text_muted);
    clay.text(title, theme.strongText(theme.font.small, color));
    return expanded;
}

pub const SECTION_HEADER_HEIGHT: f32 = 26.0;

pub fn sectionId(section: chrome.Section) clay.ElementId {
    return clay.ElementId.initIndex("ed_section", @backingInt(section));
}

pub const Ellipsis = enum {
    /// Keeps the start, for names.
    end,
    /// Keeps both ends, for paths whose folder and file each identify them.
    middle,
};

/// Keeps user-authored text on one line within `width`, never splitting a UTF-8 character.
/// The text is copied because dispatch may free it before the renderer runs.
pub fn fitText(ui: *UiShell, text: []const u8, width: f32, style: clay.TextElementConfig, ellipsis: Ellipsis) void {
    var config = style;
    config.wrap_mode = .none;
    const line = std.mem.sliceTo(text, '\n');
    if (line.len == text.len and measure(line, &config) <= width) return clay.text(ui.fmt("{s}", .{line}), config);

    const available = @max(0.0, width - measure("\u{2026}", &config));
    const tail_budget = if (ellipsis == .middle) available * 0.6 else 0.0;
    var tail = line.len;
    var used: f32 = 0.0;
    while (tail > 0) {
        var start = tail - 1;
        while (start > 0 and line[start] & 0xC0 == 0x80) start -= 1;
        const advance = measure(line[start..tail], &config);
        if (used + advance > tail_budget) break;
        used += advance;
        tail = start;
    }
    var head: usize = 0;
    while (head < tail) {
        const size = std.unicode.utf8ByteSequenceLength(line[head]) catch 1;
        const next = @min(head + size, tail);
        used += measure(line[head..next], &config);
        if (used > available) break;
        head = next;
    }
    clay.text(ui.fmt("{s}\u{2026}{s}", .{ line[0..head], line[tail..] }), config);
}

fn measure(text: []const u8, config: *clay.TextElementConfig) f32 {
    return fonts.clayMeasureText(text, config).width;
}

pub fn paletteItem(ui: *UiShell, id: clay.ElementId, label: []const u8, swatch: clay.Color, active: bool) bool {
    const it = ui.interact(id, .{ .focusable = false });

    clay.open(id, .{
        .layout = .{
            .layout_direction = .left_to_right,
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(26) },
            .padding = clay.Padding.axes(8, 3),
            .child_gap = 8,
            .child_alignment = .{ .x = .left, .y = .center },
        },
        .background_color = if (active) colors.primary else if (it.hovered) colors.surface_hover else colors.surface,
        .corner_radius = clay.CornerRadius.all(radius.sm),
        .border = .{
            .color = if (active) colors.border_accent else colors.border_subtle,
            .width = clay.BorderWidth.outside(if (active) 2 else 1),
        },
    });
    defer clay.close();

    {
        clay.openAuto(.{
            .layout = .{ .sizing = clay.Sizing.fixed(9, 9) },
            .background_color = swatch,
            .corner_radius = clay.CornerRadius.all(radius.sm),
        });
        defer clay.close();
    }

    clay.text(label, theme.strongText(theme.font.small, if (active) colors.text_primary else colors.text_muted));
    return it.activated;
}

pub fn stepperRow(ui: *UiShell, comptime id_base: []const u8, label: []const u8, val_text: []const u8) ?i64 {
    return stepperRowIds(
        ui,
        clay.ElementId.initStatic(id_base ++ "_dec"),
        clay.ElementId.initStatic(id_base ++ "_inc"),
        label,
        val_text,
    );
}

pub fn stepperRowIndexed(ui: *UiShell, comptime id_base: []const u8, index: u32, label: []const u8, val_text: []const u8) ?i64 {
    return stepperRowIds(
        ui,
        clay.ElementId.initIndex(id_base ++ "_dec", index),
        clay.ElementId.initIndex(id_base ++ "_inc", index),
        label,
        val_text,
    );
}

fn stepperRowIds(
    ui: *UiShell,
    dec_id: clay.ElementId,
    inc_id: clay.ElementId,
    label: []const u8,
    val_text: []const u8,
) ?i64 {
    clay.openAuto(.{
        .layout = .{
            .layout_direction = .left_to_right,
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(26) },
            .child_gap = 6,
            .child_alignment = .{ .x = .left, .y = .center },
        },
    });
    defer clay.close();

    clay.text(label, theme.mutedText());
    spacer();

    var delta: ?i64 = null;

    const dec_it = ui.interact(dec_id, .{ .focusable = false });
    {
        clay.open(dec_id, .{
            .layout = .{ .sizing = clay.Sizing.fixed(24, 22), .child_alignment = .{ .x = .center, .y = .center } },
            .background_color = if (dec_it.hovered) colors.surface_hover else colors.surface,
            .border = .{ .color = colors.border_subtle, .width = clay.BorderWidth.outside(1) },
        });
        defer clay.close();
        clay.textStatic("-", theme.strongText(theme.font.small, colors.text_primary));
    }
    if (dec_it.activated) delta = -1;

    clay.text(val_text, theme.strongText(theme.font.small, colors.accent_cyan));

    const inc_it = ui.interact(inc_id, .{ .focusable = false });
    {
        clay.open(inc_id, .{
            .layout = .{ .sizing = clay.Sizing.fixed(24, 22), .child_alignment = .{ .x = .center, .y = .center } },
            .background_color = if (inc_it.hovered) colors.surface_hover else colors.surface,
            .border = .{ .color = colors.border_subtle, .width = clay.BorderWidth.outside(1) },
        });
        defer clay.close();
        clay.textStatic("+", theme.strongText(theme.font.small, colors.text_primary));
    }
    if (inc_it.activated) delta = 1;

    return delta;
}

pub fn barSep() void {
    clay.openAuto(.{
        .layout = .{ .sizing = clay.Sizing.fixed(1, 22) },
        .background_color = colors.border_subtle,
    });
    defer clay.close();
}

pub fn spacer() void {
    clay.openAuto(.{
        .layout = .{ .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(1) } },
    });
    defer clay.close();
}
