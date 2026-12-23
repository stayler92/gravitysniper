//! JSON serializer and parser for `.level.json` and `.pack.json`.
//!
//! Enforces `schema_version` validation and preserves all shapes, typed properties
//! (`bool`, `int`, `float`, `string`, `enum_val`, `vec2`), entity links, and
//! anchor-relative analytical motion paths across round-trips.
const std = @import("std");
const doc = @import("document.zig");
const pack_mod = @import("pack.zig");

pub const ParseError = error{
    InvalidJson,
    ExpectedObject,
    ExpectedArray,
    ExpectedString,
    ExpectedNumber,
    ExpectedInteger,
    MissingField,
    MissingSchemaVersion,
    UnsupportedSchemaVersion,
    InvalidShapeType,
    InvalidMotionType,
    InvalidPropValue,
    InvalidEntityId,
    OutOfMemory,
};

// ============================================================================
// Serialization
// ============================================================================

pub fn serializeLevel(allocator: std.mem.Allocator, level: *const doc.Level) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    errdefer out.deinit();
    try writeLevel(&out.writer, level);
    return try out.toOwnedSlice();
}

pub fn writeLevel(writer: anytype, level: *const doc.Level) !void {
    try writer.writeAll("{\n");
    try writer.print("  \"schema_version\": {d},\n", .{level.schema_version});
    try writer.writeAll("  \"game\": ");
    try writeJsonString(writer, level.game);
    try writer.writeAll(",\n  \"id\": ");
    try writeJsonString(writer, level.id);
    try writer.writeAll(",\n  \"name\": ");
    try writeJsonString(writer, level.name);
    try writer.writeAll(",\n  \"bounds\": { \"width\": ");
    try writeJsonFloat(writer, level.bounds.width);
    try writer.writeAll(", \"height\": ");
    try writeJsonFloat(writer, level.bounds.height);
    try writer.writeAll(" },\n");

    try writer.writeAll("  \"meta\": ");
    try writePropMap(writer, level.meta.items, 2);
    try writer.writeAll(",\n");

    try writer.writeAll("  \"entities\": [");
    if (level.entities.items.len > 0) {
        try writer.writeAll("\n");
        for (level.entities.items, 0..) |*entity, idx| {
            try writeEntity(writer, entity);
            if (idx + 1 < level.entities.items.len) {
                try writer.writeAll(",\n");
            } else {
                try writer.writeAll("\n");
            }
        }
        try writer.writeAll("  ");
    }
    try writer.writeAll("]\n}\n");
}

fn writeEntity(writer: anytype, entity: *const doc.Entity) !void {
    try writer.writeAll("    {\n");
    try writer.print("      \"id\": {d},\n", .{entity.id});
    try writer.writeAll("      \"kind\": ");
    try writeJsonString(writer, entity.kind);
    try writer.writeAll(",\n      \"pos\": { \"x\": ");
    try writeJsonFloat(writer, entity.pos.x);
    try writer.writeAll(", \"y\": ");
    try writeJsonFloat(writer, entity.pos.y);
    try writer.writeAll(" },\n      \"rot\": ");
    try writeJsonFloat(writer, entity.rot);
    try writer.writeAll(",\n      \"shape\": ");
    try writeShape(writer, entity.shape);
    try writer.writeAll(",\n      \"props\": ");
    try writePropMap(writer, entity.props.items, 6);
    try writer.writeAll(",\n      \"links\": ");
    try writeLinks(writer, entity.links.items);
    try writer.writeAll(",\n      \"motion\": ");
    try writeMotion(writer, entity.motion);
    try writer.writeAll("\n    }");
}

fn writeShape(writer: anytype, shape: doc.Shape) !void {
    switch (shape) {
        .point => try writer.writeAll("{ \"type\": \"point\" }"),
        .circle => |c| {
            try writer.writeAll("{ \"type\": \"circle\", \"radius\": ");
            try writeJsonFloat(writer, c.radius);
            try writer.writeAll(" }");
        },
        .rect => |r| {
            try writer.writeAll("{ \"type\": \"rect\", \"half_w\": ");
            try writeJsonFloat(writer, r.half_w);
            try writer.writeAll(", \"half_h\": ");
            try writeJsonFloat(writer, r.half_h);
            try writer.writeAll(" }");
        },
        .segment => |s| {
            try writer.writeAll("{ \"type\": \"segment\", \"half_length\": ");
            try writeJsonFloat(writer, s.half_length);
            try writer.writeAll(", \"thickness\": ");
            try writeJsonFloat(writer, s.thickness);
            try writer.writeAll(" }");
        },
    }
}

