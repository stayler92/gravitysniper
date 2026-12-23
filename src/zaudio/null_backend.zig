//! Pure-Zig headless audio backend for `zig build test` and `--debug-io --headless`.
//!
//! Tracks all live sound/stream/voice handles (detecting leaks and invalid handle uses),
//! records playback and parameter telemetry, simulates non-looping voice completion over
//! `update(dt)`, and pumps `.procedural` stream callbacks on the main thread.

const std = @import("std");
const types = @import("types.zig");
const sources = @import("sources.zig");
const backend_mod = @import("backend.zig");

pub const BackendSoundHandle = types.BackendSoundHandle;
pub const BackendVoiceHandle = types.BackendVoiceHandle;
pub const BackendStreamHandle = types.BackendStreamHandle;
pub const SoundSource = sources.SoundSource;
pub const StreamSource = sources.StreamSource;
pub const ProceduralStreamDesc = sources.ProceduralStreamDesc;
pub const BackendCapabilities = backend_mod.BackendCapabilities;
pub const BackendVoiceParams = backend_mod.BackendVoiceParams;

pub const PlayedVoiceRecord = struct {
    sound: BackendSoundHandle,
    voice: BackendVoiceHandle,
    params: BackendVoiceParams,
};

const SoundEntry = struct {
    max_polyphony: u16,
    duration_sec: f32,
};

const VoiceEntry = struct {
    sound: BackendSoundHandle,
    params: BackendVoiceParams,
    remaining_sec: f32,
    playing: bool,
};

const StreamEntry = struct {
    looping: bool,
    playing: bool,
    params: BackendVoiceParams,
    procedural: ?ProceduralStreamDesc,
    pump_count: u32 = 0,
};

