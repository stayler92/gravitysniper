//! Tidal Arcs interface. Keep surface contrast low and keyboard focus distinct.
const clay = @import("clay");
const palette = @import("../palette.zig");

fn uiColor(comptime col: @import("zrend").Color) clay.Color {
    return clay.Color.rgba(@floatFromInt(col.r), @floatFromInt(col.g), @floatFromInt(col.b), @floatFromInt(col.a));
}

pub const colors = struct {
    pub const bg_backdrop = clay.Color.rgba(4, 8, 15, 168);
    pub const bar_bg = clay.Color.rgb(11, 17, 28);
    pub const card_bg = bar_bg;
    pub const surface = clay.Color.rgb(18, 27, 42);
    pub const surface_hover = clay.Color.rgb(26, 42, 60);
    pub const border_subtle = clay.Color.rgb(40, 54, 73);
    pub const border_accent = clay.Color.rgb(70, 127, 150);

    pub const primary = clay.Color.rgb(18, 54, 70);
    pub const primary_hover = clay.Color.rgb(20, 65, 82);
    pub const danger = clay.Color.rgb(46, 27, 30);
    pub const danger_hover = clay.Color.rgb(83, 41, 40);

    pub const text_primary = clay.Color.rgb(242, 245, 250);
    pub const text_muted = clay.Color.rgb(162, 175, 193);
    pub const text_disabled = clay.Color.rgb(84, 98, 118);
    pub const accent_cyan = uiColor(palette.player);
    pub const accent_green = uiColor(palette.target);
    pub const accent_gold = uiColor(palette.shot);
    pub const accent_coral = clay.Color.rgb(255, 153, 119);
    pub const accent_violet = uiColor(palette.gate);

    // Telemetry windows & oscilloscope surfaces
    pub const perf_window_bg = clay.Color.rgba(4, 10, 20, 244);
    pub const perf_graph_bg = clay.Color.rgba(2, 6, 14, 252);
    pub const perf_sim = accent_cyan;
    pub const perf_vfx = accent_gold;
    pub const perf_ui = accent_green;
    pub const perf_render = accent_violet;

    pub const transparent = clay.Color.rgba(0, 0, 0, 0);

    pub const focus_ring = accent_cyan;
    pub const keycap_bg = surface;
};

pub const space = struct {
    pub const xs: u16 = 4;
    pub const sm: u16 = 8;
    pub const md: u16 = 14;
    pub const lg: u16 = 22;
};

pub const radius = struct {
    pub const sm: f32 = 4;
    pub const md: f32 = 8;
    pub const lg: f32 = 12;
};

pub const font = struct {
    pub const title: u16 = 30;
    pub const heading: u16 = 22;
    pub const body: u16 = 16;
    pub const small: u16 = 13;
};

/// Every font size used by the UI. The renderer rasterizes one atlas per size and weight
/// so text is drawn at its native pixel size (crisp, no scaling). Keep sorted ascending.
pub const font_sizes = [_]u16{ font.small, font.body, font.heading, font.title };

/// Clay `font_id` values selecting the font weight.
pub const font_weight = struct {
    pub const regular: u16 = 0;
    pub const semibold: u16 = 1;
};
pub const font_weight_count = 2;

pub fn titleText() clay.TextElementConfig {
    return .{ .font_id = font_weight.semibold, .font_size = font.title, .text_color = colors.text_primary };
}

pub fn headingText() clay.TextElementConfig {
    return .{ .font_id = font_weight.semibold, .font_size = font.heading, .text_color = colors.text_primary };
}

pub fn bodyText() clay.TextElementConfig {
    return .{ .font_size = font.body, .text_color = colors.text_primary };
}

/// SemiBold body-size text for button labels.
pub fn labelText() clay.TextElementConfig {
    return .{ .font_id = font_weight.semibold, .font_size = font.body, .text_color = colors.text_primary };
}

pub fn mutedText() clay.TextElementConfig {
    return .{ .font_size = font.small, .text_color = colors.text_muted };
}

pub fn coloredText(size: u16, color: clay.Color) clay.TextElementConfig {
    return .{ .font_size = size, .text_color = color };
}

/// Semibold colored text for headings and values.
pub fn strongText(size: u16, color: clay.Color) clay.TextElementConfig {
    return .{
        .font_id = font_weight.semibold,
        .font_size = size,
        .text_color = color,
    };
}
