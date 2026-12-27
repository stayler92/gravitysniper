//! One atomic reference-clear map per levels mount, keyed by document ID.
const std = @import("std");
const gravity_sniper = @import("gravity_sniper");
const z = @import("zstorage");
const content_storage = @import("content_storage.zig");

const sim_rc = gravity_sniper.reference_clear;
pub const ReferenceShot = sim_rc.ReferenceShot;
pub const ReferenceClear = sim_rc.ReferenceClear;

pub const SCHEMA_VERSION: u32 = 1;
pub const FILENAME = "reference_clears.json";

pub const ParseError = sim_rc.ValidationError || sim_rc.CapacityError || error{
    InvalidJson,
    ExpectedObject,
    ExpectedArray,
    ExpectedNumber,
    ExpectedInteger,
    MissingField,
    MissingSchemaVersion,
    UnsupportedSchemaVersion,
    InvalidLevelId,
    NegativeReleaseTick,
    OutOfMemory,
};

pub const LoadError = ParseError || error{
    NotFound,
    IoError,
};

pub const ReferenceClears = struct {
    schema_version: u32 = SCHEMA_VERSION,
    holes: std.StringArrayHashMapUnmanaged(ReferenceClear) = .empty,

    pub const empty: ReferenceClears = .{};

    pub fn deinit(self: *ReferenceClears, allocator: std.mem.Allocator) void {
        for (self.holes.keys()) |k| allocator.free(k);
        self.holes.deinit(allocator);
        self.* = .empty;
    }

    pub fn count(self: *const ReferenceClears) usize {
        return self.holes.count();
    }

    pub fn get(self: *const ReferenceClears, level_id: []const u8) ?ReferenceClear {
        return self.holes.get(level_id);
    }

    pub fn contains(self: *const ReferenceClears, level_id: []const u8) bool {
        return self.holes.contains(level_id);
    }

    pub fn put(
        self: *ReferenceClears,
        allocator: std.mem.Allocator,
        level_id: []const u8,
        clear: ReferenceClear,
    ) (sim_rc.ValidationError || error{ InvalidLevelId, OutOfMemory })!void {
        if (level_id.len == 0) return error.InvalidLevelId;
        try clear.validate();

        if (self.holes.getPtr(level_id)) |existing| {
            existing.* = clear;
            return;
        }
        const key_copy = try allocator.dupe(u8, level_id);
        errdefer allocator.free(key_copy);
        try self.holes.put(allocator, key_copy, clear);
    }
};

// ============================================================================
// Serialization
// ============================================================================

pub fn serialize(allocator: std.mem.Allocator, clears: *const ReferenceClears) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    errdefer out.deinit();
    try write(allocator, &out.writer, clears);
    return try out.toOwnedSlice();
}

