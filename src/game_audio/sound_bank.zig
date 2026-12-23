//! Pure-Zig procedural Tron Grid SFX sound bank and real-time procedural
//! ambient/grid-pulse music generator built on `zaudio.synth`.
//!
//! Zero external audio files are required for v1; any sound or stream slot can
//! be swapped to `.file` or `.encoded_bytes` later via `GameAudioSchema.InitDesc`
//! or `AudioEngine.loadSound` / `loadStream` without changing director logic.

const std = @import("std");
const zaudio = @import("zaudio");
const schema_mod = @import("schema.zig");

pub const GameAudioSchema = schema_mod.GameAudioSchema;
pub const SoundId = GameAudioSchema.SoundId;

pub const SAMPLE_RATE: u32 = 44100;
pub const MUSIC_BUFFER_FRAMES: u32 = 2048;

pub const MusicMood = enum {
    title,
    play,
};

/// Real-time stateful procedural Tron synth pumped on the main thread via
/// `StreamSource.procedural`. Strictly allocation-free per callback invocation.
pub const TronMusicSynth = struct {
    mood: MusicMood,
    sample_index: u64 = 0,
    pad_phase_a: f32 = 0.0,
    pad_phase_b: f32 = 0.0,
    pad_phase_c: f32 = 0.0,
    bass_phase: f32 = 0.0,
    arp_phase: f32 = 0.0,
    lp_left: f32 = 0.0,
    lp_right: f32 = 0.0,
    rng: zaudio.synth.SynthRng = zaudio.synth.SynthRng.init(0x5452_4F4E_4247_4D01),

    pub fn init(mood: MusicMood) TronMusicSynth {
        return .{
            .mood = mood,
            .rng = zaudio.synth.SynthRng.init(if (mood == .title) 0x5452_4F4E_0001 else 0x5452_4F4E_0002),
        };
    }

    pub fn streamDesc(self: *TronMusicSynth) zaudio.ProceduralStreamDesc {
        return .{
            .sample_rate = SAMPLE_RATE,
            .channels = 2,
            .buffer_frames = MUSIC_BUFFER_FRAMES,
            .callback = fillCallback,
            .userdata = self,
        };
    }

    pub fn fillCallback(userdata: ?*anyopaque, out_samples: []f32, channels: u16, sample_rate: u32) void {
        const self: *TronMusicSynth = @ptrCast(@alignCast(userdata.?));
        self.render(out_samples, channels, sample_rate);
    }

    pub fn render(self: *TronMusicSynth, out_samples: []f32, channels: u16, sample_rate: u32) void {
        const ch: usize = @max(channels, 1);
        const frames = out_samples.len / ch;
        const sr: f32 = @floatFromInt(@max(sample_rate, 1));
        const inv_sr = 1.0 / sr;

        // D-minor Tron harmonic progression (4 bars: Dm -> F -> Gm -> C/Bb)
        const bass_roots = [_]f32{ 73.42, 87.31, 98.00, 65.41 }; // D2, F2, G2, C2
        const pad_thirds = [_]f32{ 174.61, 220.00, 233.08, 196.00 }; // F3, A3, Bb3, G3
        const pad_fifths = [_]f32{ 220.00, 261.63, 293.66, 261.63 }; // A3, C4, D4, C4
        const arp_notes = [_]f32{ 293.66, 349.23, 440.00, 523.25, 587.33, 523.25, 440.00, 349.23 };

        const bpm: f32 = if (self.mood == .title) 82.0 else 112.0;
        const step_sec: f32 = 60.0 / (bpm * 4.0); // 16th-note duration

        for (0..frames) |f| {
            const t: f32 = @as(f32, @floatFromInt(self.sample_index)) * inv_sr;
            self.sample_index += 1;

            const step_total: u64 = @intFromFloat(@floor(t / step_sec));
            const step_in_bar: usize = @intCast(step_total % 16);
            const bar_idx: usize = @intCast((step_total / 16) % 4);
            const step_frac: f32 = (t / step_sec) - @floor(t / step_sec);

            const root_hz = bass_roots[bar_idx];
            const third_hz = pad_thirds[bar_idx];
            const fifth_hz = pad_fifths[bar_idx];

            // Advance pad oscillators (subtle stereo detune for lush Tron analog width)
            self.pad_phase_a = wrapPhase(self.pad_phase_a + (root_hz * 2.0) * inv_sr);
            self.pad_phase_b = wrapPhase(self.pad_phase_b + (third_hz * 1.003) * inv_sr);
            self.pad_phase_c = wrapPhase(self.pad_phase_c + (fifth_hz * 0.997) * inv_sr);

            const pad_a = zaudio.synth.evalWaveform(.saw, self.pad_phase_a, &self.rng);
            const pad_b = zaudio.synth.evalWaveform(.triangle, self.pad_phase_b, &self.rng);
            const pad_c = zaudio.synth.evalWaveform(.sine, self.pad_phase_c, &self.rng);

            // Slow breathing filter modulation
            const lfo = 0.5 + 0.5 * @sin(t * 0.35);

            var left: f32 = 0.0;
            var right: f32 = 0.0;

            if (self.mood == .title) {
                // Atmospheric dark Tron pad + slow resonant sub-pulse + sparse crystal arpeggio
                const sub_env = 0.55 + 0.45 * @sin(t * (bpm / 60.0) * std.math.pi);
                self.bass_phase = wrapPhase(self.bass_phase + root_hz * inv_sr);
                const sub = @sin(self.bass_phase * std.math.tau) * 0.32 * sub_env;

                const arp_idx: usize = @intCast((step_total / 2) % arp_notes.len);
                self.arp_phase = wrapPhase(self.arp_phase + arp_notes[arp_idx] * inv_sr);
                const arp_env = if ((step_total % 2) == 0) @exp(-step_frac * 3.8) else 0.0;
                const arp = @sin(self.arp_phase * std.math.tau) * 0.14 * arp_env;

                const raw_l = sub + (pad_a * 0.16 + pad_b * 0.18 + pad_c * 0.12) + arp * 0.85;
                const raw_r = sub + (pad_a * 0.14 + pad_b * 0.15 + pad_c * 0.16) + arp * 1.15;

                const alpha = 0.04 + 0.06 * lfo;
                self.lp_left += alpha * (raw_l - self.lp_left);
                self.lp_right += alpha * (raw_r - self.lp_right);
                left = self.lp_left;
                right = self.lp_right;
            } else {
                // Active gameplay: driving 16th-note Tron grid bass pulse + shimmer + crisp pulse ticks
                const bass_accent: f32 = if ((step_in_bar % 4) == 0) 1.0 else if ((step_in_bar % 2) == 0) 0.72 else 0.48;
                const bass_env = @exp(-step_frac * 5.2) * bass_accent;
                const bass_hz = if (step_in_bar == 14 or step_in_bar == 15) root_hz * 1.5 else root_hz;
                self.bass_phase = wrapPhase(self.bass_phase + bass_hz * inv_sr);
                const bass = (zaudio.synth.evalWaveform(.saw, self.bass_phase, &self.rng) * 0.55 +
                    @sin(self.bass_phase * std.math.tau) * 0.45) * 0.40 * bass_env;

                // Off-beat shimmering synth arpeggio
                const arp_idx: usize = @intCast((step_total + bar_idx) % arp_notes.len);
                self.arp_phase = wrapPhase(self.arp_phase + arp_notes[arp_idx] * inv_sr);
                const arp_env = @exp(-step_frac * 6.5);
                const arp = zaudio.synth.evalWaveform(.triangle, self.arp_phase, &self.rng) * 0.15 * arp_env;

                // Subtle rhythmic high-frequency pulse on off-beat 8ths
                const tick_env: f32 = if ((step_in_bar % 2) == 1) @exp(-step_frac * 28.0) else 0.0;
                const tick = self.rng.nextSigned() * 0.05 * tick_env;

                const raw_l = bass + (pad_a * 0.11 + pad_b * 0.12 + pad_c * 0.09) + arp * 1.15;
                const raw_r = bass + (pad_a * 0.09 + pad_b * 0.11 + pad_c * 0.12) + arp * 0.85;

                const alpha = 0.09 + 0.11 * lfo;
                self.lp_left += alpha * (raw_l - self.lp_left);
                self.lp_right += alpha * (raw_r - self.lp_right);
                left = self.lp_left + tick;
                right = self.lp_right - tick * 0.8;
            }

            left = std.math.clamp(left, -0.85, 0.85);
            right = std.math.clamp(right, -0.85, 0.85);

            const base = f * ch;
            out_samples[base] = left;
            if (ch >= 2) {
                out_samples[base + 1] = right;
            }
        }
    }
};

