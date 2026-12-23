//! Pure-Zig hierarchical bus mixer and stream fade state machine.
//!
//! Zero heap allocations; all state lives inline in fixed-size arrays derived
//! from `zaudio.Schema`.

const std = @import("std");

/// Per-bus mixing state separating user settings (`user_gain`, `muted`) from
/// transient director fades/ducking (`duck_gain`).
pub const BusState = struct {
    user_gain: f32 = 1.0,
    duck_gain: f32 = 1.0,
    duck_start: f32 = 1.0,
    duck_target: f32 = 1.0,
    duck_elapsed: f32 = 0.0,
    duck_duration: f32 = 0.0,
    muted: bool = false,

    pub fn isFading(self: BusState) bool {
        return self.duck_duration > 0.0 and self.duck_elapsed < self.duck_duration;
    }

    pub fn startDuckFade(self: *BusState, target_gain: f32, duration_sec: f32) bool {
        const clamped_target = std.math.clamp(target_gain, 0.0, 2.0);
        if (!std.math.isFinite(duration_sec) or duration_sec <= 0.0) {
            const changed = self.duck_gain != clamped_target;
            self.duck_gain = clamped_target;
            self.duck_start = clamped_target;
            self.duck_target = clamped_target;
            self.duck_elapsed = 0.0;
            self.duck_duration = 0.0;
            return changed;
        }
        self.duck_start = self.duck_gain;
        self.duck_target = clamped_target;
        self.duck_elapsed = 0.0;
        self.duck_duration = duration_sec;
        return false;
    }

    pub fn updateFade(self: *BusState, dt: f32) bool {
        if (!self.isFading()) return false;
        self.duck_elapsed += @max(dt, 0.0);
        if (self.duck_elapsed >= self.duck_duration) {
            self.duck_elapsed = self.duck_duration;
            self.duck_duration = 0.0;
            const changed = self.duck_gain != self.duck_target;
            self.duck_gain = self.duck_target;
            return changed;
        }
        const t = std.math.clamp(self.duck_elapsed / self.duck_duration, 0.0, 1.0);
        const next = self.duck_start + (self.duck_target - self.duck_start) * t;
        const changed = next != self.duck_gain;
        self.duck_gain = next;
        return changed;
    }
};

/// Result of advancing a stream's fade ramp over `dt`.
pub const StreamFadeStep = struct {
    changed: bool = false,
    should_stop: bool = false,
};

/// Per-stream playback and crossfade state.
pub const StreamState = struct {
    playing: bool = false,
    base_gain: f32 = 1.0,
    pitch: f32 = 1.0,
    pan: f32 = 0.0,
    fade_gain: f32 = 1.0,
    fade_start: f32 = 1.0,
    fade_target: f32 = 1.0,
    fade_elapsed: f32 = 0.0,
    fade_duration: f32 = 0.0,
    stop_at_zero: bool = false,

    pub fn isFading(self: StreamState) bool {
        return self.fade_duration > 0.0 and self.fade_elapsed < self.fade_duration;
    }

    pub fn startFade(self: *StreamState, target_gain: f32, duration_sec: f32, stop_when_zero: bool) StreamFadeStep {
        const clamped = std.math.clamp(target_gain, 0.0, 2.0);
        self.stop_at_zero = stop_when_zero;
        if (!std.math.isFinite(duration_sec) or duration_sec <= 0.0) {
            const changed = self.fade_gain != clamped;
            self.fade_gain = clamped;
            self.fade_start = clamped;
            self.fade_target = clamped;
            self.fade_elapsed = 0.0;
            self.fade_duration = 0.0;
            return .{
                .changed = changed,
                .should_stop = stop_when_zero and clamped <= 0.0,
            };
        }
        self.fade_start = self.fade_gain;
        self.fade_target = clamped;
        self.fade_elapsed = 0.0;
        self.fade_duration = duration_sec;
        return .{ .changed = false, .should_stop = false };
    }

    pub fn updateFade(self: *StreamState, dt: f32) StreamFadeStep {
        if (!self.playing or !self.isFading()) return .{};
        self.fade_elapsed += @max(dt, 0.0);
        if (self.fade_elapsed >= self.fade_duration) {
            self.fade_elapsed = self.fade_duration;
            self.fade_duration = 0.0;
            const changed = self.fade_gain != self.fade_target;
            self.fade_gain = self.fade_target;
            return .{
                .changed = changed,
                .should_stop = self.stop_at_zero and self.fade_gain <= 1e-6,
            };
        }
        const t = std.math.clamp(self.fade_elapsed / self.fade_duration, 0.0, 1.0);
        const next = self.fade_start + (self.fade_target - self.fade_start) * t;
        const changed = next != self.fade_gain;
        self.fade_gain = next;
        return .{ .changed = changed, .should_stop = false };
    }

    pub fn resetStopped(self: *StreamState) void {
        self.playing = false;
        self.fade_gain = 0.0;
        self.fade_start = 0.0;
        self.fade_target = 0.0;
        self.fade_elapsed = 0.0;
        self.fade_duration = 0.0;
        self.stop_at_zero = false;
    }
};

