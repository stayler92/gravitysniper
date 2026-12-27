//! Gravity Sniper presentation-layer audio coordinator (`GameAudio(Backend)`).
//!
//! Owns the `zaudio` engine, 2D spatial listener, live `AudioConfig` bus sync,
//! and single-source-of-truth `last_seen_seq` snapshot event deduplication, then
//! delegates per-frame playback logic to focused audio cue modules (`music.zig`,
//! `sim_sfx.zig`, `flight_hum.zig`, `ui_cues.zig`).

const std = @import("std");
const gravity_sniper = @import("gravity_sniper");
const zaudio = @import("zaudio");
const ui_audio = @import("../ui/audio.zig");
const schema_mod = @import("schema.zig");
const sound_bank = @import("sound_bank.zig");
const context = @import("context.zig");
const music_mod = @import("music.zig");
const sim_sfx_mod = @import("sim_sfx.zig");
const flight_hum_mod = @import("flight_hum.zig");
const ui_cues_mod = @import("ui_cues.zig");

const types = gravity_sniper.types;
const RenderSnapshot = gravity_sniper.RenderSnapshot;
const RenderEvent = gravity_sniper.snapshot.RenderEvent;
const MAX_RENDER_EVENTS = gravity_sniper.components.MAX_RENDER_EVENTS;

pub const GameAudioSchema = schema_mod.GameAudioSchema;
pub const SoundId = GameAudioSchema.SoundId;
pub const StreamId = GameAudioSchema.StreamId;
pub const BusId = GameAudioSchema.BusId;

pub const MusicTrackPaths = music_mod.MusicTrackPaths;
pub const ActiveStreamSource = music_mod.ActiveStreamSource;
pub const MusicMood = context.MusicMood;
pub const AudioSceneDirective = context.AudioSceneDirective;
pub const AudioFrameInput = context.AudioFrameInput;
pub const AudioCtx = context.AudioCtx;

/// Cohesive initialization options for `GameAudio`.
pub const InitOptions = struct {
    audio_config: ui_audio.AudioConfig = .{},
    music_paths: MusicTrackPaths = .{},
};

/// Statically composed audio cue modules executed in declaration order each frame.
/// Add new stateless or stateful SFX controllers here with `pub fn update(self, ctx) void`.
pub const CueModules = struct {
    sim_sfx: sim_sfx_mod.SimSfx = .{},
    flight_hum: flight_hum_mod.FlightHum = .{},
    ui_cues: ui_cues_mod.UiCues = .{},
};

comptime {
    for (@typeInfo(CueModules).@"struct".field_names) |field_name| {
        if (!@hasDecl(@FieldType(CueModules, field_name), "update")) {
            @compileError("game_audio CueModules field '" ++ field_name ++ "' must declare pub fn update(self, ctx) void");
        }
    }
}

pub fn GameAudio(comptime Backend: type) type {
    return struct {
        const Self = @This();
        pub const Engine = zaudio.AudioEngine(GameAudioSchema, Backend);

        allocator: std.mem.Allocator,
        engine: Engine,
        listener: zaudio.SpatialListener = zaudio.SpatialListener.forArena(types.WORLD_WIDTH, types.WORLD_HEIGHT),
        music: music_mod.MusicController,
        cues: CueModules = .{},

        last_seen_seq: u64 = 0,
        last_config: ?ui_audio.AudioConfig = null,

        pub fn init(allocator: std.mem.Allocator, backend: *Backend, opts: InitOptions) !Self {
            var bank = try sound_bank.ProceduralSoundBank.init(allocator);
            defer bank.deinit(allocator);

            var engine = try Engine.init(backend, .{
                .sounds = bank.soundsInit(),
                .streams = .{},
            });
            errdefer engine.deinit();

            const music = try music_mod.MusicController.init(allocator, &engine, opts.music_paths);

            var self: Self = .{
                .allocator = allocator,
                .engine = engine,
                .music = music,
            };
            self.syncAudioConfig(opts.audio_config);
            return self;
        }

        pub fn deinit(self: *Self) void {
            // Stop active voices/streams before destroying `music.music_synths`.
            self.engine.deinit();
            self.music.deinit(self.allocator);
        }

        pub fn streamSourceKind(self: *const Self, id: StreamId) ActiveStreamSource {
            return self.music.streamSourceKind(id);
        }

        pub fn activeMusicStream(self: *const Self) ?StreamId {
            return self.music.activeStream();
        }

        pub fn isFlightHumActive(self: *const Self) bool {
            return self.cues.flight_hum.isActive(&self.engine);
        }

        pub fn syncAudioConfig(self: *Self, cfg: ui_audio.AudioConfig) void {
            if (self.last_config) |prev| {
                if (prev.eql(cfg)) return;
            }
            self.engine.setBusGain(.master, cfg.gain(.master));
            self.engine.setBusGain(.music, cfg.gain(.music));
            self.engine.setBusGain(.sfx, cfg.gain(.sfx));
            self.engine.setBusMuted(.master, cfg.master_muted);
            self.engine.setBusMuted(.music, cfg.music_muted);
            self.engine.setBusMuted(.sfx, cfg.sfx_muted);
            self.last_config = cfg;
        }

        /// Advances the audio director for one presentation frame (strictly read-only on `RenderSnapshot`).
        pub fn update(self: *Self, input: AudioFrameInput) void {
            self.syncAudioConfig(input.audio_config);

            var event_buf: [MAX_RENDER_EVENTS]RenderEvent = undefined;
            const new_events = self.collectNewEvents(input.snapshot, &event_buf);

            var ctx: AudioCtx(Backend) = .{
                .engine = &self.engine,
                .listener = &self.listener,
                .snapshot = input.snapshot,
                .new_events = new_events,
                .directive = input.directive,
                .ui_events = input.ui_events,
                .ui_feedback = input.ui_feedback,
                .dt = input.dt,
            };

            self.music.update(&ctx);
            inline for (@typeInfo(CueModules).@"struct".field_names) |field_name| {
                @field(self.cues, field_name).update(&ctx);
            }

            self.engine.update(input.dt);
        }

        fn collectNewEvents(
            self: *Self,
            snapshot: *const RenderSnapshot,
            buf: *[MAX_RENDER_EVENTS]RenderEvent,
        ) []const RenderEvent {
            var count: usize = 0;
            for (snapshot.eventSlice()) |ev| {
                if (ev.seq <= self.last_seen_seq) continue;
                self.last_seen_seq = ev.seq;
                buf[count] = ev;
                count += 1;
            }
            return buf[0..count];
        }
    };
}