fn writeMotion(writer: anytype, motion: doc.MotionSpec) !void {
    switch (motion) {
        .static => try writer.writeAll("{ \"type\": \"static\" }"),
        .patrol => |p| {
            try writer.writeAll("{ \"type\": \"patrol\", \"dx\": ");
            try writeJsonFloat(writer, p.dx);
            try writer.writeAll(", \"dy\": ");
            try writeJsonFloat(writer, p.dy);
            try writer.writeAll(", \"freq_hz\": ");
            try writeJsonFloat(writer, p.freq_hz);
            try writer.writeAll(", \"phase\": ");
            try writeJsonFloat(writer, p.phase);
            try writer.writeAll(" }");
        },
        .orbit => |o| {
            try writer.writeAll("{ \"type\": \"orbit\", \"radius\": ");
            try writeJsonFloat(writer, o.radius);
            try writer.writeAll(", \"angular_vel\": ");
            try writeJsonFloat(writer, o.angular_vel);
            try writer.writeAll(", \"phase\": ");
            try writeJsonFloat(writer, o.phase);
            try writer.writeAll(" }");
        },
    }
}

fn writeLinks(writer: anytype, links: []const doc.LinkEntry) !void {
    if (links.len == 0) {
        try writer.writeAll("{}");
        return;
    }
    try writer.writeAll("{ ");
    for (links, 0..) |l, idx| {
        if (idx > 0) try writer.writeAll(", ");
        try writeJsonString(writer, l.role);
        try writer.print(": {d}", .{l.target_id});
    }
    try writer.writeAll(" }");
}

fn writePropMap(writer: anytype, entries: []const doc.PropEntry, indent: usize) !void {
    if (entries.len == 0) {
        try writer.writeAll("{}");
        return;
    }
    try writer.writeAll("{\n");
    for (entries, 0..) |entry, idx| {
        try writeSpaces(writer, indent + 2);
        try writeJsonString(writer, entry.key);
        try writer.writeAll(": ");
        try writePropValue(writer, entry.value);
        if (idx + 1 < entries.len) {
            try writer.writeAll(",\n");
        } else {
            try writer.writeAll("\n");
        }
    }
    try writeSpaces(writer, indent);
    try writer.writeAll("}");
}

fn writePropValue(writer: anytype, value: doc.PropValue) !void {
    switch (value) {
        .bool => |b| try writer.writeAll(if (b) "true" else "false"),
        .int => |i| try writer.print("{d}", .{i}),
        .float => |f| try writeJsonFloat(writer, f),
        .string => |s| try writeJsonString(writer, s),
        .enum_val => |s| {
            try writer.writeAll("{ \"enum\": ");
            try writeJsonString(writer, s);
            try writer.writeAll(" }");
        },
        .vec2 => |v| {
            try writer.writeAll("{ \"x\": ");
            try writeJsonFloat(writer, v.x);
            try writer.writeAll(", \"y\": ");
            try writeJsonFloat(writer, v.y);
            try writer.writeAll(" }");
        },
    }
}

pub fn serializePack(allocator: std.mem.Allocator, pack: *const pack_mod.PackManifest) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    errdefer out.deinit();
    try writePack(&out.writer, pack);
    return try out.toOwnedSlice();
}

