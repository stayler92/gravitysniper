//! Gravity Sniper game-specific audio director module (`src/game_audio/`).

const std = @import("std");

pub const schema = @import("schema.zig");
pub const music_synth = @import("music_synth.zig");
pub const sound_bank = @import("sound_bank.zig");
pub const context = @import("context.zig");
pub const music = @import("music.zig");
pub const sim_sfx = @import("sim_sfx.zig");
pub const flight_hum = @import("flight_hum.zig");
pub const ui_cues = @import("ui_cues.zig");
pub const director = @import("director.zig");

pub const GameAudioSchema = schema.GameAudioSchema;
pub const SoundId = GameAudioSchema.SoundId;
pub const StreamId = GameAudioSchema.StreamId;
pub const BusId = GameAudioSchema.BusId;

pub const TronMusicSynth = music_synth.TronMusicSynth;
pub const MusicSynthPair = music_synth.MusicSynthPair;
pub const ProceduralSoundBank = sound_bank.ProceduralSoundBank;

pub const MusicMood = context.MusicMood;
pub const AudioSceneDirective = context.AudioSceneDirective;
pub const AudioFrameInput = context.AudioFrameInput;
pub const AudioCtx = context.AudioCtx;

pub const MusicTrackPaths = music.MusicTrackPaths;
pub const ActiveStreamSource = music.ActiveStreamSource;
pub const MusicController = music.MusicController;

pub const SimSfx = sim_sfx.SimSfx;
pub const FlightHum = flight_hum.FlightHum;
pub const UiCues = ui_cues.UiCues;

pub const InitOptions = director.InitOptions;
pub const CueModules = director.CueModules;
pub const GameAudio = director.GameAudio;

test {
    std.testing.refAllDecls(@This());
}