pub const NullBackend = struct {
    pub const capabilities: BackendCapabilities = .{
        .formats = .{ .wav = true, .ogg = true, .mp3 = true, .flac = true },
        .streaming = true,
        .procedural_streams = true,
        .stereo_pan = true,
        .pitch_control = true,
        .bus_dsp = false,
    };

    allocator: std.mem.Allocator,
    device_ready: bool = true,
    default_sound_duration_sec: f32 = 0.25,
    fail_next_create: bool = false,

    next_sound_id: u32 = 1,
    next_voice_id: u32 = 1,
    next_stream_id: u32 = 1,

    sounds: std.AutoHashMapUnmanaged(BackendSoundHandle, SoundEntry) = .empty,
    voices: std.AutoHashMapUnmanaged(BackendVoiceHandle, VoiceEntry) = .empty,
    streams: std.AutoHashMapUnmanaged(BackendStreamHandle, StreamEntry) = .empty,
    played_history: std.ArrayListUnmanaged(PlayedVoiceRecord) = .empty,
    scratch_samples: std.ArrayListUnmanaged(f32) = .empty,

    total_sounds_created: u32 = 0,
    total_sounds_destroyed: u32 = 0,
    total_streams_created: u32 = 0,
    total_streams_destroyed: u32 = 0,
    total_voices_played: u32 = 0,
    total_voices_updated: u32 = 0,
    total_voices_stopped: u32 = 0,
    total_streams_played: u32 = 0,
    total_streams_updated: u32 = 0,
    total_streams_stopped: u32 = 0,
    total_procedural_pumps: u32 = 0,
    non_finite_procedural_samples: u32 = 0,
    invalid_handle_uses: u32 = 0,
    last_played_voice_params: ?BackendVoiceParams = null,
    last_updated_voice_params: ?BackendVoiceParams = null,

    pub fn init(allocator: std.mem.Allocator) NullBackend {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *NullBackend) void {
        self.sounds.deinit(self.allocator);
        self.voices.deinit(self.allocator);
        self.streams.deinit(self.allocator);
        self.played_history.deinit(self.allocator);
        self.scratch_samples.deinit(self.allocator);
    }

    pub fn clearHistory(self: *NullBackend) void {
        self.played_history.clearRetainingCapacity();
    }

    pub fn liveSoundCount(self: *const NullBackend) usize {
        return self.sounds.count();
    }

    pub fn liveStreamCount(self: *const NullBackend) usize {
        return self.streams.count();
    }

    pub fn liveResourceCount(self: *const NullBackend) usize {
        return self.sounds.count() + self.streams.count();
    }

    pub fn hasLeaks(self: *const NullBackend) bool {
        return self.liveResourceCount() > 0;
    }

    pub fn getVoiceParams(self: *const NullBackend, voice: BackendVoiceHandle) ?BackendVoiceParams {
        const entry = self.voices.get(voice) orelse return null;
        return entry.params;
    }

    pub fn getStreamParams(self: *const NullBackend, stream: BackendStreamHandle) ?BackendVoiceParams {
        const entry = self.streams.get(stream) orelse return null;
        return entry.params;
    }

    pub fn streamPumpCount(self: *const NullBackend, stream: BackendStreamHandle) u32 {
        const entry = self.streams.get(stream) orelse return 0;
        return entry.pump_count;
    }

    pub fn isDeviceReady(self: *const NullBackend) bool {
        return self.device_ready;
    }

    pub fn createSound(self: *NullBackend, source: SoundSource, max_polyphony: u16) !BackendSoundHandle {
        if (self.fail_next_create) {
            self.fail_next_create = false;
            return error.BackendCreateFailed;
        }
        if (!self.device_ready) return .invalid;

        const duration: f32 = switch (source) {
            .unloaded => return .invalid,
            .pcm => |pcm| blk: {
                if (!pcm.isValid()) return error.InvalidPcmData;
                break :blk @max(pcm.durationSeconds(), 0.01);
            },
            .encoded_bytes => |enc| blk: {
                if (enc.data.len == 0) return error.InvalidAudioData;
                break :blk self.default_sound_duration_sec;
            },
            .file => |path| blk: {
                if (path.len == 0) return error.InvalidAudioPath;
                break :blk self.default_sound_duration_sec;
            },
        };

        const id: BackendSoundHandle = @fromBackingInt(@as(u32, self.next_sound_id));
        self.next_sound_id += 1;
        try self.sounds.put(self.allocator, id, .{
            .max_polyphony = @max(max_polyphony, 1),
            .duration_sec = duration,
        });
        self.total_sounds_created += 1;
        return id;
    }

    pub fn destroySound(self: *NullBackend, handle: BackendSoundHandle) void {
        if (handle == .invalid) return;
        if (!self.sounds.remove(handle)) {
            self.invalid_handle_uses += 1;
            return;
        }
        // Stop any voices belonging to the destroyed sound.
        var it = self.voices.valueIterator();
        while (it.next()) |v| {
            if (v.sound == handle) {
                v.playing = false;
            }
        }
        self.total_sounds_destroyed += 1;
    }

    pub fn playSound(self: *NullBackend, handle: BackendSoundHandle, params: BackendVoiceParams) BackendVoiceHandle {
        if (!self.device_ready or handle == .invalid) return .invalid;
        const entry = self.sounds.get(handle) orelse {
            self.invalid_handle_uses += 1;
            return .invalid;
        };

        const vid: BackendVoiceHandle = @fromBackingInt(@as(u32, self.next_voice_id));
        self.next_voice_id += 1;
        self.voices.put(self.allocator, vid, .{
            .sound = handle,
            .params = params,
            .remaining_sec = entry.duration_sec,
            .playing = true,
        }) catch return .invalid;

        self.total_voices_played += 1;
        self.last_played_voice_params = params;
        self.played_history.append(self.allocator, .{
            .sound = handle,
            .voice = vid,
            .params = params,
        }) catch {};
        return vid;
    }

    pub fn updateVoice(self: *NullBackend, voice: BackendVoiceHandle, params: BackendVoiceParams) void {
        if (!self.device_ready or voice == .invalid) return;
        if (self.voices.getPtr(voice)) |entry| {
            entry.params = params;
            self.total_voices_updated += 1;
            self.last_updated_voice_params = params;
        } else {
            self.invalid_handle_uses += 1;
        }
    }

    pub fn stopVoice(self: *NullBackend, voice: BackendVoiceHandle) void {
        if (voice == .invalid) return;
        if (self.voices.getPtr(voice)) |entry| {
            if (entry.playing) {
                entry.playing = false;
                self.total_voices_stopped += 1;
            }
        } else {
            self.invalid_handle_uses += 1;
        }
    }

    pub fn isVoicePlaying(self: *const NullBackend, voice: BackendVoiceHandle) bool {
        if (!self.device_ready or voice == .invalid) return false;
        const entry = self.voices.get(voice) orelse return false;
        return entry.playing;
    }

    pub fn createStream(self: *NullBackend, source: StreamSource, looping: bool) !BackendStreamHandle {
        if (self.fail_next_create) {
            self.fail_next_create = false;
            return error.BackendCreateFailed;
        }
        if (!self.device_ready) return .invalid;

        const proc: ?ProceduralStreamDesc = switch (source) {
            .unloaded => return .invalid,
            .file => |path| blk: {
                if (path.len == 0) return error.InvalidAudioPath;
                break :blk null;
            },
            .encoded_bytes => |enc| blk: {
                if (enc.data.len == 0) return error.InvalidAudioData;
                break :blk null;
            },
            .procedural => |p| blk: {
                if (!p.isValid()) return error.InvalidProceduralStream;
                break :blk p;
            },
        };

        const id: BackendStreamHandle = @fromBackingInt(@as(u32, self.next_stream_id));
        self.next_stream_id += 1;
        try self.streams.put(self.allocator, id, .{
            .looping = looping,
            .playing = false,
            .params = .{},
            .procedural = proc,
        });
        self.total_streams_created += 1;
        return id;
    }

    pub fn destroyStream(self: *NullBackend, handle: BackendStreamHandle) void {
        if (handle == .invalid) return;
        if (!self.streams.remove(handle)) {
            self.invalid_handle_uses += 1;
            return;
        }
        self.total_streams_destroyed += 1;
    }

    pub fn playStream(self: *NullBackend, handle: BackendStreamHandle, params: BackendVoiceParams) void {
        if (!self.device_ready or handle == .invalid) return;
        if (self.streams.getPtr(handle)) |entry| {
            entry.playing = true;
            entry.params = params;
            self.total_streams_played += 1;
        } else {
            self.invalid_handle_uses += 1;
        }
    }

    pub fn updateStream(self: *NullBackend, handle: BackendStreamHandle, params: BackendVoiceParams) void {
        if (!self.device_ready or handle == .invalid) return;
        if (self.streams.getPtr(handle)) |entry| {
            entry.params = params;
            self.total_streams_updated += 1;
        } else {
            self.invalid_handle_uses += 1;
        }
    }

    pub fn stopStream(self: *NullBackend, handle: BackendStreamHandle) void {
        if (handle == .invalid) return;
        if (self.streams.getPtr(handle)) |entry| {
            if (entry.playing) {
                entry.playing = false;
                self.total_streams_stopped += 1;
            }
        } else {
            self.invalid_handle_uses += 1;
        }
    }

    pub fn isStreamPlaying(self: *const NullBackend, handle: BackendStreamHandle) bool {
        if (!self.device_ready or handle == .invalid) return false;
        const entry = self.streams.get(handle) orelse return false;
        return entry.playing;
    }

    pub fn update(self: *NullBackend, dt: f32) void {
        if (!self.device_ready) return;
        const clamped_dt = @max(dt, 0.0);

        // Advance active non-looping voices.
        var vit = self.voices.valueIterator();
        while (vit.next()) |v| {
            if (!v.playing or v.params.looping) continue;
            const rate = @max(v.params.pitch, 0.05);
            v.remaining_sec -= clamped_dt * rate;
            if (v.remaining_sec <= 0.0) {
                v.playing = false;
            }
        }

        // Pump active procedural streams deterministically on the main thread.
        if (clamped_dt > 0.0) {
            var sit = self.streams.valueIterator();
            while (sit.next()) |s| {
                if (!s.playing) continue;
                const proc = s.procedural orelse continue;
                const sample_count: usize = @as(usize, proc.buffer_frames) * @as(usize, proc.channels);
                self.scratch_samples.resize(self.allocator, sample_count) catch continue;
                @memset(self.scratch_samples.items, 0.0);
                proc.callback(proc.userdata, self.scratch_samples.items, proc.channels, proc.sample_rate);
                for (self.scratch_samples.items) |sample| {
                    if (!std.math.isFinite(sample)) {
                        self.non_finite_procedural_samples += 1;
                    }
                }
                s.pump_count += 1;
                self.total_procedural_pumps += 1;
            }
        }
    }
};

