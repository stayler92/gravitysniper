//! Tidal Arcs playfield and effects. Keep the brightest highlights on the shot.
const std = @import("std");
const palette = @import("../palette.zig");
pub const Color = @import("zrend").Color;

pub const GridStyle = struct {
    flat_minor: Color = Color.rgba(112, 168, 219, 34),
    flat_major: Color = Color.rgba(115, 173, 225, 40),
    bh_mild: Color = Color.rgba(125, 159, 196, 39),
    bh_mid: Color = Color.rgba(193, 142, 109, 43),
    bh_deep: Color = palette.pull.mulAlpha(0.19),
    wh_mild: Color = Color.rgba(112, 177, 223, 39),
    wh_mid: Color = Color.rgba(122, 193, 229, 43),
    wh_peak: Color = palette.push.mulAlpha(0.19),
    major_stride: usize = 3,
    line_width: f32 = 1.0,
};

pub const StarfieldStyle = struct {
    star_brightness: f32 = 0.52,
    drift_velocity: [2]f32 = .{ 0, 0 },
    shake_parallax_scale: f32 = 0.0,
};

pub const GravityLensStyle = struct {
    strength: f32 = 0.025,
    chromatic_strength: f32 = 0.0,
    einstein_glow: f32 = 0.0,
};

pub const PostStyle = struct {
    bloom_threshold: f32 = 0.42,
    bloom_soft_knee: f32 = 0.18,
    bloom_extract_gain: f32 = 1.0,
    bloom_strength: f32 = 0.32,
    scanline_strength: f32 = 0.0,
    vignette_strength: f32 = 0.06,
};

pub const RenderStyle = struct {
    clear_color: Color = palette.base,
    border: Color = Color.rgb(45, 64, 86),
    grid: GridStyle = .{},
    starfield: StarfieldStyle = .{},
    lens: GravityLensStyle = .{},
    post: PostStyle = .{},

    player_primary: Color = palette.player,
    player_hot: Color = Color.rgb(236, 255, 255),
    player_chassis: Color = Color.rgb(8, 23, 36),
    kinetic_primary: Color = palette.shot,
    kinetic_hot: Color = Color.rgb(255, 247, 223),
    ghost_line: Color = Color.rgba(163, 201, 239, 135),

    pull: Color = palette.pull,
    push: Color = palette.push,
    goal_fill: Color = Color.rgb(7, 34, 31),
    goal_primary: Color = palette.target,
    goal_hot: Color = Color.rgb(218, 255, 241),
    reflector_body: Color = Color.rgb(19, 37, 53),
    reflector_bevel: Color = palette.reflector,
    reflector_core: Color = Color.rgb(233, 252, 255),
    reflector_cap: Color = Color.rgb(150, 232, 255),
    accel: Color = palette.boost,
    decel: Color = palette.drag,
    gate: Color = palette.gate,
    gate_core: Color = Color.rgba(24, 17, 45, 224),
    gate_abyss: Color = Color.rgb(9, 5, 20),
    gate_inner: Color = Color.rgb(20, 12, 41),
    gate_outer: Color = Color.rgb(74, 44, 130),
    gate_glow: Color = Color.rgb(158, 92, 255),
    gate_mark: Color = Color.rgb(230, 208, 255),
    /// Subtle within-violet rim accents per wormhole pair (1–4).
    /// Pair geometry still carries 100% of distinction paused and in grayscale.
    gate_pair_accents: [4]Color = .{
        palette.gate,
        Color.rgb(216, 154, 255),
        Color.rgb(179, 164, 255),
        Color.rgb(226, 168, 255),
    },
    block_fill: Color = Color.rgb(24, 37, 55),
    block_solid_border: Color = palette.wall,
    block_solid_detail: Color = Color.rgba(148, 187, 223, 41),
    block_breakable_border: Color = Color.rgb(179, 202, 228),
    block_pip: Color = Color.rgb(223, 237, 255),

    pub fn gatePairAccent(self: *const RenderStyle, pair_index: usize) Color {
        return self.gate_pair_accents[pair_index % self.gate_pair_accents.len];
    }
};

pub const tidal_arcs: RenderStyle = .{};

test "Tidal Arcs separates force, aim, player, transfer and objective colors" {
    const st = tidal_arcs;
    const cues = [_]Color{ st.pull, st.push, st.player_primary, st.kinetic_primary, st.gate, st.goal_primary };
    for (cues, 0..) |cue, i| {
        for (cues[0..i]) |other| try std.testing.expect(!cue.eql(other));
    }
    try std.testing.expect(st.post.bloom_threshold > 0 and st.post.bloom_strength > 0);
}
