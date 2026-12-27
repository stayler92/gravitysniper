//! Analytical flight effects. Flecks have no body, collision, or persistent trail.
const std = @import("std");
const sim = @import("gravity_sniper");
const Vec2 = sim.types.Vec2;
const Frame = @import("shot_frame.zig");
const Style = @import("style.zig").RenderStyle;
const pi = std.math.pi;
const clamp = std.math.clamp;

pub fn draw(f: Frame, snap: *const sim.RenderSnapshot, st: *const Style) !void {
    if (f.scale <= 0) return;
    const shot = snap.projectile;
    const time = shot.flight_time;
    if (shot.vel.lenSq() > 0) try bowWave(f, shot.launch_power, time, st);
    for (snap.wellSlice()) |well| {
        const force = sim.physics.computeWellAccel(shot.pos, well.pos, well.mass, snap.gravity);
        const strength = fieldStrength(force.len(), well.isWhiteHole());
        const distance = shot.pos.dist(well.pos);
        if (strength <= 0 or distance <= well.core_radius + 5) continue;
        // Local X always follows acceleration, including when polarity flips.
        const field = f.oriented(std.math.atan2(force.y, force.x));
        if (well.isWhiteHole()) {
            try pressure(field, distance, well.core_radius, strength, time, st);
        }
        const outward_speed = @max(0, -shot.vel.dot(force.normalize()));
        try flecks(field, .{
            .push = well.isWhiteHole(),
            .strength = strength,
            .gap = distance - well.core_radius,
            .receding = outward_speed,
        }, time, st);
    }
    // Preserve the original silhouette even as pieces appear to leave it.
    const r = @max(2.5 / f.scale, 3.9);
    try f.disk(r + 1, st.kinetic_primary);
    try f.disk(r, st.kinetic_hot);
}

fn fieldStrength(accel: f32, push: bool) f32 {
    return if (push) clamp((accel - 240) / 1120, 0, 1) else clamp((accel - 550) / 3100, 0, 1);
}

fn front(power: f32, side: f32, u: f32) Vec2 {
    return .{ .x = 6.9 + 2.5 * power - (10 + 26 * power) * u * u, .y = side * (7.2 + 10 * power) * u };
}

fn bowWave(f: Frame, p: f32, time: f32, st: *const Style) !void {
    const intensity = 0.32 + 0.68 * p;
    for ([_]f32{ -1, 1 }) |s| {
        var prev = front(p, s, 0);
        var color = st.kinetic_hot.mulAlpha(intensity);
        for (1..13) |i| {
            const u = @as(f32, @floatFromInt(i)) / 12;
            const next = front(p, s, u);
            const edge = st.kinetic_hot.lerp(st.kinetic_primary, 3 * u).mulAlpha(intensity * (1 - u * u) * (1 - u));
            try f.gradient(prev, next, 0.66 + 0.53 * p, color, edge);
            try f.shift(-1, 0).gradient(prev, next, 2.6, color.mulAlpha(0.25), edge.mulAlpha(0.25));
            try f.shift(1.65, 0).gradient(prev, next, 0.38 + 0.23 * p, color.mulAlpha(0.6), edge.mulAlpha(0.6));
            prev = next;
            color = edge;
        }
        for (0..5) |i| {
            const u = @mod(time * (4 + 5 * p) * 0.56 + @as(f32, @floatFromInt(i)) * 0.2, 1);
            const stream = f.shift(@as(f32, @floatFromInt(i % 3)) * 1.16 - 0.66, 0);
            try stream.gradient(front(p, s, u), front(p, s, u + 0.09), 0.54, st.kinetic_hot.mulAlpha(intensity * @sin(pi * u) * 0.85), st.kinetic_primary.mulAlpha(0));
        }
    }
}

fn pressure(f: Frame, distance: f32, radius: f32, strength: f32, time: f32, st: *const Style) !void {
    const rim = f.shift(-distance, 0);
    for ([_]f32{ 0, 0.5 }) |offset| {
        const u = @mod(time * 3.4 + offset, 1);
        const d = @max(1, radius + (distance - radius - 6) * u);
        const light = strength * @sin(pi * u);
        try rim.arc(d, -17 / d, 17 / d, 0.94, st.push.mulAlpha(0.28 * light));
        try rim.arc(d, -9 / d, 9 / d, 0.94, st.player_hot.mulAlpha(0.19 * light));
    }
    try f.arc(6.1, pi - 1.28, pi + 1.28, 0.9, st.push.lerp(st.player_hot, 0.35).mulAlpha(0.78 * strength));
}