// ====================================================================
// HEADLESS NULLBACKEND INTEGRATION TESTS
// ====================================================================

const testing = std.testing;

test "GameAudio consumes RenderSnapshot events idempotently with spatial pan and pitch scaling" {
    var nb = zaudio.NullBackend.init(testing.allocator);
    defer nb.deinit();

    var audio = try GameAudio(zaudio.NullBackend).init(testing.allocator, &nb, .{});
    defer audio.deinit();

    var snap: RenderSnapshot = .{ .phase = .playing };
    snap.events[0] = .{ .seq = 1, .payload = .{ .shot_fired = .{ .pos = .{ .x = 72, .y = 360 }, .aim_angle = 0.0, .power = 0.9 } } };
    snap.events[1] = .{ .seq = 2, .payload = .{ .reflected = .{ .pos = .{ .x = 120, .y = 360 }, .normal = .{ .x = 0, .y = 1 } } } };
    snap.events[2] = .{ .seq = 3, .payload = .{ .warp_entered = .{ .pos = .{ .x = 400, .y = 360 }, .dir = .{ .x = 1, .y = 0 }, .pair_id = 2, .endpoint = .a } } };
    snap.events[3] = .{ .seq = 4, .payload = .{ .warp_exited = .{ .from_pos = .{ .x = 400, .y = 360 }, .to_pos = .{ .x = 800, .y = 360 }, .dir = .{ .x = 1, .y = 0 }, .pair_id = 2, .endpoint = .b } } };
    snap.events[4] = .{ .seq = 5, .payload = .{ .impact = .{ .pos = .{ .x = 1100, .y = 360 }, .outcome = .hit_target } } };
    snap.event_count = 5;

    audio.update(.{ .snapshot = &snap, .dt = 0.016 });
    // warp_exited must not double-trigger wormhole_warp (4 cues total).
    try testing.expectEqual(@as(usize, 4), nb.played_history.items.len);

    // Reflection near left side has negative pan; target impact near right side has positive pan.
    try testing.expectEqual(audio.engine.resources.soundHandle(.shot_fire), nb.played_history.items[0].sound);
    try testing.expectEqual(audio.engine.resources.soundHandle(.reflect_ping), nb.played_history.items[1].sound);
    try testing.expect(nb.played_history.items[1].params.pan < -0.5);
    try testing.expectEqual(audio.engine.resources.soundHandle(.wormhole_warp), nb.played_history.items[2].sound);
    try testing.expect(nb.played_history.items[2].params.pitch > 1.15);
    try testing.expectEqual(audio.engine.resources.soundHandle(.impact_target), nb.played_history.items[3].sound);
    try testing.expect(nb.played_history.items[3].params.pan > 0.5);

    // Repeating update with the exact same snapshot does NOT re-trigger any event!
    audio.update(.{ .snapshot = &snap, .dt = 0.016 });
    try testing.expectEqual(@as(usize, 4), nb.played_history.items.len);
}

