//! Centralized visual style & semantic color palette for Gravity Sniper's rendering passes.
//!
//! Keeps all world, grid, VFX, and post-processing aesthetic tokens in a single cohesive
//! struct (`RenderStyle`) aligned with `ui/theme.zig`, so future theme presets or
//! accessibility palettes can slot in cleanly without scattering raw color literals.
const zrend = @import("zrend");

pub const Color = zrend.Color;

/// Warped spacetime grid color & geometry styling.
pub const GridStyle = struct {
    flat_minor: Color,
    flat_major: Color,
    flat_node: Color,

    // Black Hole funnel ramp (depth > 0)
    bh_mild: Color,
    bh_mid: Color,
    bh_deep: Color,

    // White Hole dome ramp (depth < 0)
    wh_mild: Color,
    wh_mid: Color,
    wh_peak: Color,

    major_stride: usize = 3,
    minor_line_width: f32 = 0.95,
    major_line_width: f32 = 1.55,
    node_size: f32 = 2.4,
};

/// Multi-layer procedural parallax starfield styling parameters.
pub const StarfieldStyle = struct {
    star_brightness: f32 = 0.92,
    nebula_strength: f32 = 0.16,
    /// Ambient background drift velocity in world-height units per second.
    drift_velocity: [2]f32 = .{ -0.022, 0.008 },
    /// Interactive focal parallax amplitude when tracking the projectile / aim vector.
    aim_parallax_scale: f32 = 0.055,
    projectile_parallax_scale: f32 = 0.145,
    /// Exponential damping rate (1/sec) for smooth focal parallax transitions.
    parallax_damping: f32 = 4.2,
    /// Subtle screen-shake parallax transfer into the starfield backdrop.
    shake_parallax_scale: f32 = 0.0022,
};

/// Post-scene GPU gravitational lensing styling parameters.
pub const GravityLensStyle = struct {
    /// Global refractive strength multiplier (`0.0` disables lensing cleanly).
    strength: f32 = 1.0,
    /// Chromatic dispersion strength applied proportionally to local gravitational deflection.
    chromatic_strength: f32 = 0.11,
    /// Multiplicative Einstein-ring caustic brightening near photon spheres.
    einstein_glow: f32 = 0.55,
};

/// Post-processing GPU bloom and subtle grid-glass screen polish parameters.
pub const PostStyle = struct {
    bloom_threshold: f32 = 0.30,
    bloom_soft_knee: f32 = 0.24,
    bloom_extract_gain: f32 = 1.25,
    bloom_strength: f32 = 0.78,
    scanline_strength: f32 = 0.032,
    vignette_strength: f32 = 0.18,
};

/// Complete playfield & VFX visual theme.
pub const RenderStyle = struct {
    // Void & arena frame
    clear_color: Color,
    arena_bg: Color,
    border_glow: Color,
    border_outer: Color,
    border_inner: Color,
    border_bracket: Color,

    // Warped grid
    grid: GridStyle,

    // Player / System / Friendly (Electric Cyan -> White-Hot)
    player_primary: Color,
    player_hot: Color,
    player_dim: Color,
    player_chassis: Color,
    rail_line: Color,
    rail_cap: Color,
    tee_pad_outer: Color,
    tee_pad_inner: Color,

    // Kinetic Energy / Aim / Shot (Solar Amber-Gold -> White-Hot)
    kinetic_primary: Color,
    kinetic_hot: Color,
    kinetic_aura: Color,
    power_bar_bg: Color,
    power_bar_border: Color,

    // Ghost telemetry trail
    ghost_line: Color,
    ghost_node: Color,

    // Hazards / Gravity Wells
    black_hole_hazard: Color,
    black_hole_hot: Color,
    white_hole_outer_glow: Color,
    white_hole_mid_glow: Color,
    white_hole_core: Color,
    white_hole_ring: Color,
    white_hole_hot: Color,

    // Goal / Victory (Neon Emerald)
    goal_aura: Color,
    goal_fill: Color,
    goal_primary: Color,
    goal_hot: Color,

    // Reflectors (Light-Barrier Mirrors)
    reflector_aura: Color,
    reflector_bevel: Color,
    reflector_core: Color,
    reflector_cap: Color,

    // Speed Zones (Vector Conduit Fields)
    accel_fill: Color,
    accel_rim: Color,
    accel_inner: Color,
    decel_fill: Color,
    decel_rim: Color,
    decel_inner: Color,

    // Wormhole Pairs (4 distinct neon hues)
    wormhole_pairs: [4]Color,
    wormhole_core: Color,
    wormhole_hot: Color,

    // Blocks (Dark-Glass Monoliths by durability tier)
    block_solid_fill: Color,
    block_solid_border: Color,
    block_solid_detail: Color,
    block_hp3_fill: Color,
    block_hp3_border: Color,
    block_hp2_fill: Color,
    block_hp2_border: Color,
    block_hp1_damaged_fill: Color,
    block_hp1_damaged_border: Color,
    block_hp1_single_fill: Color,
    block_hp1_single_border: Color,
    block_moving_accent: Color,
    block_pip_alive: Color,
    block_pip_empty: Color,

    // VFX Derezzing colors
    vfx_muzzle: Color,
    vfx_muzzle_sparks: Color,
    vfx_reflect_ring: Color,
    vfx_reflect_sparks: Color,
    vfx_warp_exit: Color,
    vfx_warp_entry: Color,
    vfx_goal_primary: Color,
    vfx_goal_secondary: Color,
    vfx_shatter_primary: Color,
    vfx_shatter_hot: Color,
    vfx_hit_block: Color,
    vfx_hit_well_ring: Color,
    vfx_hit_well_sparks: Color,
    vfx_hit_solid: Color,
    vfx_fallback: Color,

    // Background starfield, gravitational lensing & post-processing
    starfield: StarfieldStyle = .{},
    lens: GravityLensStyle = .{},
    post: PostStyle = .{},

    pub fn wormholeColor(self: *const RenderStyle, pair_id: u8) Color {
        return self.wormhole_pairs[pair_id % self.wormhole_pairs.len];
    }
};

