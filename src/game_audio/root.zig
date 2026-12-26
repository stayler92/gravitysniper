//! Gravity Sniper game-specific audio director module (`src/game_audio/`).

const std = @import("std");

pub const schema = @import("schema.zig");
pub const music_synth = @import("music_synth.zig");
pub const sound_bank = @import("sound_bank.zig");
pub const director = @import("director.zig");

pub const GameAudioSchema = schema.GameAudioSchema;
pub const SoundId = GameAudioSchema.SoundId;
pub const StreamId = GameAudioSchema.StreamId;
pub const BusId = GameAudioSchema.BusId;

pub const TronMusicSynth = music_synth.TronMusicSynth;
pub const MusicSynthPair = music_synth.MusicSynthPair;
pub const ProceduralSoundBank = sound_bank.ProceduralSoundBank;

pub const MusicTrackPaths = director.MusicTrackPaths;
pub const ActiveStreamSource = director.ActiveStreamSource;
pub const InitOptions = director.InitOptions;
pub const MusicMood = director.MusicMood;
pub const AudioSceneDirective = director.AudioSceneDirective;
pub const AudioFrameInput = director.AudioFrameInput;
pub const GameAudio = director.GameAudio;

test {
    std.testing.refAllDecls(@This());
}
