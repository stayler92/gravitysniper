//! Declarative compile-time audio schema for `zaudio`.
//!
//! Generates strongly typed `BusId` (with implicit `.master` root), `SoundId`,
//! and `StreamId` enums, validates bus parent chains and rejects cyclic bus
//! graphs at compile time, verifies sound/stream bus references, and synthesizes
//! total resource initialization, teardown, and atomic hot-swap helpers.

const std = @import("std");
const types = @import("types.zig");
const sources = @import("sources.zig");

pub const BackendSoundHandle = types.BackendSoundHandle;
pub const BackendStreamHandle = types.BackendStreamHandle;
pub const SoundSource = sources.SoundSource;
pub const StreamSource = sources.StreamSource;

pub const ResolvedBusDesc = struct {
    parent_index: ?usize,
    max_voices: u16,
    default_gain: f32,
};

pub const ResolvedSoundDesc = struct {
    bus_index: usize,
    max_polyphony: u16,
    cooldown_sec: f32,
    pitch_jitter: f32,
    gain_jitter: f32,
    default_gain: f32,
    priority: i16,
};

pub const ResolvedStreamDesc = struct {
    bus_index: usize,
    looping: bool,
    default_gain: f32,
};

fn getFieldNames(comptime container: anytype) []const [:0]const u8 {
    const T = @TypeOf(container);
    const info = @typeInfo(T);
    if (info != .@"struct") {
        @compileError("zaudio.Schema: section must be a struct literal, got " ++ @typeName(T));
    }
    return info.@"struct".field_names;
}

fn makeEnum(comptime names: []const [:0]const u8) type {
    if (names.len == 0) {
        return @Enum(u0, .exhaustive, &.{}, &.{});
    }
    const TagInt = std.math.IntFittingRange(0, names.len - 1);
    var values: [names.len]TagInt = undefined;
    for (0..names.len) |i| {
        values[i] = @intCast(i);
    }
    const const_values = values;
    return @Enum(TagInt, .exhaustive, names, &const_values);
}

fn makeBusNames(comptime declared_bus_names: []const [:0]const u8) [declared_bus_names.len + 1][:0]const u8 {
    var names: [declared_bus_names.len + 1][:0]const u8 = undefined;
    names[0] = "master";
    for (declared_bus_names, 0..) |name, i| {
        if (std.mem.eql(u8, name, "master")) {
            @compileError("zaudio.Schema: 'master' is a reserved root bus name and is always implicitly present");
        }
        names[i + 1] = name;
    }
    return names;
}

fn makeDefaultedStructMap(
    comptime names: []const [:0]const u8,
    comptime ValType: type,
    comptime default_val: ValType,
) type {
    if (names.len == 0) return struct {};
    const types_arr: [names.len]type = @splat(ValType);
    const default_copy = default_val;
    const attrs_arr: [names.len]std.builtin.Type.Struct.FieldAttributes = @splat(.{
        .default_value_ptr = @ptrCast(&default_copy),
    });
    return @Struct(.auto, null, names, &types_arr, &attrs_arr);
}

fn enumTagName(comptime val: anytype) []const u8 {
    const T = @TypeOf(val);
    return switch (@typeInfo(T)) {
        .enum_literal, .@"enum" => @tagName(val),
        else => @compileError("zaudio.Schema: expected an enum literal (e.g. `.sfx`), got " ++ @typeName(T)),
    };
}

fn findNameIndex(comptime names: []const [:0]const u8, comptime needle: []const u8) ?usize {
    for (names, 0..) |n, i| {
        if (std.mem.eql(u8, n, needle)) return i;
    }
    return null;
}

fn optField(comptime container: anytype, comptime name: []const u8, comptime T: type, comptime default_val: T) T {
    const C = @TypeOf(container);
    if (@hasField(C, name)) {
        return @as(T, @field(container, name));
    }
    return default_val;
}

