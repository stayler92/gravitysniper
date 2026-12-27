//! Shared presentation-layer audio types and per-frame update context (`AudioCtx`).
//!
//! Keeps individual cue modules (`music.zig`, `sim_sfx.zig`, `flight_hum.zig`,
//! `ui_cues.zig`, and future audio controllers) decoupled from `director.zig`
//! while giving every module a uniform, allocation-free interface for playback,
//! 2D spatialization, and read-only access to the frame snapshot and directives.

const gravity_sniper = @import("gravity_sniper");
const zaudio = @import("zaudio");
const ui_audio = @import("../ui/audio.zig");
const ui_contract = @import("../ui/contract.zig");
const schema_mod = @import("schema.zig");
const music_synth = @import("music_synth.zig");

const types = gravity_sniper.types;
const RenderSnapshot = gravity_sniper.RenderSnapshot;
const RenderEvent = gravity_sniper.snapshot.RenderEvent;

pub const GameAudioSchema = schema_mod.GameAudioSchema;
pub const SoundId = GameAudioSchema.SoundId;
pub const StreamId = GameAudioSchema.StreamId;
pub const BusId = GameAudioSchema.BusId;

/// High-level background music track mood declared by active scenes.
pub const MusicMood = music_synth.MusicMood;

/// Scene-stack presentation directive controlling background music track selection
/// and music-bus ducking independently of headless simulation `RunPhase`.
pub const AudioSceneDirective = struct {
    /// Non-null selects `.bgm_title` or `.bgm_play`; `null` preserves the active track.
    music_mood: ?MusicMood = null,
    /// When `true`, smoothly ducks the `.music` bus and silences active gameplay loops.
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

/// Per-frame execution context passed to every `game_audio` module's `update`.
pub fn AudioCtx(comptime Backend: type) type {
    const Engine = zaudio.AudioEngine(GameAudioSchema, Backend);

    return struct {
        const Self = @This();

        engine: *Engine,
        listener: *const zaudio.SpatialListener,
        snapshot: *const RenderSnapshot,
        /// Sequence-deduplicated simulation events newly emitted since the prior frame.
        new_events: []const RenderEvent = &.{},
        directive: AudioSceneDirective = .{},
        ui_events: []const ui_contract.UiEvent = &.{},
        ui_feedback: ui_contract.UiFeedback = .{},
        dt: f32 = 0.0,

        pub fn play(self: *Self, id: SoundId, opts: zaudio.PlayOpts) zaudio.VoiceHandle {
            return self.engine.play(id, opts);
        }

        pub fn spatial(self: *const Self, pos: types.Vec2) zaudio.SpatialResult {
            return self.listener.evaluate(pos.x, pos.y);
        }

        /// Plays a sound spatialized at world `pos`, scaling `opts.gain` by
        /// listener attenuation and overriding `pan` from the active listener.
        pub fn playSpatial(
            self: *Self,
            id: SoundId,
            pos: types.Vec2,
            opts: zaudio.PlayOpts,
        ) zaudio.VoiceHandle {
            const sp = self.spatial(pos);
            var resolved = opts;
            resolved.gain *= sp.gain;
            resolved.pan = sp.pan;
            return self.engine.play(id, resolved);
        }
    };
}
