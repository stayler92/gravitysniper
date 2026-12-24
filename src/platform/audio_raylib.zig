//! Platform-isolated Raylib 6.2 (`raudio` / `miniaudio`) audio backend implementing
//! the `zaudio` backend contract.
//!
//! Supports buffered sounds from `.file`, `.encoded_bytes` (WAV/OGG/MP3/FLAC), and
//! raw `.pcm` with `LoadSoundAlias` polyphony pools, plus streamed `.file` /
//! `.encoded_bytes` music and `.procedural` audio streams (`LoadAudioStream`) pumped
//! on a dedicated background thread so main-thread stalls never underrun music.
//! Degrades safely to no-ops whenever `IsAudioDeviceReady()` is `false`.

const std = @import("std");
const zaudio = @import("zaudio");
const rl = @import("c.zig").rl;

pub const BackendSoundHandle = zaudio.BackendSoundHandle;
pub const BackendVoiceHandle = zaudio.BackendVoiceHandle;
pub const BackendStreamHandle = zaudio.BackendStreamHandle;
pub const SoundSource = zaudio.SoundSource;
pub const StreamSource = zaudio.StreamSource;
pub const ProceduralStreamDesc = zaudio.ProceduralStreamDesc;
pub const BackendCapabilities = zaudio.BackendCapabilities;
pub const BackendVoiceParams = zaudio.BackendVoiceParams;

const AliasSlot = struct {
    sound: rl.Sound,
    is_alias: bool,
    voice_handle: BackendVoiceHandle = .invalid,
    looping: bool = false,
    params: BackendVoiceParams = .{},
    age_seq: u64 = 0,
};

const SoundEntry = struct {
    aliases: []AliasSlot,
};

const VoiceEntry = struct {
    sound_handle: BackendSoundHandle,
    alias_index: usize,
    looping: bool,
    params: BackendVoiceParams,
};

const StreamKind = union(enum) {
    music: rl.Music,
    procedural: struct {
        stream: rl.AudioStream,
        desc: ProceduralStreamDesc,
        scratch: []f32,
        playing: bool = false,
    },
};

const StreamEntry = struct {
    kind: StreamKind,
    looping: bool,
    params: BackendVoiceParams = .{},
};

