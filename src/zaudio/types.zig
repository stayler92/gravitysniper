//! Core handles and parameter types for `zaudio`.

const std = @import("std");

/// Generational handle identifying an active playing sound voice in `AudioEngine`.
/// Generation `0` is reserved for `invalid`, so stale handles never alias recycled slots.
pub const VoiceHandle = struct {
    index: u16 = 0,
    gen: u16 = 0,

    pub const invalid: VoiceHandle = .{ .index = 0, .gen = 0 };

    pub fn isValid(self: VoiceHandle) bool {
        return self.gen != 0;
    }

    pub fn eql(a: VoiceHandle, b: VoiceHandle) bool {
        return a.index == b.index and a.gen == b.gen;
    }
};

/// Opaque backend handle for a loaded buffered sound (with its polyphony alias pool).
pub const BackendSoundHandle = enum(u32) {
    invalid = 0,
    _,

    pub fn isValid(self: BackendSoundHandle) bool {
        return self != .invalid;
    }
};

/// Opaque backend handle for a single active playback voice instance of a buffered sound.
pub const BackendVoiceHandle = enum(u32) {
    invalid = 0,
    _,

    pub fn isValid(self: BackendVoiceHandle) bool {
        return self != .invalid;
    }
};

/// Opaque backend handle for a loaded music or real-time procedural stream.
pub const BackendStreamHandle = enum(u32) {
    invalid = 0,
    _,

    pub fn isValid(self: BackendStreamHandle) bool {
        return self != .invalid;
    }
};

/// Per-play options for buffered sounds.
pub const PlayOpts = struct {
    /// Linear gain multiplier before schema default gain and bus mixing (`>= 0.0`).
    gain: f32 = 1.0,
    /// Playback pitch / speed multiplier (`1.0` = original pitch).
    pitch: f32 = 1.0,
    /// Stereo pan in `[-1.0, 1.0]` (`-1.0` = left, `0.0` = center, `+1.0` = right).
    pan: f32 = 0.0,
    /// Whether the voice loops continuously until explicitly stopped.
    looping: bool = false,
    /// Optional priority override for voice stealing (defaults to schema sound priority).
    priority: ?i16 = null,
};

/// Per-play options for music and procedural streams.
pub const StreamPlayOpts = struct {
    /// Target stream gain in `[0.0, 1.0]` before schema default gain and bus mixing.
    gain: f32 = 1.0,
    /// Playback pitch / speed multiplier (`1.0` = original pitch).
    pitch: f32 = 1.0,
    /// Stereo pan in `[-1.0, 1.0]`.
    pan: f32 = 0.0,
    /// Optional fade-in duration in seconds (`0.0` = immediate).
    fade_in_sec: f32 = 0.0,
    /// When `true` and the stream is already playing, restarts playback from the beginning.
    restart: bool = false,
};

test "VoiceHandle and backend handle validity and equality" {
    try std.testing.expect(!VoiceHandle.invalid.isValid());
    const h1: VoiceHandle = .{ .index = 3, .gen = 1 };
    const h2: VoiceHandle = .{ .index = 3, .gen = 2 };
    try std.testing.expect(h1.isValid());
    try std.testing.expect(h1.eql(.{ .index = 3, .gen = 1 }));
    try std.testing.expect(!h1.eql(h2));

    try std.testing.expect(!BackendSoundHandle.invalid.isValid());
    try std.testing.expect(!BackendVoiceHandle.invalid.isValid());
    try std.testing.expect(!BackendStreamHandle.invalid.isValid());

    const sh: BackendSoundHandle = @fromBackingInt(@as(u32, 1));
    const vh: BackendVoiceHandle = @fromBackingInt(@as(u32, 2));
    const sth: BackendStreamHandle = @fromBackingInt(@as(u32, 3));
    try std.testing.expect(sh.isValid());
    try std.testing.expect(vh.isValid());
    try std.testing.expect(sth.isValid());
}