pub fn writePack(writer: anytype, pack: *const pack_mod.PackManifest) !void {
    try writer.writeAll("{\n");
    try writer.print("  \"schema_version\": {d},\n", .{pack.schema_version});
    try writer.writeAll("  \"game\": ");
    try writeJsonString(writer, pack.game);
    try writer.writeAll(",\n  \"name\": ");
    try writeJsonString(writer, pack.name);
    try writer.writeAll(",\n  \"meta\": ");
    try writePropMap(writer, pack.meta.items, 2);
    try writer.writeAll(",\n  \"levels\": [");
    if (pack.levels.items.len > 0) {
        try writer.writeAll("\n");
        for (pack.levels.items, 0..) |path, idx| {
            try writer.writeAll("    ");
            try writeJsonString(writer, path);
            if (idx + 1 < pack.levels.items.len) {
                try writer.writeAll(",\n");
            } else {
                try writer.writeAll("\n");
            }
        }
        try writer.writeAll("  ");
    }
    try writer.writeAll("]\n}\n");
}

fn writeSpaces(writer: anytype, count: usize) !void {
    var i: usize = 0;
    while (i < count) : (i += 1) {
        try writer.writeByte(' ');
    }
}

fn writeJsonFloat(writer: anytype, value: anytype) !void {
    const f: f64 = @floatCast(value);
    const clean: f64 = if (!std.math.isFinite(f)) 0.0 else if (f == 0.0) 0.0 else f;
    var buf: [64]u8 = undefined;
    const formatted = std.fmt.bufPrint(&buf, "{d}", .{clean}) catch "0.0";
    try writer.writeAll(formatted);
    if (std.mem.indexOfAny(u8, formatted, ".eE") == null) {
        try writer.writeAll(".0");
    }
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

pub fn parseLevel(allocator: std.mem.Allocator, json_bytes: []const u8) ParseError!doc.Level {
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, json_bytes, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidJson,
    };
    defer parsed.deinit();

    const root_obj = switch (parsed.value) {
        .object => |obj| obj,
        else => return error.ExpectedObject,
    };

    const schema_version = try parseSchemaVersion(root_obj);
    const game = try requireString(root_obj, "game");
    const id = try requireString(root_obj, "id");
    const name = try requireString(root_obj, "name");

    const bounds_val = root_obj.get("bounds") orelse return error.MissingField;
    const bounds_obj = switch (bounds_val) {
        .object => |obj| obj,
        else => return error.ExpectedObject,
    };
    const bounds: doc.Bounds = .{
        .width = try requireF32(bounds_obj, "width"),
        .height = try requireF32(bounds_obj, "height"),
    };

    var level = try doc.Level.init(allocator, game, id, name, bounds);
    errdefer level.deinit(allocator);
    level.schema_version = schema_version;

    if (root_obj.get("meta")) |meta_val| {
        const meta_obj = switch (meta_val) {
            .object => |obj| obj,
            else => return error.ExpectedObject,
        };
        var it = meta_obj.iterator();
        while (it.next()) |kv| {
            const pv = try parsePropValue(allocator, kv.value_ptr.*);
            errdefer pv.deinit(allocator);
            try level.setMeta(allocator, kv.key_ptr.*, pv);
            pv.deinit(allocator);
        }
    }

    const entities_val = root_obj.get("entities") orelse return error.MissingField;
    const entities_arr = switch (entities_val) {
        .array => |arr| arr,
        else => return error.ExpectedArray,
    };

    for (entities_arr.items) |ent_val| {
        var entity = try parseEntity(allocator, ent_val);
        errdefer entity.deinit(allocator);
        try level.entities.append(allocator, entity);
    }
    level.syncNextEntityId();

    return level;
}