comptime {
    backend_mod.verifyBackend(NullBackend);
}

test "NullBackend tracks voices, streams, procedural pumps, no-device mode, and zero leaks" {
    const allocator = std.testing.allocator;
    var nb = NullBackend.init(allocator);
    defer nb.deinit();

    var pcm_samples: [4410]i16 = @splat(1000); // 0.1s at 44100 Hz mono
    const s = try nb.createSound(.{ .pcm = .{
        .sample_rate = 44100,
        .channels = 1,
        .sample_format = .i16,
        .bytes = std.mem.sliceAsBytes(&pcm_samples),
    } }, 4);
    try std.testing.expect(s.isValid());
    try std.testing.expect(nb.hasLeaks());

    const v = nb.playSound(s, .{ .volume = 0.8, .pitch = 1.0, .pan = -0.5, .looping = false });
    try std.testing.expect(v.isValid());
    try std.testing.expect(nb.isVoicePlaying(v));
    try std.testing.expectApproxEqAbs(@as(f32, -0.5), nb.getVoiceParams(v).?.pan, 1e-6);

    nb.update(0.05);
    try std.testing.expect(nb.isVoicePlaying(v));
    nb.update(0.06);
    try std.testing.expect(!nb.isVoicePlaying(v));

    var pump_counter: u32 = 0;
    const cb = struct {
        fn gen(ud: ?*anyopaque, out: []f32, _: u16, _: u32) void {
            const cnt: *u32 = @ptrCast(@alignCast(ud.?));
            cnt.* += 1;
            for (out, 0..) |*sample, i| {
                sample.* = @sin(@as(f32, @floatFromInt(i)) * 0.01) * 0.25;
            }
        }
    }.gen;

    const st = try nb.createStream(.{ .procedural = .{
        .sample_rate = 44100,
        .channels = 2,
        .buffer_frames = 256,
        .callback = cb,
        .userdata = &pump_counter,
    } }, true);
    nb.playStream(st, .{ .volume = 0.6 });
    try std.testing.expect(nb.isStreamPlaying(st));
    nb.update(0.016);
    nb.update(0.016);
    try std.testing.expectEqual(@as(u32, 2), pump_counter);
    try std.testing.expectEqual(@as(u32, 2), nb.streamPumpCount(st));
    try std.testing.expectEqual(@as(u32, 0), nb.non_finite_procedural_samples);

    nb.stopStream(st);
    try std.testing.expect(!nb.isStreamPlaying(st));

    nb.destroyStream(st);
    nb.destroySound(s);
    try std.testing.expect(!nb.hasLeaks());
    try std.testing.expectEqual(@as(u32, 0), nb.invalid_handle_uses);

    // No-device graceful no-op mode
    nb.device_ready = false;
    try std.testing.expect(!nb.isDeviceReady());
    const no_dev_s = try nb.createSound(.{ .file = "test.wav" }, 2);
    try std.testing.expect(!no_dev_s.isValid());
    try std.testing.expect(!nb.hasLeaks());
}