pub fn write(
    allocator: std.mem.Allocator,
    writer: anytype,
    clears: *const ReferenceClears,
) !void {
    const keys = try allocator.dupe([]const u8, clears.holes.keys());
    defer allocator.free(keys);
    std.mem.sort([]const u8, keys, {}, struct {
        fn lessThan(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.lessThan);

    try writer.writeAll("{\n");
    try writer.print("  \"schema_version\": {d},\n", .{clears.schema_version});
    try writer.writeAll("  \"holes\": {");
    if (keys.len > 0) {
        try writer.writeAll("\n");
        for (keys, 0..) |level_id, idx| {
            const clear = clears.holes.get(level_id).?;
            try writer.writeAll("    ");
            try writeJsonString(writer, level_id);
            try writer.writeAll(": {\n      \"shots\": [\n");
            for (clear.slice(), 0..) |raw_shot, sidx| {
                const shot = raw_shot.quantize();
                const angle_deg: f32 = if (shot.angle_deg == 0.0) 0.0 else shot.angle_deg;
                const power: f32 = if (shot.power == 0.0) 0.0 else shot.power;
                try writer.print("        {{ \"angle_deg\": {d:.2}, \"power\": {d:.3}", .{
                    angle_deg,
                    power,
                });
                if (shot.release_tick) |rt| {
                    try writer.print(", \"release_tick\": {d}", .{rt});
                }
                try writer.writeAll(" }");
                if (sidx + 1 < clear.count) {
                    try writer.writeAll(",\n");
                } else {
                    try writer.writeAll("\n");
                }
            }
            try writer.writeAll("      ]\n    }");
            if (idx + 1 < keys.len) {
                try writer.writeAll(",\n");
            } else {
                try writer.writeAll("\n");
            }
        }
        try writer.writeAll("  ");
    }
    try writer.writeAll("}\n}\n");
}

fn writeJsonString(writer: anytype, s: []const u8) !void {
    try writer.writeByte('"');
    for (s) |c| {
        switch (c) {
            '"' => try writer.writeAll("\\\""),
            '\\' => try writer.writeAll("\\\\"),
            '\n' => try writer.writeAll("\\n"),
            '\r' => try writer.writeAll("\\r"),
            '\t' => try writer.writeAll("\\t"),
            0x08 => try writer.writeAll("\\b"),
            0x0c => try writer.writeAll("\\f"),
            else => {
                if (c < 0x20) {
                    try writer.print("\\u{x:0>4}", .{c});
                } else {
                    try writer.writeByte(c);
                }
            },
        }
    }
    try writer.writeByte('"');
}

// ============================================================================
// Deserialization
// ============================================================================

pub fn parse(allocator: std.mem.Allocator, json_bytes: []const u8) ParseError!ReferenceClears {
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, json_bytes, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidJson,
    };
    defer parsed.deinit();

    const root_obj = switch (parsed.value) {
        .object => |obj| obj,
        else => return error.ExpectedObject,
    };

    const version_val = root_obj.get("schema_version") orelse return error.MissingSchemaVersion;
    const version_i64: i64 = switch (version_val) {
        .integer => |i| i,
        else => return error.ExpectedInteger,
    };
    if (version_i64 != SCHEMA_VERSION) return error.UnsupportedSchemaVersion;

    const holes_val = root_obj.get("holes") orelse return error.MissingField;
    const holes_obj = switch (holes_val) {
        .object => |obj| obj,
        else => return error.ExpectedObject,
    };

    var out: ReferenceClears = .{ .schema_version = SCHEMA_VERSION };
    errdefer out.deinit(allocator);

    var it = holes_obj.iterator();
    while (it.next()) |kv| {
        const level_id = kv.key_ptr.*;
        if (level_id.len == 0) return error.InvalidLevelId;

        const entry_obj = switch (kv.value_ptr.*) {
            .object => |obj| obj,
            else => return error.ExpectedObject,
        };
        const shots_val = entry_obj.get("shots") orelse return error.MissingField;
        const shots_arr = switch (shots_val) {
            .array => |arr| arr,
            else => return error.ExpectedArray,
        };

        var clear: ReferenceClear = .empty;
        for (shots_arr.items) |shot_val| {
            const shot_obj = switch (shot_val) {
                .object => |obj| obj,
                else => return error.ExpectedObject,
            };
            const angle_deg = try requireF32(shot_obj, "angle_deg");
            const power = try requireF32(shot_obj, "power");
            const release_tick = try optionalReleaseTick(shot_obj, "release_tick");

            try clear.push(.{
                .angle_deg = angle_deg,
                .power = power,
                .release_tick = release_tick,
            });
        }

        try out.put(allocator, level_id, clear);
    }

    return out;
}

fn requireF32(obj: std.json.ObjectMap, key: []const u8) ParseError!f32 {
    const val = obj.get(key) orelse return error.MissingField;
    return switch (val) {
        .float => |f| @floatCast(f),
        .integer => |i| @floatFromInt(i),
        else => return error.ExpectedNumber,
    };
}

fn optionalReleaseTick(obj: std.json.ObjectMap, key: []const u8) ParseError!?u32 {
    const val = obj.get(key) orelse return null;
    return switch (val) {
        .null => null,
        .integer => |i| {
            if (i < 0 or i > std.math.maxInt(u32)) return error.NegativeReleaseTick;
            return @intCast(i);
        },
        else => return error.ExpectedInteger,
    };
}

// ============================================================================
// Store Helpers
// ============================================================================

pub fn load(store: content_storage.Store) LoadError!ReferenceClears {
    const bytes = store.backend.readAll(store.io, store.allocator, FILENAME, .{}) catch |err| switch (err) {
        error.FileNotFound => return error.NotFound,
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.IoError,
    };
    defer store.allocator.free(bytes);

    return try parse(store.allocator, bytes);
}

pub fn save(store: content_storage.Store, clears: *const ReferenceClears) !void {
    const payload = try serialize(store.allocator, clears);
    defer store.allocator.free(payload);

    try store.backend.writeAtomic(store.io, store.allocator, FILENAME, payload);
}

/// Loads (or initializes if missing) the mount's `reference_clears.json`, updates only
/// `level_id` while preserving all sibling hole entries, and writes atomically.
pub fn upsertHole(
    store: content_storage.Store,
    level_id: []const u8,
    clear: ReferenceClear,
) !void {
    if (level_id.len == 0) return error.InvalidLevelId;
    try clear.validate();

    var clears = load(store) catch |err| switch (err) {
        error.NotFound => ReferenceClears.empty,
        else => return err,
    };
    defer clears.deinit(store.allocator);

    try clears.put(store.allocator, level_id, clear);
    try save(store, &clears);
}

// ============================================================================
// TESTS
// ============================================================================

const testing = std.testing;

test "reference_clear_storage - deterministic round-trip, upsert preservation, and precision" {
    const alloc = testing.allocator;
    var mem = z.MemoryBackend.init(alloc);
    defer mem.deinit();
    const store: content_storage.Store = .{
        .backend = z.backend(&mem),
        .io = testing.io,
        .allocator = alloc,
    };

    try testing.expectError(error.NotFound, load(store));
    // Upsert hole B then hole A; serialization must sort keys deterministically.
    const clear_b = try ReferenceClear.fromSlice(&.{
        .{ .angle_deg = 12.345, .power = 0.5126, .release_tick = 144 },
        .{ .angle_deg = -4.0, .power = 0.8, .release_tick = 260 },
    });
    const clear_a = try ReferenceClear.fromSlice(&.{
        .{ .angle_deg = -15.764, .power = 0.6426, .release_tick = null },
    });
    try upsertHole(store, "bh_02_second", clear_b);
    try upsertHole(store, "bh_01_first", clear_a);

    var reloaded = try load(store);
    defer reloaded.deinit(alloc);
    try testing.expectEqual(@as(u32, SCHEMA_VERSION), reloaded.schema_version);
    try testing.expectEqual(@as(usize, 2), reloaded.count());

    const got_a = reloaded.get("bh_01_first").?;
    try testing.expectEqual(@as(usize, 1), got_a.count);
    try testing.expectApproxEqAbs(@as(f32, -15.76), got_a.slice()[0].angle_deg, 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 0.643), got_a.slice()[0].power, 1e-5);
    try testing.expectEqual(@as(?u32, null), got_a.slice()[0].release_tick);

    const got_b = reloaded.get("bh_02_second").?;
    try testing.expectEqual(@as(usize, 2), got_b.count);
    try testing.expectApproxEqAbs(@as(f32, 12.35), got_b.slice()[0].angle_deg, 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 0.513), got_b.slice()[0].power, 1e-5);
    try testing.expectEqual(@as(?u32, 144), got_b.slice()[0].release_tick);
    try testing.expectEqual(@as(?u32, 260), got_b.slice()[1].release_tick);

    // Deterministic output: serializing again yields identical bytes and lists bh_01 before bh_02.
    const bytes1 = try serialize(alloc, &reloaded);
    defer alloc.free(bytes1);
    const on_disk = try store.backend.readAll(testing.io, alloc, FILENAME, .{});
    defer alloc.free(on_disk);
    try testing.expectEqualStrings(bytes1, on_disk);
    const idx_a = std.mem.indexOf(u8, bytes1, "\"bh_01_first\"").?;
    const idx_b = std.mem.indexOf(u8, bytes1, "\"bh_02_second\"").?;
    try testing.expect(idx_a < idx_b);
    try testing.expect(std.mem.indexOf(u8, bytes1, "\"release_tick\": 144") != null);

    // A relocated document still addresses the same entry.
    var level = try gravity_sniper.level_adapter.createStarterLevel(alloc);
    defer level.deinit(alloc);
    try level.setId(alloc, "bh_01_first");
    try store.saveLevelJson("old.level.json", &level, .{});
    try store.saveLevelJson("nested/moved.level.json", &level, .{});
    try store.backend.delete(testing.io, "old.level.json");
    var moved = try store.loadLevelJson("nested/moved.level.json");
    defer moved.deinit(alloc);
    const updated_a = try ReferenceClear.fromSlice(&.{
        .{ .angle_deg = -10.50, .power = 0.700, .release_tick = null },
    });
    try upsertHole(store, moved.id, updated_a);
    var reloaded2 = try load(store);
    defer reloaded2.deinit(alloc);
    try testing.expectEqual(@as(usize, 2), reloaded2.count());
    try testing.expectApproxEqAbs(@as(f32, -10.50), reloaded2.get("bh_01_first").?.slice()[0].angle_deg, 1e-5);
    try testing.expectEqualDeep(got_b.slice(), reloaded2.get("bh_02_second").?.slice());
}