fn parseEntity(allocator: std.mem.Allocator, value: std.json.Value) ParseError!doc.Entity {
    const obj = switch (value) {
        .object => |o| o,
        else => return error.ExpectedObject,
    };

    const raw_id = try requireI64(obj, "id");
    if (raw_id <= 0 or raw_id > std.math.maxInt(doc.EntityId)) return error.InvalidEntityId;
    const id: doc.EntityId = @intCast(raw_id);

    const kind = try requireString(obj, "kind");
    const pos = try parseVec2Field(obj, "pos");
    const rot: f32 = if (obj.get("rot")) |rot_val| try valueAsF32(rot_val) else 0.0;
    const shape_val = obj.get("shape") orelse return error.MissingField;
    const shape = try parseShape(shape_val);

    var entity = try doc.Entity.init(allocator, id, kind, pos, shape);
    errdefer entity.deinit(allocator);
    entity.rot = rot;

    if (obj.get("props")) |props_val| {
        const props_obj = switch (props_val) {
            .object => |o| o,
            else => return error.ExpectedObject,
        };
        var it = props_obj.iterator();
        while (it.next()) |kv| {
            const pv = try parsePropValue(allocator, kv.value_ptr.*);
            errdefer pv.deinit(allocator);
            try entity.setProp(allocator, kv.key_ptr.*, pv);
            pv.deinit(allocator);
        }
    }

    if (obj.get("links")) |links_val| {
        const links_obj = switch (links_val) {
            .object => |o| o,
            else => return error.ExpectedObject,
        };
        var it = links_obj.iterator();
        while (it.next()) |kv| {
            const tid = try valueAsI64(kv.value_ptr.*);
            if (tid <= 0 or tid > std.math.maxInt(doc.EntityId)) return error.InvalidEntityId;
            try entity.setLink(allocator, kv.key_ptr.*, @intCast(tid));
        }
    }

    if (obj.get("motion")) |motion_val| {
        entity.motion = try parseMotion(motion_val);
    }

    return entity;
}

fn parseShape(value: std.json.Value) ParseError!doc.Shape {
    const obj = switch (value) {
        .object => |o| o,
        else => return error.ExpectedObject,
    };
    const shape_type = try requireString(obj, "type");
    if (std.mem.eql(u8, shape_type, "point")) {
        return .point;
    } else if (std.mem.eql(u8, shape_type, "circle")) {
        return .{ .circle = .{ .radius = try requireF32(obj, "radius") } };
    } else if (std.mem.eql(u8, shape_type, "rect")) {
        return .{ .rect = .{
            .half_w = try requireF32(obj, "half_w"),
            .half_h = try requireF32(obj, "half_h"),
        } };
    } else if (std.mem.eql(u8, shape_type, "segment")) {
        const thickness: f32 = if (obj.get("thickness")) |tv| try valueAsF32(tv) else 6.0;
        return .{ .segment = .{
            .half_length = try requireF32(obj, "half_length"),
            .thickness = thickness,
        } };
    }
    return error.InvalidShapeType;
}

fn parseMotion(value: std.json.Value) ParseError!doc.MotionSpec {
    const obj = switch (value) {
        .object => |o| o,
        else => return error.ExpectedObject,
    };
    const motion_type = try requireString(obj, "type");
    if (std.mem.eql(u8, motion_type, "static")) {
        return .static;
    } else if (std.mem.eql(u8, motion_type, "patrol")) {
        return .{ .patrol = .{
            .dx = try requireF32(obj, "dx"),
            .dy = try requireF32(obj, "dy"),
            .freq_hz = try requireF32(obj, "freq_hz"),
            .phase = if (obj.get("phase")) |pv| try valueAsF32(pv) else 0.0,
        } };
    } else if (std.mem.eql(u8, motion_type, "orbit")) {
        return .{ .orbit = .{
            .radius = try requireF32(obj, "radius"),
            .angular_vel = try requireF32(obj, "angular_vel"),
            .phase = if (obj.get("phase")) |pv| try valueAsF32(pv) else 0.0,
        } };
    }
    return error.InvalidMotionType;
}

fn parsePropValue(allocator: std.mem.Allocator, value: std.json.Value) ParseError!doc.PropValue {
    return switch (value) {
        .bool => |b| .{ .bool = b },
        .integer => |i| .{ .int = i },
        .float => |f| .{ .float = f },
        .number_string => |s| {
            if (std.fmt.parseInt(i64, s, 10)) |i| return .{ .int = i } else |_| {}
            const f = std.fmt.parseFloat(f64, s) catch return error.ExpectedNumber;
            return .{ .float = f };
        },
        .string => |s| .{ .string = try allocator.dupe(u8, s) },
        .object => |obj| {
            if (obj.get("enum")) |ev| {
                const s = switch (ev) {
                    .string => |str| str,
                    else => return error.ExpectedString,
                };
                return .{ .enum_val = try allocator.dupe(u8, s) };
            }
            if (obj.get("x") != null and obj.get("y") != null) {
                return .{ .vec2 = .{
                    .x = try requireF32(obj, "x"),
                    .y = try requireF32(obj, "y"),
                } };
            }
            return error.InvalidPropValue;
        },
        else => error.InvalidPropValue,
    };
}

