//! Phase-Locked Aperture wormhole visuals and synchronized centre-to-centre spiral transit.
//!
//! Stateless analytical renderer reading only `RenderSnapshot`, `display_time`, and `RenderStyle`.
const std = @import("std");
const sim = @import("gravity_sniper");
const zrend = @import("zrend");
const ShotFrame = @import("shot_frame.zig");
const style_mod = @import("style.zig");

const types = sim.types;
const Vec2 = types.Vec2;
const WormholeEndpoint = types.WormholeEndpoint;
const RenderSnapshot = sim.RenderSnapshot;
const WormholePairView = sim.snapshot.WormholePairView;
const Color = zrend.Color;
const SortedBatch = zrend.SortedBatch;
const ViewportTransform = zrend.ViewportTransform;
const RenderStyle = style_mod.RenderStyle;

const pi = std.math.pi;
const tau = std.math.tau;
const clamp = std.math.clamp;

pub const SPIRAL_TURN: f32 = 0.78 * tau;
pub const RAD_POW: f32 = 1.35;
pub const THETA_POW: f32 = 1.65;

const ENTRY_PINCH_SECONDS: f32 = 0.24;
const EXIT_DILATION_SECONDS: f32 = 0.30;
const POST_EXIT_RIBBON_SECONDS: f32 = 0.16;
const POST_EXIT_SHEEN_SECONDS: f32 = 0.11;

pub const SyncFade = struct {
    fade_out: f32,
    fade_in: f32,
};

pub fn smoothstep(edge0: f32, edge1: f32, x: f32) f32 {
    if (edge0 == edge1) return if (x < edge0) 0.0 else 1.0;
    const u = clamp((x - edge0) / (edge1 - edge0), 0.0, 1.0);
    return u * u * (3.0 - 2.0 * u);
}

fn lerpf(a: f32, b: f32, t: f32) f32 {
    return a + (b - a) * t;
}

/// Synchronized cross-fade across normalized transit progress `u in [0, 1]`.
/// `fade_out + fade_in == 1.0` identically across the entire transit window.
pub fn syncFade(u: f32) SyncFade {
    const fi = smoothstep(0.0, 1.0, u);
    return .{
        .fade_out = 1.0 - fi,
        .fade_in = fi,
    };
}

/// Clockwise inward spiral from actual entry rim angle (`u = 0`) to Mouth A dead center (`u = 1`).
pub fn spiralInPos(center: Vec2, radius: f32, entry_angle: f32, u_raw: f32) Vec2 {
    const u = clamp(u_raw, 0.0, 1.0);
    const rad = radius * std.math.pow(f32, 1.0 - u, RAD_POW);
    const theta = entry_angle + SPIRAL_TURN * std.math.pow(f32, u, THETA_POW);
    return center.add(Vec2.fromAngle(theta, rad));
}

/// Clockwise outward spiral from Mouth B dead center (`u = 0`) unwinding strictly tangent
/// to `dir_angle` at Mouth B's physical release offset `radius + 2.0` (`u = 1`).
pub fn spiralOutPos(center: Vec2, radius: f32, dir_angle: f32, u_raw: f32) Vec2 {
    const u = clamp(u_raw, 0.0, 1.0);
    const rad = (radius + 2.0) * std.math.pow(f32, u, RAD_POW);
    const theta = dir_angle - SPIRAL_TURN * std.math.pow(f32, 1.0 - u, THETA_POW);
    return center.add(Vec2.fromAngle(theta, rad));
}

const MouthRole = enum(u8) {
    idle,
    entry,
    exit,
};

const MouthState = struct {
    wake: f32 = 0.0,
    role: MouthRole = .idle,
    dir_angle: f32 = 0.0,
    rim_scale: f32 = 1.0,
    inner_compress: f32 = 0.0,
    flash: f32 = 0.0,
};

fn endpointPos(pair: WormholePairView, ep: WormholeEndpoint) Vec2 {
    return switch (ep) {
        .a => pair.pos_a,
        .b => pair.pos_b,
    };
}