const Field = struct {
    push: bool,
    strength: f32,
    gap: f32,
    receding: f32,
};

const Chip = struct {
    side: f32,
    fan: f32,
    reach: f32,

    fn at(c: Chip, field: Field, u: f32) Vec2 {
        if (field.push) {
            // Slide around either shoulder, then straighten into a widening fan.
            const t = (1 - u) * (1 - u);
            const angle = c.side * (c.fan + (1.93 - c.fan) * t * t);
            return Vec2.fromAngle(angle, 4.9 + c.reach * u * (0.32 + 0.68 * u));
        }
        // Peel from the facing hemisphere. Compensate for a departing ball
        // so its chips keep moving inward as the ball climbs out of the well.
        const start = Vec2.fromAngle(c.side, 4.7);
        const fall = 0.08 * u + 0.92 * u * u;
        const gap = @max(0, field.gap - start.x);
        const lead = @min(gap, field.receding * 0.11 * u);
        return .{
            .x = start.x + lead + (gap - lead) * fall,
            .y = start.y * (1 - fall) + c.side * field.gap * 0.075 * @sin(pi * u),
        };
    }
};

fn flecks(f: Frame, field: Field, time: f32, st: *const Style) !void {
    const strength = field.strength;
    const density = if (field.push) 9 * @sqrt(strength) else 12 * strength;
    const tint = if (field.push) st.push else st.kinetic_primary;
    // Stagger a bounded set of lifetimes. No emitter history crosses a warp.
    for (0..12) |i| {
        const n: f32 = @floatFromInt(i);
        if (n >= density) break;
        const life = 0.078 + 0.04 * @mod(n * 0.414, 1);
        const age = @mod(time / life + n * 0.381966, 1);
        if (age * life > time) continue;
        const sign: f32 = if (i % 2 == 0) 1 else -1;
        const chip = Chip{
            .side = if (field.push) sign else 1.65 * (@mod((n + 1) * 0.618, 1) - 0.5),
            .fan = 0.23 + 0.62 * @mod(n * 0.618, 1),
            .reach = 12 + 13 * strength + 5 * @mod(n * 0.31, 1),
        };
        const a = chip.at(field, @max(0, age - 0.15));
        const b = chip.at(field, age);
        const alpha = @min(1, density - n) * (0.34 + 0.66 * strength) * @min(1, age * 12) * @min(1, (1 - age) * 7);
        const size = (0.85 + 0.65 * @mod((n + 1) * 0.739, 1)) * (1 - 0.4 * age * age);
        try f.gradient(a, b, 0.72 * size, tint.mulAlpha(0), tint.mulAlpha(0.64 * alpha));
        const piece = f.shift(b.x, b.y);
        if (field.push) {
            const dir = b.sub(a).normalize().scale(1.55 * size);
            try piece.gradient(dir.scale(-1), dir, size, tint.mulAlpha(alpha), st.player_hot.mulAlpha(alpha));
        } else {
            const turn = chip.side + sign * age * (1.3 + 2.9 * @mod(n * 0.573, 1));
            try piece.arc(1.25 * size, turn - 0.96, turn + 0.96, 1.25 * size, tint.lerp(st.kinetic_hot, 0.32).mulAlpha(alpha));
        }
    }
}

test "Bow wave widens and extends behind the ball with launch power" {
    const small = front(0, 1, 1);
    const large = front(1, 1, 1);
    try std.testing.expect(large.y > small.y and large.x < small.x);
    try std.testing.expectEqual(-large.y, front(1, -1, 1).y);
    try std.testing.expect(front(1, 1, 0).x > front(0, 1, 0).x);
}

test "Flecks stay quiet at distance, converge on a pull rim and fan out under repulsion" {
    try std.testing.expectEqual(0, fieldStrength(200, true));
    try std.testing.expectEqual(0, fieldStrength(200, false));
    try std.testing.expect(fieldStrength(500, true) > fieldStrength(500, false));
    var field: Field = .{ .push = false, .strength = 1, .gap = 52, .receding = 120 };
    const chip: Chip = .{ .side = 1, .fan = 0.6, .reach = 24 };
    const start = chip.at(field, 0);
    const end = chip.at(field, 1);
    try std.testing.expectApproxEqAbs(4.7, start.len(), 1e-4);
    try std.testing.expectApproxEqAbs(field.gap, end.x, 1e-4);
    try std.testing.expectApproxEqAbs(0, end.y, 1e-4);
    field.push = true;
    const shoulder = chip.at(field, 0);
    const blown = chip.at(field, 1);
    try std.testing.expect(shoulder.x < 0 and blown.x > 0 and blown.y > shoulder.y);
}