pub fn parsePack(allocator: std.mem.Allocator, json_bytes: []const u8) ParseError!pack_mod.PackManifest {
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, json_bytes, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidJson,
    };
    defer parsed.deinit();

    const root_obj = switch (parsed.value) {
        .object => |o| o,
        else => return error.ExpectedObject,
    };

    const schema_version = try parseSchemaVersion(root_obj);
    const game = try requireString(root_obj, "game");
    const name = try requireString(root_obj, "name");

    var pack = try pack_mod.PackManifest.init(allocator, game, name);
    errdefer pack.deinit(allocator);
    pack.schema_version = schema_version;

    if (root_obj.get("meta")) |meta_val| {
        const meta_obj = switch (meta_val) {
            .object => |o| o,
            else => return error.ExpectedObject,
        };
        var it = meta_obj.iterator();
        while (it.next()) |kv| {
            const pv = try parsePropValue(allocator, kv.value_ptr.*);
            errdefer pv.deinit(allocator);
            try pack.setMeta(allocator, kv.key_ptr.*, pv);
            pv.deinit(allocator);
        }
    }

    const levels_val = root_obj.get("levels") orelse return error.MissingField;
    const levels_arr = switch (levels_val) {
        .array => |arr| arr,
        else => return error.ExpectedArray,
    };
    for (levels_arr.items) |lv| {
        const path = switch (lv) {
            .string => |s| s,
            else => return error.ExpectedString,
        };
        try pack.addLevelPath(allocator, path);
    }

    return pack;
}

fn parseSchemaVersion(obj: std.json.ObjectMap) ParseError!u32 {
    const val = obj.get("schema_version") orelse return error.MissingSchemaVersion;
    const ver = valueAsI64(val) catch return error.UnsupportedSchemaVersion;
    if (ver <= 0 or ver > doc.CURRENT_SCHEMA_VERSION) return error.UnsupportedSchemaVersion;
    return @intCast(ver);
}

fn parseVec2Field(obj: std.json.ObjectMap, key: []const u8) ParseError!doc.Vec2 {
    const val = obj.get(key) orelse return error.MissingField;
    const vobj = switch (val) {
        .object => |o| o,
        else => return error.ExpectedObject,
    };
    return .{
        .x = try requireF32(vobj, "x"),
        .y = try requireF32(vobj, "y"),
    };
}

fn requireString(obj: std.json.ObjectMap, key: []const u8) ParseError![]const u8 {
    const val = obj.get(key) orelse return error.MissingField;
    return switch (val) {
        .string => |s| s,
        else => error.ExpectedString,
    };
}

fn requireF32(obj: std.json.ObjectMap, key: []const u8) ParseError!f32 {
    const val = obj.get(key) orelse return error.MissingField;
    return valueAsF32(val);
}

fn requireI64(obj: std.json.ObjectMap, key: []const u8) ParseError!i64 {
    const val = obj.get(key) orelse return error.MissingField;
    return valueAsI64(val);
}

fn valueAsF32(val: std.json.Value) ParseError!f32 {
    return switch (val) {
        .float => |f| @floatCast(f),
        .integer => |i| @floatFromInt(i),
        .number_string => |s| std.fmt.parseFloat(f32, s) catch error.ExpectedNumber,
        else => error.ExpectedNumber,
    };
}

fn valueAsI64(val: std.json.Value) ParseError!i64 {
    return switch (val) {
        .integer => |i| i,
        .number_string => |s| std.fmt.parseInt(i64, s, 10) catch error.ExpectedInteger,
        else => error.ExpectedInteger,
    };
}

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