fn findPair(snap: *const RenderSnapshot, pair_id: u8) ?WormholePairView {
    for (snap.wormholeSlice()) |pair| {
        if (pair.pair_id == pair_id) return pair;
    }
    return null;
}

/// Evaluates sympathetic proximity wake and entry/exit spring reactions for one wormhole mouth.
fn computeMouthState(
    pair: WormholePairView,
    ep: WormholeEndpoint,
    snap: *const RenderSnapshot,
) MouthState {
    var out: MouthState = .{};
    const shot = snap.projectile;

    // 1. Sympathetic proximity wake when an in-flight projectile approaches either mouth.
    if (shot.inFlight() and shot.vel.lenSq() > 1e-4) {
        const vel_dir = shot.vel.normalize();
        const vel_angle = std.math.atan2(vel_dir.y, vel_dir.x);
        const wake_range = pair.radius * 4.5;

        var best_wake: f32 = 0.0;
        var approached_ep: ?WormholeEndpoint = null;

        for ([_]WormholeEndpoint{ .a, .b }) |cand| {
            const mpos = endpointPos(pair, cand);
            const to_mouth = mpos.sub(shot.pos);
            const dist = to_mouth.len();
            const gap = dist - pair.radius;
            if (gap < wake_range and to_mouth.dot(vel_dir) > -pair.radius * 0.25) {
                const w = smoothstep(wake_range, 0.0, gap);
                if (w > best_wake) {
                    best_wake = w;
                    approached_ep = cand;
                }
            }
        }

        if (approached_ep) |entry_ep| {
            out.wake = best_wake;
            out.dir_angle = vel_angle;
            out.role = if (ep == entry_ep) .entry else .exit;
        }
    }

    // 2. Active transit response: Mouth A inward pinch; Mouth B heightened anticipation.
    if (shot.wormhole_transit) |tr| {
        if (tr.pair_id == pair.pair_id) {
            const dir_angle = std.math.atan2(tr.dir.y, tr.dir.x);
            out.dir_angle = dir_angle;
            if (ep == tr.entry_endpoint) {
                const t_entry = tr.progress * types.WORMHOLE_TRANSIT_SECONDS;
                const u = clamp(t_entry / ENTRY_PINCH_SECONDS, 0.0, 1.0);
                const pinch = @sin(pi * clamp(u * 2.4, 0.0, 1.0)) * @exp(-u * 4.2);
                out.role = .entry;
                out.rim_scale = 1.0 - 0.08 * pinch;
                out.inner_compress = @exp(-u * 5.2);
                out.flash = @exp(-u * 6.5);
                out.wake = @max(out.wake, 1.0 - tr.progress);
            } else {
                out.role = .exit;
                out.wake = @max(out.wake, 0.45 + 0.55 * tr.progress);
                out.flash = @max(out.flash, 0.35 * tr.progress);
            }
        }
    }

    // 3. Post-exit damped outward dilation kick on Mouth B.
    if (shot.last_warp_exit) |ex| {
        if (ex.pair_id == pair.pair_id and ep == ex.exit_endpoint and ex.since_exit < EXIT_DILATION_SECONDS) {
            const u = clamp(ex.since_exit / EXIT_DILATION_SECONDS, 0.0, 1.0);
            const kick = @sin(u * pi * 2.2) * @exp(-u * 5.0);
            out.role = .exit;
            out.dir_angle = std.math.atan2(ex.dir.y, ex.dir.x);
            out.rim_scale = 1.0 + 0.11 * kick;
            out.inner_compress = -0.35 * @exp(-u * 4.8);
            out.flash = @max(out.flash, @exp(-u * 5.0));
        }
    }

    return out;
}

