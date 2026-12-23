//! Minimal comptime-verified audio backend execution contract for `zaudio`.
//!
//! Backends execute decoded sound playback, polyphony pools, and stream pumping
//! while `zaudio` owns schema validation, hierarchical bus mixing, voice
//! scheduling, cooldowns, stealing, jitter, and 2D spatialization in pure Zig.

const std = @import("std");
const types = @import("types.zig");
const sources = @import("sources.zig");

pub const BackendSoundHandle = types.BackendSoundHandle;
pub const BackendVoiceHandle = types.BackendVoiceHandle;
pub const BackendStreamHandle = types.BackendStreamHandle;
pub const AudioFormat = sources.AudioFormat;
pub const SoundSource = sources.SoundSource;
pub const StreamSource = sources.StreamSource;

/// Decoded container/codec formats supported by a backend.
pub const SupportedFormats = struct {
    wav: bool = false,
    ogg: bool = false,
    mp3: bool = false,
    flac: bool = false,

    pub fn supports(self: SupportedFormats, fmt: AudioFormat) bool {
        return switch (fmt) {
            .wav => self.wav,
            .ogg => self.ogg,
            .mp3 => self.mp3,
            .flac => self.flac,
        };
    }
};

/// Capabilities advertised by a `zaudio` backend at compile time.
pub const BackendCapabilities = struct {
    formats: SupportedFormats = .{},
    streaming: bool = false,
    procedural_streams: bool = false,
    stereo_pan: bool = false,
    pitch_control: bool = false,
    /// Reserved for future software-mixed backends supporting per-bus real-time DSP.
    bus_dsp: bool = false,
};

/// Resolved per-voice or per-stream parameters submitted to the backend after
/// bus mixing, spatialization, and jitter have been evaluated by `zaudio`.
pub const BackendVoiceParams = struct {
    /// Final effective linear volume (`0.0` = silent, `1.0` = unity).
    volume: f32 = 1.0,
    /// Effective pitch / playback rate multiplier (`1.0` = original pitch).
    pitch: f32 = 1.0,
    /// Effective stereo pan in `[-1.0, 1.0]` (`-1.0` = left, `0.0` = center, `+1.0` = right).
    pan: f32 = 0.0,
    /// Whether the voice loops until explicitly stopped.
    looping: bool = false,
};

fn requireMethod(comptime Backend: type, comptime name: []const u8, comptime expected_params: usize) void {
    if (!@hasDecl(Backend, name)) {
        @compileError("zaudio.verifyBackend(" ++ @typeName(Backend) ++ "): missing required declaration '" ++ name ++ "'");
    }
    const decl = @field(Backend, name);
    const info = @typeInfo(@TypeOf(decl));
    if (info != .@"fn") {
        @compileError("zaudio.verifyBackend(" ++ @typeName(Backend) ++ "): '" ++ name ++ "' must be a function");
    }
    if (info.@"fn".param_types.len != expected_params) {
        @compileError("zaudio.verifyBackend(" ++ @typeName(Backend) ++ "): '" ++ name ++ "' has wrong parameter count");
    }
}

/// Validates at compile time that `Backend` satisfies the `zaudio` audio execution contract.
pub fn verifyBackend(comptime Backend: type) void {
    if (!@hasDecl(Backend, "capabilities")) {
        @compileError("zaudio.verifyBackend(" ++ @typeName(Backend) ++ "): missing `pub const capabilities: zaudio.BackendCapabilities`");
    }
    if (@TypeOf(Backend.capabilities) != BackendCapabilities) {
        @compileError("zaudio.verifyBackend(" ++ @typeName(Backend) ++ "): `capabilities` must have type `zaudio.BackendCapabilities`");
    }

    requireMethod(Backend, "isDeviceReady", 1);
    requireMethod(Backend, "createSound", 3);
    requireMethod(Backend, "destroySound", 2);
    requireMethod(Backend, "playSound", 3);
    requireMethod(Backend, "updateVoice", 3);
    requireMethod(Backend, "stopVoice", 2);
    requireMethod(Backend, "isVoicePlaying", 2);
    requireMethod(Backend, "createStream", 3);
    requireMethod(Backend, "destroyStream", 2);
    requireMethod(Backend, "playStream", 3);
    requireMethod(Backend, "updateStream", 3);
    requireMethod(Backend, "stopStream", 2);
    requireMethod(Backend, "isStreamPlaying", 2);
    requireMethod(Backend, "update", 2);
}

test "SupportedFormats lookup matches AudioFormat variants" {
    const caps: BackendCapabilities = .{
        .formats = .{ .wav = true, .ogg = true, .mp3 = false, .flac = true },
        .streaming = true,
        .procedural_streams = true,
        .stereo_pan = true,
        .pitch_control = true,
    };
    try std.testing.expect(caps.formats.supports(.wav));
    try std.testing.expect(caps.formats.supports(.ogg));
    try std.testing.expect(!caps.formats.supports(.mp3));
    try std.testing.expect(caps.formats.supports(.flac));
    try std.testing.expect(!caps.bus_dsp);
}
