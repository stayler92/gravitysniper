//! Rail launcher. All motion is sampled from the committed shot, including on replay.
const std = @import("std");
const sim = @import("gravity_sniper");
const Frame = @import("shot_frame.zig");
const Style = @import("style.zig").RenderStyle;
const pi = std.math.pi;
const sides = [_]f32{ -1, 1 };
const clamp = std.math.clamp;

fn smooth(a: f32, b: f32, x: f32) f32 {
    const u = clamp((x - a) / (b - a), 0, 1);
    return u * u * (3 - 2 * u);
}

const Pose = struct {
    weight: f32,
    charge: f32,
    draw: f32 = 0,
    snap: f32 = 0,
    load: f32 = 0,
    heat: f32 = 0,
    spread: f32 = 0,
    kick: f32 = 0,
    base: f32 = 0,
    spent: f32 = 0,
    recovery: f32 = -1,

    fn sample(shot: sim.snapshot.ProjectileView, power: f32) Pose {
        const p = if (shot.active) shot.launch_power else power;
        const weight = 0.35 + 0.65 * p;
        var pose: Pose = .{ .weight = weight, .charge = power };
        if (!shot.active) return pose;
        if (shot.windup_progress) |u| {
            // Reserve the last few frames for the forward snap.
            const lock = 1 - @min(0.24, 0.046 / sim.types.windupDuration(p));
            pose.draw = @min(1, u / lock);
            pose.snap = @max(0, (u - lock) / (1 - lock));
            pose.load = weight * smooth(0, 0.85, pose.draw) * (1 - pose.snap * pose.snap);
            pose.heat = weight * smooth(0.16, 0.98, pose.draw);
            pose.spread = 1.9 * weight * smooth(0, 0.53, pose.draw) * (1 - smooth(0.54, 0.96, pose.draw)) + 0.42 * pose.load;
        } else {
            const t = shot.flight_time / (0.6 + 0.4 * p);
            pose.recovery = t;
            const rise = 1 - @min(1, t / 0.066);
            const impact = (1 - rise * rise * rise) * (1 - smooth(0.115, 0.48, t));
            const rebound = if (t > 0.48 and t < 0.62) 0.09 * @sin(pi * (t - 0.48) / 0.14) else 0;
            pose.kick = weight * (impact - rebound);
            pose.base = weight * smooth(0.01, 0.088, t) * (1 - smooth(0.09, 0.38, t));
            pose.spent = smooth(0, 0.065, t) * (1 - smooth(0.52, 0.97, t));
            pose.heat = weight * (1 - smooth(0, 0.07, t));
            pose.spread = 1.65 * pose.kick;
            pose.charge *= 1 - pose.spent;
        }
        return pose;
    }
};

pub fn draw(frame: Frame, snap: *const sim.RenderSnapshot, time: f32, st: *const Style) !void {
    const shot = snap.projectile;
    const p = Pose.sample(shot, snap.sniper.power);
    const body = frame.shift(-2.75 * p.base, 0);
    if (p.load > 0) try windup(body, p, st);
    try housing(body, p, time, st);
    const rails = body.shift(-5.1 * p.kick - 4.6 * p.load, 0);
    try rails.line(6, 0, 26, 0, 0.55, st.player_hot.mulAlpha(0.72));
    for (sides) |side| try rail(rails.shift(0, side * p.spread), side, p, st);
    try chamber(body, p, st);
    if (p.recovery >= 0 and p.recovery < 0.48) try discharge(frame, shot, p, st);
}