/// Draws all wormhole pairs on `layer` as Phase-Locked Apertures anchored strictly to physical radius `r`.
pub fn drawPortals(
    vp: ViewportTransform,
    layer: u16,
    snap: *const RenderSnapshot,
    display_time: f32,
    st: *const RenderStyle,
    batch: *SortedBatch,
) !void {
    if (vp.scale <= 0.0) return;

    for (snap.wormholeSlice(), 0..) |pair, pair_idx| {
        const marks: usize = (pair_idx % 4) + 1;
        const accent = st.gatePairAccent(pair_idx);
        const phase = display_time * 0.42 + @as(f32, @floatFromInt(pair_idx)) * 0.71;
        const breath = @sin(display_time * 2.2 + @as(f32, @floatFromInt(marks)) * 1.4) * 0.025;

        for ([_]WormholeEndpoint{ .a, .b }) |ep| {
            const pos = endpointPos(pair, ep);
            const ms = computeMouthState(pair, ep, snap);
            const f = ShotFrame.init(batch, layer, vp, pos, 0.0);
            try drawMouth(f, pair.radius, marks, accent, phase, breath, ms, st);
        }
    }
}

fn drawMouth(
    f: ShotFrame,
    r: f32,
    marks: usize,
    accent: Color,
    phase: f32,
    breath: f32,
    ms: MouthState,
    st: *const RenderStyle,
) !void {
    const eff_r = r * ms.rim_scale;
    const energy = clamp(ms.wake * 0.75 + ms.flash, 0.0, 1.0);

    // 1. Compact outer spatial halo (tighter than gravity wells so portals never read as force fields).
    const halo_col = if (energy > 0.05) accent else st.gate_glow;
    try f.disk(eff_r * (1.36 + 0.12 * energy), halo_col.mulAlpha(0.06 + 0.05 * energy));
    try f.disk(eff_r * (1.20 + 0.07 * energy), halo_col.mulAlpha(0.10 + 0.07 * energy));
    try f.disk(eff_r * 1.07, halo_col.mulAlpha(0.15 + 0.09 * energy));

    // 2. Deep folded-space concentric interior disks (dark center preserves gold shot contrast).
    try f.disk(eff_r, st.gate_outer);
    try f.disk(eff_r * 0.91, st.gate_core);
    try f.disk(eff_r * 0.64, st.gate_inner);
    try f.disk(eff_r * 0.34, st.gate_abyss);

    // 3. Receding concentric aperture depth strata (0.78r, 0.56r) with phase-locked breathing.
    const strata = [_]f32{ 0.78, 0.56 };
    for (strata, 0..) |frac, idx| {
        const compress = 1.0 - ms.inner_compress * (0.28 + @as(f32, @floatFromInt(idx)) * 0.14) - ms.wake * 0.06;
        const b_sign: f32 = if (idx == 0) -1.0 else 1.0;
        const rr = @max(@as(f32, 3.0), eff_r * (frac + breath * b_sign) * compress);
        const alpha = clamp(0.22 + @as(f32, @floatFromInt(idx)) * 0.08 + energy * 0.26, 0.0, 0.85);
        const w = @max(0.85 / f.scale, r * 0.028);
        try f.batch.drawCircleOutline(f.layer, f.origin, rr * f.scale, w * f.scale, st.gate.mulAlpha(alpha), 40);
    }

    // 4. Twin phase-locked rotational inner arcs at 0.89r (rotational contrast against radial wells).
    const arc_r = eff_r * 0.89;
    const arc_span = 1.08 + ms.wake * 0.25;
    const arc_w = @max(1.25 / f.scale, r * 0.048);
    const arc_segs: usize = 10;
    for (0..2) |arc_i| {
        const a0 = phase + @as(f32, @floatFromInt(arc_i)) * pi;
        var prev = Vec2.fromAngle(a0, arc_r);
        var prev_col = st.gate.mulAlpha(0.0);
        for (1..arc_segs + 1) |si| {
            const t = @as(f32, @floatFromInt(si)) / @as(f32, @floatFromInt(arc_segs));
            const next = Vec2.fromAngle(a0 + arc_span * t, arc_r);
            const next_col = if (t < 0.55)
                accent.mulAlpha(t / 0.55)
            else
                accent.lerp(st.gate_mark, (t - 0.55) / 0.45);
            try f.gradient(prev, next, arc_w, prev_col, next_col);
            prev = next;
            prev_col = next_col;
        }
    }

    // 5. Crisp physical collision rim anchored strictly on radius `eff_r`.
    const rim_w = @max(1.45 / f.scale, r * 0.052) + energy * 0.65;
    const rim_col = accent.lerp(st.gate_mark, clamp(energy * 0.85, 0.0, 1.0));
    if (energy > 0.05) {
        try f.batch.drawCircleOutline(f.layer, f.origin, eff_r * f.scale, (rim_w + 3.0 * energy) * f.scale, accent.mulAlpha(0.32 * energy), 48);
    }
    try f.batch.drawCircleOutline(f.layer, f.origin, eff_r * f.scale, rim_w * f.scale, rim_col, 48);

    // 6. Quiet inner collar ticks tucked strictly inside the collision rim (zero external protrusion).
    const tick_count: usize = 12;
    const tick_inner = eff_r * 0.93;
    const tick_outer = @max(tick_inner, eff_r - 0.5);
    const tick_w = @max(0.85 / f.scale, r * 0.030);
    const tick_frame = f.oriented(phase * 0.35);
    for (0..tick_count) |ti| {
        const ang = @as(f32, @floatFromInt(ti)) * (tau / @as(f32, @floatFromInt(tick_count)));
        const ca = @cos(ang);
        const sa = @sin(ang);
        const major = (ti % 3 == 0);
        const col = st.gate_mark.mulAlpha(if (major) 0.65 else 0.32);
        const inner = if (major) eff_r * 0.90 else tick_inner;
        try tick_frame.line(ca * inner, sa * inner, ca * tick_outer, sa * tick_outer, tick_w, col);
    }

    // 7. Omnidirectional pair marks (1–4), rotating in phase lock, readable paused & in grayscale.
    try drawPairSigil(f.oriented(-phase * 0.28), eff_r, marks, energy, st);

    // 8. Sympathetic directional rim crescent during proximity wake or transit.
    if (ms.wake > 0.02 and ms.role != .idle) {
        const edge_angle = if (ms.role == .entry) ms.dir_angle + pi else ms.dir_angle;
        const span = 0.45 + 0.55 * ms.wake;
        const crescent_w = @max(2.0 / f.scale, r * 0.075);
        try f.arc(eff_r, edge_angle - span, edge_angle + span, crescent_w, st.gate_mark.mulAlpha(0.75 * ms.wake));
        if (ms.role == .exit) {
            const bead = f.shift(@cos(edge_angle) * eff_r, @sin(edge_angle) * eff_r);
            try bead.disk(r * 0.32 * ms.wake, st.gate_mark.mulAlpha(0.30 * ms.wake));
            try bead.disk(r * 0.16 * ms.wake, st.gate_mark.mulAlpha(0.55 * ms.wake));
        }
    }
}