fn wrapPhase(p: f32) f32 {
    return if (p >= 1.0) p - @floor(p) else p;
}

/// Stable heap-allocated container holding the procedural music stream synthesizers
/// so their `userdata` pointers stay valid even if `GameAudio` is moved by value.
pub const MusicSynthPair = struct {
    title: TronMusicSynth,
    play: TronMusicSynth,

    pub fn init() MusicSynthPair {
        return .{
            .title = TronMusicSynth.init(.title),
            .play = TronMusicSynth.init(.play),
        };
    }
};

/// Owns all synthesized PCM buffers for `GameAudioSchema` during initialization.
/// Backends copy `.pcm` samples on `createSound`, so callers may `deinit` this bank
/// right after `AudioEngine.init` succeeds.
pub const ProceduralSoundBank = struct {
    buffers: [GameAudioSchema.sound_count]zaudio.PcmBuffer,

    pub fn init(allocator: std.mem.Allocator) !ProceduralSoundBank {
        var buffers: [GameAudioSchema.sound_count]zaudio.PcmBuffer = undefined;
        var built: usize = 0;
        errdefer {
            for (0..built) |i| buffers[i].deinit(allocator);
        }

        const sound_ids = std.enums.values(SoundId);
        for (sound_ids, 0..) |id, i| {
            buffers[i] = try synthesizeSound(allocator, id);
            built = i + 1;
        }
        return .{ .buffers = buffers };
    }

    pub fn deinit(self: *ProceduralSoundBank, allocator: std.mem.Allocator) void {
        for (&self.buffers) |*buf| {
            buf.deinit(allocator);
        }
    }

    pub fn initDesc(self: *const ProceduralSoundBank, music: *MusicSynthPair) GameAudioSchema.InitDesc {
        var sounds: GameAudioSchema.SoundsInit = .{};
        inline for (GameAudioSchema.sound_names, 0..) |sname, i| {
            @field(sounds, sname) = .{ .pcm = self.buffers[i].toPcmData() };
        }
        return .{
            .sounds = sounds,
            .streams = .{
                .bgm_title = .{ .procedural = music.title.streamDesc() },
                .bgm_play = .{ .procedural = music.play.streamDesc() },
            },
        };
    }
};

