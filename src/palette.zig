//! Tidal Arcs semantic colors shared by the playfield and the interface.
const Color = @import("zrend").Color;

pub const base = Color.rgb(6, 10, 17);
pub const player = entityColor("tee");
pub const shot = Color.rgb(255, 204, 105);
pub const pull = entityColor("black_hole");
pub const push = entityColor("white_hole");
pub const target = entityColor("target");
pub const gate = entityColor("wormhole");
pub const boost = entityColor("accelerator");
pub const drag = entityColor("decelerator");
pub const wall = entityColor("block");
pub const reflector = entityColor("reflector");

/// Resolve the same semantic colors used by the level palette and placement previews.
fn entityColor(comptime kind: []const u8) Color {
    const schema = @import("gravity_sniper").level_adapter.SCHEMA;
    const hint = schema.findKind(kind).?.color_hint;
    return Color.rgba(hint.r, hint.g, hint.b, hint.a);
}