test "JSON round-trip preserves all shapes, prop types, links, and motion paths" {
    const alloc = testing.allocator;
    var level = try doc.Level.init(alloc, "gravity_sniper", "hole_test", "Round Trip \"Test\"", .{ .width = 1200, .height = 720 });
    defer level.deinit(alloc);

    try level.setMeta(alloc, "par", .{ .int = 3 });
    try level.setMeta(alloc, "author", .{ .string = "tester" });
    try level.setMeta(alloc, "featured", .{ .bool = true });
    try level.setMeta(alloc, "difficulty", .{ .enum_val = "hard" });
    try level.setMeta(alloc, "gravity_scale", .{ .float = 1.5 });
    try level.setMeta(alloc, "offset", .{ .vec2 = .{ .x = 12.5, .y = -4.25 } });

    _ = try level.addEntity(alloc, "tee", .{ .x = 72, .y = 360 }, .point);

    const bh = try level.addEntity(alloc, "black_hole", .{ .x = 560, .y = 240 }, .{ .circle = .{ .radius = 24 } });
    try bh.setProp(alloc, "mass", .{ .float = 2400.0 });
    bh.motion = .{ .orbit = .{ .radius = 75.0, .angular_vel = 1.25, .phase = 0.5 } };

    const wall = try level.addEntity(alloc, "block", .{ .x = 620, .y = 510 }, .{ .rect = .{ .half_w = 18, .half_h = 140 } });
    try wall.setProp(alloc, "max_hp", .{ .int = 0 });
    try wall.setProp(alloc, "destructible", .{ .bool = false });

    const refl = try level.addEntity(alloc, "reflector", .{ .x = 540, .y = 150 }, .{ .segment = .{ .half_length = 110, .thickness = 6 } });
    refl.rot = 0.25;
    refl.motion = .{ .patrol = .{ .dx = 0.0, .dy = 95.0, .freq_hz = 0.22, .phase = 1.1 } };

    const wa = try level.addEntity(alloc, "wormhole", .{ .x = 400, .y = 200 }, .{ .circle = .{ .radius = 22 } });
    const wa_id = wa.id;
    const wb = try level.addEntity(alloc, "wormhole", .{ .x = 850, .y = 500 }, .{ .circle = .{ .radius = 22 } });
    const wb_id = wb.id;
    try level.findEntityMut(wa_id).?.setLink(alloc, "pair", wb_id);
    try level.findEntityMut(wb_id).?.setLink(alloc, "pair", wa_id);

    const encoded = try serializeLevel(alloc, &level);
    defer alloc.free(encoded);

    var decoded = try parseLevel(alloc, encoded);
    defer decoded.deinit(alloc);

    try testing.expect(level.eql(&decoded));
}

test "JSON parser rejects missing or unsupported schema_version" {
    const alloc = testing.allocator;

    const missing_ver =
        \\{ "game": "g", "id": "1", "name": "N", "bounds": {"width": 100, "height": 100}, "entities": [] }
    ;
    try testing.expectError(error.MissingSchemaVersion, parseLevel(alloc, missing_ver));

    const future_ver =
        \\{ "schema_version": 99, "game": "g", "id": "1", "name": "N", "bounds": {"width": 100, "height": 100}, "entities": [] }
    ;
    try testing.expectError(error.UnsupportedSchemaVersion, parseLevel(alloc, future_ver));

    const zero_ver =
        \\{ "schema_version": 0, "game": "g", "id": "1", "name": "N", "bounds": {"width": 100, "height": 100}, "entities": [] }
    ;
    try testing.expectError(error.UnsupportedSchemaVersion, parseLevel(alloc, zero_ver));
}

test "JSON pack manifest round-trip preserves order and metadata" {
    const alloc = testing.allocator;
    var pack = try pack_mod.PackManifest.init(alloc, "gravity_sniper", "Shipped 10-Hole Course");
    defer pack.deinit(alloc);

    try pack.setMeta(alloc, "course_par", .{ .int = 30 });
    try pack.addLevelPath(alloc, "levels/hole_01.level.json");
    try pack.addLevelPath(alloc, "levels/hole_02.level.json");
    try pack.addLevelPath(alloc, "levels/hole_03.level.json");

    const encoded = try serializePack(alloc, &pack);
    defer alloc.free(encoded);

    var decoded = try parsePack(alloc, encoded);
    defer decoded.deinit(alloc);

    try testing.expect(pack.eql(&decoded));
}
