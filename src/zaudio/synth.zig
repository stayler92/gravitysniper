//! Pure-Zig procedural PCM synthesis toolkit for `zaudio`.
//!
//! Provides standard waveforms, ADSR envelopes, linear/exponential frequency
//! sweeps, one-pole low-pass and high-pass filters, a `PcmBuffer` builder that
//! exports directly to `SoundSource.pcm`, and a minimal 16-bit PCM WAV encoder
//! for self-contained `.encoded_bytes` / `.file` asset workflows and tests.

const std = @import("std");
const sources = @import("sources.zig");

pub const PcmData = sources.PcmData;

pub const Waveform = enum {
    sine,
    triangle,
    saw,
    square,
    noise,
};

pub const SynthRng = struct {
    state: u64,

    pub fn init(seed: u64) SynthRng {
        return .{ .state = if (seed == 0) 0xD1B5_4A32_D192_ED03 else seed };
    }

    pub fn nextSigned(self: *SynthRng) f32 {
        var x = self.state;
        x ^= x >> 12;
        x ^= x << 25;
        x ^= x >> 27;
        self.state = x;
        const mixed = x *% 2685821657736338717;
        const u: u32 = @truncate(mixed >> 40);
        const norm: f32 = @as(f32, @floatFromInt(u)) / @as(f32, @floatFromInt((@as(u32, 1) << 24) - 1));
        return norm * 2.0 - 1.0;
    }
};

/// Evaluates a standard waveform at normalized phase `p` in `[0.0, 1.0)`.
pub fn evalWaveform(waveform: Waveform, phase: f32, rng: *SynthRng) f32 {
    const p = phase - @floor(phase);
    return switch (waveform) {
        .sine => @sin(p * (2.0 * std.math.pi)),
        .triangle => 1.0 - 4.0 * @abs(p - 0.5),
        .saw => 2.0 * p - 1.0,
        .square => if (p < 0.5) 1.0 else -1.0,
        .noise => rng.nextSigned(),
    };
}

/// Standard Attack-Decay-Sustain-Release envelope generator.
pub const Adsr = struct {
    attack_sec: f32 = 0.005,
    decay_sec: f32 = 0.04,
    sustain_level: f32 = 0.6,
    release_sec: f32 = 0.08,

    /// Evaluates envelope amplitude in `[0.0, 1.0]` at time `t` within a note
    /// whose total duration is `total_duration`. Release occupies the final
    /// `release_sec` of the note.
    pub fn evaluate(self: Adsr, t: f32, total_duration: f32) f32 {
        if (t < 0.0 or t >= total_duration or total_duration <= 0.0) return 0.0;
        const rel = @min(@max(self.release_sec, 0.0), total_duration);
        const gate_end = total_duration - rel;
        const sustain = std.math.clamp(self.sustain_level, 0.0, 1.0);

        const gate_amp: f32 = blk: {
            const eval_t = @min(t, gate_end);
            if (self.attack_sec > 0.0 and eval_t < self.attack_sec) {
                break :blk eval_t / self.attack_sec;
            }
            const after_attack = eval_t - @max(self.attack_sec, 0.0);
            if (self.decay_sec > 0.0 and after_attack < self.decay_sec) {
                const k = after_attack / self.decay_sec;
                break :blk 1.0 - k * (1.0 - sustain);
            }
            break :blk sustain;
        };

        if (t <= gate_end or rel <= 0.0) {
            return std.math.clamp(gate_amp, 0.0, 1.0);
        }
        const rel_t = std.math.clamp((t - gate_end) / rel, 0.0, 1.0);
        return std.math.clamp(gate_amp * (1.0 - rel_t), 0.0, 1.0);
    }
};

pub const SweepCurve = enum {
    linear,
    exponential,
};

