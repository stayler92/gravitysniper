//! Unified, source-agnostic buffered sound and stream descriptors.
//!
//! Callers can mix disk files, embedded encoded bytes, raw PCM buffers, real-time
//! procedural callbacks, and lazy `.unloaded` slots transparently within the same
//! `zaudio.Schema` and swap sources at runtime without changing playback code.

const std = @import("std");

/// Encoded container/codec format for `.encoded_bytes` sources.
pub const AudioFormat = enum {
    wav,
    ogg,
    mp3,
    flac,

    pub fn fileExtension(self: AudioFormat) [:0]const u8 {
        return switch (self) {
            .wav => ".wav",
            .ogg => ".ogg",
            .mp3 => ".mp3",
            .flac => ".flac",
        };
    }
};

/// Raw PCM sample encoding for `PcmData`.
pub const SampleFormat = enum {
    i16,
    f32,

    pub fn bytesPerSample(self: SampleFormat) u32 {
        return switch (self) {
            .i16 => 2,
            .f32 => 4,
        };
    }

    pub fn bitsPerSample(self: SampleFormat) u32 {
        return self.bytesPerSample() * 8;
    }
};

/// Interleaved raw PCM sample buffer passed via `SoundSource.pcm`.
pub const PcmData = struct {
    sample_rate: u32,
    channels: u16 = 1,
    sample_format: SampleFormat = .i16,
    bytes: []const u8,

    pub fn frameStride(self: PcmData) u32 {
        return @as(u32, self.channels) * self.sample_format.bytesPerSample();
    }

    pub fn frameCount(self: PcmData) u32 {
        const stride = self.frameStride();
        if (stride == 0) return 0;
        return @intCast(self.bytes.len / stride);
    }

    pub fn durationSeconds(self: PcmData) f32 {
        if (self.sample_rate == 0) return 0.0;
        return @as(f32, @floatFromInt(self.frameCount())) / @as(f32, @floatFromInt(self.sample_rate));
    }

    pub fn isValid(self: PcmData) bool {
        if (self.sample_rate == 0) return false;
        if (self.channels == 0 or self.channels > 2) return false;
        const stride = self.frameStride();
        if (stride == 0 or self.bytes.len == 0) return false;
        return (self.bytes.len % stride) == 0;
    }
};

/// Encoded audio bytes held in memory (e.g. `@embedFile` or procedurally encoded WAV).
pub const EncodedBytes = struct {
    format: AudioFormat,
    data: []const u8,
};

/// Main-thread pumped callback generating interleaved `f32` samples in `[-1.0, 1.0]`.
/// `out_samples.len` is `frames * channels`.
pub const ProceduralCallback = *const fn (
    userdata: ?*anyopaque,
    out_samples: []f32,
    channels: u16,
    sample_rate: u32,
) void;

/// Descriptor for a main-thread pumped real-time procedural audio stream.
pub const ProceduralStreamDesc = struct {
    sample_rate: u32 = 44100,
    channels: u16 = 2,
    buffer_frames: u32 = 2048,
    callback: ProceduralCallback,
    userdata: ?*anyopaque = null,

    pub fn isValid(self: ProceduralStreamDesc) bool {
        return self.sample_rate > 0 and
            self.channels >= 1 and
            self.channels <= 2 and
            self.buffer_frames > 0;
    }
};

/// Source descriptor for buffered (fully decoded in RAM) sound effects.
pub const SoundSource = union(enum) {
    /// Path to an audio file on disk (WAV, OGG, MP3, FLAC as supported by backend).
    file: [:0]const u8,
    /// Encoded audio file bytes in memory (decoded during `createSound`; caller may free after init/load).
    encoded_bytes: EncodedBytes,
    /// Raw decoded interleaved PCM samples (copied during `createSound`; caller may free after init/load).
    pcm: PcmData,
    /// Slot starts unloaded and may be populated later via `loadSound`.
    unloaded: void,

    pub fn isLoaded(self: SoundSource) bool {
        return self != .unloaded;
    }
};

/// Source descriptor for long-form streamed music or real-time procedural audio.
pub const StreamSource = union(enum) {
    /// Path to a streamed audio file on disk.
    file: [:0]const u8,
    /// Encoded audio bytes in memory.
    /// LIFETIME CONTRACT: The caller's byte slice MUST outlive the loaded stream
    /// (true for `@embedFile` or application-owned buffers freed after `deinit` / `unloadStream`).
    encoded_bytes: EncodedBytes,
    /// Main-thread pumped real-time procedural synthesis callback.
    procedural: ProceduralStreamDesc,
    /// Slot starts unloaded and may be populated later via `loadStream`.
    unloaded: void,

    pub fn isLoaded(self: StreamSource) bool {
        return self != .unloaded;
    }
};

test "PcmData metrics and SoundSource/StreamSource variants" {
    var samples: [4410]i16 = @splat(0);
    const pcm: PcmData = .{
        .sample_rate = 44100,
        .channels = 1,
        .sample_format = .i16,
        .bytes = std.mem.sliceAsBytes(&samples),
    };
    try std.testing.expect(pcm.isValid());
    try std.testing.expectEqual(@as(u32, 4410), pcm.frameCount());
    try std.testing.expectApproxEqAbs(@as(f32, 0.1), pcm.durationSeconds(), 1e-5);

    const invalid_pcm: PcmData = .{
        .sample_rate = 44100,
        .channels = 2,
        .sample_format = .i16,
        .bytes = &.{ 1, 2, 3 }, // not divisible by 4-byte stereo i16 stride
    };
    try std.testing.expect(!invalid_pcm.isValid());

    try std.testing.expectEqualStrings(".wav", AudioFormat.wav.fileExtension());
    try std.testing.expectEqualStrings(".ogg", AudioFormat.ogg.fileExtension());
    try std.testing.expectEqualStrings(".mp3", AudioFormat.mp3.fileExtension());
    try std.testing.expectEqualStrings(".flac", AudioFormat.flac.fileExtension());

    const s_unloaded: SoundSource = .unloaded;
    const s_pcm: SoundSource = .{ .pcm = pcm };
    const s_file: SoundSource = .{ .file = "sfx/laser.wav" };
    const s_bytes: SoundSource = .{ .encoded_bytes = .{ .format = .ogg, .data = "fake" } };
    try std.testing.expect(!s_unloaded.isLoaded());
    try std.testing.expect(s_pcm.isLoaded());
    try std.testing.expect(s_file.isLoaded());
    try std.testing.expect(s_bytes.isLoaded());

    const dummy_cb = struct {
        fn gen(_: ?*anyopaque, out: []f32, _: u16, _: u32) void {
            @memset(out, 0.0);
        }
    }.gen;

    const st_unloaded: StreamSource = .unloaded;
    const st_proc: StreamSource = .{ .procedural = .{ .callback = dummy_cb } };
    try std.testing.expect(!st_unloaded.isLoaded());
    try std.testing.expect(st_proc.isLoaded());
    try std.testing.expect(st_proc.procedural.isValid());
}