/// Declarative compile-time audio schema generating `BusId`, `SoundId`, and `StreamId`,
/// validating bus hierarchy and cycles at compile time, and managing backend sound/stream
/// lifecycles cleanly.
pub fn Schema(comptime desc: anytype) type {
    const desc_type = @TypeOf(desc);
    if (@typeInfo(desc_type) != .@"struct") {
        @compileError("zaudio.Schema expects a struct literal description");
    }

    const buses_spec = if (@hasField(desc_type, "buses")) desc.buses else .{};
    const sounds_spec = if (@hasField(desc_type, "sounds")) desc.sounds else .{};
    const streams_spec = if (@hasField(desc_type, "streams")) desc.streams else .{};

    const declared_bus_names = getFieldNames(buses_spec);
    const all_bus_names = makeBusNames(declared_bus_names);
    const sound_names_list = getFieldNames(sounds_spec);
    const stream_names_list = getFieldNames(streams_spec);

    // Resolve bus descriptors & verify parents exist.
    const resolved_buses: [all_bus_names.len]ResolvedBusDesc = blk: {
        var arr: [all_bus_names.len]ResolvedBusDesc = undefined;
        arr[0] = .{
            .parent_index = null,
            .max_voices = 64,
            .default_gain = 1.0,
        };
        for (declared_bus_names, 0..) |bname, idx| {
            const bspec = @field(buses_spec, bname);
            const BSpecType = @TypeOf(bspec);
            const parent_name = if (@hasField(BSpecType, "parent"))
                enumTagName(bspec.parent)
            else
                "master";
            const parent_idx = findNameIndex(&all_bus_names, parent_name) orelse
                @compileError("zaudio.Schema: bus '" ++ bname ++ "' references unknown parent bus '." ++ parent_name ++ "'");
            if (parent_idx == idx + 1) {
                @compileError("zaudio.Schema: bus '" ++ bname ++ "' cannot be its own parent");
            }
            const max_voices = optField(bspec, "max_voices", u16, 64);
            if (max_voices == 0) {
                @compileError("zaudio.Schema: bus '" ++ bname ++ "' must declare max_voices >= 1");
            }
            const default_gain = optField(bspec, "default_gain", f32, 1.0);
            if (default_gain < 0.0) {
                @compileError("zaudio.Schema: bus '" ++ bname ++ "' must declare default_gain >= 0.0");
            }
            arr[idx + 1] = .{
                .parent_index = parent_idx,
                .max_voices = max_voices,
                .default_gain = default_gain,
            };
        }

        // Comptime cycle check: every bus must reach `.master` (index 0) within `all_bus_names.len` hops.
        for (1..all_bus_names.len) |start_idx| {
            var cur: ?usize = start_idx;
            var hops: usize = 0;
            while (cur) |c| {
                if (c == 0) break;
                cur = arr[c].parent_index;
                hops += 1;
                if (hops > all_bus_names.len) {
                    @compileError("zaudio.Schema: cycle detected in bus hierarchy involving '." ++ all_bus_names[start_idx] ++ "'");
                }
            }
        }
        break :blk arr;
    };

    // Resolve sounds & verify bus references.
    const resolved_sounds: [sound_names_list.len]ResolvedSoundDesc = blk: {
        var arr: [sound_names_list.len]ResolvedSoundDesc = undefined;
        for (sound_names_list, 0..) |sname, idx| {
            const sspec = @field(sounds_spec, sname);
            const SSpecType = @TypeOf(sspec);
            if (!@hasField(SSpecType, "bus")) {
                @compileError("zaudio.Schema: sound '" ++ sname ++ "' must declare a `.bus` field");
            }
            const bus_name = enumTagName(sspec.bus);
            const bus_idx = findNameIndex(&all_bus_names, bus_name) orelse
                @compileError("zaudio.Schema: sound '" ++ sname ++ "' references unknown bus '." ++ bus_name ++ "'");
            const max_poly = optField(sspec, "max_polyphony", u16, 4);
            if (max_poly == 0) {
                @compileError("zaudio.Schema: sound '" ++ sname ++ "' must declare max_polyphony >= 1");
            }
            const cooldown = optField(sspec, "cooldown_sec", f32, 0.0);
            const pitch_jit = optField(sspec, "pitch_jitter", f32, 0.0);
            const gain_jit = optField(sspec, "gain_jitter", f32, 0.0);
            const def_gain = optField(sspec, "default_gain", f32, 1.0);
            const prio = optField(sspec, "priority", i16, 0);
            if (cooldown < 0.0 or pitch_jit < 0.0 or gain_jit < 0.0 or def_gain < 0.0) {
                @compileError("zaudio.Schema: sound '" ++ sname ++ "' cannot use negative cooldown, jitter, or gain");
            }
            arr[idx] = .{
                .bus_index = bus_idx,
                .max_polyphony = max_poly,
                .cooldown_sec = cooldown,
                .pitch_jitter = pitch_jit,
                .gain_jitter = gain_jit,
                .default_gain = def_gain,
                .priority = prio,
            };
        }
        break :blk arr;
    };

    // Resolve streams & verify bus references.
    const resolved_streams: [stream_names_list.len]ResolvedStreamDesc = blk: {
        var arr: [stream_names_list.len]ResolvedStreamDesc = undefined;
        for (stream_names_list, 0..) |stname, idx| {
            const stspec = @field(streams_spec, stname);
            const StSpecType = @TypeOf(stspec);
            if (!@hasField(StSpecType, "bus")) {
                @compileError("zaudio.Schema: stream '" ++ stname ++ "' must declare a `.bus` field");
            }
            const bus_name = enumTagName(stspec.bus);
            const bus_idx = findNameIndex(&all_bus_names, bus_name) orelse
                @compileError("zaudio.Schema: stream '" ++ stname ++ "' references unknown bus '." ++ bus_name ++ "'");
            const looping = optField(stspec, "looping", bool, true);
            const def_gain = optField(stspec, "default_gain", f32, 1.0);
            if (def_gain < 0.0) {
                @compileError("zaudio.Schema: stream '" ++ stname ++ "' must declare default_gain >= 0.0");
            }
            arr[idx] = .{
                .bus_index = bus_idx,
                .looping = looping,
                .default_gain = def_gain,
            };
        }
        break :blk arr;
    };

    const GenBusId = makeEnum(&all_bus_names);
    const GenSoundId = makeEnum(sound_names_list);
    const GenStreamId = makeEnum(stream_names_list);

    return struct {
        pub const is_zaudio_schema = true;

        pub const BusId = GenBusId;
        pub const SoundId = GenSoundId;
        pub const StreamId = GenStreamId;

        pub const bus_names = all_bus_names;
        pub const sound_names = sound_names_list;
        pub const stream_names = stream_names_list;

        pub const bus_count: usize = all_bus_names.len;
        pub const sound_count: usize = sound_names_list.len;
        pub const stream_count: usize = stream_names_list.len;

        pub const bus_descs: [bus_count]ResolvedBusDesc = resolved_buses;
        pub const sound_descs: [sound_count]ResolvedSoundDesc = resolved_sounds;
        pub const stream_descs: [stream_count]ResolvedStreamDesc = resolved_streams;

        pub const SoundsInit = makeDefaultedStructMap(sound_names_list, SoundSource, .unloaded);
        pub const StreamsInit = makeDefaultedStructMap(stream_names_list, StreamSource, .unloaded);

        pub const InitDesc = struct {
            sounds: SoundsInit = .{},
            streams: StreamsInit = .{},
            prng_seed: u64 = 0x5A41_5544_494F_0001,
        };

        pub fn busIndex(id: BusId) usize {
            return @backingInt(id);
        }

        pub fn soundIndex(id: SoundId) usize {
            if (sound_count == 0) unreachable;
            return @backingInt(id);
        }

        pub fn streamIndex(id: StreamId) usize {
            if (stream_count == 0) unreachable;
            return @backingInt(id);
        }

        pub fn busParent(id: BusId) ?BusId {
            const p = bus_descs[busIndex(id)].parent_index orelse return null;
            return @fromBackingInt(@as(std.meta.Tag(BusId), @intCast(p)));
        }

        pub fn isBusOrDescendant(bus_idx: usize, ancestor_idx: usize) bool {
            var cur: ?usize = bus_idx;
            while (cur) |c| {
                if (c == ancestor_idx) return true;
                cur = bus_descs[c].parent_index;
            }
            return false;
        }

        pub fn soundBus(id: SoundId) BusId {
            const idx = sound_descs[soundIndex(id)].bus_index;
            return @fromBackingInt(@as(std.meta.Tag(BusId), @intCast(idx)));
        }

        pub fn streamBus(id: StreamId) BusId {
            const idx = stream_descs[streamIndex(id)].bus_index;
            return @fromBackingInt(@as(std.meta.Tag(BusId), @intCast(idx)));
        }

        /// Owns all backend sound and stream handles declared by this schema with
        /// total initialization, teardown, and atomic slot replacement.
        pub const Resources = struct {
            sounds: [sound_count]BackendSoundHandle = @splat(.invalid),
            streams: [stream_count]BackendStreamHandle = @splat(.invalid),

            pub fn init(backend: anytype, init_desc: InitDesc) !Resources {
                var self: Resources = .{};
                errdefer self.deinit(backend);

                inline for (sound_names_list, 0..) |sname, i| {
                    const src: SoundSource = @field(init_desc.sounds, sname);
                    if (src.isLoaded()) {
                        self.sounds[i] = try backend.createSound(src, sound_descs[i].max_polyphony);
                    }
                }

                inline for (stream_names_list, 0..) |stname, i| {
                    const src: StreamSource = @field(init_desc.streams, stname);
                    if (src.isLoaded()) {
                        self.streams[i] = try backend.createStream(src, stream_descs[i].looping);
                    }
                }

                return self;
            }

            pub fn deinit(self: *Resources, backend: anytype) void {
                for (&self.streams) |*st| {
                    if (st.isValid()) {
                        backend.stopStream(st.*);
                        backend.destroyStream(st.*);
                        st.* = .invalid;
                    }
                }
                for (&self.sounds) |*s| {
                    if (s.isValid()) {
                        backend.destroySound(s.*);
                        s.* = .invalid;
                    }
                }
            }

            pub fn soundHandle(self: *const Resources, id: SoundId) BackendSoundHandle {
                if (sound_count == 0) unreachable;
                return self.sounds[soundIndex(id)];
            }

            pub fn streamHandle(self: *const Resources, id: StreamId) BackendStreamHandle {
                if (stream_count == 0) unreachable;
                return self.streams[streamIndex(id)];
            }

            /// Replaces sound slot `id` atomically: creates the new backend sound first,
            /// swaps it in on success, and destroys any prior handle so failures leave the
            /// previous resource intact with zero leaks.
            pub fn loadSound(self: *Resources, backend: anytype, id: SoundId, source: SoundSource) !void {
                if (sound_count == 0) unreachable;
                const idx = soundIndex(id);
                const new_handle: BackendSoundHandle = if (source.isLoaded())
                    try backend.createSound(source, sound_descs[idx].max_polyphony)
                else
                    .invalid;
                const old_handle = self.sounds[idx];
                self.sounds[idx] = new_handle;
                if (old_handle.isValid()) {
                    backend.destroySound(old_handle);
                }
            }

            pub fn unloadSound(self: *Resources, backend: anytype, id: SoundId) void {
                if (sound_count == 0) unreachable;
                const idx = soundIndex(id);
                if (self.sounds[idx].isValid()) {
                    backend.destroySound(self.sounds[idx]);
                    self.sounds[idx] = .invalid;
                }
            }

            /// Replaces stream slot `id` atomically with zero leaked handles on success or failure.
            pub fn loadStream(self: *Resources, backend: anytype, id: StreamId, source: StreamSource) !void {
                if (stream_count == 0) unreachable;
                const idx = streamIndex(id);
                const new_handle: BackendStreamHandle = if (source.isLoaded())
                    try backend.createStream(source, stream_descs[idx].looping)
                else
                    .invalid;
                const old_handle = self.streams[idx];
                self.streams[idx] = new_handle;
                if (old_handle.isValid()) {
                    backend.stopStream(old_handle);
                    backend.destroyStream(old_handle);
                }
            }

            pub fn unloadStream(self: *Resources, backend: anytype, id: StreamId) void {
                if (stream_count == 0) unreachable;
                const idx = streamIndex(id);
                if (self.streams[idx].isValid()) {
                    backend.stopStream(self.streams[idx]);
                    backend.destroyStream(self.streams[idx]);
                    self.streams[idx] = .invalid;
                }
            }
        };
    };
}