/// Default Gravity Sniper aesthetic: Tron: Legacy ("The Grid") — obsidian glass & electric neon.
pub const tron: RenderStyle = .{
    // Pitch-dark obsidian void & glossy floor
    .clear_color = Color.rgb(2, 5, 10),
    .arena_bg = Color.rgb(3, 8, 18),
    .border_glow = Color.rgba(0, 232, 255, 58),
    .border_outer = Color.rgba(0, 232, 255, 225),
    .border_inner = Color.rgba(0, 188, 235, 92),
    .border_bracket = Color.rgb(220, 252, 255),

    // Warped Grid: calm electric blue flat -> CLU orange-red funnels / icy-white domes
    .grid = .{
        .flat_minor = Color.rgba(10, 42, 74, 118),
        .flat_major = Color.rgba(16, 76, 124, 178),
        .flat_node = Color.rgba(24, 128, 192, 165),

        .bh_mild = Color.rgba(128, 44, 24, 188),
        .bh_mid = Color.rgba(232, 72, 16, 226),
        .bh_deep = Color.rgba(255, 118, 42, 250),

        .wh_mild = Color.rgba(0, 178, 224, 185),
        .wh_mid = Color.rgba(96, 238, 255, 228),
        .wh_peak = Color.rgba(232, 252, 255, 252),

        .major_stride = 3,
        .minor_line_width = 0.95,
        .major_line_width = 1.55,
        .node_size = 2.4,
    },

    // Player / System (Electric Cyan #00E8FF -> White-Hot #E6FCFF)
    .player_primary = Color.rgb(0, 232, 255),
    .player_hot = Color.rgb(230, 252, 255),
    .player_dim = Color.rgba(0, 152, 204, 150),
    .player_chassis = Color.rgb(5, 14, 28),
    .rail_line = Color.rgba(0, 162, 212, 130),
    .rail_cap = Color.rgba(0, 232, 255, 215),
    .tee_pad_outer = Color.rgba(0, 232, 255, 190),
    .tee_pad_inner = Color.rgba(180, 248, 255, 120),

    // Kinetic Energy / Aim / Shot (Solar Amber-Gold #FFB830 -> #FFF6D6)
    .kinetic_primary = Color.rgb(255, 184, 48),
    .kinetic_hot = Color.rgb(255, 246, 214),
    .kinetic_aura = Color.rgba(255, 166, 28, 92),
    .power_bar_bg = Color.rgba(4, 10, 22, 235),
    .power_bar_border = Color.rgba(0, 212, 248, 195),

    // Holographic ghost telemetry trace
    .ghost_line = Color.rgba(0, 210, 255, 76),
    .ghost_node = Color.rgba(160, 244, 255, 105),

    // Gravity Wells: CLU Orange-Red Black Holes vs Ice-Cyan/White Crystalline White Holes
    .black_hole_hazard = Color.rgb(255, 77, 12),
    .black_hole_hot = Color.rgb(255, 216, 168),
    .white_hole_outer_glow = Color.rgba(0, 228, 255, 42),
    .white_hole_mid_glow = Color.rgba(128, 246, 255, 86),
    .white_hole_core = Color.rgba(222, 252, 255, 248),
    .white_hole_ring = Color.rgb(0, 238, 255),
    .white_hole_hot = Color.rgb(255, 255, 255),

    // Goal / Victory (Neon Emerald #19FF9B)
    .goal_aura = Color.rgba(25, 255, 155, 46),
    .goal_fill = Color.rgba(4, 28, 22, 238),
    .goal_primary = Color.rgb(25, 255, 155),
    .goal_hot = Color.rgb(220, 255, 240),

    // Reflectors (Blazing Cyan-White Light-Barrier Mirrors)
    .reflector_aura = Color.rgba(0, 232, 255, 96),
    .reflector_bevel = Color.rgb(0, 232, 255),
    .reflector_core = Color.rgb(236, 253, 255),
    .reflector_cap = Color.rgb(180, 250, 255),

    // Speed Zones (Emerald-Cyan Accelerators vs Amber-Orange Decelerators)
    .accel_fill = Color.rgba(8, 168, 138, 40),
    .accel_rim = Color.rgba(25, 255, 184, 215),
    .accel_inner = Color.rgba(128, 255, 226, 155),
    .decel_fill = Color.rgba(196, 94, 16, 44),
    .decel_rim = Color.rgba(255, 148, 36, 215),
    .decel_inner = Color.rgba(255, 198, 96, 155),

    // Wormhole Pairs (Pair 0 = Neon Magenta-Violet so Hole 10 has zero hue overlap!)
    .wormhole_pairs = .{
        Color.rgb(212, 43, 255), // Pair 0: Deep Neon Magenta-Violet
        Color.rgb(0, 196, 255), // Pair 1: Electric Grid Blue
        Color.rgb(92, 255, 84), // Pair 2: Neon Acid Emerald
        Color.rgb(255, 56, 152), // Pair 3: Cyber Rose-Magenta
    },
    .wormhole_core = Color.rgba(3, 6, 15, 244),
    .wormhole_hot = Color.rgba(244, 236, 255, 235),

    // Blocks (Translucent Obsidian-Glass Monoliths)
    .block_solid_fill = Color.rgba(10, 18, 32, 232),
    .block_solid_border = Color.rgba(138, 184, 218, 240),
    .block_solid_detail = Color.rgba(72, 118, 156, 120),
    .block_hp3_fill = Color.rgba(6, 24, 52, 224),
    .block_hp3_border = Color.rgba(44, 168, 255, 245),
    .block_hp2_fill = Color.rgba(5, 34, 46, 224),
    .block_hp2_border = Color.rgba(0, 232, 255, 245),
    .block_hp1_damaged_fill = Color.rgba(44, 10, 12, 226),
    .block_hp1_damaged_border = Color.rgba(255, 77, 20, 250),
    .block_hp1_single_fill = Color.rgba(38, 22, 6, 224),
    .block_hp1_single_border = Color.rgba(255, 184, 48, 245),
    .block_moving_accent = Color.rgba(0, 244, 255, 250),
    .block_pip_alive = Color.rgba(234, 252, 255, 245),
    .block_pip_empty = Color.rgba(8, 16, 30, 215),

    // Derezzing VFX
    .vfx_muzzle = Color.rgb(255, 204, 72),
    .vfx_muzzle_sparks = Color.rgb(0, 236, 255),
    .vfx_reflect_ring = Color.rgb(0, 238, 255),
    .vfx_reflect_sparks = Color.rgb(230, 252, 255),
    .vfx_warp_entry = Color.rgb(212, 43, 255),
    .vfx_warp_exit = Color.rgb(0, 232, 255),
    .vfx_goal_primary = Color.rgb(25, 255, 155),
    .vfx_goal_secondary = Color.rgb(255, 212, 92),
    .vfx_shatter_primary = Color.rgb(255, 152, 40),
    .vfx_shatter_hot = Color.rgb(255, 232, 156),
    .vfx_hit_block = Color.rgb(255, 190, 74),
    .vfx_hit_well_ring = Color.rgb(255, 77, 16),
    .vfx_hit_well_sparks = Color.rgb(255, 148, 64),
    .vfx_hit_solid = Color.rgb(168, 216, 246),
    .vfx_fallback = Color.rgb(0, 216, 255),

    .post = .{},
};

const std = @import("std");

test "RenderStyle.tron defines high-contrast semantic polarity across game mechanics" {
    // Player cyan, kinetic gold, black hole CLU orange-red, goal emerald, wormhole magenta must all be distinct.
    try std.testing.expect(!tron.player_primary.eql(tron.kinetic_primary));
    try std.testing.expect(!tron.player_primary.eql(tron.black_hole_hazard));
    try std.testing.expect(!tron.black_hole_hazard.eql(tron.goal_primary));
    try std.testing.expect(!tron.wormholeColor(0).eql(tron.player_primary));
    try std.testing.expect(!tron.wormholeColor(0).eql(tron.black_hole_hazard));
    try std.testing.expect(tron.clear_color.r < 10 and tron.clear_color.g < 10 and tron.clear_color.b < 16);
    try std.testing.expect(tron.post.bloom_threshold > 0.0 and tron.post.bloom_strength > 0.0);
}
