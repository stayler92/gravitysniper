//! Pure-Zig (`std`-only) game-agnostic audio engine core (`zaudio`).
//!
//! Designed with a `comptime`-verified declarative `Schema` (hierarchical buses,
//! buffered sounds, and streams), unified multi-source descriptors (`.file`,
//! `.encoded_bytes`, `.pcm`, `.procedural`, `.unloaded`), pure-Zig bus mixing
//! with fades and ducking, fixed-capacity generational voice scheduling, 2D
//! spatialization, procedural PCM synthesis utilities, and a minimal backend
//! contract with a built-in headless `NullBackend`.

const std = @import("std");

pub const types = @import("types.zig");
pub const sources = @import("sources.zig");
pub const backend = @import("backend.zig");
pub const null_backend = @import("null_backend.zig");
pub const schema = @import("schema.zig");
pub const mixer = @import("mixer.zig");
pub const voices = @import("voices.zig");
pub const engine = @import("engine.zig");
pub const spatial = @import("spatial.zig");
pub const synth = @import("synth.zig");

pub const VoiceHandle = types.VoiceHandle;
pub const BackendSoundHandle = types.BackendSoundHandle;
pub const BackendVoiceHandle = types.BackendVoiceHandle;
pub const BackendStreamHandle = types.BackendStreamHandle;
pub const PlayOpts = types.PlayOpts;
pub const StreamPlayOpts = types.StreamPlayOpts;

pub const AudioFormat = sources.AudioFormat;
pub const SampleFormat = sources.SampleFormat;
pub const PcmData = sources.PcmData;
pub const EncodedBytes = sources.EncodedBytes;
pub const ProceduralCallback = sources.ProceduralCallback;
pub const ProceduralStreamDesc = sources.ProceduralStreamDesc;
pub const SoundSource = sources.SoundSource;
pub const StreamSource = sources.StreamSource;

pub const SupportedFormats = backend.SupportedFormats;
pub const BackendCapabilities = backend.BackendCapabilities;
pub const BackendVoiceParams = backend.BackendVoiceParams;
pub const verifyBackend = backend.verifyBackend;

pub const NullBackend = null_backend.NullBackend;
pub const PlayedVoiceRecord = null_backend.PlayedVoiceRecord;

pub const ResolvedBusDesc = schema.ResolvedBusDesc;
pub const ResolvedSoundDesc = schema.ResolvedSoundDesc;
pub const ResolvedStreamDesc = schema.ResolvedStreamDesc;
pub const Schema = schema.Schema;

pub const BusState = mixer.BusState;
pub const StreamState = mixer.StreamState;
pub const BusMixer = mixer.BusMixer;
pub const VoiceSlot = voices.VoiceSlot;
pub const VoicePool = voices.VoicePool;
pub const AudioEngine = engine.AudioEngine;
pub const AudioEngineEx = engine.AudioEngineEx;

pub const SpatialListener = spatial.SpatialListener;
pub const SpatialResult = spatial.SpatialResult;

pub const Waveform = synth.Waveform;
pub const Adsr = synth.Adsr;
pub const FreqSweep = synth.FreqSweep;
pub const ToneDesc = synth.ToneDesc;
pub const PcmBuffer = synth.PcmBuffer;

test {
    std.testing.refAllDecls(@This());
}