pub const RaylibAudioBackend = struct {
    pub const capabilities: BackendCapabilities = .{
        .formats = .{
            .wav = true,
            .ogg = true,
            .mp3 = true,
            .flac = true,
        },
        .streaming = true,
        .procedural_streams = true,
        .stereo_pan = true,
        .pitch_control = true,
        .bus_dsp = false,
    };

    /// Background stream-pump cadence when at least one stream is active.
    /// With 2048-frame double-buffered streams at 44.1 kHz (~46 ms/half-buffer),
    /// 10 ms gives generous headroom against scheduling jitter while idling at 0% CPU
    /// when no streams are playing.
    const PUMP_INTERVAL_MS: i64 = 10;

    allocator: std.mem.Allocator,
    io: std.Io,
    owns_device: bool = false,
    device_ready: bool = false,

    next_sound_id: u32 = 1,
    next_voice_id: u32 = 1,
    next_stream_id: u32 = 1,
    next_age_seq: u64 = 1,

    sounds: std.AutoHashMapUnmanaged(BackendSoundHandle, SoundEntry) = .empty,
    voices: std.AutoHashMapUnmanaged(BackendVoiceHandle, VoiceEntry) = .empty,
    streams: std.AutoHashMapUnmanaged(BackendStreamHandle, StreamEntry) = .empty,

    // Synchronizes `streams` and pump lifecycle between the main thread and the
    // background stream-pump thread (started lazily on first `playStream`).
    stream_mutex: std.Io.Mutex = .init,
    stream_cond: std.Io.Condition = .init,
    pump_stop: bool = false,
    pump_thread: ?std.Thread = null,

    /// Initializes Raylib's audio device if not already open. If no audio output
    /// device is available, `isDeviceReady()` returns `false` and all backend
    /// methods degrade cleanly to no-ops.
    pub fn init(allocator: std.mem.Allocator, io: std.Io) RaylibAudioBackend {
        var owns_device = false;
        if (!rl.IsAudioDeviceReady()) {
            rl.InitAudioDevice();
            owns_device = rl.IsAudioDeviceReady();
        }
        return .{
            .allocator = allocator,
            .io = io,
            .owns_device = owns_device,
            .device_ready = rl.IsAudioDeviceReady(),
        };
    }

    /// Creates a backend explicitly in no-device mode (useful for headless testing
    /// of no-device fallback behavior even on hosts with audio hardware).
    pub fn initNoDevice(allocator: std.mem.Allocator, io: std.Io) RaylibAudioBackend {
        return .{
            .allocator = allocator,
            .io = io,
            .owns_device = false,
            .device_ready = false,
        };
    }

    pub fn deinit(self: *RaylibAudioBackend) void {
        self.stopPumpThread();

        // Release any streams still registered.
        var sit = self.streams.valueIterator();
        while (sit.next()) |entry| {
            self.unloadStreamEntry(entry);
        }
        self.streams.deinit(self.allocator);

        // Release any sounds + alias pools still registered.
        var so_it = self.sounds.valueIterator();
        while (so_it.next()) |entry| {
            self.unloadSoundEntry(entry);
        }
        self.sounds.deinit(self.allocator);
        self.voices.deinit(self.allocator);

        if (self.owns_device and rl.IsAudioDeviceReady()) {
            rl.CloseAudioDevice();
        }
        self.owns_device = false;
        self.device_ready = false;
    }

    pub fn liveResourceCount(self: *const RaylibAudioBackend) usize {
        return self.sounds.count() + self.streams.count();
    }

    pub fn isDeviceReady(self: *const RaylibAudioBackend) bool {
        return self.device_ready;
    }

    pub fn isPumpThreadRunning(self: *const RaylibAudioBackend) bool {
        return self.pump_thread != null;
    }

    // ------------------------------------------------------------------
    // Buffered Sounds & Alias Polyphony Pools
    // ------------------------------------------------------------------

    pub fn createSound(self: *RaylibAudioBackend, source: SoundSource, max_polyphony: u16) !BackendSoundHandle {
        if (!self.device_ready) return .invalid;

        const base_sound: rl.Sound = switch (source) {
            .unloaded => return .invalid,
            .file => |path| blk: {
                if (path.len == 0) return error.InvalidAudioPath;
                const wave = rl.LoadWave(path.ptr);
                if (!rl.IsWaveValid(wave)) return error.AudioLoadFailed;
                defer rl.UnloadWave(wave);
                const snd = rl.LoadSoundFromWave(wave);
                if (!rl.IsSoundValid(snd)) return error.AudioLoadFailed;
                break :blk snd;
            },
            .encoded_bytes => |enc| blk: {
                if (enc.data.len == 0) return error.InvalidAudioData;
                const ext = enc.format.fileExtension();
                const wave = rl.LoadWaveFromMemory(ext.ptr, enc.data.ptr, @intCast(enc.data.len));
                if (!rl.IsWaveValid(wave)) return error.AudioLoadFailed;
                defer rl.UnloadWave(wave);
                const snd = rl.LoadSoundFromWave(wave);
                if (!rl.IsSoundValid(snd)) return error.AudioLoadFailed;
                break :blk snd;
            },
            .pcm => |pcm| blk: {
                if (!pcm.isValid()) return error.InvalidPcmData;
                // `LoadSoundFromWave` copies the raw PCM buffer into raudio's internal
                // AudioBuffer; do NOT call `UnloadWave` because `pcm.bytes` is caller-owned.
                const wave: rl.Wave = .{
                    .frameCount = pcm.frameCount(),
                    .sampleRate = pcm.sample_rate,
                    .sampleSize = pcm.sample_format.bitsPerSample(),
                    .channels = pcm.channels,
                    .data = @ptrCast(@constCast(pcm.bytes.ptr)),
                };
                const snd = rl.LoadSoundFromWave(wave);
                if (!rl.IsSoundValid(snd)) return error.AudioLoadFailed;
                break :blk snd;
            },
        };
        errdefer rl.UnloadSound(base_sound);

        const pool_len: usize = @max(@as(usize, max_polyphony), 1);
        const aliases = try self.allocator.alloc(AliasSlot, pool_len);
        var initialized: usize = 1;
        errdefer {
            var k: usize = 1;
            while (k < initialized) : (k += 1) {
                rl.UnloadSoundAlias(aliases[k].sound);
            }
            self.allocator.free(aliases);
        }

        aliases[0] = .{
            .sound = base_sound,
            .is_alias = false,
        };
        while (initialized < pool_len) : (initialized += 1) {
            const alias = rl.LoadSoundAlias(base_sound);
            if (!rl.IsSoundValid(alias)) return error.AudioAliasFailed;
            aliases[initialized] = .{
                .sound = alias,
                .is_alias = true,
            };
        }

        const handle: BackendSoundHandle = @fromBackingInt(@as(u32, self.next_sound_id));
        self.next_sound_id += 1;
        try self.sounds.put(self.allocator, handle, .{ .aliases = aliases });
        return handle;
    }

    pub fn destroySound(self: *RaylibAudioBackend, handle: BackendSoundHandle) void {
        if (handle == .invalid) return;
        const kv = self.sounds.fetchRemove(handle) orelse return;
        var entry = kv.value;
        // Remove any voice mappings referencing this sound's aliases.
        for (entry.aliases) |slot| {
            if (slot.voice_handle.isValid()) {
                _ = self.voices.remove(slot.voice_handle);
            }
        }
        self.unloadSoundEntry(&entry);
    }

    pub fn playSound(self: *RaylibAudioBackend, handle: BackendSoundHandle, params: BackendVoiceParams) BackendVoiceHandle {
        if (!self.device_ready or handle == .invalid) return .invalid;
        const entry = self.sounds.getPtr(handle) orelse return .invalid;

        // Pick an idle alias slot, or steal the oldest active alias in this sound's pool.
        var chosen_idx: usize = 0;
        var found_idle = false;
        var oldest_seq: u64 = std.math.maxInt(u64);

        for (entry.aliases, 0..) |*slot, i| {
            const busy = slot.voice_handle.isValid() and (slot.looping or rl.IsSoundPlaying(slot.sound));
            if (!busy) {
                if (slot.voice_handle.isValid()) {
                    _ = self.voices.remove(slot.voice_handle);
                    slot.voice_handle = .invalid;
                    slot.looping = false;
                }
                chosen_idx = i;
                found_idle = true;
                break;
            }
            if (slot.age_seq < oldest_seq) {
                oldest_seq = slot.age_seq;
                chosen_idx = i;
            }
        }

        const slot = &entry.aliases[chosen_idx];
        if (!found_idle and slot.voice_handle.isValid()) {
            rl.StopSound(slot.sound);
            _ = self.voices.remove(slot.voice_handle);
            slot.voice_handle = .invalid;
        }

        const vid: BackendVoiceHandle = @fromBackingInt(@as(u32, self.next_voice_id));
        self.next_voice_id += 1;
        self.voices.put(self.allocator, vid, .{
            .sound_handle = handle,
            .alias_index = chosen_idx,
            .looping = params.looping,
            .params = params,
        }) catch return .invalid;

        applySoundParams(slot.sound, params);
        rl.PlaySound(slot.sound);

        slot.voice_handle = vid;
        slot.looping = params.looping;
        slot.params = params;
        slot.age_seq = self.next_age_seq;
        self.next_age_seq += 1;
        return vid;
    }

    pub fn updateVoice(self: *RaylibAudioBackend, voice: BackendVoiceHandle, params: BackendVoiceParams) void {
        if (!self.device_ready or voice == .invalid) return;
        const ventry = self.voices.getPtr(voice) orelse return;
        const sentry = self.sounds.getPtr(ventry.sound_handle) orelse return;
        const slot = &sentry.aliases[ventry.alias_index];
        if (slot.voice_handle != voice) return;

        ventry.looping = params.looping;
        ventry.params = params;
        slot.looping = params.looping;
        slot.params = params;
        applySoundParams(slot.sound, params);
    }

    pub fn stopVoice(self: *RaylibAudioBackend, voice: BackendVoiceHandle) void {
        if (voice == .invalid) return;
        const kv = self.voices.fetchRemove(voice) orelse return;
        const ventry = kv.value;
        if (self.sounds.getPtr(ventry.sound_handle)) |sentry| {
            const slot = &sentry.aliases[ventry.alias_index];
            if (slot.voice_handle == voice) {
                if (self.device_ready) {
                    rl.StopSound(slot.sound);
                }
                slot.voice_handle = .invalid;
                slot.looping = false;
            }
        }
    }

    pub fn isVoicePlaying(self: *const RaylibAudioBackend, voice: BackendVoiceHandle) bool {
        if (!self.device_ready or voice == .invalid) return false;
        const ventry = self.voices.get(voice) orelse return false;
        const sentry = self.sounds.get(ventry.sound_handle) orelse return false;
        const slot = sentry.aliases[ventry.alias_index];
        if (slot.voice_handle != voice) return false;
        if (ventry.looping) return true;
        return rl.IsSoundPlaying(slot.sound);
    }

    // ------------------------------------------------------------------
    // Music & Background-Pumped Procedural Streams
    // ------------------------------------------------------------------

    pub fn createStream(self: *RaylibAudioBackend, source: StreamSource, looping: bool) !BackendStreamHandle {
        if (!self.device_ready) return .invalid;

        const kind: StreamKind = switch (source) {
            .unloaded => return .invalid,
            .file => |path| blk: {
                if (path.len == 0) return error.InvalidAudioPath;
                var music = rl.LoadMusicStream(path.ptr);
                if (!rl.IsMusicValid(music)) return error.AudioLoadFailed;
                music.looping = looping;
                break :blk .{ .music = music };
            },
            .encoded_bytes => |enc| blk: {
                if (enc.data.len == 0) return error.InvalidAudioData;
                const ext = enc.format.fileExtension();
                var music = rl.LoadMusicStreamFromMemory(ext.ptr, enc.data.ptr, @intCast(enc.data.len));
                if (!rl.IsMusicValid(music)) return error.AudioLoadFailed;
                music.looping = looping;
                break :blk .{ .music = music };
            },
            .procedural => |proc| blk: {
                if (!proc.isValid()) return error.InvalidProceduralStream;
                rl.SetAudioStreamBufferSizeDefault(@intCast(proc.buffer_frames));
                const stream = rl.LoadAudioStream(proc.sample_rate, 32, proc.channels);
                if (!rl.IsAudioStreamValid(stream)) return error.AudioStreamFailed;
                errdefer rl.UnloadAudioStream(stream);
                const scratch = try self.allocator.alloc(f32, @as(usize, proc.buffer_frames) * @as(usize, proc.channels));
                @memset(scratch, 0.0);
                break :blk .{ .procedural = .{
                    .stream = stream,
                    .desc = proc,
                    .scratch = scratch,
                    .playing = false,
                } };
            },
        };

        const handle: BackendStreamHandle = @fromBackingInt(@as(u32, self.next_stream_id));
        self.next_stream_id += 1;
        {
            self.stream_mutex.lockUncancelable(self.io);
            defer self.stream_mutex.unlock(self.io);
            self.streams.put(self.allocator, handle, .{
                .kind = kind,
                .looping = looping,
            }) catch |err| {
                var tmp: StreamEntry = .{ .kind = kind, .looping = looping };
                self.unloadStreamEntry(&tmp);
                return err;
            };
        }
        return handle;
    }

    pub fn destroyStream(self: *RaylibAudioBackend, handle: BackendStreamHandle) void {
        if (handle == .invalid) return;
        const removed = blk: {
            self.stream_mutex.lockUncancelable(self.io);
            defer self.stream_mutex.unlock(self.io);
            break :blk self.streams.fetchRemove(handle);
        };
        const kv = removed orelse return;
        var entry = kv.value;
        self.unloadStreamEntry(&entry);
    }

    pub fn playStream(self: *RaylibAudioBackend, handle: BackendStreamHandle, params: BackendVoiceParams) void {
        if (!self.device_ready or handle == .invalid) return;
        self.stream_mutex.lockUncancelable(self.io);
        defer self.stream_mutex.unlock(self.io);

        const entry = self.streams.getPtr(handle) orelse return;
        entry.params = params;
        switch (entry.kind) {
            .music => |*music| {
                music.looping = entry.looping;
                applyMusicParams(music.*, params);
                rl.PlayMusicStream(music.*);
            },
            .procedural => |*proc| {
                applyAudioStreamParams(proc.stream, params);
                // Pre-fill one chunk before starting playback so the first frame is populated.
                @memset(proc.scratch, 0.0);
                proc.desc.callback(proc.desc.userdata, proc.scratch, proc.desc.channels, proc.desc.sample_rate);
                rl.UpdateAudioStream(proc.stream, proc.scratch.ptr, @intCast(proc.desc.buffer_frames));
                rl.PlayAudioStream(proc.stream);
                proc.playing = true;
            },
        }
        self.ensurePumpThreadStartedLocked();
        self.stream_cond.signal(self.io);
    }

    pub fn updateStream(self: *RaylibAudioBackend, handle: BackendStreamHandle, params: BackendVoiceParams) void {
        if (!self.device_ready or handle == .invalid) return;
        self.stream_mutex.lockUncancelable(self.io);
        defer self.stream_mutex.unlock(self.io);

        const entry = self.streams.getPtr(handle) orelse return;
        entry.params = params;
        switch (entry.kind) {
            .music => |music| applyMusicParams(music, params),
            .procedural => |proc| applyAudioStreamParams(proc.stream, params),
        }
    }

    pub fn stopStream(self: *RaylibAudioBackend, handle: BackendStreamHandle) void {
        if (handle == .invalid) return;
        self.stream_mutex.lockUncancelable(self.io);
        defer self.stream_mutex.unlock(self.io);

        const entry = self.streams.getPtr(handle) orelse return;
        switch (entry.kind) {
            .music => |music| {
                if (self.device_ready) rl.StopMusicStream(music);
            },
            .procedural => |*proc| {
                if (self.device_ready) rl.StopAudioStream(proc.stream);
                proc.playing = false;
            },
        }
    }

    pub fn isStreamPlaying(self: *RaylibAudioBackend, handle: BackendStreamHandle) bool {
        if (!self.device_ready or handle == .invalid) return false;
        self.stream_mutex.lockUncancelable(self.io);
        defer self.stream_mutex.unlock(self.io);
        const entry = self.streams.get(handle) orelse return false;
        return switch (entry.kind) {
            .music => |music| rl.IsMusicStreamPlaying(music),
            .procedural => |proc| proc.playing and rl.IsAudioStreamPlaying(proc.stream),
        };
    }

    pub fn update(self: *RaylibAudioBackend, _: f32) void {
        if (!self.device_ready) return;

        // Maintain looping voices and clear finished non-looping alias slots.
        var so_it = self.sounds.valueIterator();
        while (so_it.next()) |sentry| {
            for (sentry.aliases) |*slot| {
                if (!slot.voice_handle.isValid()) continue;
                if (!rl.IsSoundPlaying(slot.sound)) {
                    if (slot.looping) {
                        applySoundParams(slot.sound, slot.params);
                        rl.PlaySound(slot.sound);
                    } else {
                        _ = self.voices.remove(slot.voice_handle);
                        slot.voice_handle = .invalid;
                    }
                }
            }
        }

        // Streams are pumped on the background thread when running; fall back to
        // main-thread pumping only if background thread creation failed.
        if (self.pump_thread == null) {
            self.stream_mutex.lockUncancelable(self.io);
            defer self.stream_mutex.unlock(self.io);
            _ = self.pumpStreamsLocked();
        }
    }

    // ------------------------------------------------------------------
    // Background stream-pump thread
    // ------------------------------------------------------------------

    fn ensurePumpThreadStartedLocked(self: *RaylibAudioBackend) void {
        if (self.pump_thread != null or self.pump_stop or !self.device_ready) return;
        self.pump_thread = std.Thread.spawn(.{}, streamPumpMain, .{self}) catch null;
    }

    fn stopPumpThread(self: *RaylibAudioBackend) void {
        const thread = self.pump_thread orelse return;
        {
            self.stream_mutex.lockUncancelable(self.io);
            defer self.stream_mutex.unlock(self.io);
            self.pump_stop = true;
            self.stream_cond.broadcast(self.io);
        }
        thread.join();
        self.pump_thread = null;
    }

    fn streamPumpMain(self: *RaylibAudioBackend) void {
        self.stream_mutex.lockUncancelable(self.io);
        defer self.stream_mutex.unlock(self.io);

        while (!self.pump_stop) {
            const any_active = self.pumpStreamsLocked();
            if (self.pump_stop) break;

            if (any_active) {
                self.stream_cond.waitTimeout(self.io, &self.stream_mutex, .{
                    .duration = .{
                        .raw = .fromMilliseconds(PUMP_INTERVAL_MS),
                        .clock = .awake,
                    },
                }) catch {};
            } else {
                self.stream_cond.waitUncancelable(self.io, &self.stream_mutex);
            }
        }
    }

    fn pumpStreamsLocked(self: *RaylibAudioBackend) bool {
        var any_active = false;
        var sit = self.streams.valueIterator();
        while (sit.next()) |entry| {
            switch (entry.kind) {
                .music => |music| {
                    if (rl.IsMusicStreamPlaying(music)) {
                        rl.UpdateMusicStream(music);
                        any_active = true;
                    }
                },
                .procedural => |*proc| {
                    if (!proc.playing) continue;
                    any_active = true;
                    var refills: u32 = 0;
                    while (refills < 4 and rl.IsAudioStreamProcessed(proc.stream)) : (refills += 1) {
                        @memset(proc.scratch, 0.0);
                        proc.desc.callback(proc.desc.userdata, proc.scratch, proc.desc.channels, proc.desc.sample_rate);
                        rl.UpdateAudioStream(proc.stream, proc.scratch.ptr, @intCast(proc.desc.buffer_frames));
                    }
                },
            }
        }
        return any_active;
    }

    // ------------------------------------------------------------------
    // Internal helpers
    // ------------------------------------------------------------------

    fn unloadSoundEntry(self: *RaylibAudioBackend, entry: *SoundEntry) void {
        if (entry.aliases.len == 0) return;
        // Unload aliases first, then the owning base sound at index 0.
        var i: usize = entry.aliases.len;
        while (i > 1) {
            i -= 1;
            if (self.device_ready) {
                rl.StopSound(entry.aliases[i].sound);
                rl.UnloadSoundAlias(entry.aliases[i].sound);
            }
        }
        if (self.device_ready) {
            rl.StopSound(entry.aliases[0].sound);
            rl.UnloadSound(entry.aliases[0].sound);
        }
        self.allocator.free(entry.aliases);
        entry.aliases = &.{};
    }

    fn unloadStreamEntry(self: *RaylibAudioBackend, entry: *StreamEntry) void {
        switch (entry.kind) {
            .music => |music| {
                if (self.device_ready) {
                    rl.StopMusicStream(music);
                    rl.UnloadMusicStream(music);
                }
            },
            .procedural => |*proc| {
                if (self.device_ready) {
                    rl.StopAudioStream(proc.stream);
                    rl.UnloadAudioStream(proc.stream);
                }
                self.allocator.free(proc.scratch);
                proc.scratch = &.{};
                proc.playing = false;
            },
        }
    }
};