fn synthesizeSound(allocator: std.mem.Allocator, id: SoundId) !zaudio.PcmBuffer {
    return switch (id) {
        .shot_fire => blk: {
            var buf = try zaudio.PcmBuffer.init(allocator, SAMPLE_RATE, 1, 0.22);
            errdefer buf.deinit(allocator);
            // Punchy laser plasma sweep + crisp transient snap
            buf.addTone(.{
                .waveform = .saw,
                .freq = .{ .start_hz = 1150.0, .end_hz = 190.0, .curve = .exponential },
                .adsr = .{ .attack_sec = 0.003, .decay_sec = 0.06, .sustain_level = 0.25, .release_sec = 0.10 },
                .gain = 0.85,
                .duration_sec = 0.20,
                .lowpass_hz = 3400.0,
            });
            buf.addTone(.{
                .waveform = .sine,
                .freq = .{ .start_hz = 220.0, .end_hz = 65.0, .curve = .exponential },
                .adsr = .{ .attack_sec = 0.002, .decay_sec = 0.05, .sustain_level = 0.2, .release_sec = 0.08 },
                .gain = 0.65,
                .duration_sec = 0.16,
            });
            buf.addTone(.{
                .waveform = .noise,
                .freq = zaudio.FreqSweep.constant(1000.0),
                .adsr = .{ .attack_sec = 0.001, .decay_sec = 0.02, .sustain_level = 0.0, .release_sec = 0.015 },
                .gain = 0.4,
                .duration_sec = 0.04,
                .highpass_hz = 1800.0,
                .seed = 101,
            });
            buf.softClip(1.25);
            buf.normalize(0.88);
            break :blk buf;
        },
        .reflect_ping => blk: {
            var buf = try zaudio.PcmBuffer.init(allocator, SAMPLE_RATE, 1, 0.16);
            errdefer buf.deinit(allocator);
            // Crystalline Tron disc ricochet harmonic pair
            buf.addTone(.{
                .waveform = .triangle,
                .freq = .{ .start_hz = 1320.0, .end_hz = 1980.0, .curve = .exponential },
                .adsr = .{ .attack_sec = 0.002, .decay_sec = 0.05, .sustain_level = 0.25, .release_sec = 0.08 },
                .gain = 0.75,
                .duration_sec = 0.15,
            });
            buf.addTone(.{
                .waveform = .sine,
                .freq = .{ .start_hz = 2640.0, .end_hz = 2100.0, .curve = .linear },
                .adsr = .{ .attack_sec = 0.001, .decay_sec = 0.04, .sustain_level = 0.15, .release_sec = 0.06 },
                .gain = 0.45,
                .duration_sec = 0.12,
            });
            buf.normalize(0.82);
            break :blk buf;
        },
        .wormhole_warp => blk: {
            var buf = try zaudio.PcmBuffer.init(allocator, SAMPLE_RATE, 1, 0.28);
            errdefer buf.deinit(allocator);
            // Shimmering portal phase-shift up-and-down sweep
            buf.addTone(.{
                .waveform = .sine,
                .freq = .{ .start_hz = 320.0, .end_hz = 1280.0, .curve = .exponential },
                .adsr = .{ .attack_sec = 0.015, .decay_sec = 0.06, .sustain_level = 0.5, .release_sec = 0.08 },
                .gain = 0.7,
                .duration_sec = 0.18,
            });
            buf.addTone(.{
                .waveform = .triangle,
                .freq = .{ .start_hz = 1480.0, .end_hz = 520.0, .curve = .exponential },
                .adsr = .{ .attack_sec = 0.01, .decay_sec = 0.08, .sustain_level = 0.3, .release_sec = 0.10 },
                .gain = 0.6,
                .start_sec = 0.06,
                .duration_sec = 0.21,
            });
            buf.normalize(0.85);
            break :blk buf;
        },
        .impact_target => blk: {
            var buf = try zaudio.PcmBuffer.init(allocator, SAMPLE_RATE, 1, 0.36);
            errdefer buf.deinit(allocator);
            // Triumphant bright derezz harmonic burst (D5 + A5 + D6 + sub punch)
            buf.addTone(.{
                .waveform = .sine,
                .freq = .{ .start_hz = 180.0, .end_hz = 55.0, .curve = .exponential },
                .adsr = .{ .attack_sec = 0.002, .decay_sec = 0.08, .sustain_level = 0.2, .release_sec = 0.12 },
                .gain = 0.7,
                .duration_sec = 0.22,
            });
            buf.addTone(.{
                .waveform = .triangle,
                .freq = zaudio.FreqSweep.constant(587.33),
                .adsr = .{ .attack_sec = 0.004, .decay_sec = 0.09, .sustain_level = 0.4, .release_sec = 0.18 },
                .gain = 0.65,
                .duration_sec = 0.34,
            });
            buf.addTone(.{
                .waveform = .sine,
                .freq = zaudio.FreqSweep.constant(880.0),
                .adsr = .{ .attack_sec = 0.008, .decay_sec = 0.08, .sustain_level = 0.35, .release_sec = 0.18 },
                .gain = 0.55,
                .start_sec = 0.025,
                .duration_sec = 0.32,
            });
            buf.addTone(.{
                .waveform = .sine,
                .freq = zaudio.FreqSweep.constant(1174.66),
                .adsr = .{ .attack_sec = 0.01, .decay_sec = 0.10, .sustain_level = 0.25, .release_sec = 0.16 },
                .gain = 0.45,
                .start_sec = 0.05,
                .duration_sec = 0.30,
            });
            buf.normalize(0.92);
            break :blk buf;
        },
        .impact_block_hit => blk: {
            var buf = try zaudio.PcmBuffer.init(allocator, SAMPLE_RATE, 1, 0.14);
            errdefer buf.deinit(allocator);
            buf.addTone(.{
                .waveform = .square,
                .freq = .{ .start_hz = 280.0, .end_hz = 95.0, .curve = .exponential },
                .adsr = .{ .attack_sec = 0.002, .decay_sec = 0.04, .sustain_level = 0.15, .release_sec = 0.06 },
                .gain = 0.7,
                .duration_sec = 0.13,
                .lowpass_hz = 900.0,
            });
            buf.addTone(.{
                .waveform = .noise,
                .freq = zaudio.FreqSweep.constant(500.0),
                .adsr = .{ .attack_sec = 0.001, .decay_sec = 0.025, .sustain_level = 0.0, .release_sec = 0.02 },
                .gain = 0.45,
                .duration_sec = 0.05,
                .lowpass_hz = 1600.0,
                .seed = 202,
            });
            buf.normalize(0.80);
            break :blk buf;
        },
        .impact_block_break => blk: {
            var buf = try zaudio.PcmBuffer.init(allocator, SAMPLE_RATE, 1, 0.26);
            errdefer buf.deinit(allocator);
            // Digital derezz shatter crunch
            buf.addTone(.{
                .waveform = .saw,
                .freq = .{ .start_hz = 460.0, .end_hz = 75.0, .curve = .exponential },
                .adsr = .{ .attack_sec = 0.002, .decay_sec = 0.07, .sustain_level = 0.2, .release_sec = 0.12 },
                .gain = 0.8,
                .duration_sec = 0.24,
                .lowpass_hz = 2200.0,
            });
            buf.addTone(.{
                .waveform = .noise,
                .freq = zaudio.FreqSweep.constant(800.0),
                .adsr = .{ .attack_sec = 0.002, .decay_sec = 0.08, .sustain_level = 0.15, .release_sec = 0.10 },
                .gain = 0.7,
                .duration_sec = 0.22,
                .highpass_hz = 900.0,
                .seed = 303,
            });
            buf.softClip(1.3);
            buf.normalize(0.88);
            break :blk buf;
        },
        .impact_well => blk: {
            var buf = try zaudio.PcmBuffer.init(allocator, SAMPLE_RATE, 1, 0.34);
            errdefer buf.deinit(allocator);
            // Deep gravity singularity sub-bass collapse
            buf.addTone(.{
                .waveform = .sine,
                .freq = .{ .start_hz = 160.0, .end_hz = 38.0, .curve = .exponential },
                .adsr = .{ .attack_sec = 0.006, .decay_sec = 0.12, .sustain_level = 0.3, .release_sec = 0.16 },
                .gain = 0.95,
                .duration_sec = 0.33,
            });
            buf.addTone(.{
                .waveform = .saw,
                .freq = .{ .start_hz = 240.0, .end_hz = 48.0, .curve = .exponential },
                .adsr = .{ .attack_sec = 0.005, .decay_sec = 0.10, .sustain_level = 0.15, .release_sec = 0.14 },
                .gain = 0.5,
                .duration_sec = 0.28,
                .lowpass_hz = 420.0,
            });
            buf.softClip(1.2);
            buf.normalize(0.90);
            break :blk buf;
        },
        .impact_fizzle => blk: {
            var buf = try zaudio.PcmBuffer.init(allocator, SAMPLE_RATE, 1, 0.20);
            errdefer buf.deinit(allocator);
            buf.addTone(.{
                .waveform = .triangle,
                .freq = .{ .start_hz = 520.0, .end_hz = 160.0, .curve = .exponential },
                .adsr = .{ .attack_sec = 0.004, .decay_sec = 0.08, .sustain_level = 0.1, .release_sec = 0.10 },
                .gain = 0.65,
                .duration_sec = 0.19,
            });
            buf.normalize(0.70);
            break :blk buf;
        },
        .shot_abort => blk: {
            var buf = try zaudio.PcmBuffer.init(allocator, SAMPLE_RATE, 1, 0.12);
            errdefer buf.deinit(allocator);
            buf.addTone(.{
                .waveform = .triangle,
                .freq = .{ .start_hz = 480.0, .end_hz = 240.0, .curve = .linear },
                .adsr = .{ .attack_sec = 0.003, .decay_sec = 0.04, .sustain_level = 0.2, .release_sec = 0.05 },
                .gain = 0.65,
                .duration_sec = 0.11,
            });
            buf.normalize(0.68);
            break :blk buf;
        },
        .stage_ready => blk: {
            var buf = try zaudio.PcmBuffer.init(allocator, SAMPLE_RATE, 1, 0.22);
            errdefer buf.deinit(allocator);
            buf.addTone(.{
                .waveform = .sine,
                .freq = zaudio.FreqSweep.constant(440.0),
                .adsr = .{ .attack_sec = 0.005, .decay_sec = 0.04, .sustain_level = 0.3, .release_sec = 0.06 },
                .gain = 0.6,
                .duration_sec = 0.11,
            });
            buf.addTone(.{
                .waveform = .sine,
                .freq = zaudio.FreqSweep.constant(587.33),
                .adsr = .{ .attack_sec = 0.005, .decay_sec = 0.05, .sustain_level = 0.3, .release_sec = 0.08 },
                .gain = 0.7,
                .start_sec = 0.07,
                .duration_sec = 0.14,
            });
            buf.normalize(0.65);
            break :blk buf;
        },
        .flight_hum => blk: {
            // Seamlessly loopable integer-cycle harmonic hum (147 Hz * 0.5s ≈ 73.5 -> use 148 Hz for exact 74 cycles!)
            const dur: f32 = 0.5;
            var buf = try zaudio.PcmBuffer.init(allocator, SAMPLE_RATE, 1, dur);
            errdefer buf.deinit(allocator);
            const sr: f32 = @floatFromInt(SAMPLE_RATE);
            const n = buf.frame_count;
            for (0..n) |i| {
                const phase = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n));
                const s1 = @sin(phase * 74.0 * std.math.tau); // 148 Hz fundamental
                const s2 = @sin(phase * 148.0 * std.math.tau) * 0.42; // 296 Hz octave
                const s3 = @sin(phase * 222.0 * std.math.tau) * 0.22; // 444 Hz fifth
                const shimmer = 0.85 + 0.15 * @sin(phase * 4.0 * std.math.tau);
                buf.samples[i] = (s1 + s2 + s3) * 0.38 * shimmer;
            }
            _ = sr;
            buf.normalize(0.55);
            break :blk buf;
        },
        .stinger_hole_clear => blk: {
            var buf = try zaudio.PcmBuffer.init(allocator, SAMPLE_RATE, 1, 0.58);
            errdefer buf.deinit(allocator);
            const notes = [_]f32{ 587.33, 698.46, 880.00, 1174.66 }; // D5, F5, A5, D6
            for (notes, 0..) |hz, idx| {
                const start = @as(f32, @floatFromInt(idx)) * 0.085;
                buf.addTone(.{
                    .waveform = .triangle,
                    .freq = zaudio.FreqSweep.constant(hz),
                    .adsr = .{ .attack_sec = 0.006, .decay_sec = 0.08, .sustain_level = 0.45, .release_sec = 0.16 },
                    .gain = 0.65,
                    .start_sec = start,
                    .duration_sec = 0.28,
                });
                buf.addTone(.{
                    .waveform = .sine,
                    .freq = zaudio.FreqSweep.constant(hz * 0.5),
                    .adsr = .{ .attack_sec = 0.008, .decay_sec = 0.08, .sustain_level = 0.35, .release_sec = 0.16 },
                    .gain = 0.35,
                    .start_sec = start,
                    .duration_sec = 0.28,
                });
            }
            buf.normalize(0.88);
            break :blk buf;
        },
        .stinger_course_complete => blk: {
            var buf = try zaudio.PcmBuffer.init(allocator, SAMPLE_RATE, 1, 0.92);
            errdefer buf.deinit(allocator);
            const notes = [_]f32{ 440.00, 587.33, 698.46, 880.00, 1174.66 };
            for (notes, 0..) |hz, idx| {
                const start = @as(f32, @floatFromInt(idx)) * 0.10;
                const dur: f32 = if (idx + 1 == notes.len) 0.48 else 0.26;
                buf.addTone(.{
                    .waveform = .saw,
                    .freq = zaudio.FreqSweep.constant(hz),
                    .adsr = .{ .attack_sec = 0.01, .decay_sec = 0.08, .sustain_level = 0.45, .release_sec = 0.20 },
                    .gain = 0.50,
                    .start_sec = start,
                    .duration_sec = dur,
                    .lowpass_hz = 2800.0,
                });
                buf.addTone(.{
                    .waveform = .sine,
                    .freq = zaudio.FreqSweep.constant(hz * 0.5),
                    .adsr = .{ .attack_sec = 0.01, .decay_sec = 0.10, .sustain_level = 0.4, .release_sec = 0.22 },
                    .gain = 0.45,
                    .start_sec = start,
                    .duration_sec = dur,
                });
            }
            buf.normalize(0.92);
            break :blk buf;
        },
        .ui_focus => blk: {
            var buf = try zaudio.PcmBuffer.init(allocator, SAMPLE_RATE, 1, 0.045);
            errdefer buf.deinit(allocator);
            buf.addTone(.{
                .waveform = .sine,
                .freq = .{ .start_hz = 980.0, .end_hz = 1240.0, .curve = .linear },
                .adsr = .{ .attack_sec = 0.002, .decay_sec = 0.015, .sustain_level = 0.1, .release_sec = 0.02 },
                .gain = 0.65,
                .duration_sec = 0.042,
            });
            buf.normalize(0.55);
            break :blk buf;
        },
        .ui_confirm => blk: {
            var buf = try zaudio.PcmBuffer.init(allocator, SAMPLE_RATE, 1, 0.11);
            errdefer buf.deinit(allocator);
            buf.addTone(.{
                .waveform = .triangle,
                .freq = zaudio.FreqSweep.constant(660.0),
                .adsr = .{ .attack_sec = 0.002, .decay_sec = 0.025, .sustain_level = 0.2, .release_sec = 0.03 },
                .gain = 0.65,
                .duration_sec = 0.06,
            });
            buf.addTone(.{
                .waveform = .sine,
                .freq = zaudio.FreqSweep.constant(990.0),
                .adsr = .{ .attack_sec = 0.002, .decay_sec = 0.03, .sustain_level = 0.2, .release_sec = 0.04 },
                .gain = 0.70,
                .start_sec = 0.03,
                .duration_sec = 0.075,
            });
            buf.normalize(0.72);
            break :blk buf;
        },
        .ui_back => blk: {
            var buf = try zaudio.PcmBuffer.init(allocator, SAMPLE_RATE, 1, 0.095);
            errdefer buf.deinit(allocator);
            buf.addTone(.{
                .waveform = .triangle,
                .freq = .{ .start_hz = 620.0, .end_hz = 380.0, .curve = .exponential },
                .adsr = .{ .attack_sec = 0.002, .decay_sec = 0.035, .sustain_level = 0.15, .release_sec = 0.045 },
                .gain = 0.70,
                .duration_sec = 0.09,
            });
            buf.normalize(0.68);
            break :blk buf;
        },
    };
}