fn housing(f: Frame, p: Pose, time: f32, st: *const Style) !void {
    const cyan = st.player_primary;
    const ice = st.player_hot;
    const dark = st.player_chassis;
    const metal = dark.lerp(ice, 0.27);
    try f.disk(16.2, metal);
    try f.disk(15.6, dark);
    for (0..10) |i| {
        const n: f32 = @floatFromInt(i);
        const a = pi - 2.42 + n * 0.484 + 0.038;
        const lit = clamp(10 * p.charge - n, 0, 1);
        try f.arc(14.15, a, a + 0.408, 2.25, dark.lerp(metal, 0.68));
        if (lit > 0) try f.arc(14.15, a, a + 0.408 * lit, 1.95, cyan.lerp(ice, p.heat));
    }
    try f.disk(12.35, metal);
    try f.disk(11.65, dark);
    for (0..12) |i| {
        const a = @as(f32, @floatFromInt(i)) * pi / 6 - 0.68 * f.angle + 0.64 * p.load - 0.24 * p.kick;
        try f.line(9.8 * @cos(a), 9.8 * @sin(a), 11 * @cos(a), 11 * @sin(a), 0.55, ice.mulAlpha(0.65));
    }
    for (0..3) |i| {
        const a = @as(f32, @floatFromInt(i)) * 2 * pi / 3 + 0.55 * f.angle + 0.45 * p.kick - 1.36 * p.load;
        try f.arc(8.3, a + 0.1, a + 1.88, 1.4, metal);
        try f.arc(8.3, a + 0.16, a + 1.24, 0.85, cyan.lerp(ice, 0.4));
    }
    const breath = 1 + 0.14 * @sin(time * 2.7) + 0.72 * p.heat;
    const r = 4.65 + 0.37 * breath + 0.38 * p.charge - 1.3 * p.load - 1.25 * p.spent;
    const light = 1 - 0.72 * p.spent;
    try f.disk(7, cyan.mulAlpha(0.2 * light * breath));
    try f.disk(r, cyan.mulAlpha(light));
    try f.shift(-0.25, -0.4).disk(r * (0.36 + 0.14 * breath), ice.mulAlpha(light));
}

fn rail(f: Frame, s: f32, p: Pose, st: *const Style) !void {
    const metal = st.player_chassis.lerp(st.player_hot, 0.26);
    const lit = st.player_primary.lerp(st.player_hot, p.heat).mulAlpha(1 - 0.72 * p.spent);
    try f.line(7, 6 * s, 26, 4.6 * s, 5.2, st.player_chassis);
    try f.line(10, 8 * s, 26, 5 * s, 2.3, metal);
    try f.line(12, 9 * s, 26, 6 * s, 0.52, st.player_hot.mulAlpha(0.64));
    try f.line(9, 4.3 * s, 27, 4 * s, 1.75, lit);
    try f.line(7, 5 * s, 13, 7 * s, 5, metal);
    for (0..3) |i| {
        const n: f32 = @floatFromInt(i);
        const x = 8 + 1.55 * n;
        try f.line(x, 5 * s, x + 1.25, 7.6 * s, 0.8, if (n / 3 < p.charge) lit else st.player_chassis);
    }
    try f.line(25, 5.8 * s, 27.4, 3.7 * s, 2.1, metal);
    try f.line(24, 3.3 * s, sim.types.SNIPER_BARREL_LEN, 3.3 * s, 0.85, st.player_hot);
    try f.line(27.8, 3.6 * s, 26.25, 6 * s, 0.72, st.player_primary);
}

fn windup(f: Frame, p: Pose, st: *const Style) !void {
    const r = 18 + 10 * (1 - smooth(0, 0.85, p.draw));
    for (sides) |s| {
        try f.arc(r, s * (0.83 + 0.58 * (1 - p.load)), s * 2.64, 0.66, st.player_primary.mulAlpha(p.load));
        try f.arc(r, s * (2.65 - 0.86 * p.load), s * 2.65, 1.1, st.player_hot.mulAlpha(p.load));
    }
    for (0..20) |i| {
        const u = (p.draw - @as(f32, @floatFromInt(i * 7 % 20)) * 0.026) * 2.18;
        if (u <= 0 or u >= 1) continue;
        const d = 17 + (9 + @as(f32, @floatFromInt(i * 11 % 15))) * (1 - u * u);
        const a = 0.73 + 4.82 * @as(f32, @floatFromInt(i)) / 19;
        try f.gradient(sim.types.Vec2.fromAngle(a, d), sim.types.Vec2.fromAngle(a, d + 1 + 5 * u), 0.75, st.player_hot.mulAlpha(@sin(pi * u) * p.weight), st.player_primary.mulAlpha(0));
    }
}

