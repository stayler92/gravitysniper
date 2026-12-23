//! High-level `AudioEngine(Schema, Backend)` unifying schema resources,
//! hierarchical bus mixing, fixed-capacity voice scheduling, stream crossfades,
//! and live parameter modulation with zero steady-state heap allocations.

const std = @import("std");
const types = @import("types.zig");
const sources = @import("sources.zig");
const backend_mod = @import("backend.zig");
const mixer_mod = @import("mixer.zig");
const voices_mod = @import("voices.zig");

pub const VoiceHandle = types.VoiceHandle;
pub const PlayOpts = types.PlayOpts;
pub const StreamPlayOpts = types.StreamPlayOpts;
pub const SoundSource = sources.SoundSource;
pub const StreamSource = sources.StreamSource;
pub const BackendVoiceParams = backend_mod.BackendVoiceParams;
pub const BusMixer = mixer_mod.BusMixer;
pub const StreamState = mixer_mod.StreamState;
pub const VoicePool = voices_mod.VoicePool;

pub const DEFAULT_MAX_VOICES: usize = 64;

/// Deterministic splitmix/xorshift PRNG for organic pitch/gain jitter without heap state.
const JitterRng = struct {
    state: u64,

    fn init(seed: u64) JitterRng {
        return .{ .state = if (seed == 0) 0x9E37_79B9_7F4A_7C15 else seed };
    }

    fn nextU64(self: *JitterRng) u64 {
        var x = self.state;
        x ^= x >> 12;
        x ^= x << 25;
        x ^= x >> 27;
        self.state = x;
        return x *% 2685821657736338717;
    }

    /// Returns a deterministic float in `[-1.0, 1.0]`.
    fn nextSigned(self: *JitterRng) f32 {
        const u: u32 = @truncate(self.nextU64() >> 40); // 24-bit mantissa precision
        const norm: f32 = @as(f32, @floatFromInt(u)) / @as(f32, @floatFromInt((@as(u32, 1) << 24) - 1));
        return norm * 2.0 - 1.0;
    }
};

pub fn AudioEngine(comptime AudioSchema: type, comptime Backend: type) type {
    return AudioEngineEx(AudioSchema, Backend, DEFAULT_MAX_VOICES);
}