pub const FreqSweep = struct {
    start_hz: f32,
    end_hz: f32,
    curve: SweepCurve = .exponential,

    pub fn constant(hz: f32) FreqSweep {
        return .{ .start_hz = hz, .end_hz = hz, .curve = .linear };
    }

    pub fn freqAt(self: FreqSweep, t_norm: f32) f32 {
        const k = std.math.clamp(t_norm, 0.0, 1.0);
        return switch (self.curve) {
            .linear => self.start_hz + (self.end_hz - self.start_hz) * k,
            .exponential => blk: {
                const f0 = @max(self.start_hz, 1.0);
                const f1 = @max(self.end_hz, 1.0);
                break :blk f0 * std.math.pow(f32, f1 / f0, k);
            },
        };
    }
};

/// First-order RC low-pass filter (`y[n] = y[n-1] + alpha * (x[n] - y[n-1])`).
pub const OnePoleLowPass = struct {
    alpha: f32,
    prev: f32 = 0.0,

    pub fn init(cutoff_hz: f32, sample_rate: u32) OnePoleLowPass {
        const sr: f32 = @floatFromInt(@max(sample_rate, 1));
        const fc = std.math.clamp(cutoff_hz, 5.0, sr * 0.45);
        const rc = 1.0 / (2.0 * std.math.pi * fc);
        const dt = 1.0 / sr;
        return .{ .alpha = dt / (rc + dt) };
    }

    pub fn process(self: *OnePoleLowPass, x: f32) f32 {
        self.prev += self.alpha * (x - self.prev);
        return self.prev;
    }
};

/// First-order RC high-pass filter.
pub const OnePoleHighPass = struct {
    alpha: f32,
    prev_x: f32 = 0.0,
    prev_y: f32 = 0.0,

    pub fn init(cutoff_hz: f32, sample_rate: u32) OnePoleHighPass {
        const sr: f32 = @floatFromInt(@max(sample_rate, 1));
        const fc = std.math.clamp(cutoff_hz, 5.0, sr * 0.45);
        const rc = 1.0 / (2.0 * std.math.pi * fc);
        const dt = 1.0 / sr;
        return .{ .alpha = rc / (rc + dt) };
    }

    pub fn process(self: *OnePoleHighPass, x: f32) f32 {
        const y = self.alpha * (self.prev_y + x - self.prev_x);
        self.prev_x = x;
        self.prev_y = y;
        return y;
    }
};

/// Declarative descriptor for rendering one synthesized layer into a `PcmBuffer`.
pub const ToneDesc = struct {
    waveform: Waveform = .sine,
    freq: FreqSweep,
    adsr: Adsr = .{},
    gain: f32 = 0.8,
    start_sec: f32 = 0.0,
    duration_sec: f32,
    lowpass_hz: ?f32 = null,
    highpass_hz: ?f32 = null,
    seed: u64 = 1,
};

