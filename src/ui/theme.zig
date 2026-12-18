//! Centralized UI design tokens for Gravity Sniper.
//! Edit colors, spacing, radii, and font sizes here to restyle every screen consistently.
const clay = @import("clay");

pub const colors = struct {
    pub const bg_backdrop = clay.Color.rgba(6, 9, 20, 210);
    pub const bar_bg = clay.Color.rgba(12, 18, 36, 245);
    pub const card_bg = clay.Color.rgba(15, 22, 42, 248);
    pub const surface = clay.Color.rgba(22, 32, 58, 235);
    pub const surface_hover = clay.Color.rgba(34, 52, 92, 255);

    pub const border_subtle = clay.Color.rgba(56, 84, 138, 165);
    pub const border_accent = clay.Color.rgba(82, 214, 255, 225);

    pub const primary = clay.Color.rgba(44, 132, 240, 245);
    pub const primary_hover = clay.Color.rgba(72, 162, 255, 255);
    pub const danger = clay.Color.rgba(196, 54, 72, 240);
    pub const danger_hover = clay.Color.rgba(228, 76, 94, 255);

    pub const text_primary = clay.Color.rgb(242, 247, 255);
    pub const text_muted = clay.Color.rgb(148, 168, 204);
    pub const accent_cyan = clay.Color.rgb(92, 222, 255);
    pub const accent_green = clay.Color.rgb(86, 246, 164);
    pub const accent_gold = clay.Color.rgb(255, 210, 92);
    pub const accent_coral = clay.Color.rgb(255, 114, 126);
    pub const accent_violet = clay.Color.rgb(186, 134, 255);

    pub const perf_window_bg = clay.Color.rgba(12, 18, 34, 238);
    pub const perf_graph_bg = clay.Color.rgba(7, 11, 22, 245);
    pub const perf_sim = accent_cyan;
    pub const perf_vfx = accent_gold;
    pub const perf_ui = accent_green;
    pub const perf_render = accent_violet;

    pub const transparent = clay.Color.rgba(0, 0, 0, 0);

    /// Keyboard focus ring: bright and distinct from `border_accent`.
    pub const focus_ring = clay.Color.rgb(200, 244, 255);
    /// Key-cap hint badge background.
    pub const keycap_bg = clay.Color.rgba(34, 50, 86, 255);
};

pub const space = struct {
    pub const xs: u16 = 4;
    pub const sm: u16 = 8;
    pub const md: u16 = 14;
    pub const lg: u16 = 22;
};

pub const radius = struct {
    pub const sm: f32 = 5.0;
    pub const md: f32 = 8.0;
    pub const lg: f32 = 12.0;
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
    return .{ .font_id = font_weight.semibold, .font_size = font.title, .letter_spacing = 2, .text_color = colors.text_primary };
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

/// SemiBold colored text (headlines, title logo).
pub fn strongText(size: u16, color: clay.Color) clay.TextElementConfig {
    return .{
        .font_id = font_weight.semibold,
        .font_size = size,
        .letter_spacing = if (size >= font.title) 2 else 0,
        .text_color = color,
    };
}