test "GameAudio drives flight hum modulation, directive ducking, music crossfade, stingers, UI cues, and AudioConfig" {
    var nb = zaudio.NullBackend.init(testing.allocator);
    defer nb.deinit();

    var audio = try GameAudio(zaudio.NullBackend).init(testing.allocator, &nb, .{});
    defer audio.deinit();

    // 1. Title directive starts bgm_title
    var snap: RenderSnapshot = .{ .phase = .idle };
    audio.update(.{
        .snapshot = &snap,
        .directive = .{ .music_mood = .title, .duck_music = false },
        .dt = 0.05,
    });
    try testing.expectEqual(@as(?StreamId, .bgm_title), audio.activeMusicStream());
    try testing.expect(audio.engine.isStreamPlaying(.bgm_title));
    try testing.expect(nb.total_procedural_pumps >= 1);

    // 2. Playing with active projectile starts flight hum and crossfades to bgm_play
    snap.phase = .playing;
    snap.projectile = .{
        .active = true,
        .pos = .{ .x = 200.0, .y = 360.0 },
        .vel = .{ .x = 500.0, .y = 0.0 },
    };
    snap.wells[0] = .{ .pos = .{ .x = 600.0, .y = 360.0 }, .core_radius = 24.0, .mass = 2400.0 };
    snap.well_count = 1;

    snap.projectile.windup_progress = 0.9;
    audio.update(.{
        .snapshot = &snap,
        .directive = .{ .music_mood = .play, .duck_music = false },
        .dt = 0.05,
    });
    try testing.expect(!audio.isFlightHumActive());
    snap.projectile.windup_progress = null;
    audio.update(.{
        .snapshot = &snap,
        .directive = .{ .music_mood = .play, .duck_music = false },
        .dt = 0.05,
    });
    try testing.expectEqual(@as(?StreamId, .bgm_play), audio.activeMusicStream());
    try testing.expect(audio.isFlightHumActive());
    const hum_far_pitch = nb.last_played_voice_params.?.pitch;
    const hum_left_pan = nb.last_played_voice_params.?.pan;
    try testing.expect(hum_left_pan < -0.3);

    // Move projectile right next to the gravity well on the right -> pitch rises, pan shifts right
    snap.projectile.pos = .{ .x = 640.0, .y = 360.0 };
    snap.projectile.vel = .{ .x = 780.0, .y = 0.0 };
    audio.update(.{
        .snapshot = &snap,
        .directive = .{ .music_mood = .play, .duck_music = false },
        .dt = 0.05,
    });
    try testing.expect(nb.last_updated_voice_params.?.pitch > hum_far_pitch + 0.25);
    try testing.expect(nb.last_updated_voice_params.?.pan > 0.0);

    // 3. Pause overlay directive keeps bgm_play, stops flight hum, and ducks .music smoothly toward 0.35
    audio.update(.{
        .snapshot = &snap,
        .directive = .{ .music_mood = .play, .duck_music = true },
        .dt = 0.25,
    });
    try testing.expectEqual(@as(?StreamId, .bgm_play), audio.activeMusicStream());
    try testing.expect(!audio.isFlightHumActive());
    try testing.expectApproxEqAbs(@as(f32, 0.35), audio.engine.busDuckGain(.music), 1e-4);

    // Resume restores .music duck gain smoothly to 1.0 without altering user music volume
    snap.projectile.active = false;
    audio.update(.{
        .snapshot = &snap,
        .directive = .{ .music_mood = .play, .duck_music = false },
        .dt = 0.25,
    });
    try testing.expectApproxEqAbs(@as(f32, 1.0), audio.engine.busDuckGain(.music), 1e-4);

    // 4. Settings-over-Editor directive (title mood inherited + duck_music = true) crossfades & ducks
    snap.phase = .idle;
    audio.update(.{
        .snapshot = &snap,
        .directive = .{ .music_mood = .title, .duck_music = false },
        .dt = 0.25,
    });
    try testing.expectEqual(@as(?StreamId, .bgm_title), audio.activeMusicStream());
    audio.update(.{
        .snapshot = &snap,
        .directive = .{ .music_mood = null, .duck_music = true },
        .dt = 0.25,
    });
    try testing.expectEqual(@as(?StreamId, .bgm_title), audio.activeMusicStream());
    try testing.expectApproxEqAbs(@as(f32, 0.35), audio.engine.busDuckGain(.music), 1e-4);
    audio.update(.{
        .snapshot = &snap,
        .directive = .{ .music_mood = .title, .duck_music = false },
        .dt = 0.25,
    });
    try testing.expectApproxEqAbs(@as(f32, 1.0), audio.engine.busDuckGain(.music), 1e-4);

    // 5. Stingers fire once on .hole_clear and .course_complete transitions
    nb.clearHistory();
    snap.phase = .hole_clear;
    audio.update(.{ .snapshot = &snap, .directive = .{ .music_mood = .play }, .dt = 0.016 });
    audio.update(.{ .snapshot = &snap, .directive = .{ .music_mood = .play }, .dt = 0.016 });
    try testing.expectEqual(@as(usize, 1), nb.played_history.items.len);
    try testing.expectEqual(audio.engine.resources.soundHandle(.stinger_hole_clear), nb.played_history.items[0].sound);

    snap.phase = .course_complete;
    audio.update(.{ .snapshot = &snap, .directive = .{ .music_mood = .play }, .dt = 0.016 });
    try testing.expectEqual(@as(usize, 2), nb.played_history.items.len);
    try testing.expectEqual(audio.engine.resources.soundHandle(.stinger_course_complete), nb.played_history.items[1].sound);

    // 6. UI feedback and UI events route to .ui cues, and AudioConfig updates bus gains/mutes
    nb.clearHistory();
    audio.update(.{
        .snapshot = &snap,
        .directive = .{ .music_mood = .play },
        .audio_config = .{ .master_volume = 50, .music_volume = 40, .sfx_volume = 80, .sfx_muted = true },
        .ui_feedback = .{ .focus_changed = true },
        .dt = 0.05,
    });
    try testing.expectEqual(@as(usize, 1), nb.played_history.items.len);
    try testing.expectEqual(audio.engine.resources.soundHandle(.ui_focus), nb.played_history.items[0].sound);
    try testing.expectApproxEqAbs(@as(f32, 0.0), audio.engine.effectiveBusGain(.ui), 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0.20), audio.engine.effectiveBusGain(.music), 1e-4);

    audio.update(.{
        .snapshot = &snap,
        .directive = .{ .music_mood = .play },
        .audio_config = .{ .master_volume = 50, .music_volume = 40, .sfx_volume = 80, .sfx_muted = false },
        .ui_events = &.{.open_settings},
        .dt = 0.05,
    });
    try testing.expectEqual(audio.engine.resources.soundHandle(.ui_confirm), nb.played_history.items[1].sound);

    audio.update(.{
        .snapshot = &snap,
        .directive = .{ .music_mood = .play },
        .audio_config = .{ .master_volume = 50, .music_volume = 40, .sfx_volume = 80, .sfx_muted = false },
        .ui_events = &.{.close_settings},
        .dt = 0.05,
    });
    try testing.expectEqual(audio.engine.resources.soundHandle(.ui_back), nb.played_history.items[2].sound);
    try testing.expectEqual(@as(u32, 0), nb.non_finite_procedural_samples);
    try testing.expectEqual(@as(u32, 0), nb.invalid_handle_uses);
}