pub fn AudioEngineEx(
    comptime AudioSchema: type,
    comptime Backend: type,
    comptime max_voices: usize,
) type {
    comptime {
        if (!@hasDecl(AudioSchema, "is_zaudio_schema")) {
            @compileError("zaudio.AudioEngine expects a zaudio.Schema type");
        }
        backend_mod.verifyBackend(Backend);
    }

    return struct {
        const Self = @This();

        pub const Schema = AudioSchema;
        pub const BackendType = Backend;
        pub const BusId = AudioSchema.BusId;
        pub const SoundId = AudioSchema.SoundId;
        pub const StreamId = AudioSchema.StreamId;

        backend: *Backend,
        resources: AudioSchema.Resources,
        mixer: BusMixer(AudioSchema),
        voices: VoicePool(max_voices) = .{},
        streams: [AudioSchema.stream_count]StreamState = @splat(.{}),
        sound_last_play_sec: [AudioSchema.sound_count]f64 = @splat(-std.math.inf(f64)),
        elapsed_sec: f64 = 0.0,
        rng: JitterRng,

        pub fn init(backend: *Backend, init_desc: AudioSchema.InitDesc) !Self {
            const resources = try AudioSchema.Resources.init(backend, init_desc);
            return .{
                .backend = backend,
                .resources = resources,
                .mixer = BusMixer(AudioSchema).init(),
                .rng = JitterRng.init(init_desc.prng_seed),
            };
        }

        pub fn deinit(self: *Self) void {
            // Stop active voices cleanly before releasing underlying sounds.
            for (&self.voices.slots, 0..) |*slot, i| {
                if (slot.active) {
                    if (slot.backend_voice.isValid()) {
                        self.backend.stopVoice(slot.backend_voice);
                    }
                    self.voices.releaseSlot(i);
                }
            }
            for (&self.streams) |*st| {
                st.resetStopped();
            }
            self.resources.deinit(self.backend);
        }

        pub fn isDeviceReady(self: *const Self) bool {
            return self.backend.isDeviceReady();
        }

        // ------------------------------------------------------------------
        // Runtime lazy loading & hot-swap replacement
        // ------------------------------------------------------------------

        pub fn loadSound(self: *Self, id: SoundId, source: SoundSource) !void {
            if (comptime AudioSchema.sound_count == 0) return;
            const sound_idx: u16 = @intCast(AudioSchema.soundIndex(id));
            // Stop active voices using this sound slot before swapping the backend handle.
            self.stopVoicesForSoundIndex(sound_idx);
            try self.resources.loadSound(self.backend, id, source);
        }

        pub fn unloadSound(self: *Self, id: SoundId) void {
            if (comptime AudioSchema.sound_count == 0) return;
            const sound_idx: u16 = @intCast(AudioSchema.soundIndex(id));
            self.stopVoicesForSoundIndex(sound_idx);
            self.resources.unloadSound(self.backend, id);
        }

        pub fn loadStream(self: *Self, id: StreamId, source: StreamSource) !void {
            if (comptime AudioSchema.stream_count == 0) return;
            const idx = AudioSchema.streamIndex(id);
            if (self.streams[idx].playing) {
                const h = self.resources.streamHandle(id);
                if (h.isValid()) self.backend.stopStream(h);
                self.streams[idx].resetStopped();
            }
            try self.resources.loadStream(self.backend, id, source);
        }

        pub fn unloadStream(self: *Self, id: StreamId) void {
            if (comptime AudioSchema.stream_count == 0) return;
            const idx = AudioSchema.streamIndex(id);
            self.streams[idx].resetStopped();
            self.resources.unloadStream(self.backend, id);
        }

        // ------------------------------------------------------------------
        // Bus mixing, mute, fades, and ducking
        // ------------------------------------------------------------------

        pub fn setBusGain(self: *Self, id: BusId, gain: f32) void {
            self.mixer.setBusGain(id, gain);
        }

        pub fn busGain(self: *const Self, id: BusId) f32 {
            return self.mixer.busGain(id);
        }

        pub fn busDuckGain(self: *const Self, id: BusId) f32 {
            return self.mixer.busDuckGain(id);
        }

        pub fn setBusMuted(self: *Self, id: BusId, muted: bool) void {
            self.mixer.setBusMuted(id, muted);
        }

        pub fn isBusMuted(self: *const Self, id: BusId) bool {
            return self.mixer.isBusMuted(id);
        }

        pub fn effectiveBusGain(self: *const Self, id: BusId) f32 {
            return self.mixer.effectiveGain(id);
        }

        pub fn fadeBus(self: *Self, id: BusId, target_duck_gain: f32, duration_sec: f32) void {
            self.mixer.fadeBus(id, target_duck_gain, duration_sec);
        }

        pub fn duckBus(self: *Self, id: BusId, target_duck_gain: f32, duration_sec: f32) void {
            self.mixer.duckBus(id, target_duck_gain, duration_sec);
        }

        // ------------------------------------------------------------------
        // Sound playback & live voice modulation
        // ------------------------------------------------------------------

        pub fn play(self: *Self, id: SoundId, opts: PlayOpts) VoiceHandle {
            if (comptime AudioSchema.sound_count == 0) return .invalid;
            if (!self.backend.isDeviceReady()) return .invalid;

            const sound_idx_usize = AudioSchema.soundIndex(id);
            const sound_idx: u16 = @intCast(sound_idx_usize);
            const sound_handle = self.resources.soundHandle(id);
            if (!sound_handle.isValid()) return .invalid;

            const sdesc = AudioSchema.sound_descs[sound_idx_usize];
            const bus_idx: u16 = @intCast(sdesc.bus_index);
            const bdesc = AudioSchema.bus_descs[sdesc.bus_index];

            // Per-sound cooldown window check
            if (sdesc.cooldown_sec > 0.0) {
                const delta = self.elapsed_sec - self.sound_last_play_sec[sound_idx_usize];
                if (delta < @as(f64, sdesc.cooldown_sec)) {
                    return .invalid;
                }
            }

            const incoming_priority: i16 = opts.priority orelse sdesc.priority;

            // Enforce per-sound polyphony cap, per-bus voice cap, and global pool cap.
            var target_slot: ?usize = null;

            if (self.voices.countForSound(sound_idx) >= sdesc.max_polyphony) {
                const victim = self.voices.findStealCandidate(sound_idx, null, incoming_priority) orelse
                    return .invalid;
                self.stealSlot(victim);
                target_slot = victim;
            } else if (self.voices.countForBus(bus_idx) >= bdesc.max_voices) {
                const victim = self.voices.findStealCandidate(null, bus_idx, incoming_priority) orelse
                    return .invalid;
                self.stealSlot(victim);
                target_slot = victim;
            } else if (self.voices.findFreeSlot()) |free_idx| {
                target_slot = free_idx;
            } else {
                const victim = self.voices.findStealCandidate(null, null, incoming_priority) orelse
                    return .invalid;
                self.stealSlot(victim);
                target_slot = victim;
            }

            // Deterministic pitch & gain jitter
            const pitch_mul: f32 = if (sdesc.pitch_jitter > 0.0)
                1.0 + self.rng.nextSigned() * sdesc.pitch_jitter
            else
                1.0;
            const gain_mul: f32 = if (sdesc.gain_jitter > 0.0)
                1.0 + self.rng.nextSigned() * sdesc.gain_jitter
            else
                1.0;

            const voice_gain = @max(0.0, (if (std.math.isFinite(opts.gain)) opts.gain else 1.0) * gain_mul);
            const voice_pitch = std.math.clamp(
                (if (std.math.isFinite(opts.pitch)) opts.pitch else 1.0) * pitch_mul,
                0.1,
                4.0,
            );
            const voice_pan = std.math.clamp(if (std.math.isFinite(opts.pan)) opts.pan else 0.0, -1.0, 1.0);

            const effective_vol = voice_gain * sdesc.default_gain * self.mixer.effectiveGainByIndex(sdesc.bus_index);
            const bvoice = self.backend.playSound(sound_handle, .{
                .volume = effective_vol,
                .pitch = voice_pitch,
                .pan = voice_pan,
                .looping = opts.looping,
            });
            if (!bvoice.isValid()) return .invalid;

            self.sound_last_play_sec[sound_idx_usize] = self.elapsed_sec;
            return self.voices.activateSlot(
                target_slot.?,
                sound_idx,
                bus_idx,
                bvoice,
                incoming_priority,
                voice_gain,
                voice_pitch,
                voice_pan,
                opts.looping,
            );
        }

        pub fn stopVoice(self: *Self, handle: VoiceHandle) void {
            const slot = self.voices.resolve(handle) orelse return;
            if (slot.backend_voice.isValid()) {
                self.backend.stopVoice(slot.backend_voice);
            }
            self.voices.releaseSlot(handle.index);
        }

        pub fn isVoiceActive(self: *const Self, handle: VoiceHandle) bool {
            return self.voices.resolveConst(handle) != null;
        }

        pub fn activeVoiceCount(self: *const Self) usize {
            return self.voices.activeCount();
        }

        pub fn setVoicePitch(self: *Self, handle: VoiceHandle, pitch: f32) void {
            const slot = self.voices.resolve(handle) orelse return;
            slot.pitch = std.math.clamp(if (std.math.isFinite(pitch)) pitch else 1.0, 0.1, 4.0);
            self.pushVoiceParams(slot);
        }

        pub fn setVoicePan(self: *Self, handle: VoiceHandle, pan: f32) void {
            const slot = self.voices.resolve(handle) orelse return;
            slot.pan = std.math.clamp(if (std.math.isFinite(pan)) pan else 0.0, -1.0, 1.0);
            self.pushVoiceParams(slot);
        }

        pub fn setVoiceGain(self: *Self, handle: VoiceHandle, gain: f32) void {
            const slot = self.voices.resolve(handle) orelse return;
            slot.gain = @max(0.0, if (std.math.isFinite(gain)) gain else 0.0);
            self.pushVoiceParams(slot);
        }

        /// Stops all active voices belonging to `bus` or any descendant bus.
        pub fn stopBus(self: *Self, bus: BusId) void {
            const ancestor_idx = AudioSchema.busIndex(bus);
            for (&self.voices.slots, 0..) |*slot, i| {
                if (!slot.active) continue;
                if (AudioSchema.isBusOrDescendant(slot.bus_idx, ancestor_idx)) {
                    if (slot.backend_voice.isValid()) {
                        self.backend.stopVoice(slot.backend_voice);
                    }
                    self.voices.releaseSlot(i);
                }
            }
        }

        // ------------------------------------------------------------------
        // Stream playback & crossfading
        // ------------------------------------------------------------------

        pub fn playStream(self: *Self, id: StreamId, opts: StreamPlayOpts) void {
            if (comptime AudioSchema.stream_count == 0) return;
            if (!self.backend.isDeviceReady()) return;

            const idx = AudioSchema.streamIndex(id);
            const handle = self.resources.streamHandle(id);
            if (!handle.isValid()) return;

            var st = &self.streams[idx];
            st.base_gain = @max(0.0, if (std.math.isFinite(opts.gain)) opts.gain else 1.0);
            st.pitch = std.math.clamp(if (std.math.isFinite(opts.pitch)) opts.pitch else 1.0, 0.1, 4.0);
            st.pan = std.math.clamp(if (std.math.isFinite(opts.pan)) opts.pan else 0.0, -1.0, 1.0);

            const need_start = !st.playing or opts.restart;
            if (need_start) {
                if (opts.fade_in_sec > 0.0) {
                    st.fade_gain = 0.0;
                    _ = st.startFade(1.0, opts.fade_in_sec, false);
                } else {
                    st.fade_gain = 1.0;
                    _ = st.startFade(1.0, 0.0, false);
                }
                st.playing = true;
                self.backend.playStream(handle, self.computeStreamParams(idx));
            } else {
                _ = st.startFade(1.0, opts.fade_in_sec, false);
                self.backend.updateStream(handle, self.computeStreamParams(idx));
            }
        }

        pub fn stopStream(self: *Self, id: StreamId, fade_out_sec: f32) void {
            if (comptime AudioSchema.stream_count == 0) return;
            const idx = AudioSchema.streamIndex(id);
            const handle = self.resources.streamHandle(id);
            var st = &self.streams[idx];
            if (!st.playing) return;

            const step = st.startFade(0.0, fade_out_sec, true);
            if (step.should_stop) {
                if (handle.isValid()) self.backend.stopStream(handle);
                st.resetStopped();
            } else if (handle.isValid()) {
                self.backend.updateStream(handle, self.computeStreamParams(idx));
            }
        }

        /// Smoothly crossfades from `from` (stopping automatically when its fade hits 0)
        /// into `to` over `duration_sec`.
        pub fn crossfadeStreams(self: *Self, from: StreamId, to: StreamId, duration_sec: f32) void {
            if (comptime AudioSchema.stream_count == 0) return;
            if (from == to) {
                self.playStream(to, .{ .fade_in_sec = duration_sec });
                return;
            }
            self.stopStream(from, duration_sec);
            self.playStream(to, .{ .fade_in_sec = duration_sec });
        }

        pub fn isStreamPlaying(self: *const Self, id: StreamId) bool {
            if (comptime AudioSchema.stream_count == 0) return false;
            return self.streams[AudioSchema.streamIndex(id)].playing;
        }

        pub fn streamFadeGain(self: *const Self, id: StreamId) f32 {
            if (comptime AudioSchema.stream_count == 0) return 0.0;
            return self.streams[AudioSchema.streamIndex(id)].fade_gain;
        }

        // ------------------------------------------------------------------
        // Per-frame update (strictly allocation-free)
        // ------------------------------------------------------------------

        pub fn update(self: *Self, dt: f32) void {
            const safe_dt: f32 = if (std.math.isFinite(dt) and dt > 0.0) dt else 0.0;
            self.elapsed_sec += @as(f64, safe_dt);

            self.backend.update(safe_dt);

            // Reclaim finished voices.
            for (&self.voices.slots, 0..) |*slot, i| {
                if (!slot.active) continue;
                if (!self.backend.isVoicePlaying(slot.backend_voice)) {
                    self.voices.releaseSlot(i);
                }
            }

            // Advance bus fades & re-push active voice volumes when bus mix changes.
            const buses_changed = self.mixer.update(safe_dt);
            if (buses_changed) {
                for (&self.voices.slots) |*slot| {
                    if (!slot.active) continue;
                    self.pushVoiceParams(slot);
                }
            }

            // Advance stream fades & sync volumes / auto-stop at zero.
            if (comptime AudioSchema.stream_count > 0) {
                for (&self.streams, 0..) |*st, idx| {
                    if (!st.playing) continue;
                    const handle = self.resources.streams[idx];
                    if (!handle.isValid() or !self.backend.isStreamPlaying(handle)) {
                        st.resetStopped();
                        continue;
                    }
                    const step = st.updateFade(safe_dt);
                    if (step.should_stop) {
                        self.backend.stopStream(handle);
                        st.resetStopped();
                    } else if (step.changed or buses_changed) {
                        self.backend.updateStream(handle, self.computeStreamParams(idx));
                    }
                }
            }
        }

        // ------------------------------------------------------------------
        // Internal helpers
        // ------------------------------------------------------------------

        fn stealSlot(self: *Self, slot_idx: usize) void {
            const slot = &self.voices.slots[slot_idx];
            if (slot.active and slot.backend_voice.isValid()) {
                self.backend.stopVoice(slot.backend_voice);
            }
            self.voices.releaseSlot(slot_idx);
        }

        fn stopVoicesForSoundIndex(self: *Self, sound_idx: u16) void {
            for (&self.voices.slots, 0..) |*slot, i| {
                if (!slot.active or slot.sound_idx != sound_idx) continue;
                if (slot.backend_voice.isValid()) {
                    self.backend.stopVoice(slot.backend_voice);
                }
                self.voices.releaseSlot(i);
            }
        }

        fn pushVoiceParams(self: *Self, slot: *const voices_mod.VoiceSlot) void {
            if (!slot.backend_voice.isValid()) return;
            const sdesc = AudioSchema.sound_descs[slot.sound_idx];
            const vol = slot.gain * sdesc.default_gain * self.mixer.effectiveGainByIndex(sdesc.bus_index);
            self.backend.updateVoice(slot.backend_voice, .{
                .volume = vol,
                .pitch = slot.pitch,
                .pan = slot.pan,
                .looping = slot.looping,
            });
        }

        fn computeStreamParams(self: *const Self, idx: usize) BackendVoiceParams {
            const st = self.streams[idx];
            const sdesc = AudioSchema.stream_descs[idx];
            const vol = st.base_gain * st.fade_gain * sdesc.default_gain * self.mixer.effectiveGainByIndex(sdesc.bus_index);
            return .{
                .volume = vol,
                .pitch = st.pitch,
                .pan = st.pan,
                .looping = sdesc.looping,
            };
        }
    };
}