fn drawPairSigil(f: ShotFrame, r: f32, marks: usize, boost: f32, st: *const RenderStyle) !void {
    const alpha = clamp(0.82 + 0.18 * boost, 0.0, 1.0);
    const col = st.gate_mark.mulAlpha(alpha);

    if (marks <= 1) {
        // Pair 1: crisp centered circular aperture eye (distinct from diamond HP pips).
        const eye_r = r * 0.21;
        const stroke_w = @max(1.4 / f.scale, r * 0.06);
        try f.batch.drawCircleOutline(f.layer, f.origin, eye_r * f.scale, stroke_w * f.scale, col, 24);
        try f.disk(@max(1.5 / f.scale, r * 0.068), col);
        return;
    }

    // Pairs 2, 3, 4: evenly spaced luminous orbital nodes on a quiet inner ring.
    const orb_r = switch (marks) {
        2 => r * 0.275,
        3 => r * 0.30,
        else => r * 0.31,
    };
    const ring_w = @max(0.85 / f.scale, r * 0.03);
    try f.batch.drawCircleOutline(f.layer, f.origin, orb_r * f.scale, ring_w * f.scale, st.gate.mulAlpha(0.44 * alpha), 28);

    const base_dot_r = @max(2.0 / f.scale, r * 0.098);
    const dot_r = if (marks >= 4) base_dot_r * 0.90 else base_dot_r;
    const start_a: f32 = if (marks == 2) 0.0 else -pi * 0.5;
    for (0..marks) |i| {
        const a = start_a + @as(f32, @floatFromInt(i)) * (tau / @as(f32, @floatFromInt(marks)));
        const node = f.shift(@cos(a) * orb_r, @sin(a) * orb_r);
        try node.disk(dot_r * 2.1, st.gate_mark.mulAlpha(0.28 * alpha));
        try node.disk(dot_r, col);
    }
}