test "reference_clear_storage - rejects missing, malformed, unsupported schema, and invalid shot bounds" {
    const alloc = testing.allocator;
    var mem = z.MemoryBackend.init(alloc);
    defer mem.deinit();
    const store: content_storage.Store = .{
        .backend = z.backend(&mem),
        .io = testing.io,
        .allocator = alloc,
    };

    const clear = try ReferenceClear.fromSlice(&.{.{ .angle_deg = 0, .power = 0.6 }});
    const cases = [_]struct { []const u8, anyerror }{
        .{ "{ broken", error.InvalidJson },
        .{ "{\"schema_version\":2,\"holes\":{}}", error.UnsupportedSchemaVersion },
        .{ "{\"schema_version\":1,\"holes\":{\"a\":{}}}", error.MissingField },
    };
    for (cases) |case| {
        try store.backend.writeAtomic(testing.io, alloc, FILENAME, case[0]);
        try testing.expectError(case[1], upsertHole(store, "other", clear));
        const unchanged = try store.backend.readAll(testing.io, alloc, FILENAME, .{});
        defer alloc.free(unchanged);
        try testing.expectEqualStrings(case[0], unchanged);
    }

    // Unsupported schema_version.
    try testing.expectError(
        error.UnsupportedSchemaVersion,
        parse(alloc, "{ \"schema_version\": 99, \"holes\": {} }"),
    );

    // Empty shots array -> EmptyClear.
    try testing.expectError(
        error.EmptyClear,
        parse(alloc, "{ \"schema_version\": 1, \"holes\": { \"h1\": { \"shots\": [] } } }"),
    );

    // Out-of-range angle -> AngleOutOfRange.
    try testing.expectError(
        error.AngleOutOfRange,
        parse(alloc, "{ \"schema_version\": 1, \"holes\": { \"h1\": { \"shots\": [{ \"angle_deg\": 90.0, \"power\": 0.5 }] } } }"),
    );

    // Out-of-range power -> PowerOutOfRange.
    try testing.expectError(
        error.PowerOutOfRange,
        parse(alloc, "{ \"schema_version\": 1, \"holes\": { \"h1\": { \"shots\": [{ \"angle_deg\": 0.0, \"power\": 1.5 }] } } }"),
    );

    // Negative release_tick -> NegativeReleaseTick.
    try testing.expectError(
        error.NegativeReleaseTick,
        parse(alloc, "{ \"schema_version\": 1, \"holes\": { \"h1\": { \"shots\": [{ \"angle_deg\": 0.0, \"power\": 0.5, \"release_tick\": -1 }] } } }"),
    );
}