test "GameAudio loads file music tracks when configured and falls back to procedural synth on load failure" {
    // 1. Valid file paths resolve to `.file` streams without touching procedural synths.
    {
        var nb = zaudio.NullBackend.init(testing.allocator);
        defer nb.deinit();

        var audio = try GameAudio(zaudio.NullBackend).init(testing.allocator, &nb, .{
            .music_paths = MusicTrackPaths.shipped_files,
        });
        defer audio.deinit();

        try testing.expectEqual(ActiveStreamSource.file, audio.streamSourceKind(.bgm_title));
        try testing.expectEqual(ActiveStreamSource.file, audio.streamSourceKind(.bgm_play));

        const snap: RenderSnapshot = .{ .phase = .idle };
        audio.update(.{ .snapshot = &snap, .directive = .{ .music_mood = .title }, .dt = 0.05 });
        try testing.expect(audio.engine.isStreamPlaying(.bgm_title));
        try testing.expectEqual(@as(u32, 0), nb.total_procedural_pumps);
    }

    // 2. When a backend fails to open a file path, `GameAudio` transparently falls back to `.procedural`.
    {
        var nb = zaudio.NullBackend.init(testing.allocator);
        defer nb.deinit();

        // Empty path triggers `error.InvalidAudioPath` in NullBackend.createStream -> fallback to synth.
        var audio = try GameAudio(zaudio.NullBackend).init(testing.allocator, &nb, .{
            .music_paths = .{
                .bgm_title = "",
                .bgm_play = MusicTrackPaths.shipped_files.bgm_play,
            },
        });
        defer audio.deinit();

        try testing.expectEqual(ActiveStreamSource.procedural, audio.streamSourceKind(.bgm_title));
        try testing.expectEqual(ActiveStreamSource.file, audio.streamSourceKind(.bgm_play));

        const snap: RenderSnapshot = .{ .phase = .idle };
        audio.update(.{ .snapshot = &snap, .directive = .{ .music_mood = .title }, .dt = 0.05 });
        try testing.expect(audio.engine.isStreamPlaying(.bgm_title));
        try testing.expect(nb.total_procedural_pumps >= 1);
    }
}