// ====================================================================
// TESTS
// ====================================================================

test "AudioEngine bus fades, ancestor mute, and stream crossfade auto-stop" {
    const schema_mod = @import("schema.zig");
    const NullBackend = @import("null_backend.zig").NullBackend;

    const TestSchema = schema_mod.Schema(.{
        .buses = .{
            .sfx = .{ .parent = .master, .max_voices = 8 },
            .ui = .{ .parent = .sfx, .max_voices = 4 },
            .music = .{ .parent = .master, .max_voices = 4 },
        },
        .sounds = .{
            .ping = .{ .bus = .ui, .default_gain = 1.0 },
        },
        .streams = .{
            .bgm_a = .{ .bus = .music, .looping = true, .default_gain = 1.0 },
            .bgm_b = .{ .bus = .music, .looping = true, .default_gain = 1.0 },
        },
    });

    var nb = NullBackend.init(std.testing.allocator);
    defer nb.deinit();

    var engine = try AudioEngine(TestSchema, NullBackend).init(&nb, .{
        .sounds = .{ .ping = .{ .file = "ui/ping.wav" } },
        .streams = .{
            .bgm_a = .{ .file = "music/a.ogg" },
            .bgm_b = .{ .file = "music/b.ogg" },
        },
    });
    defer engine.deinit();

    engine.setBusGain(.master, 0.5);
    engine.setBusGain(.sfx, 0.8);
    engine.setBusGain(.ui, 0.5);
    const v = engine.play(.ping, .{ .looping = true });
    try std.testing.expect(v.isValid());
    try std.testing.expectApproxEqAbs(@as(f32, 0.2), nb.last_played_voice_params.?.volume, 1e-5);

    // Muting .sfx pushes 0.0 volume to active .ui voice on next update
    engine.setBusMuted(.sfx, true);
    engine.update(0.016);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), nb.last_updated_voice_params.?.volume, 1e-6);

    // Unmuting restores 0.2 volume
    engine.setBusMuted(.sfx, false);
    engine.update(0.016);
    try std.testing.expectApproxEqAbs(@as(f32, 0.2), nb.last_updated_voice_params.?.volume, 1e-5);

    // Stream crossfade from bgm_a -> bgm_b over 0.5s
    engine.playStream(.bgm_a, .{});
    try std.testing.expect(engine.isStreamPlaying(.bgm_a));
    try std.testing.expect(!engine.isStreamPlaying(.bgm_b));

    engine.crossfadeStreams(.bgm_a, .bgm_b, 0.5);
    try std.testing.expect(engine.isStreamPlaying(.bgm_a));
    try std.testing.expect(engine.isStreamPlaying(.bgm_b));

    // Halfway through crossfade
    engine.update(0.25);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), engine.streamFadeGain(.bgm_a), 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), engine.streamFadeGain(.bgm_b), 1e-4);
    try std.testing.expect(engine.isStreamPlaying(.bgm_a));
    try std.testing.expect(engine.isStreamPlaying(.bgm_b));

    // Completion: bgm_a stops automatically, bgm_b reaches 1.0
    engine.update(0.25);
    try std.testing.expect(!engine.isStreamPlaying(.bgm_a));
    try std.testing.expect(!nb.isStreamPlaying(engine.resources.streamHandle(.bgm_a)));
    try std.testing.expect(engine.isStreamPlaying(.bgm_b));
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), engine.streamFadeGain(.bgm_b), 1e-5);
}

