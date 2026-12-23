//! Fixed-capacity generational voice pool for allocation-free voice scheduling.

const std = @import("std");
const types = @import("types.zig");

pub const VoiceHandle = types.VoiceHandle;
pub const BackendVoiceHandle = types.BackendVoiceHandle;

pub const VoiceSlot = struct {
    active: bool = false,
    gen: u16 = 0,
    sound_idx: u16 = 0,
    bus_idx: u16 = 0,
    backend_voice: BackendVoiceHandle = .invalid,
    priority: i16 = 0,
    seq: u64 = 0,
    gain: f32 = 1.0,
    pitch: f32 = 1.0,
    pan: f32 = 0.0,
    looping: bool = false,
};

pub fn VoicePool(comptime capacity: usize) type {
    comptime {
        if (capacity == 0 or capacity > std.math.maxInt(u16)) {
            @compileError("zaudio.VoicePool capacity must be in 1..65535");
        }
    }

    return struct {
        const Self = @This();
        pub const max_voices: usize = capacity;

        slots: [capacity]VoiceSlot = @splat(.{}),
        next_seq: u64 = 1,

        pub fn activeCount(self: *const Self) usize {
            var n: usize = 0;
            for (&self.slots) |*slot| {
                if (slot.active) n += 1;
            }
            return n;
        }

        pub fn countForSound(self: *const Self, sound_idx: u16) usize {
            var n: usize = 0;
            for (&self.slots) |*slot| {
                if (slot.active and slot.sound_idx == sound_idx) n += 1;
            }
            return n;
        }

        pub fn countForBus(self: *const Self, bus_idx: u16) usize {
            var n: usize = 0;
            for (&self.slots) |*slot| {
                if (slot.active and slot.bus_idx == bus_idx) n += 1;
            }
            return n;
        }

        pub fn findFreeSlot(self: *const Self) ?usize {
            for (&self.slots, 0..) |*slot, i| {
                if (!slot.active) return i;
            }
            return null;
        }

        /// Finds the best active voice to steal matching optional `sound_filter` / `bus_filter`
        /// with `slot.priority <= incoming_priority`. Picks the lowest priority first, breaking
        /// ties by oldest (`seq`). Returns `null` if all matching voices have higher priority.
        pub fn findStealCandidate(
            self: *const Self,
            sound_filter: ?u16,
            bus_filter: ?u16,
            incoming_priority: i16,
        ) ?usize {
            var best_idx: ?usize = null;
            var best_prio: i16 = std.math.maxInt(i16);
            var best_seq: u64 = std.math.maxInt(u64);

            for (&self.slots, 0..) |*slot, i| {
                if (!slot.active) continue;
                if (sound_filter) |sf| {
                    if (slot.sound_idx != sf) continue;
                }
                if (bus_filter) |bf| {
                    if (slot.bus_idx != bf) continue;
                }
                if (slot.priority > incoming_priority) continue;

                if (best_idx == null or
                    slot.priority < best_prio or
                    (slot.priority == best_prio and slot.seq < best_seq))
                {
                    best_idx = i;
                    best_prio = slot.priority;
                    best_seq = slot.seq;
                }
            }
            return best_idx;
        }

        /// Activates slot `idx` with a new non-zero generation and returns its `VoiceHandle`.
        pub fn activateSlot(
            self: *Self,
            idx: usize,
            sound_idx: u16,
            bus_idx: u16,
            backend_voice: BackendVoiceHandle,
            priority: i16,
            gain: f32,
            pitch: f32,
            pan: f32,
            looping: bool,
        ) VoiceHandle {
            var slot = &self.slots[idx];
            slot.gen +%= 1;
            if (slot.gen == 0) slot.gen = 1;
            slot.active = true;
            slot.sound_idx = sound_idx;
            slot.bus_idx = bus_idx;
            slot.backend_voice = backend_voice;
            slot.priority = priority;
            slot.seq = self.next_seq;
            self.next_seq += 1;
            slot.gain = gain;
            slot.pitch = pitch;
            slot.pan = pan;
            slot.looping = looping;
            return .{
                .index = @intCast(idx),
                .gen = slot.gen,
            };
        }

        pub fn releaseSlot(self: *Self, idx: usize) void {
            self.slots[idx].active = false;
            self.slots[idx].backend_voice = .invalid;
        }

        pub fn resolve(self: *Self, handle: VoiceHandle) ?*VoiceSlot {
            if (!handle.isValid()) return null;
            if (handle.index >= capacity) return null;
            const slot = &self.slots[handle.index];
            if (!slot.active or slot.gen != handle.gen) return null;
            return slot;
        }

        pub fn resolveConst(self: *const Self, handle: VoiceHandle) ?*const VoiceSlot {
            if (!handle.isValid()) return null;
            if (handle.index >= capacity) return null;
            const slot = &self.slots[handle.index];
            if (!slot.active or slot.gen != handle.gen) return null;
            return slot;
        }
    };
}

test "VoicePool generational handles invalidate stale references and select steal victims by priority then age" {
    var pool: VoicePool(4) = .{};
    const v0: BackendVoiceHandle = @fromBackingInt(@as(u32, 10));
    const v1: BackendVoiceHandle = @fromBackingInt(@as(u32, 11));
    const v2: BackendVoiceHandle = @fromBackingInt(@as(u32, 12));

    const h0 = pool.activateSlot(0, 1, 1, v0, 5, 1.0, 1.0, 0.0, false);
    const h1 = pool.activateSlot(1, 1, 1, v1, 2, 1.0, 1.0, 0.0, false);
    const h2 = pool.activateSlot(2, 2, 1, v2, 2, 1.0, 1.0, 0.0, false);
    _ = h0;
    _ = h2;

    // Lowest priority first (2), oldest tie-breaker -> slot 1 (h1)
    try std.testing.expectEqual(@as(?usize, 1), pool.findStealCandidate(null, 1, 5));
    // Lower priority (1) cannot steal any slot of priority >= 2
    try std.testing.expectEqual(@as(?usize, null), pool.findStealCandidate(null, 1, 1));

    // Recycle slot 1 and verify old h1 is invalidated
    pool.releaseSlot(1);
    try std.testing.expect(pool.resolve(h1) == null);
    const h1_new = pool.activateSlot(1, 3, 1, v1, 8, 1.0, 1.0, 0.0, false);
    try std.testing.expect(!h1.eql(h1_new));
    try std.testing.expect(pool.resolve(h1) == null);
    try std.testing.expect(pool.resolve(h1_new) != null);
}