test "Schema generates strongly typed IDs, validates bus hierarchy, and manages Resources lifecycle" {
    const NullBackend = @import("null_backend.zig").NullBackend;
    const allocator = std.testing.allocator;

    const TestSchema = Schema(.{
        .buses = .{
            .sfx = .{ .parent = .master, .max_voices = 16 },
            .ui = .{ .parent = .sfx, .max_voices = 4 },
            .music = .{ .max_voices = 4 },
        },
        .sounds = .{
            .laser = .{ .bus = .sfx, .max_polyphony = 4, .cooldown_sec = 0.03, .priority = 5 },
            .click = .{ .bus = .ui, .max_polyphony = 2 },
            .lazy_boom = .{ .bus = .sfx },
        },
        .streams = .{
            .bgm = .{ .bus = .music, .looping = true },
        },
    });

    try std.testing.expectEqual(@as(usize, 4), TestSchema.bus_count); // master + sfx + ui + music
    try std.testing.expectEqual(@as(usize, 3), TestSchema.sound_count);
    try std.testing.expectEqual(@as(usize, 1), TestSchema.stream_count);

    try std.testing.expect(TestSchema.busParent(.master) == null);
    try std.testing.expectEqual(TestSchema.BusId.master, TestSchema.busParent(.sfx).?);
    try std.testing.expectEqual(TestSchema.BusId.sfx, TestSchema.busParent(.ui).?);
    try std.testing.expectEqual(TestSchema.BusId.master, TestSchema.busParent(.music).?);
    try std.testing.expectEqual(TestSchema.BusId.ui, TestSchema.soundBus(.click));
    try std.testing.expectEqual(TestSchema.BusId.music, TestSchema.streamBus(.bgm));
    try std.testing.expect(TestSchema.isBusOrDescendant(TestSchema.busIndex(.ui), TestSchema.busIndex(.sfx)));
    try std.testing.expect(TestSchema.isBusOrDescendant(TestSchema.busIndex(.ui), TestSchema.busIndex(.master)));
    try std.testing.expect(!TestSchema.isBusOrDescendant(TestSchema.busIndex(.music), TestSchema.busIndex(.sfx)));

    var nb = NullBackend.init(allocator);
    defer nb.deinit();

    var samples: [1024]i16 = @splat(0);
    const pcm: sources.PcmData = .{
        .sample_rate = 44100,
        .channels = 1,
        .sample_format = .i16,
        .bytes = std.mem.sliceAsBytes(&samples),
    };

    var res = try TestSchema.Resources.init(&nb, .{
        .sounds = .{
            .laser = .{ .pcm = pcm },
            .click = .{ .encoded_bytes = .{ .format = .wav, .data = "RIFF..." } },
            // lazy_boom defaults to .unloaded
        },
        .streams = .{
            .bgm = .{ .file = "music/grid.ogg" },
        },
    });

    // 2 loaded sounds + 1 stream = 3 live resources
    try std.testing.expectEqual(@as(usize, 3), nb.liveResourceCount());
    try std.testing.expect(res.soundHandle(.laser).isValid());
    try std.testing.expect(res.soundHandle(.click).isValid());
    try std.testing.expect(!res.soundHandle(.lazy_boom).isValid());
    try std.testing.expect(res.streamHandle(.bgm).isValid());

    // Lazy load and atomic hot-swap on lazy_boom
    try res.loadSound(&nb, .lazy_boom, .{ .pcm = pcm });
    try std.testing.expect(res.soundHandle(.lazy_boom).isValid());
    try std.testing.expectEqual(@as(usize, 4), nb.liveResourceCount());

    const first_handle = res.soundHandle(.lazy_boom);
    try res.loadSound(&nb, .lazy_boom, .{ .file = "sfx/boom.wav" });
    try std.testing.expect(res.soundHandle(.lazy_boom).isValid());
    try std.testing.expect(res.soundHandle(.lazy_boom) != first_handle);
    try std.testing.expectEqual(@as(usize, 4), nb.liveResourceCount());

    // Failure during replacement preserves prior handle with zero leaks
    nb.fail_next_create = true;
    const prev_handle = res.soundHandle(.lazy_boom);
    try std.testing.expectError(error.BackendCreateFailed, res.loadSound(&nb, .lazy_boom, .{ .pcm = pcm }));
    try std.testing.expectEqual(prev_handle, res.soundHandle(.lazy_boom));

    res.deinit(&nb);
    try std.testing.expect(!nb.hasLeaks());
    try std.testing.expectEqual(@as(u32, 0), nb.invalid_handle_uses);
}
