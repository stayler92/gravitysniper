//! Real-time stateful procedural Tron music stream synthesizer (`TronMusicSynth`,
//! `MusicSynthPair`) built on `zaudio.synth`.
//!
//! Separated from init-time one-shot SFX recipes (`sound_bank.zig`) because
//! `MusicSynthPair` lives heap-pinned for the entire lifetime of `GameAudio` and
//! serves as the streaming runtime fallback when `.ogg` tracks are unavailable.
const std = @import("std");
const zaudio = @import("zaudio");

pub const SAMPLE_RATE: u32 = 44100;
pub const MUSIC_BUFFER_FRAMES: u32 = 2048;

pub const MusicMood = enum {
    title,
    play,
};

/// Real-time stateful procedural Tron synth pumped via `StreamSource.procedural`.
/// Strictly allocation-free per callback invocation.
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
        const step_sec: f32 = 60.0 / (bpm * 4.0);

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

            self.pad_phase_a = wrapPhase(self.pad_phase_a + (root_hz * 2.0) * inv_sr);
            self.pad_phase_b = wrapPhase(self.pad_phase_b + (third_hz * 1.003) * inv_sr);
            self.pad_phase_c = wrapPhase(self.pad_phase_c + (fifth_hz * 0.997) * inv_sr);

            const pad_a = zaudio.synth.evalWaveform(.saw, self.pad_phase_a, &self.rng);
            const pad_b = zaudio.synth.evalWaveform(.triangle, self.pad_phase_b, &self.rng);
            const pad_c = zaudio.synth.evalWaveform(.sine, self.pad_phase_c, &self.rng);

            const lfo = 0.5 + 0.5 * @sin(t * 0.35);

            var left: f32 = 0.0;
            var right: f32 = 0.0;

            if (self.mood == .title) {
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
                const bass_accent: f32 = if ((step_in_bar % 4) == 0) 1.0 else if ((step_in_bar % 2) == 0) 0.72 else 0.48;
                const bass_env = @exp(-step_frac * 5.2) * bass_accent;
                const bass_hz = if (step_in_bar == 14 or step_in_bar == 15) root_hz * 1.5 else root_hz;
                self.bass_phase = wrapPhase(self.bass_phase + bass_hz * inv_sr);
                const bass = (zaudio.synth.evalWaveform(.saw, self.bass_phase, &self.rng) * 0.55 +
                    @sin(self.bass_phase * std.math.tau) * 0.45) * 0.40 * bass_env;

                const arp_idx: usize = @intCast((step_total + bar_idx) % arp_notes.len);
                self.arp_phase = wrapPhase(self.arp_phase + arp_notes[arp_idx] * inv_sr);
                const arp_env = @exp(-step_frac * 6.5);
                const arp = zaudio.synth.evalWaveform(.triangle, self.arp_phase, &self.rng) * 0.15 * arp_env;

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

test "TronMusicSynth renders finite bounded stereo frames for title and play moods" {
    const testing = std.testing;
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
