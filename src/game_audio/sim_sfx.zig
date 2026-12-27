//! Simulation one-shot SFX and `RunPhase` stinger cue module (`SimSfx`).
//!
//! Consumes sequence-deduplicated `ctx.new_events` for spatialized gameplay
//! impacts/shots/reflections/warps and tracks `RunPhase` transitions to fire
//! hole-clear and course-complete stingers once per transition.

const std = @import("std");
const gravity_sniper = @import("gravity_sniper");
const zaudio = @import("zaudio");
const schema_mod = @import("schema.zig");
const context = @import("context.zig");

const types = gravity_sniper.types;
const RenderEvent = gravity_sniper.snapshot.RenderEvent;
const SoundId = schema_mod.GameAudioSchema.SoundId;

pub const SimSfx = struct {
    last_phase: ?types.RunPhase = null,

    pub fn update(self: *SimSfx, ctx: anytype) void {
        self.processPhaseStingers(ctx);
        for (ctx.new_events) |ev| {
            handleEvent(ev, ctx);
        }
    }

    fn processPhaseStingers(self: *SimSfx, ctx: anytype) void {
        const phase = ctx.snapshot.phase;
        if (self.last_phase != null and self.last_phase.? == phase) return;

        switch (phase) {
            .hole_clear => _ = ctx.play(.stinger_hole_clear, .{}),
            .course_complete => _ = ctx.play(.stinger_course_complete, .{}),
            else => {},
        }
        self.last_phase = phase;
    }

    fn handleEvent(ev: RenderEvent, ctx: anytype) void {
        switch (ev.payload) {
            .shot_fired => |sf| {
                const p = std.math.clamp(sf.power, 0.0, 1.0);
                _ = ctx.playSpatial(.shot_fire, sf.pos, .{
                    .gain = 0.72 + 0.28 * p,
                    .pitch = 0.85 + 0.35 * p,
                });
            },
            .reflected => |rf| {
                _ = ctx.playSpatial(.reflect_ping, rf.pos, .{});
            },
            .warp_entered => |we| {
                const pitch_offset: f32 = 1.0 + @as(f32, @floatFromInt(we.pair_id % 4)) * 0.12;
                _ = ctx.playSpatial(.wormhole_warp, we.pos, .{
                    .pitch = pitch_offset,
                });
            },
            .warp_exited => {},
            .impact => |imp| {
                const cue: ?SoundId = switch (imp.outcome) {
                    .hit_target => .impact_target,
                    .block_destroyed => .impact_block_break,
                    .hit_block, .hit_solid => .impact_block_hit,
                    .hit_well => .impact_well,
                    .out_of_bounds, .expired => .impact_fizzle,
                    .aborted => .shot_abort,
                    .in_flight => null,
                };
                if (cue) |sound_id| {
                    _ = ctx.playSpatial(sound_id, imp.pos, .{});
                }
            },
            .stage_loaded => {
                _ = ctx.play(.stage_ready, .{});
            },
        }
    }
};

// ====================================================================
// UNIT TESTS
// ====================================================================

const testing = std.testing;

test "SimSfx plays spatialized simulation events and phase transition stingers" {
    var nb = zaudio.NullBackend.init(testing.allocator);
    defer nb.deinit();

    const Engine = zaudio.AudioEngine(schema_mod.GameAudioSchema, zaudio.NullBackend);
    var engine = try Engine.init(&nb, .{
        .sounds = .{
            .shot_fire = .{ .file = "shot.wav" },
            .reflect_ping = .{ .file = "reflect.wav" },
            .wormhole_warp = .{ .file = "warp.wav" },
            .impact_target = .{ .file = "target.wav" },
            .shot_abort = .{ .file = "abort.wav" },
            .stage_ready = .{ .file = "ready.wav" },
            .stinger_hole_clear = .{ .file = "clear.wav" },
            .stinger_course_complete = .{ .file = "complete.wav" },
        },
    });
    defer engine.deinit();

    const listener = zaudio.SpatialListener.forArena(types.WORLD_WIDTH, types.WORLD_HEIGHT);
    var snap: gravity_sniper.RenderSnapshot = .{ .phase = .playing };
    var sim_sfx: SimSfx = .{};

    const events = [_]RenderEvent{
        .{ .seq = 1, .payload = .{ .shot_fired = .{ .pos = .{ .x = 72, .y = 360 }, .aim_angle = 0.0, .power = 0.9 } } },
        .{ .seq = 2, .payload = .{ .reflected = .{ .pos = .{ .x = 120, .y = 360 }, .normal = .{ .x = 0, .y = 1 } } } },
        .{ .seq = 3, .payload = .{ .warp_entered = .{ .pos = .{ .x = 400, .y = 360 }, .dir = .{ .x = 1, .y = 0 }, .pair_id = 2, .endpoint = .a } } },
        .{ .seq = 4, .payload = .{ .warp_exited = .{ .from_pos = .{ .x = 400, .y = 360 }, .to_pos = .{ .x = 800, .y = 360 }, .dir = .{ .x = 1, .y = 0 }, .pair_id = 2, .endpoint = .b } } },
        .{ .seq = 5, .payload = .{ .impact = .{ .pos = .{ .x = 1100, .y = 360 }, .outcome = .hit_target } } },
        .{ .seq = 6, .payload = .{ .impact = .{ .pos = .{ .x = 640, .y = 360 }, .outcome = .aborted } } },
        .{ .seq = 7, .payload = .{ .stage_loaded = .{ .stage_index = 1 } } },
    };

    var ctx: context.AudioCtx(zaudio.NullBackend) = .{
        .engine = &engine,
        .listener = &listener,
        .snapshot = &snap,
        .new_events = &events,
    };
    sim_sfx.update(&ctx);

    try testing.expectEqual(@as(usize, 6), nb.played_history.items.len);
    try testing.expectEqual(engine.resources.soundHandle(.shot_fire), nb.played_history.items[0].sound);
    try testing.expect(nb.played_history.items[1].params.pan < -0.5);
    try testing.expectEqual(engine.resources.soundHandle(.wormhole_warp), nb.played_history.items[2].sound);
    try testing.expect(nb.played_history.items[2].params.pitch > 1.15);
    try testing.expect(nb.played_history.items[3].params.pan > 0.5);
    try testing.expectEqual(engine.resources.soundHandle(.shot_abort), nb.played_history.items[4].sound);
    try testing.expectEqual(engine.resources.soundHandle(.stage_ready), nb.played_history.items[5].sound);

    // Phase stingers fire once on transition
    nb.clearHistory();
    snap.phase = .hole_clear;
    ctx.new_events = &.{};
    sim_sfx.update(&ctx);
    sim_sfx.update(&ctx);
    try testing.expectEqual(@as(usize, 1), nb.played_history.items.len);
    try testing.expectEqual(engine.resources.soundHandle(.stinger_hole_clear), nb.played_history.items[0].sound);

    snap.phase = .course_complete;
    sim_sfx.update(&ctx);
    try testing.expectEqual(@as(usize, 2), nb.played_history.items.len);
    try testing.expectEqual(engine.resources.soundHandle(.stinger_course_complete), nb.played_history.items[1].sound);
}