fn applySoundParams(sound: rl.Sound, params: BackendVoiceParams) void {
    rl.SetSoundVolume(sound, std.math.clamp(params.volume, 0.0, 2.0));
    rl.SetSoundPitch(sound, std.math.clamp(params.pitch, 0.1, 4.0));
    // Raylib 6.2 uses standard [-1.0 left, 0.0 center, +1.0 right] pan range.
    rl.SetSoundPan(sound, std.math.clamp(params.pan, -1.0, 1.0));
}

fn applyMusicParams(music: rl.Music, params: BackendVoiceParams) void {
    rl.SetMusicVolume(music, std.math.clamp(params.volume, 0.0, 2.0));
    rl.SetMusicPitch(music, std.math.clamp(params.pitch, 0.1, 4.0));
    rl.SetMusicPan(music, std.math.clamp(params.pan, -1.0, 1.0));
}

fn applyAudioStreamParams(stream: rl.AudioStream, params: BackendVoiceParams) void {
    rl.SetAudioStreamVolume(stream, std.math.clamp(params.volume, 0.0, 2.0));
    rl.SetAudioStreamPitch(stream, std.math.clamp(params.pitch, 0.1, 4.0));
    rl.SetAudioStreamPan(stream, std.math.clamp(params.pan, -1.0, 1.0));
}