// ====================================================================
// TESTS
// ====================================================================

const testing = std.testing;

test "ProceduralSoundBank synthesizes valid finite non-empty PCM buffers for every GameAudioSchema sound" {
    var bank = try ProceduralSoundBank.init(testing.allocator);
    defer bank.deinit(testing.allocator);

    for (bank.buffers) |buf| {
        const pcm = buf.toPcmData();
        try testing.expect(pcm.isValid());
        try testing.expect(pcm.frameCount() > 0);

        var peak: f32 = 0.0;
        for (buf.samples) |s| {
            try testing.expect(std.math.isFinite(s));
            try testing.expect(s >= -1.0 and s <= 1.0);
            peak = @max(peak, @abs(s));
        }
        try testing.expect(peak > 0.05);
    }
}

test "TronMusicSynth renders finite bounded stereo frames for title and play moods" {
    var scratch: [MUSIC_BUFFER_FRAMES * 2]f32 = undefined;
    for ([_]MusicMood{ .title, .play }) |mood| {
        var synth = TronMusicSynth.init(mood);
        var peak: f32 = 0.0;
        for (0..4) |_| {
            @memset(&scratch, 0.0);
            synth.render(&scratch, 2, SAMPLE_RATE);
            for (scratch) |s| {
                try testing.expect(std.math.isFinite(s));
                try testing.expect(s >= -1.0 and s <= 1.0);
                peak = @max(peak, @abs(s));
            }
        }
        try testing.expect(peak > 0.02);
    }
}