/// Mutable interleaved `f32` PCM buffer builder with export to `PcmData` and WAV bytes.
pub const PcmBuffer = struct {
    sample_rate: u32,
    channels: u16,
    frame_count: u32,
    samples: []f32,

    pub fn init(allocator: std.mem.Allocator, sample_rate: u32, channels: u16, duration_sec: f32) !PcmBuffer {
        const sr = @max(sample_rate, 1);
        const ch: u16 = std.math.clamp(channels, 1, 2);
        const frames: u32 = @max(@as(u32, @intFromFloat(@ceil(@as(f32, @floatFromInt(sr)) * @max(duration_sec, 0.001)))), 1);
        const samples = try allocator.alloc(f32, @as(usize, frames) * @as(usize, ch));
        @memset(samples, 0.0);
        return .{
            .sample_rate = sr,
            .channels = ch,
            .frame_count = frames,
            .samples = samples,
        };
    }

    pub fn deinit(self: *PcmBuffer, allocator: std.mem.Allocator) void {
        allocator.free(self.samples);
        self.samples = &.{};
        self.frame_count = 0;
    }

    /// Mixes a synthesized tone layer additively into the buffer.
    pub fn addTone(self: *PcmBuffer, desc: ToneDesc) void {
        if (desc.duration_sec <= 0.0 or self.frame_count == 0) return;
        const sr_f: f32 = @floatFromInt(self.sample_rate);
        const start_frame: usize = @intFromFloat(@max(desc.start_sec, 0.0) * sr_f);
        if (start_frame >= self.frame_count) return;
        const dur_frames: usize = @intFromFloat(@ceil(desc.duration_sec * sr_f));
        const end_frame: usize = @min(self.frame_count, start_frame + dur_frames);

        var phase: f32 = 0.0;
        var rng = SynthRng.init(desc.seed);
        var lp: ?OnePoleLowPass = if (desc.lowpass_hz) |fc| OnePoleLowPass.init(fc, self.sample_rate) else null;
        var hp: ?OnePoleHighPass = if (desc.highpass_hz) |fc| OnePoleHighPass.init(fc, self.sample_rate) else null;

        for (start_frame..end_frame) |frame| {
            const local_t = @as(f32, @floatFromInt(frame - start_frame)) / sr_f;
            const norm_t = std.math.clamp(local_t / desc.duration_sec, 0.0, 1.0);
            const hz = desc.freq.freqAt(norm_t);
            const env = desc.adsr.evaluate(local_t, desc.duration_sec);

            var sample = evalWaveform(desc.waveform, phase, &rng) * env * desc.gain;
            if (lp) |*f| sample = f.process(sample);
            if (hp) |*f| sample = f.process(sample);

            phase += hz / sr_f;
            if (phase >= 1.0) phase -= @floor(phase);

            const base = frame * self.channels;
            for (0..self.channels) |ch| {
                self.samples[base + ch] += sample;
            }
        }
    }

    /// Applies gentle soft clipping saturation (`x / (1 + |x|)`-style cubic/rational curve).
    pub fn softClip(self: *PcmBuffer, drive: f32) void {
        const d = @max(drive, 0.01);
        for (self.samples) |*s| {
            const x = s.* * d;
            s.* = x / (1.0 + @abs(x));
        }
    }

    /// Normalizes the buffer peak to `target_peak` (clamped in `(0.0, 1.0]`) and
    /// guarantees all samples are finite within `[-1.0, 1.0]`.
    pub fn normalize(self: *PcmBuffer, target_peak: f32) void {
        var peak: f32 = 0.0;
        for (self.samples) |*s| {
            if (!std.math.isFinite(s.*)) {
                s.* = 0.0;
                continue;
            }
            peak = @max(peak, @abs(s.*));
        }
        const desired = std.math.clamp(target_peak, 0.0, 1.0);
        if (peak > 1e-6 and desired > 0.0) {
            const scale = desired / peak;
            for (self.samples) |*s| {
                s.* = std.math.clamp(s.* * scale, -1.0, 1.0);
            }
        }
    }

    /// Returns a zero-copy `PcmData` view (`.f32` sample format) valid until `deinit`.
    pub fn toPcmData(self: *const PcmBuffer) PcmData {
        return .{
            .sample_rate = self.sample_rate,
            .channels = self.channels,
            .sample_format = .f32,
            .bytes = std.mem.sliceAsBytes(self.samples),
        };
    }

    /// Encodes the buffer into a standard 44-byte RIFF/WAVE 16-bit signed PCM byte slice.
    pub fn encodeWavI16(self: *const PcmBuffer, allocator: std.mem.Allocator) ![]u8 {
        const sample_count = self.samples.len;
        const data_bytes: u32 = @intCast(sample_count * 2);
        const total_bytes: usize = 44 + data_bytes;
        const buf = try allocator.alloc(u8, total_bytes);
        errdefer allocator.free(buf);

        const byte_rate: u32 = self.sample_rate * @as(u32, self.channels) * 2;
        const block_align: u16 = self.channels * 2;

        // RIFF header
        @memcpy(buf[0..4], "RIFF");
        std.mem.writeInt(u32, buf[4..8], 36 + data_bytes, .little);
        @memcpy(buf[8..12], "WAVE");

        // fmt chunk
        @memcpy(buf[12..16], "fmt ");
        std.mem.writeInt(u32, buf[16..20], 16, .little); // PCM chunk size
        std.mem.writeInt(u16, buf[20..22], 1, .little); // AudioFormat = 1 (PCM)
        std.mem.writeInt(u16, buf[22..24], self.channels, .little);
        std.mem.writeInt(u32, buf[24..28], self.sample_rate, .little);
        std.mem.writeInt(u32, buf[28..32], byte_rate, .little);
        std.mem.writeInt(u16, buf[32..34], block_align, .little);
        std.mem.writeInt(u16, buf[34..36], 16, .little); // BitsPerSample

        // data chunk
        @memcpy(buf[36..40], "data");
        std.mem.writeInt(u32, buf[40..44], data_bytes, .little);

        var offset: usize = 44;
        for (self.samples) |s| {
            const clamped = if (std.math.isFinite(s)) std.math.clamp(s, -1.0, 1.0) else 0.0;
            const scaled: i16 = @intFromFloat(@round(clamped * 32767.0));
            std.mem.writeInt(i16, buf[offset..][0..2], scaled, .little);
            offset += 2;
        }
        return buf;
    }
};