/// Hierarchical pure-Zig bus mixer instantiated for a specific `zaudio.Schema`.
pub fn BusMixer(comptime AudioSchema: type) type {
    comptime {
        if (!@hasDecl(AudioSchema, "is_zaudio_schema")) {
            @compileError("zaudio.BusMixer expects a zaudio.Schema type");
        }
    }

    return struct {
        const Self = @This();
        pub const BusId = AudioSchema.BusId;

        buses: [AudioSchema.bus_count]BusState,
        dirty: bool = false,

        pub fn init() Self {
            var buses: [AudioSchema.bus_count]BusState = undefined;
            for (0..AudioSchema.bus_count) |i| {
                buses[i] = .{
                    .user_gain = AudioSchema.bus_descs[i].default_gain,
                };
            }
            return .{ .buses = buses };
        }

        pub fn setBusGain(self: *Self, id: BusId, gain: f32) void {
            const idx = AudioSchema.busIndex(id);
            const clamped = if (std.math.isFinite(gain)) std.math.clamp(gain, 0.0, 2.0) else 0.0;
            if (self.buses[idx].user_gain != clamped) {
                self.buses[idx].user_gain = clamped;
                self.dirty = true;
            }
        }

        pub fn busGain(self: *const Self, id: BusId) f32 {
            return self.buses[AudioSchema.busIndex(id)].user_gain;
        }

        pub fn busDuckGain(self: *const Self, id: BusId) f32 {
            return self.buses[AudioSchema.busIndex(id)].duck_gain;
        }

        pub fn setBusMuted(self: *Self, id: BusId, muted: bool) void {
            const idx = AudioSchema.busIndex(id);
            if (self.buses[idx].muted != muted) {
                self.buses[idx].muted = muted;
                self.dirty = true;
            }
        }

        pub fn isBusMuted(self: *const Self, id: BusId) bool {
            return self.buses[AudioSchema.busIndex(id)].muted;
        }

        pub fn fadeBus(self: *Self, id: BusId, target_duck_gain: f32, duration_sec: f32) void {
            const idx = AudioSchema.busIndex(id);
            if (self.buses[idx].startDuckFade(target_duck_gain, duration_sec)) {
                self.dirty = true;
            }
        }

        pub fn duckBus(self: *Self, id: BusId, target_duck_gain: f32, duration_sec: f32) void {
            self.fadeBus(id, target_duck_gain, duration_sec);
        }

        /// Computes effective linear gain by multiplying `(user_gain * duck_gain)`
        /// along the ancestor chain up to `.master`, returning `0.0` if any bus
        /// in the chain is muted.
        pub fn effectiveGainByIndex(self: *const Self, bus_idx: usize) f32 {
            var gain: f32 = 1.0;
            var cur: ?usize = bus_idx;
            while (cur) |c| {
                const state = self.buses[c];
                if (state.muted) return 0.0;
                gain *= state.user_gain * state.duck_gain;
                cur = AudioSchema.bus_descs[c].parent_index;
            }
            return gain;
        }

        pub fn effectiveGain(self: *const Self, id: BusId) f32 {
            return self.effectiveGainByIndex(AudioSchema.busIndex(id));
        }

        /// Advances all active bus duck/fade ramps. Returns `true` if any bus gain
        /// changed since the previous `update`.
        pub fn update(self: *Self, dt: f32) bool {
            var changed = self.dirty;
            self.dirty = false;
            for (&self.buses) |*bus| {
                if (bus.updateFade(dt)) {
                    changed = true;
                }
            }
            return changed;
        }
    };
}

test "BusMixer multiplies ancestor gains, respects ancestor mute, and interpolates duck fades" {
    const schema_mod = @import("schema.zig");
    const TestSchema = schema_mod.Schema(.{
        .buses = .{
            .sfx = .{ .parent = .master },
            .ui = .{ .parent = .sfx },
            .music = .{ .parent = .master },
        },
    });

    var mixer = BusMixer(TestSchema).init();
    mixer.setBusGain(.master, 0.5);
    mixer.setBusGain(.sfx, 0.8);
    mixer.setBusGain(.ui, 0.5);

    // 0.5 * 0.8 * 0.5 = 0.2
    try std.testing.expectApproxEqAbs(@as(f32, 0.2), mixer.effectiveGain(.ui), 1e-5);

    // Muting .sfx mutes .ui without altering .ui's configured user_gain
    mixer.setBusMuted(.sfx, true);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), mixer.effectiveGain(.ui), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), mixer.busGain(.ui), 1e-6);
    // .music is unaffected
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), mixer.effectiveGain(.music), 1e-5);

    // Unmuting restores .ui effective gain cleanly
    mixer.setBusMuted(.sfx, false);
    try std.testing.expectApproxEqAbs(@as(f32, 0.2), mixer.effectiveGain(.ui), 1e-5);

    // Smooth ducking on .music toward 0.35 over 0.25s
    _ = mixer.update(0.0); // clear dirty
    mixer.duckBus(.music, 0.35, 0.25);
    try std.testing.expect(mixer.update(0.125));
    try std.testing.expectApproxEqAbs(@as(f32, 0.675), mixer.busDuckGain(.music), 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5 * 0.675), mixer.effectiveGain(.music), 1e-4);

    try std.testing.expect(mixer.update(0.125));
    try std.testing.expectApproxEqAbs(@as(f32, 0.35), mixer.busDuckGain(.music), 1e-5);
    // Once converged, further updates report no change
    try std.testing.expect(!mixer.update(0.1));
}
