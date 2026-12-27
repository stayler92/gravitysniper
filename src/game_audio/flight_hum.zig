//! Continuous looping projectile flight-hum audio module (`FlightHum`).
//!
//! Tracks a single looping `.flight_hum` voice while the projectile is released
//! in flight (`ProjectileView.inFlight()`) and gameplay is not ducked, smoothly
//! modulating pitch, stereo pan, and gain from speed and gravity-well proximity.

const std = @import("std");
const gravity_sniper = @import("gravity_sniper");
const zaudio = @import("zaudio");
const schema_mod = @import("schema.zig");
const context = @import("context.zig");

const types = gravity_sniper.types;

pub const FlightHum = struct {
    voice: zaudio.VoiceHandle = .invalid,

    pub fn isActive(self: *const FlightHum, engine: anytype) bool {
        return engine.isVoiceActive(self.voice);
    }

    pub fn update(self: *FlightHum, ctx: anytype) void {
        const snapshot = ctx.snapshot;
        const active = !ctx.directive.duck_music and snapshot.phase == .playing and snapshot.projectile.inFlight();
        if (!active) {
            if (self.voice.isValid()) {
                ctx.engine.stopVoice(self.voice);
                self.voice = .invalid;
            }
            return;
        }

        const proj = snapshot.projectile;
        const sp = ctx.spatial(proj.pos);

        const speed = proj.vel.len();
        const speed_span = @max(types.MAX_LAUNCH_SPEED - types.MIN_LAUNCH_SPEED, 1.0);
        const speed_norm = std.math.clamp((speed - types.MIN_LAUNCH_SPEED) / speed_span, 0.0, 1.5);

        var well_prox: f32 = 0.0;
        for (snapshot.wellSlice()) |well| {
            const d = proj.pos.dist(well.pos) - well.core_radius;
            const prox = std.math.clamp(1.0 - d / 220.0, 0.0, 1.0);
            well_prox = @max(well_prox, prox);
        }

        const pitch = std.math.clamp(0.82 + speed_norm * 0.42 + well_prox * 0.55, 0.65, 2.0);
        const gain = std.math.clamp(sp.gain * (0.65 + speed_norm * 0.25 + well_prox * 0.25), 0.2, 1.1);

        if (!ctx.engine.isVoiceActive(self.voice)) {
            self.voice = ctx.play(.flight_hum, .{
                .gain = gain,
                .pitch = pitch,
                .pan = sp.pan,
                .looping = true,
            });
        } else {
            ctx.engine.setVoicePitch(self.voice, pitch);
            ctx.engine.setVoicePan(self.voice, sp.pan);
            ctx.engine.setVoiceGain(self.voice, gain);
        }
    }
};

// ====================================================================
// UNIT TESTS
// ====================================================================

const testing = std.testing;

test "FlightHum gates on release and ducking, and modulates pitch/pan with speed and well proximity" {
    var nb = zaudio.NullBackend.init(testing.allocator);
    defer nb.deinit();

    const Engine = zaudio.AudioEngine(schema_mod.GameAudioSchema, zaudio.NullBackend);
    var engine = try Engine.init(&nb, .{
        .sounds = .{ .flight_hum = .{ .file = "hum.wav" } },
    });
    defer engine.deinit();

    const listener = zaudio.SpatialListener.forArena(types.WORLD_WIDTH, types.WORLD_HEIGHT);
    var snap: gravity_sniper.RenderSnapshot = .{
        .phase = .playing,
        .projectile = .{
            .active = true,
            .windup_progress = 0.5,
            .pos = .{ .x = 200.0, .y = 360.0 },
            .vel = .{ .x = 500.0, .y = 0.0 },
        },
    };
    snap.wells[0] = .{ .pos = .{ .x = 600.0, .y = 360.0 }, .core_radius = 24.0, .mass = 2400.0 };
    snap.well_count = 1;

    var hum: FlightHum = .{};
    var ctx: context.AudioCtx(zaudio.NullBackend) = .{
        .engine = &engine,
        .listener = &listener,
        .snapshot = &snap,
    };

    // During windup, flight hum stays silent
    hum.update(&ctx);
    try testing.expect(!hum.isActive(&engine));

    // Once released, hum starts on left side
    snap.projectile.windup_progress = null;
    hum.update(&ctx);
    try testing.expect(hum.isActive(&engine));
    const initial_pitch = nb.last_played_voice_params.?.pitch;
    try testing.expect(nb.last_played_voice_params.?.pan < -0.3);

    // Approaching gravity well on the right raises pitch and pans right
    snap.projectile.pos = .{ .x = 640.0, .y = 360.0 };
    snap.projectile.vel = .{ .x = 780.0, .y = 0.0 };
    hum.update(&ctx);
    try testing.expect(nb.last_updated_voice_params.?.pitch > initial_pitch + 0.25);
    try testing.expect(nb.last_updated_voice_params.?.pan > 0.0);

    // Active wormhole transit silences the flight hum cleanly until release
    snap.projectile.wormhole_transit = .{
        .pair_id = 0,
        .entry_endpoint = .a,
        .exit_endpoint = .b,
        .entry_pos = .{ .x = 400.0, .y = 360.0 },
        .entry_angle = std.math.pi,
        .dir = .{ .x = 1.0, .y = 0.0 },
        .progress = 0.5,
    };
    hum.update(&ctx);
    try testing.expect(!hum.isActive(&engine));

    // Releasing from wormhole transit resumes the flight hum
    snap.projectile.wormhole_transit = null;
    hum.update(&ctx);
    try testing.expect(hum.isActive(&engine));

    // Modal ducking stops the active voice cleanly
    ctx.directive.duck_music = true;
    hum.update(&ctx);
    try testing.expect(!hum.isActive(&engine));
}