test "PcmBuffer synthesizes finite normalized waveforms and encodes valid RIFF WAVE bytes" {
    const allocator = std.testing.allocator;
    var buf = try PcmBuffer.init(allocator, 44100, 1, 0.15);
    defer buf.deinit(allocator);

    buf.addTone(.{
        .waveform = .saw,
        .freq = .{ .start_hz = 880.0, .end_hz = 180.0, .curve = .exponential },
        .adsr = .{ .attack_sec = 0.005, .decay_sec = 0.04, .sustain_level = 0.4, .release_sec = 0.06 },
        .gain = 0.9,
        .duration_sec = 0.15,
        .lowpass_hz = 2800.0,
    });
    buf.addTone(.{
        .waveform = .noise,
        .freq = FreqSweep.constant(440.0),
        .adsr = .{ .attack_sec = 0.002, .decay_sec = 0.02, .sustain_level = 0.0, .release_sec = 0.02 },
        .gain = 0.35,
        .duration_sec = 0.04,
        .highpass_hz = 1200.0,
        .seed = 99,
    });
    buf.normalize(0.85);

    const pcm = buf.toPcmData();
    try std.testing.expect(pcm.isValid());
    try std.testing.expectEqual(@as(u32, 44100), pcm.sample_rate);
    try std.testing.expectApproxEqAbs(@as(f32, 0.15), pcm.durationSeconds(), 0.002);

    var peak: f32 = 0.0;
    for (buf.samples) |s| {
        try std.testing.expect(std.math.isFinite(s));
        try std.testing.expect(s >= -1.0 and s <= 1.0);
        peak = @max(peak, @abs(s));
    }
    try std.testing.expectApproxEqAbs(@as(f32, 0.85), peak, 1e-4);

    const wav = try buf.encodeWavI16(allocator);
    defer allocator.free(wav);
    try std.testing.expectEqualStrings("RIFF", wav[0..4]);
    try std.testing.expectEqualStrings("WAVE", wav[8..12]);
    try std.testing.expectEqualStrings("fmt ", wav[12..16]);
    try std.testing.expectEqualStrings("data", wav[36..40]);
    const data_len = std.mem.readInt(u32, wav[40..44], .little);
    try std.testing.expectEqual(@as(u32, @intCast(buf.samples.len * 2)), data_len);
    try std.testing.expectEqual(@as(usize, 44 + data_len), wav.len);
}