comptime {
    zaudio.verifyBackend(RaylibAudioBackend);
}

// ====================================================================
// TESTS
// ====================================================================

const testing = std.testing;

test "RaylibAudioBackend degrades safely in no-device mode with zero leaks" {
    var backend = RaylibAudioBackend.initNoDevice(testing.allocator, testing.io);
    defer backend.deinit();

    try testing.expect(!backend.isDeviceReady());
    try testing.expect(!backend.isPumpThreadRunning());
    var buf = try zaudio.PcmBuffer.init(testing.allocator, 44100, 1, 0.05);
    defer buf.deinit(testing.allocator);
    buf.addTone(.{ .waveform = .sine, .freq = zaudio.FreqSweep.constant(440.0), .duration_sec = 0.05 });

    const s = try backend.createSound(.{ .pcm = buf.toPcmData() }, 3);
    try testing.expect(!s.isValid());
    const v = backend.playSound(s, .{});
    try testing.expect(!v.isValid());
    backend.updateVoice(v, .{ .volume = 0.5 });
    backend.stopVoice(v);
    try testing.expect(!backend.isVoicePlaying(v));

    const cb = struct {
        fn gen(_: ?*anyopaque, out: []f32, _: u16, _: u32) void {
            @memset(out, 0.0);
        }
    }.gen;
    const st = try backend.createStream(.{ .procedural = .{ .callback = cb } }, true);
    try testing.expect(!st.isValid());
    backend.playStream(st, .{});
    backend.update(0.016);
    backend.stopStream(st);
    backend.destroyStream(st);
    backend.destroySound(s);
    try testing.expectEqual(@as(usize, 0), backend.liveResourceCount());
}