/// Draws synchronized spiral-in/spiral-out wormhole transit (during active transit) and
/// brief post-exit spiral tail unfurling + rim threshold sheen (immediately after release).
pub fn drawTransit(
    vp: ViewportTransform,
    layer: u16,
    snap: *const RenderSnapshot,
    st: *const RenderStyle,
    batch: *SortedBatch,
) !void {
    if (vp.scale <= 0.0) return;
    const shot = snap.projectile;
    if (!shot.active) return;

    if (shot.wormhole_transit) |tr| {
        const pair = findPair(snap, tr.pair_id) orelse return;
        const center_in = endpointPos(pair, tr.entry_endpoint);
        const center_out = endpointPos(pair, tr.exit_endpoint);
        const r = pair.radius;
        const u = clamp(tr.progress, 0.0, 1.0);
        const fade = syncFade(u);
        const dir_angle = std.math.atan2(tr.dir.y, tr.dir.x);
        const speed = @max(shot.vel.len(), types.MIN_LAUNCH_SPEED);
        const transit_sec = types.WORMHOLE_TRANSIT_SECONDS;

        // 1. INCOMING SPIRAL-IN + FADE-OUT (Mouth A rim -> dead center, 100% -> 0%)
        if (fade.fade_out > 0.01) {
            const tail_u = clamp((@min(@as(f32, 0.14), transit_sec * 0.95) * (1.0 - u * 0.30)) / transit_sec, 0.05, 1.0);
            const steps: usize = 28;
            var prev_pt = sampleSpiralInExtended(center_in, tr.entry_pos, tr.dir, r, tr.entry_angle, speed, transit_sec, u - tail_u);
            var prev_col = st.kinetic_primary.mulAlpha(0.0);
            const end_w = lerpf(2.1, 0.9, u);

            for (1..steps + 1) |i| {
                const f_frac = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
                const su = (u - tail_u) + tail_u * f_frac;
                const next_pt = sampleSpiralInExtended(center_in, tr.entry_pos, tr.dir, r, tr.entry_angle, speed, transit_sec, su);
                const a = std.math.pow(f32, f_frac, 1.5) * fade.fade_out * 0.90;
                const mix = clamp(f_frac * u * 1.25, 0.0, 1.0);
                const next_col = st.kinetic_primary.lerp(st.gate_mark, mix).mulAlpha(a);
                const w = lerpf(0.7, end_w, f_frac) * vp.scale;
                try batch.drawLineGradient(
                    layer,
                    vp.toScreen(.{ .x = prev_pt.x, .y = prev_pt.y }),
                    vp.toScreen(.{ .x = next_pt.x, .y = next_pt.y }),
                    @max(0.8, w),
                    prev_col,
                    next_col,
                );
                prev_pt = next_pt;
                prev_col = next_col;
            }

            const head_in = spiralInPos(center_in, r, tr.entry_angle, u);
            const prev_in = sampleSpiralInExtended(center_in, tr.entry_pos, tr.dir, r, tr.entry_angle, speed, transit_sec, u - 0.025);
            const delta_in = head_in.sub(prev_in);
            const head_angle = if (delta_in.lenSq() > 1e-6) std.math.atan2(delta_in.y, delta_in.x) else dir_angle;
            try drawTransitBall(
                ShotFrame.init(batch, layer, vp, head_in, head_angle),
                shot.launch_power,
                fade.fade_out,
                lerpf(0.95, 0.34, std.math.pow(f32, u, 0.9)),
                std.math.pow(f32, 1.0 - u, 2.6) * 0.82,
                lerpf(0.86, 0.40, u),
                clamp(0.25 + u * 0.75, 0.0, 1.0),
                st,
            );
        }

        // 2. OUTGOING SPIRAL-OUT + FADE-IN (Mouth B dead center -> exit rim, 0% -> 100%)
        const core_glow = @sin(pi * u) * 0.72;
        if (core_glow > 0.01) {
            const exit_center_frame = ShotFrame.init(batch, layer, vp, center_out, 0.0);
            try exit_center_frame.disk(r * 0.40, st.gate_mark.mulAlpha(core_glow * 0.42));
            try exit_center_frame.disk(r * 0.22, st.gate_mark.mulAlpha(core_glow * 0.65));
        }

        // Rim threshold sheen building right as u -> 1.0
        const time_to_exit = (1.0 - u) * transit_sec;
        const rim_peak = @exp(-(time_to_exit * time_to_exit) / (0.04 * 0.04));
        if (rim_peak > 0.02) {
            try drawRimSheen(vp, layer, center_out.add(tr.dir.scale(r)), r, rim_peak, st, batch);
        }

        if (u > 0.015 and fade.fade_in > 0.01) {
            const steps: usize = 28;
            var prev_pt = spiralOutPos(center_out, r, dir_angle, 0.0);
            var prev_col = st.gate_mark.mulAlpha(0.0);
            const end_w = lerpf(1.0, 2.1, fade.fade_in);

            for (1..steps + 1) |i| {
                const f_frac = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
                const next_pt = spiralOutPos(center_out, r, dir_angle, u * f_frac);
                const a = std.math.pow(f32, f_frac, 1.45) * fade.fade_in * 0.92;
                const violet_mix = clamp(1.0 - f_frac * 0.35, 0.0, 1.0);
                const warm = st.kinetic_primary.lerp(st.kinetic_hot, f_frac * f_frac);
                const next_col = warm.lerp(st.gate_mark, violet_mix).mulAlpha(a);
                const w = lerpf(0.7, end_w, f_frac) * vp.scale;
                try batch.drawLineGradient(
                    layer,
                    vp.toScreen(.{ .x = prev_pt.x, .y = prev_pt.y }),
                    vp.toScreen(.{ .x = next_pt.x, .y = next_pt.y }),
                    @max(0.8, w),
                    prev_col,
                    next_col,
                );
                prev_pt = next_pt;
                prev_col = next_col;
            }
        }

        if (fade.fade_in > 0.01) {
            const head_out = spiralOutPos(center_out, r, dir_angle, u);
            const prev_out = spiralOutPos(center_out, r, dir_angle, @max(@as(f32, 0.0), u - 0.025));
            const delta_out = head_out.sub(prev_out);
            const head_angle = if (delta_out.lenSq() > 1e-6) std.math.atan2(delta_out.y, delta_out.x) else dir_angle;
            const emerge_wave = smoothstep(0.78, 1.0, u);
            try drawTransitBall(
                ShotFrame.init(batch, layer, vp, head_out, head_angle),
                shot.launch_power,
                fade.fade_in,
                lerpf(0.34, 1.0, fade.fade_in),
                emerge_wave * 0.65,
                lerpf(0.50, 0.95, emerge_wave),
                1.0 - smoothstep(0.68, 1.0, u) * 0.45,
                st,
            );
        }
        return;
    }

    // 3. POST-EXIT UNFURLING (Mouth B spiral tail retracting cleanly into open-flight trail + rim sheen)
    if (shot.inFlight()) {
        const ex = shot.last_warp_exit orelse return;
        if (ex.since_exit >= POST_EXIT_RIBBON_SECONDS) return;
        const pair = findPair(snap, ex.pair_id) orelse return;
        const center_out = endpointPos(pair, ex.exit_endpoint);
        const r = pair.radius;
        const dir_angle = std.math.atan2(ex.dir.y, ex.dir.x);

        if (ex.since_exit < POST_EXIT_SHEEN_SECONDS) {
            const rim_peak = @exp(-(ex.since_exit * ex.since_exit) / (0.04 * 0.04));
            if (rim_peak > 0.02) {
                try drawRimSheen(vp, layer, center_out.add(ex.dir.scale(r)), r, rim_peak, st, batch);
            }
        }

        const retract = clamp(ex.since_exit / POST_EXIT_RIBBON_SECONDS, 0.0, 1.0);
        const u_start = retract;
        const remain_alpha = (1.0 - retract) * (1.0 - retract);
        if (remain_alpha > 0.01 and u_start < 0.98) {
            const steps: usize = 20;
            var prev_pt = spiralOutPos(center_out, r, dir_angle, u_start);
            var prev_col = st.gate_mark.mulAlpha(0.0);
            const violet_fade = 1.0 - clamp(ex.since_exit / 0.10, 0.0, 1.0);
            for (1..steps + 1) |i| {
                const f_frac = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
                const su = lerpf(u_start, 1.0, f_frac);
                const next_pt = spiralOutPos(center_out, r, dir_angle, su);
                const a = std.math.pow(f32, f_frac, 1.4) * remain_alpha * 0.85;
                const warm = st.kinetic_primary.lerp(st.kinetic_hot, f_frac * f_frac);
                const next_col = warm.lerp(st.gate_mark, violet_fade * (1.0 - f_frac * 0.5)).mulAlpha(a);
                const w = lerpf(0.7, 2.0, f_frac) * vp.scale;
                try batch.drawLineGradient(
                    layer,
                    vp.toScreen(.{ .x = prev_pt.x, .y = prev_pt.y }),
                    vp.toScreen(.{ .x = next_pt.x, .y = next_pt.y }),
                    @max(0.8, w),
                    prev_col,
                    next_col,
                );
                prev_pt = next_pt;
                prev_col = next_col;
            }
        }
    }
}

