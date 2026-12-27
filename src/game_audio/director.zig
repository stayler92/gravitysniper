//! Gravity Sniper presentation-layer audio director (`GameAudio(Backend)`).
//!
//! Consumes read-only `RenderSnapshot` state idempotently via `last_seen_seq`,
//! drives spatialized procedural Tron SFX, modulates a continuous stereo-panned
//! projectile flight hum, manages scene-stack music crossfades and bus ducking via
//! `AudioSceneDirective`, routes typed `UiEvent` + read-only `UiFeedback` to `.ui`
//! cues, and syncs `AudioConfig` live onto the `zaudio` bus hierarchy.

const std = @import("std");
const gravity_sniper = @import("gravity_sniper");
const zaudio = @import("zaudio");
const ui_audio = @import("../ui/audio.zig");
const ui_contract = @import("../ui/contract.zig");
const schema_mod = @import("schema.zig");
const music_synth = @import("music_synth.zig");
const sound_bank = @import("sound_bank.zig");

const types = gravity_sniper.types;
const RenderSnapshot = gravity_sniper.RenderSnapshot;

pub const GameAudioSchema = schema_mod.GameAudioSchema;
pub const SoundId = GameAudioSchema.SoundId;
pub const StreamId = GameAudioSchema.StreamId;
pub const BusId = GameAudioSchema.BusId;

/// Disk file paths for streamed music tracks (`null` uses the procedural `TronMusicSynth`).
pub const MusicTrackPaths = struct {
    bgm_title: ?[:0]const u8 = null,
    bgm_play: ?[:0]const u8 = null,

    pub const shipped_files: MusicTrackPaths = .{
        .bgm_title = "assets/music/menu_of_the_void.ogg",
        .bgm_play = "assets/music/orbital_mechanics.ogg",
    };
};

/// Active backing source resolved for a music stream slot.
pub const ActiveStreamSource = enum {
    procedural,
    file,
};

/// Cohesive initialization options for `GameAudio`.
pub const InitOptions = struct {
    audio_config: ui_audio.AudioConfig = .{},
    music_paths: MusicTrackPaths = .{},
};

/// High-level background music track mood declared by active scenes.
pub const MusicMood = enum {
    title,
    play,
};

/// Scene-stack presentation directive controlling background music track selection
/// and music-bus ducking independently of headless simulation `RunPhase`.
pub const AudioSceneDirective = struct {
    /// Non-null selects `.bgm_title` or `.bgm_play`; `null` preserves the active track.
    music_mood: ?MusicMood = null,
    /// When `true`, smoothly ducks the `.music` bus and silences active flight hum.
    duck_music: bool = false,
};

/// Cohesive per-frame input context for `GameAudio.update`.
pub const AudioFrameInput = struct {
    snapshot: *const RenderSnapshot,
    directive: AudioSceneDirective = .{},
    audio_config: ui_audio.AudioConfig = .{},
    ui_events: []const ui_contract.UiEvent = &.{},
    ui_feedback: ui_contract.UiFeedback = .{},
    dt: f32 = 0.0,
};