test "RaylibAudioBackend loads .pcm, .encoded_bytes, .file, and .procedural sources cleanly" {
    rl.SetTraceLogLevel(rl.LOG_ERROR);
    defer rl.SetTraceLogLevel(rl.LOG_INFO);

    var backend = RaylibAudioBackend.init(testing.allocator, testing.io);
    defer backend.deinit();

    // Synthesize a clean test tone and encode it as WAV bytes + a temp WAV file on disk.
    var pcm_buf = try zaudio.PcmBuffer.init(testing.allocator, 44100, 1, 0.06);
    defer pcm_buf.deinit(testing.allocator);
    pcm_buf.addTone(.{
        .waveform = .sine,
        .freq = .{ .start_hz = 660.0, .end_hz = 330.0 },
        .duration_sec = 0.06,
        .gain = 0.25,
    });
    pcm_buf.normalize(0.25);

    const wav_bytes = try pcm_buf.encodeWavI16(testing.allocator);
    defer testing.allocator.free(wav_bytes);

    const wav_path: [:0]const u8 = "/tmp/zaudio_raylib_backend_test.wav";
    {
        var file = try std.Io.Dir.createFileAbsolute(testing.io, wav_path, .{ .truncate = true });
        defer file.close(testing.io);
        var wbuf: [4096]u8 = undefined;
        var writer = file.writer(testing.io, &wbuf);
        try writer.interface.writeAll(wav_bytes);
        try writer.interface.flush();
    }
    defer std.Io.Dir.deleteFileAbsolute(testing.io, wav_path) catch {};

    const cb = struct {
        fn gen(_: ?*anyopaque, out: []f32, _: u16, _: u32) void {
            @memset(out, 0.0);
        }
    }.gen;

    const s_pcm = try backend.createSound(.{ .pcm = pcm_buf.toPcmData() }, 3);
    const s_mem = try backend.createSound(.{ .encoded_bytes = .{ .format = .wav, .data = wav_bytes } }, 2);
    const s_file = try backend.createSound(.{ .file = wav_path }, 2);
    const st_mem = try backend.createStream(.{ .encoded_bytes = .{ .format = .wav, .data = wav_bytes } }, true);
    const st_file = try backend.createStream(.{ .file = wav_path }, true);
    const st_proc = try backend.createStream(.{ .procedural = .{
        .sample_rate = 44100,
        .channels = 2,
        .buffer_frames = 1024,
        .callback = cb,
    } }, true);

    if (backend.isDeviceReady()) {
        try testing.expect(s_pcm.isValid());
        try testing.expect(s_mem.isValid());
        try testing.expect(s_file.isValid());
        try testing.expect(st_mem.isValid());
        try testing.expect(st_file.isValid());
        try testing.expect(st_proc.isValid());
        try testing.expectEqual(@as(usize, 6), backend.liveResourceCount());

        // Exercise polyphonic alias playback at zero volume so tests stay silent.
        const v1 = backend.playSound(s_pcm, .{ .volume = 0.0, .pitch = 1.0, .pan = -0.5 });
        const v2 = backend.playSound(s_pcm, .{ .volume = 0.0, .pitch = 1.2, .pan = 0.5 });
        try testing.expect(v1.isValid());
        try testing.expect(v2.isValid());
        try testing.expect(v1 != v2);

        backend.playStream(st_mem, .{ .volume = 0.0 });
        backend.playStream(st_file, .{ .volume = 0.0 });
        backend.playStream(st_proc, .{ .volume = 0.0 });
        backend.update(0.016);

        backend.stopVoice(v1);
        backend.stopVoice(v2);
        backend.stopStream(st_mem);
        backend.stopStream(st_file);
        backend.stopStream(st_proc);
    }

    backend.destroyStream(st_proc);
    backend.destroyStream(st_file);
    backend.destroyStream(st_mem);
    backend.destroySound(s_file);
    backend.destroySound(s_mem);
    backend.destroySound(s_pcm);
    try testing.expectEqual(@as(usize, 0), backend.liveResourceCount());
}