fn sampleSpiralInExtended(
    center: Vec2,
    entry_pos: Vec2,
    dir: Vec2,
    radius: f32,
    entry_angle: f32,
    speed: f32,
    transit_sec: f32,
    u: f32,
) Vec2 {
    if (u <= 0.0) {
        return entry_pos.add(dir.scale(u * transit_sec * speed));
    }
    return spiralInPos(center, radius, entry_angle, u);
}

fn drawRimSheen(
    vp: ViewportTransform,
    layer: u16,
    rim_pos: Vec2,
    r: f32,
    peak: f32,
    st: *const RenderStyle,
    batch: *SortedBatch,
) !void {
    const f = ShotFrame.init(batch, layer, vp, rim_pos, 0.0);
    try f.disk(r * 0.50, st.gate_mark.mulAlpha(0.32 * peak));
    try f.disk(r * 0.26, st.gate_mark.mulAlpha(0.62 * peak));
}

fn drawTransitBall(
    f: ShotFrame,
    power: f32,
    alpha: f32,
    scale: f32,
    wave_alpha: f32,
    wave_scale: f32,
    phase_mix: f32,
    st: *const RenderStyle,
) !void {
    if (alpha <= 0.01) return;

    if (wave_alpha > 0.02) {
        const p = clamp(power, 0.0, 1.0);
        const intensity = (0.32 + 0.68 * p) * wave_alpha * alpha;
        const tip = (6.9 + 2.5 * p) * wave_scale;
        const len = (10.0 + 26.0 * p) * wave_scale;
        const span = (7.2 + 10.0 * p) * wave_scale;
        const hot_col = st.kinetic_hot.lerp(st.gate_mark, phase_mix);
        const edge_col = st.kinetic_primary.lerp(st.gate, phase_mix);
        const w = (0.66 + 0.53 * p) * @max(0.55, wave_scale);

        for ([_]f32{ -1.0, 1.0 }) |side| {
            var prev: Vec2 = .{ .x = tip, .y = 0.0 };
            var prev_c = hot_col.mulAlpha(intensity);
            for (1..9) |i| {
                const t = @as(f32, @floatFromInt(i)) / 8.0;
                const next: Vec2 = .{ .x = tip - len * t * t, .y = side * span * t };
                const next_c = hot_col.lerp(edge_col, clamp(3.0 * t, 0.0, 1.0)).mulAlpha(intensity * (1.0 - t * t) * (1.0 - t));
                try f.gradient(prev, next, w, prev_c, next_c);
                prev = next;
                prev_c = next_c;
            }
        }
    }

    const r = @max(2.0 / f.scale, 3.9 * scale);
    const outer_col = st.kinetic_primary.lerp(st.gate, phase_mix).mulAlpha(alpha);
    const inner_col = st.kinetic_hot.lerp(st.gate_mark, phase_mix * 0.85).mulAlpha(alpha);
    if (phase_mix > 0.05) {
        try f.disk(10.5 * scale, st.gate_mark.mulAlpha(0.32 * phase_mix * alpha));
    }
    try f.disk(r + 1.0 * scale, outer_col);
    try f.disk(r, inner_col);
}