pub fn GameAudio(comptime Backend: type) type {
    return struct {
        const Self = @This();
        pub const Engine = zaudio.AudioEngine(GameAudioSchema, Backend);

        allocator: std.mem.Allocator,
        music_synths: *music_synth.MusicSynthPair,
        engine: Engine,
        listener: zaudio.SpatialListener = zaudio.SpatialListener.forArena(types.WORLD_WIDTH, types.WORLD_HEIGHT),

        last_seen_seq: u64 = 0,
        last_phase: ?types.RunPhase = null,
        active_music: ?StreamId = null,
        music_ducked: bool = false,
        flight_voice: zaudio.VoiceHandle = .invalid,
        last_config: ?ui_audio.AudioConfig = null,
        stream_sources: [GameAudioSchema.stream_count]ActiveStreamSource = @splat(.procedural),

        pub fn init(allocator: std.mem.Allocator, backend: *Backend, opts: InitOptions) !Self {
            const music_synths = try allocator.create(music_synth.MusicSynthPair);
            errdefer allocator.destroy(music_synths);
            music_synths.* = music_synth.MusicSynthPair.init();

            var bank = try sound_bank.ProceduralSoundBank.init(allocator);
            defer bank.deinit(allocator);

            var engine = try Engine.init(backend, .{
                .sounds = bank.soundsInit(),
                .streams = .{},
            });
            errdefer engine.deinit();

            var stream_sources: [GameAudioSchema.stream_count]ActiveStreamSource = @splat(.procedural);
            stream_sources[GameAudioSchema.streamIndex(.bgm_title)] = try loadMusicTrack(
                &engine,
                .bgm_title,
                opts.music_paths.bgm_title,
                .{ .procedural = music_synths.title.streamDesc() },
            );
            stream_sources[GameAudioSchema.streamIndex(.bgm_play)] = try loadMusicTrack(
                &engine,
                .bgm_play,
                opts.music_paths.bgm_play,
                .{ .procedural = music_synths.play.streamDesc() },
            );

            var self: Self = .{
                .allocator = allocator,
                .music_synths = music_synths,
                .engine = engine,
                .stream_sources = stream_sources,
            };
            self.syncAudioConfig(opts.audio_config);
            return self;
        }

        fn loadMusicTrack(
            engine: *Engine,
            id: StreamId,
            opt_path: ?[:0]const u8,
            fallback: zaudio.StreamSource,
        ) !ActiveStreamSource {
            if (opt_path) |path| {
                if (engine.loadStream(id, .{ .file = path })) {
                    return .file;
                } else |_| {}
            }
            try engine.loadStream(id, fallback);
            return .procedural;
        }

        pub fn streamSourceKind(self: *const Self, id: StreamId) ActiveStreamSource {
            return self.stream_sources[GameAudioSchema.streamIndex(id)];
        }

        pub fn deinit(self: *Self) void {
            self.engine.deinit();
            self.allocator.destroy(self.music_synths);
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
            self.processSceneMusicAndStingers(input.directive, input.snapshot.phase);
            self.processSimEvents(input.snapshot);
            self.updateFlightHum(input.directive, input.snapshot);
            self.processUiCues(input.ui_events, input.ui_feedback);
            self.engine.update(input.dt);
        }

        pub fn activeMusicStream(self: *const Self) ?StreamId {
            return self.active_music;
        }

        pub fn isFlightHumActive(self: *const Self) bool {
            return self.engine.isVoiceActive(self.flight_voice);
        }

        // ------------------------------------------------------------------
        // Scene-stack music, crossfades, ducking, and simulation stingers
        // ------------------------------------------------------------------

        fn processSceneMusicAndStingers(
            self: *Self,
            directive: AudioSceneDirective,
            phase: types.RunPhase,
        ) void {
            const desired_stream: StreamId = if (directive.music_mood) |mood| switch (mood) {
                .title => .bgm_title,
                .play => .bgm_play,
            } else self.active_music orelse .bgm_title;

            if (self.active_music == null) {
                self.engine.playStream(desired_stream, .{ .fade_in_sec = 0.5 });
                self.active_music = desired_stream;
            } else if (self.active_music.? != desired_stream) {
                self.engine.crossfadeStreams(self.active_music.?, desired_stream, 0.75);
                self.active_music = desired_stream;
            }

            if (directive.duck_music != self.music_ducked) {
                self.engine.duckBus(.music, if (directive.duck_music) 0.35 else 1.0, 0.25);
                self.music_ducked = directive.duck_music;
            }

            const phase_changed = self.last_phase == null or self.last_phase.? != phase;
            if (phase_changed) {
                switch (phase) {
                    .hole_clear => _ = self.engine.play(.stinger_hole_clear, .{}),
                    .course_complete => _ = self.engine.play(.stinger_course_complete, .{}),
                    else => {},
                }
                self.last_phase = phase;
            }
        }

        // ------------------------------------------------------------------
        // Idempotent RenderSnapshot event consumption
        // ------------------------------------------------------------------

        fn processSimEvents(self: *Self, snapshot: *const RenderSnapshot) void {
            for (snapshot.eventSlice()) |ev| {
                if (ev.seq <= self.last_seen_seq) continue;
                self.last_seen_seq = ev.seq;

                switch (ev.payload) {
                    .shot_fired => |sf| {
                        const sp = self.listener.evaluate(sf.pos.x, sf.pos.y);
                        const p = std.math.clamp(sf.power, 0.0, 1.0);
                        _ = self.engine.play(.shot_fire, .{
                            .gain = sp.gain * (0.72 + 0.28 * p),
                            .pitch = 0.85 + 0.35 * p,
                            .pan = sp.pan,
                        });
                    },
                    .reflected => |rf| {
                        const sp = self.listener.evaluate(rf.pos.x, rf.pos.y);
                        _ = self.engine.play(.reflect_ping, .{
                            .gain = sp.gain,
                            .pan = sp.pan,
                        });
                    },
                    .warped => |wp| {
                        const sp = self.listener.evaluate(wp.to_pos.x, wp.to_pos.y);
                        const pitch_offset: f32 = 1.0 + @as(f32, @floatFromInt(wp.pair_id % 4)) * 0.12;
                        _ = self.engine.play(.wormhole_warp, .{
                            .gain = sp.gain,
                            .pitch = pitch_offset,
                            .pan = sp.pan,
                        });
                    },
                    .impact => |imp| {
                        const sp = self.listener.evaluate(imp.pos.x, imp.pos.y);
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
                            _ = self.engine.play(sound_id, .{
                                .gain = sp.gain,
                                .pan = sp.pan,
                            });
                        }
                    },
                    .stage_loaded => {
                        _ = self.engine.play(.stage_ready, .{});
                    },
                }
            }
        }

        // ------------------------------------------------------------------
        // Continuous looping projectile flight hum
        // ------------------------------------------------------------------

        fn updateFlightHum(self: *Self, directive: AudioSceneDirective, snapshot: *const RenderSnapshot) void {
            const active = !directive.duck_music and snapshot.phase == .playing and snapshot.projectile.inFlight();
            if (!active) {
                if (self.flight_voice.isValid()) {
                    self.engine.stopVoice(self.flight_voice);
                    self.flight_voice = .invalid;
                }
                return;
            }

            const proj = snapshot.projectile;
            const sp = self.listener.evaluate(proj.pos.x, proj.pos.y);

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

            if (!self.engine.isVoiceActive(self.flight_voice)) {
                self.flight_voice = self.engine.play(.flight_hum, .{
                    .gain = gain,
                    .pitch = pitch,
                    .pan = sp.pan,
                    .looping = true,
                });
            } else {
                self.engine.setVoicePitch(self.flight_voice, pitch);
                self.engine.setVoicePan(self.flight_voice, sp.pan);
                self.engine.setVoiceGain(self.flight_voice, gain);
            }
        }

        // ------------------------------------------------------------------
        // Audio-free UI event & feedback cue routing
        // ------------------------------------------------------------------

        fn processUiCues(self: *Self, events: []const ui_contract.UiEvent, fb: ui_contract.UiFeedback) void {
            var played_action = false;
            for (events) |ev| {
                switch (ev) {
                    .close_settings, .revert_display_mode, .return_to_title, .quit_game => {
                        _ = self.engine.play(.ui_back, .{});
                        played_action = true;
                    },
                    .set_gravity_params => {},
                    else => {
                        _ = self.engine.play(.ui_confirm, .{});
                        played_action = true;
                    },
                }
            }
            if (!played_action and (fb.focus_changed or fb.hover_changed)) {
                _ = self.engine.play(.ui_focus, .{});
            }
        }
    };
}

// ====================================================================
// HEADLESS NULLBACKEND TESTS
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
    snap.events[2] = .{ .seq = 3, .payload = .{ .warped = .{ .from_pos = .{ .x = 400, .y = 360 }, .to_pos = .{ .x = 800, .y = 360 }, .pair_id = 2 } } };
    snap.events[3] = .{ .seq = 4, .payload = .{ .impact = .{ .pos = .{ .x = 1100, .y = 360 }, .outcome = .hit_target } } };
    snap.event_count = 4;

    audio.update(.{ .snapshot = &snap, .dt = 0.016 });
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