test "AudioEngine enforces cooldowns, polyphony stealing, stale handle safety, jitter, and hot-swap" {
    const schema_mod = @import("schema.zig");
    const NullBackend = @import("null_backend.zig").NullBackend;

    const TestSchema = schema_mod.Schema(.{
        .buses = .{
            .sfx = .{ .parent = .master, .max_voices = 2 },
        },
        .sounds = .{
            .rapid = .{ .bus = .sfx, .max_polyphony = 4, .cooldown_sec = 0.05, .pitch_jitter = 0.1, .priority = 1 },
            .low_prio = .{ .bus = .sfx, .max_polyphony = 2, .priority = 1 },
            .high_prio = .{ .bus = .sfx, .max_polyphony = 2, .priority = 10 },
            .lazy_slot = .{ .bus = .sfx, .max_polyphony = 2, .priority = 5 },
        },
    });

    var nb = NullBackend.init(std.testing.allocator);
    defer nb.deinit();

    var engine = try AudioEngine(TestSchema, NullBackend).init(&nb, .{
        .sounds = .{
            .rapid = .{ .file = "rapid.wav" },
            .low_prio = .{ .file = "low.wav" },
            .high_prio = .{ .file = "high.wav" },
        },
        .prng_seed = 42,
    });
    defer engine.deinit();

    // Unloaded slot returns invalid handle safely
    try std.testing.expect(!engine.play(.lazy_slot, .{}).isValid());

    // Cooldown suppression: second trigger within 0.05s is suppressed
    const r1 = engine.play(.rapid, .{});
    try std.testing.expect(r1.isValid());
    const p1 = nb.last_played_voice_params.?.pitch;
    try std.testing.expect(p1 >= 0.9 and p1 <= 1.1);

    engine.update(0.02);
    const r_suppressed = engine.play(.rapid, .{});
    try std.testing.expect(!r_suppressed.isValid());

    // After cooldown expires, trigger succeeds with deterministic jitter
    engine.update(0.04);
    const r2 = engine.play(.rapid, .{});
    try std.testing.expect(r2.isValid());
    engine.stopVoice(r1);
    engine.stopVoice(r2);

    // Priority-based voice stealing when bus max_voices = 2 is full
    const low1 = engine.play(.low_prio, .{ .looping = true });
    const low2 = engine.play(.low_prio, .{ .looping = true });
    try std.testing.expect(low1.isValid() and low2.isValid());
    try std.testing.expectEqual(@as(usize, 2), engine.activeVoiceCount());

    // Higher priority sound steals oldest low-priority voice (low1)
    const high1 = engine.play(.high_prio, .{ .looping = true });
    try std.testing.expect(high1.isValid());
    try std.testing.expect(!engine.isVoiceActive(low1));
    try std.testing.expect(engine.isVoiceActive(low2));
    try std.testing.expect(engine.isVoiceActive(high1));

    // Stale handle (low1) must NOT affect recycled slot (high1)
    engine.setVoicePitch(low1, 0.25);
    engine.stopVoice(low1);
    try std.testing.expect(engine.isVoiceActive(high1));

    // Fill bus with two high-priority voices; low-priority trigger must be dropped
    const high2 = engine.play(.high_prio, .{ .looping = true });
    try std.testing.expect(high2.isValid());
    try std.testing.expect(!engine.isVoiceActive(low2));
    const dropped = engine.play(.low_prio, .{ .looping = true });
    try std.testing.expect(!dropped.isValid());

    // Live parameter modulation on active handle
    engine.setVoicePitch(high1, 1.75);
    try std.testing.expectApproxEqAbs(@as(f32, 1.75), nb.last_updated_voice_params.?.pitch, 1e-5);
    engine.setVoicePan(high1, -0.8);
    try std.testing.expectApproxEqAbs(@as(f32, -0.8), nb.last_updated_voice_params.?.pan, 1e-5);

    // Lazy load + hot-swap replacement stops active voices on that sound cleanly with zero leaks
    engine.stopBus(.sfx);
    try std.testing.expectEqual(@as(usize, 0), engine.activeVoiceCount());

    try engine.loadSound(.lazy_slot, .{ .file = "a.wav" });
    const lv = engine.play(.lazy_slot, .{ .looping = true });
    try std.testing.expect(engine.isVoiceActive(lv));

    try engine.loadSound(.lazy_slot, .{ .file = "b.wav" });
    try std.testing.expect(!engine.isVoiceActive(lv));
    engine.unloadSound(.lazy_slot);
    try std.testing.expect(!engine.play(.lazy_slot, .{}).isValid());

    try std.testing.expectEqual(@as(u32, 0), nb.invalid_handle_uses);
}