// ====================================================================
// UNIT TESTS
// ====================================================================

const testing = std.testing;

test "wormhole spiral endpoints match entry rim, dead centres, and exit rim tangent to velocity" {
    const center_a: Vec2 = .{ .x = 320.0, .y = 240.0 };
    const center_b: Vec2 = .{ .x = 840.0, .y = 480.0 };
    const r: f32 = 24.0;

    // Test both head-on and off-center glancing entry angles.
    for ([_]f32{ pi, pi + 0.55, -0.72, 0.25 }) |entry_angle| {
        const p0 = spiralInPos(center_a, r, entry_angle, 0.0);
        const expected_rim = center_a.add(Vec2.fromAngle(entry_angle, r));
        try testing.expectApproxEqAbs(expected_rim.x, p0.x, 1e-4);
        try testing.expectApproxEqAbs(expected_rim.y, p0.y, 1e-4);

        const p1 = spiralInPos(center_a, r, entry_angle, 1.0);
        try testing.expectApproxEqAbs(center_a.x, p1.x, 1e-4);
        try testing.expectApproxEqAbs(center_a.y, p1.y, 1e-4);

        // Radius monotonically shrinks from r to 0.
        const p_mid = spiralInPos(center_a, r, entry_angle, 0.5);
        try testing.expect(p_mid.dist(center_a) < r and p_mid.dist(center_a) > 0.0);
    }

    // Exit spiral originates at Mouth B dead center and unwinds tangent to preserved velocity at r + 2.
    for ([_]f32{ 0.0, -0.45, 1.15, -2.3 }) |dir_angle| {
        const out0 = spiralOutPos(center_b, r, dir_angle, 0.0);
        try testing.expectApproxEqAbs(center_b.x, out0.x, 1e-4);
        try testing.expectApproxEqAbs(center_b.y, out0.y, 1e-4);

        const out1 = spiralOutPos(center_b, r, dir_angle, 1.0);
        const dir = Vec2.fromAngle(dir_angle, 1.0);
        const expected_exit = center_b.add(dir.scale(r + 2.0));
        try testing.expectApproxEqAbs(expected_exit.x, out1.x, 1e-4);
        try testing.expectApproxEqAbs(expected_exit.y, out1.y, 1e-4);

        // Unwind tangent strictly matches preserved velocity direction at u -> 1.
        const out_prev = spiralOutPos(center_b, r, dir_angle, 0.999);
        const tangent = out1.sub(out_prev).normalize();
        try testing.expect(tangent.dot(dir) > 0.995);
    }
}

test "wormhole syncFade preserves fadeOut + fadeIn == 1.0 across [0, 1]" {
    var prev_in: f32 = -1.0;
    var prev_out: f32 = 2.0;
    for (0..21) |i| {
        const u = @as(f32, @floatFromInt(i)) / 20.0;
        const sf = syncFade(u);
        try testing.expectApproxEqAbs(@as(f32, 1.0), sf.fade_out + sf.fade_in, 1e-6);
        try testing.expect(sf.fade_in >= prev_in - 1e-6);
        try testing.expect(sf.fade_out <= prev_out + 1e-6);
        prev_in = sf.fade_in;
        prev_out = sf.fade_out;
    }
    try testing.expectApproxEqAbs(@as(f32, 1.0), syncFade(0.0).fade_out, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0.0), syncFade(0.0).fade_in, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0.0), syncFade(1.0).fade_out, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 1.0), syncFade(1.0).fade_in, 1e-6);
}