test "RaylibAudioBackend pumps procedural streams on a background thread without main-thread update calls" {
    rl.SetTraceLogLevel(rl.LOG_ERROR);
    defer rl.SetTraceLogLevel(rl.LOG_INFO);

    var backend = RaylibAudioBackend.init(testing.allocator, testing.io);
    defer backend.deinit();

    if (!backend.isDeviceReady()) return;

    const Probe = struct {
        main_tid: std.Thread.Id,
        total_calls: std.atomic.Value(u32) = .init(0),
        bg_calls: std.atomic.Value(u32) = .init(0),

        fn cb(userdata: ?*anyopaque, out: []f32, _: u16, _: u32) void {
            const self: *@This() = @ptrCast(@alignCast(userdata.?));
            @memset(out, 0.0);
            _ = self.total_calls.fetchAdd(1, .monotonic);
            if (std.Thread.getCurrentId() != self.main_tid) {
                _ = self.bg_calls.fetchAdd(1, .monotonic);
            }
        }
    };

    var probe: Probe = .{ .main_tid = std.Thread.getCurrentId() };
    const st = try backend.createStream(.{ .procedural = .{
        .sample_rate = 44100,
        .channels = 2,
        .buffer_frames = 512,
        .callback = Probe.cb,
        .userdata = &probe,
    } }, true);
    try testing.expect(st.isValid());
    try testing.expect(!backend.isPumpThreadRunning());

    backend.playStream(st, .{ .volume = 0.0 });
    try testing.expect(backend.isPumpThreadRunning());

    // Simulate a ~120 ms main-thread stall with ZERO `backend.update()` calls.
    // The background pump thread must refill the stream off the main thread.
    std.Io.sleep(testing.io, .fromMilliseconds(120), .awake) catch {};

    const total = probe.total_calls.load(.monotonic);
    const bg = probe.bg_calls.load(.monotonic);
    try testing.expect(total >= 2);
    try testing.expect(bg >= 1);

    backend.stopStream(st);
    backend.destroyStream(st);
    try testing.expectEqual(@as(usize, 0), backend.liveResourceCount());
}