fn chamber(f: Frame, p: Pose, st: *const Style) !void {
    var x = 19.6 - 5.5 * p.load + 8.4 * p.snap * p.snap;
    var r = 3.35 + 0.55 * p.heat + 0.99 * p.snap;
    if (p.recovery >= 0) {
        for (0..3) |i| {
            const u = (p.recovery - 0.56 - 0.055 * @as(f32, @floatFromInt(i))) / 0.35;
            if (u > 0 and u < 1) try f.line(25 - 23 * u, -2, 25 - 23 * u, 2, 1, st.player_hot.mulAlpha(@sin(pi * u)));
        }
        const reload = smooth(0.92, 1.13, p.recovery);
        if (reload == 0) return;
        x = 7 + 12.6 * reload;
        r = 3.35 * reload;
    } else if (p.heat > 0) {
        try f.line(6, 0, x + 10, 0, 1.55, st.kinetic_hot.mulAlpha(p.heat));
        try f.shift(x, 0).disk(8, st.kinetic_primary.mulAlpha(0.24 * p.heat));
        const j = x + 5 + 6 * (1 - p.load);
        for (sides) |s| try f.line(j, s, j - 2, 3.3 * s, 1.3, st.kinetic_primary.mulAlpha(p.load));
    }
    const ball = f.shift(x, 0);
    try ball.disk(r, st.kinetic_primary);
    try ball.disk(r * 0.72, st.kinetic_hot);
}

fn discharge(f: Frame, shot: sim.snapshot.ProjectileView, p: Pose, st: *const Style) !void {
    const muzzle = f.shift(sim.types.SNIPER_BARREL_LEN, 0);
    const u = shot.flight_time / (0.14 + 0.18 * shot.launch_power);
    if (u < 1) {
        const fade = (1 - u) * (1 - u) * p.weight;
        const radius = 4 + (6 + 16 * shot.launch_power) * (1 - (1 - u) * (1 - u) * (1 - u));
        const ring = muzzle.shift(8 * u, 0);
        var prev = sim.types.Vec2{ .x = 0.56 * radius };
        for (1..25) |i| {
            var v = sim.types.Vec2.fromAngle(@as(f32, @floatFromInt(i)) * pi / 12, radius);
            v.x *= 0.56;
            const tint = st.player_primary.lerp(st.player_hot, 0.5).mulAlpha(fade);
            try ring.gradient(prev, v, 1.65 - 1.4 * u, tint, tint);
            prev = v;
        }
        for (sides) |s| {
            for (0..4) |i| {
                const n: f32 = @floatFromInt(i);
                const a = s * (0.19 + n * 0.17);
                const start = 4 + (19 + shot.launch_power * 10 - n * 3) * u;
                try muzzle.gradient(sim.types.Vec2.fromAngle(a, start), sim.types.Vec2.fromAngle(a, start + (1 - u) * (8 - n)), 0.9, st.kinetic_primary.mulAlpha(fade), st.kinetic_hot.mulAlpha(0));
            }
        }
    }
    const age = p.recovery / 0.48;
    for (sides) |s| {
        for (0..7) |i| {
            const t = (age - 0.025 * @as(f32, @floatFromInt(i))) * 1.38;
            if (t <= 0 or t >= 1) continue;
            const x = -10 - (6 + @as(f32, @floatFromInt(i * 7 % 13))) * @sqrt(t) * p.weight;
            const y = s * (10 + (3 + @as(f32, @floatFromInt(i * 13 % 17))) * t);
            try f.line(x, y, x + 5 * (1 - t), y - s * 2 * (1 - t), 0.88 - 0.72 * t, st.player_primary.mulAlpha((1 - age) * (1 - age) * p.weight));
        }
    }
}

test "Power increases rail travel and recoil, then the launcher recharges" {
    var shot: sim.snapshot.ProjectileView = .{ .active = true, .launch_power = 0, .windup_progress = 0.72 };
    const light = Pose.sample(shot, 0);
    shot.launch_power = 1;
    const heavy = Pose.sample(shot, 1);
    try std.testing.expect(heavy.load > light.load and heavy.heat > light.heat);
    try std.testing.expectEqual(0, heavy.kick);
    shot.windup_progress = null;
    shot.flight_time = 0.09;
    const recoil = Pose.sample(shot, 1);
    try std.testing.expect(recoil.kick > 0.95 and recoil.base > 0.95);
    try std.testing.expectEqual(0, recoil.charge);
    shot.launch_power = 0;
    try std.testing.expect(Pose.sample(shot, 0).kick < recoil.kick);
    shot.flight_time = 1.2;
    const ready = Pose.sample(shot, 0.8);
    try std.testing.expectEqual(0, ready.kick);
    try std.testing.expectEqual(0.8, ready.charge);
}
