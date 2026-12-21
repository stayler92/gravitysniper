//! Centralized ENCOM / Grid HUD UI design tokens for Gravity Sniper.
//! Aligned with `game_render/style.zig`'s Tron: Legacy neon-on-obsidian color system.
const clay = @import("clay");

pub const colors = struct {
    // Deep obsidian-glass surfaces
    pub const bg_backdrop = clay.Color.rgba(2, 5, 11, 188);
    pub const bar_bg = clay.Color.rgba(4, 10, 20, 246);
    pub const card_bg = clay.Color.rgba(5, 13, 25, 248);
    pub const surface = clay.Color.rgba(8, 22, 40, 236);
    pub const surface_hover = clay.Color.rgba(12, 42, 72, 252);

    // Crisp neon circuit borders
    pub const border_subtle = clay.Color.rgba(0, 152, 208, 128);
    pub const border_accent = clay.Color.rgba(0, 232, 255, 242);

    // Interactive action fills (high contrast with crisp light text)
    pub const primary = clay.Color.rgba(0, 132, 186, 238);
    pub const primary_hover = clay.Color.rgba(0, 178, 226, 255);
    pub const danger = clay.Color.rgba(182, 42, 12, 238);
    pub const danger_hover = clay.Color.rgba(228, 68, 22, 255);

    // Semantic neon text & telemetry accents
    pub const text_primary = clay.Color.rgb(234, 250, 255);
    pub const text_muted = clay.Color.rgb(112, 168, 202);
    pub const accent_cyan = clay.Color.rgb(0, 232, 255);
    pub const accent_green = clay.Color.rgb(25, 255, 155);
    pub const accent_gold = clay.Color.rgb(255, 184, 48);
    pub const accent_coral = clay.Color.rgb(255, 77, 16);
    pub const accent_violet = clay.Color.rgb(212, 43, 255);

    // Telemetry windows & oscilloscope surfaces
    pub const perf_window_bg = clay.Color.rgba(4, 10, 20, 244);
    pub const perf_graph_bg = clay.Color.rgba(2, 6, 14, 252);
    pub const perf_sim = accent_cyan;
    pub const perf_vfx = accent_gold;
    pub const perf_ui = accent_green;
    pub const perf_render = accent_violet;

    pub const transparent = clay.Color.rgba(0, 0, 0, 0);

    /// Keyboard focus ring: blazing white-hot cyan distinct from `border_accent`.
    pub const focus_ring = clay.Color.rgb(230, 252, 255);
    /// Key-cap hint badge background.
    pub const keycap_bg = clay.Color.rgba(7, 26, 48, 255);
};

pub const space = struct {
    pub const xs: u16 = 4;
    pub const sm: u16 = 8;
    pub const md: u16 = 14;
    pub const lg: u16 = 22;
};

/// Sharp architectural ENCOM / Grid geometry (0px–2px crisp edges).
pub const radius = struct {
    pub const sm: f32 = 0.0;
    pub const md: f32 = 1.0;
    pub const lg: f32 = 2.0;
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
    return .{ .font_id = font_weight.semibold, .font_size = font.title, .letter_spacing = 3, .text_color = colors.text_primary };
}

pub fn headingText() clay.TextElementConfig {
    return .{ .font_id = font_weight.semibold, .font_size = font.heading, .letter_spacing = 2, .text_color = colors.text_primary };
}

pub fn bodyText() clay.TextElementConfig {
    return .{ .font_size = font.body, .text_color = colors.text_primary };
}

/// SemiBold body-size text for button labels.
pub fn labelText() clay.TextElementConfig {
    return .{ .font_id = font_weight.semibold, .font_size = font.body, .letter_spacing = 1, .text_color = colors.text_primary };
}

pub fn mutedText() clay.TextElementConfig {
    return .{ .font_size = font.small, .text_color = colors.text_muted };
}

pub fn coloredText(size: u16, color: clay.Color) clay.TextElementConfig {
    return .{ .font_size = size, .text_color = color };
}

/// SemiBold colored text with wider architectural tracking on headers and title logos.
pub fn strongText(size: u16, color: clay.Color) clay.TextElementConfig {
    return .{
        .font_id = font_weight.semibold,
        .font_size = size,
        .letter_spacing = if (size >= font.title) 3 else if (size >= font.heading) 2 else 1,
        .text_color = color,
    };
}
