//! Structural and schema-driven validation for 2D level documents.
const std = @import("std");
const doc = @import("document.zig");
const schema_mod = @import("schema.zig");

pub const Severity = enum {
    warning,
    err,
};

pub const DiagnosticCode = enum {
    invalid_schema_version,
    invalid_bounds,
    invalid_entity_id,
    duplicate_entity_id,
    invalid_geometry,
    invalid_motion,
    dangling_link,
    broken_link_rule,
    unknown_entity_kind,
    disallowed_shape,
    axis_constraint_violated,
    motion_not_supported,
    invalid_prop_type,
    prop_out_of_range,
    invalid_enum_value,
    entity_count_below_min,
    entity_count_above_max,
};

pub const Diagnostic = struct {
    severity: Severity = .err,
    code: DiagnosticCode,
    entity_id: ?doc.EntityId = null,
    target_id: ?doc.EntityId = null,
    field: []const u8 = "",
    message: []const u8,
};

pub const ValidationReport = struct {
    diagnostics: std.ArrayList(Diagnostic) = .empty,

    pub fn deinit(self: *ValidationReport, allocator: std.mem.Allocator) void {
        for (self.diagnostics.items) |d| {
            if (d.field.len > 0) allocator.free(d.field);
            allocator.free(d.message);
        }
        self.diagnostics.deinit(allocator);
        self.* = undefined;
    }

    pub fn hasErrors(self: *const ValidationReport) bool {
        for (self.diagnostics.items) |d| {
            if (d.severity == .err) return true;
        }
        return false;
    }

    pub fn errorCount(self: *const ValidationReport) usize {
        var count: usize = 0;
        for (self.diagnostics.items) |d| {
            if (d.severity == .err) count += 1;
        }
        return count;
    }

    pub fn add(
        self: *ValidationReport,
        allocator: std.mem.Allocator,
        severity: Severity,
        code: DiagnosticCode,
        entity_id: ?doc.EntityId,
        target_id: ?doc.EntityId,
        field: []const u8,
        comptime fmt: []const u8,
        args: anytype,
    ) std.mem.Allocator.Error!void {
        const field_copy: []const u8 = if (field.len > 0) try allocator.dupe(u8, field) else "";
        errdefer if (field_copy.len > 0) allocator.free(field_copy);
        const msg = try std.fmt.allocPrint(allocator, fmt, args);
        errdefer allocator.free(msg);
        try self.diagnostics.append(allocator, .{
            .severity = severity,
            .code = code,
            .entity_id = entity_id,
            .target_id = target_id,
            .field = field_copy,
            .message = msg,
        });
    }
};

pub fn validateLevel(
    allocator: std.mem.Allocator,
    level: *const doc.Level,
    maybe_schema: ?*const schema_mod.Schema,
) std.mem.Allocator.Error!ValidationReport {
    var report: ValidationReport = .{};
    errdefer report.deinit(allocator);

    if (level.schema_version == 0 or level.schema_version > doc.CURRENT_SCHEMA_VERSION) {
        try report.add(
            allocator,
            .err,
            .invalid_schema_version,
            null,
            null,
            "schema_version",
            "unsupported schema_version {d} (supported: 1..{d})",
            .{ level.schema_version, doc.CURRENT_SCHEMA_VERSION },
        );
    }

    if (!level.bounds.isValid()) {
        try report.add(
            allocator,
            .err,
            .invalid_bounds,
            null,
            null,
            "bounds",
            "level bounds must be positive finite values (got {d}x{d})",
            .{ level.bounds.width, level.bounds.height },
        );
    }

    // Structural entity checks (IDs, geometry, motion, links)
    for (level.entities.items, 0..) |*entity, idx| {
        if (entity.id == 0) {
            try report.add(
                allocator,
                .err,
                .invalid_entity_id,
                entity.id,
                null,
                "id",
                "entity at index {d} has invalid id 0",
                .{idx},
            );
        } else {
            for (level.entities.items[0..idx]) |*prev| {
                if (prev.id == entity.id) {
                    try report.add(
                        allocator,
                        .err,
                        .duplicate_entity_id,
                        entity.id,
                        null,
                        "id",
                        "duplicate entity id {d}",
                        .{entity.id},
                    );
                    break;
                }
            }
        }

        if (!std.math.isFinite(entity.pos.x) or !std.math.isFinite(entity.pos.y) or !std.math.isFinite(entity.rot)) {
            try report.add(
                allocator,
                .err,
                .invalid_geometry,
                entity.id,
                null,
                "pos",
                "entity {d} has non-finite transform",
                .{entity.id},
            );
        }

        if (!entity.shape.isValid()) {
            try report.add(
                allocator,
                .err,
                .invalid_geometry,
                entity.id,
                null,
                "shape",
                "entity {d} ({s}) has non-positive or non-finite shape dimensions",
                .{ entity.id, entity.kind },
            );
        }

        switch (entity.motion) {
            .static => {},
            .patrol => |p| {
                if (!std.math.isFinite(p.dx) or !std.math.isFinite(p.dy) or !std.math.isFinite(p.freq_hz) or !std.math.isFinite(p.phase)) {
                    try report.add(allocator, .err, .invalid_motion, entity.id, null, "motion", "entity {d} has non-finite patrol motion", .{entity.id});
                }
            },
            .orbit => |o| {
                if (!std.math.isFinite(o.radius) or !std.math.isFinite(o.angular_vel) or !std.math.isFinite(o.phase) or o.radius < 0.0) {
                    try report.add(allocator, .err, .invalid_motion, entity.id, null, "motion", "entity {d} has invalid orbit motion", .{entity.id});
                }
            },
        }

        for (entity.links.items) |link| {
            if (level.findEntity(link.target_id) == null) {
                try report.add(
                    allocator,
                    .err,
                    .dangling_link,
                    entity.id,
                    link.target_id,
                    link.role,
                    "entity {d} link '{s}' references missing entity {d}",
                    .{ entity.id, link.role, link.target_id },
                );
            }
        }
    }

    const schema = maybe_schema orelse return report;

    // Validate level metadata against schema meta_fields
    for (level.meta.items) |meta_entry| {
        if (schema.findMetaField(meta_entry.key)) |meta_def| {
            try validateProp(allocator, &report, null, meta_def, meta_entry.value);
        }
    }

    // Per-entity schema validation
    for (level.entities.items) |*entity| {
        const kind_def = schema.findKind(entity.kind) orelse {
            try report.add(
                allocator,
                .err,
                .unknown_entity_kind,
                entity.id,
                null,
                "kind",
                "entity {d} has unknown kind '{s}' for schema '{s}'",
                .{ entity.id, entity.kind, schema.game_id },
            );
            continue;
        };

        if (!kind_def.allowsShape(entity.shape.kind())) {
            try report.add(
                allocator,
                .err,
                .disallowed_shape,
                entity.id,
                null,
                "shape",
                "entity {d} ({s}) does not allow shape '{s}'",
                .{ entity.id, entity.kind, @tagName(entity.shape.kind()) },
            );
        }

        if (kind_def.axis_lock.violates(entity.pos, 0.5)) {
            try report.add(
                allocator,
                .err,
                .axis_constraint_violated,
                entity.id,
                null,
                "pos",
                "entity {d} ({s}) violates schema axis constraint at ({d:.1}, {d:.1})",
                .{ entity.id, entity.kind, entity.pos.x, entity.pos.y },
            );
        }

        if (!kind_def.supports_motion and entity.motion != .static) {
            try report.add(
                allocator,
                .err,
                .motion_not_supported,
                entity.id,
                null,
                "motion",
                "entity {d} ({s}) does not support motion paths",
                .{ entity.id, entity.kind },
            );
        }

        // Validate declared properties
        for (entity.props.items) |prop_entry| {
            if (kind_def.findProp(prop_entry.key)) |prop_def| {
                try validateProp(allocator, &report, entity.id, prop_def, prop_entry.value);
            }
        }

        // Validate link rules
        for (kind_def.link_rules) |rule| {
            const target_id = entity.findLink(rule.role);
            if (target_id == null) {
                if (rule.required) {
                    try report.add(
                        allocator,
                        .err,
                        .broken_link_rule,
                        entity.id,
                        null,
                        rule.role,
                        "entity {d} ({s}) is missing required link '{s}'",
                        .{ entity.id, entity.kind, rule.role },
                    );
                }
                continue;
            }
            const tid = target_id.?;
            if (tid == entity.id) {
                try report.add(
                    allocator,
                    .err,
                    .broken_link_rule,
                    entity.id,
                    tid,
                    rule.role,
                    "entity {d} link '{s}' cannot reference itself",
                    .{ entity.id, rule.role },
                );
                continue;
            }
            const target = level.findEntity(tid) orelse continue; // already reported as dangling_link
            if (rule.target_kind) |expected_kind| {
                if (!std.mem.eql(u8, target.kind, expected_kind)) {
                    try report.add(
                        allocator,
                        .err,
                        .broken_link_rule,
                        entity.id,
                        tid,
                        rule.role,
                        "entity {d} link '{s}' targets kind '{s}', expected '{s}'",
                        .{ entity.id, rule.role, target.kind, expected_kind },
                    );
                }
            }
            if (rule.bidirectional) {
                const back = target.findLink(rule.role);
                if (back == null or back.? != entity.id) {
                    try report.add(
                        allocator,
                        .err,
                        .broken_link_rule,
                        entity.id,
                        tid,
                        rule.role,
                        "entity {d} link '{s}' to {d} is not reciprocated",
                        .{ entity.id, rule.role, tid },
                    );
                }
            }
        }
    }

    // Per-kind count constraints
    for (schema.entity_kinds) |kind_def| {
        var count: u32 = 0;
        for (level.entities.items) |*e| {
            if (std.mem.eql(u8, e.kind, kind_def.kind)) count += 1;
        }
        if (count < kind_def.min_count) {
            try report.add(
                allocator,
                .err,
                .entity_count_below_min,
                null,
                null,
                kind_def.kind,
                "kind '{s}' count {d} is below minimum {d}",
                .{ kind_def.kind, count, kind_def.min_count },
            );
        }
        if (kind_def.max_count) |max_c| {
            if (count > max_c) {
                try report.add(
                    allocator,
                    .err,
                    .entity_count_above_max,
                    null,
                    null,
                    kind_def.kind,
                    "kind '{s}' count {d} exceeds maximum {d}",
                    .{ kind_def.kind, count, max_c },
                );
            }
        }
    }

    return report;
}

fn validateProp(
    allocator: std.mem.Allocator,
    report: *ValidationReport,
    entity_id: ?doc.EntityId,
    prop_def: *const schema_mod.PropDef,
    value: doc.PropValue,
) std.mem.Allocator.Error!void {
    const val_tag = std.meta.activeTag(value);
    const compatible = (val_tag == prop_def.prop_type) or
        (prop_def.prop_type == .float and val_tag == .int) or
        (prop_def.prop_type == .enum_val and val_tag == .string);

    if (!compatible) {
        try report.add(
            allocator,
            .err,
            .invalid_prop_type,
            entity_id,
            null,
            prop_def.name,
            "property '{s}' has type '{s}', expected '{s}'",
            .{ prop_def.name, @tagName(val_tag), @tagName(prop_def.prop_type) },
        );
        return;
    }

    switch (prop_def.prop_type) {
        .int, .float => {
            const num: f64 = switch (value) {
                .int => |i| @floatFromInt(i),
                .float => |f| f,
                else => unreachable,
            };
            if (!std.math.isFinite(num)) {
                try report.add(allocator, .err, .prop_out_of_range, entity_id, null, prop_def.name, "property '{s}' is not finite", .{prop_def.name});
                return;
            }
            if (prop_def.min_value) |min_v| {
                if (num < min_v - 1e-6) {
                    try report.add(allocator, .err, .prop_out_of_range, entity_id, null, prop_def.name, "property '{s}' value {d} is below minimum {d}", .{ prop_def.name, num, min_v });
                }
            }
            if (prop_def.max_value) |max_v| {
                if (num > max_v + 1e-6) {
                    try report.add(allocator, .err, .prop_out_of_range, entity_id, null, prop_def.name, "property '{s}' value {d} exceeds maximum {d}", .{ prop_def.name, num, max_v });
                }
            }
        },
        .enum_val => {
            const s = switch (value) {
                .enum_val => |v| v,
                .string => |v| v,
                else => unreachable,
            };
            if (!prop_def.isEnumValid(s)) {
                try report.add(allocator, .err, .invalid_enum_value, entity_id, null, prop_def.name, "property '{s}' has invalid enum option '{s}'", .{ prop_def.name, s });
            }
        },
        else => {},
    }
}

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

const test_schema: schema_mod.Schema = .{
    .game_id = "test",
    .display_name = "Test",
    .entity_kinds = &.{
        .{
            .kind = "tee",
            .label = "Tee",
            .default_shape = .point,
            .allowed_shapes = &.{.point},
            .axis_lock = .{ .lock_x = .{ .value = 72.0, .min_y = 80.0, .max_y = 640.0 } },
            .min_count = 1,
            .max_count = 1,
            .supports_motion = false,
        },
        .{
            .kind = "well",
            .label = "Well",
            .default_shape = .{ .circle = .{ .radius = 24.0 } },
            .allowed_shapes = &.{.circle},
            .props = &.{
                .{ .name = "mass", .label = "Mass", .prop_type = .float, .default_value = .{ .float = 2000.0 }, .min_value = 100.0, .max_value = 5000.0 },
            },
        },
        .{
            .kind = "portal",
            .label = "Portal",
            .default_shape = .{ .circle = .{ .radius = 20.0 } },
            .allowed_shapes = &.{.circle},
            .pair_link_role = "pair",
            .link_rules = &.{
                .{ .role = "pair", .target_kind = "portal", .bidirectional = true, .required = true },
            },
        },
    },
};

test "validateLevel accepts a clean valid level" {
    const alloc = testing.allocator;
    var level = try doc.Level.init(alloc, "test", "ok", "Valid", .{ .width = 1200, .height = 720 });
    defer level.deinit(alloc);

    _ = try level.addEntity(alloc, "tee", .{ .x = 72, .y = 360 }, .point);
    const w = try level.addEntity(alloc, "well", .{ .x = 500, .y = 300 }, .{ .circle = .{ .radius = 24 } });
    try w.setProp(alloc, "mass", .{ .float = 2400.0 });

    var report = try validateLevel(alloc, &level, &test_schema);
    defer report.deinit(alloc);
    try testing.expect(!report.hasErrors());
}

test "validateLevel catches geometry, dangling links, unknown kind, range, count, and axis violations" {
    const alloc = testing.allocator;
    var level = try doc.Level.init(alloc, "test", "bad", "Broken", .{ .width = 1200, .height = 720 });
    defer level.deinit(alloc);

    // Axis violation on tee (x != 72)
    _ = try level.addEntity(alloc, "tee", .{ .x = 200, .y = 360 }, .point);
    // Second tee violates max_count = 1
    _ = try level.addEntity(alloc, "tee", .{ .x = 72, .y = 300 }, .point);

    // Bad circle radius + out-of-range mass
    const bad_well = try level.addEntity(alloc, "well", .{ .x = 400, .y = 400 }, .{ .circle = .{ .radius = -5 } });
    try bad_well.setProp(alloc, "mass", .{ .float = 99999.0 });

    // Unknown kind
    _ = try level.addEntity(alloc, "mystery", .{ .x = 300, .y = 300 }, .point);

    // Dangling link on portal
    const p = try level.addEntity(alloc, "portal", .{ .x = 600, .y = 300 }, .{ .circle = .{ .radius = 20 } });
    try p.setLink(alloc, "pair", 999);

    var report = try validateLevel(alloc, &level, &test_schema);
    defer report.deinit(alloc);
    try testing.expect(report.hasErrors());

    var saw_axis = false;
    var saw_max_count = false;
    var saw_geom = false;
    var saw_range = false;
    var saw_unknown = false;
    var saw_dangling = false;
    for (report.diagnostics.items) |d| {
        switch (d.code) {
            .axis_constraint_violated => saw_axis = true,
            .entity_count_above_max => saw_max_count = true,
            .invalid_geometry => saw_geom = true,
            .prop_out_of_range => saw_range = true,
            .unknown_entity_kind => saw_unknown = true,
            .dangling_link => {
                saw_dangling = true;
                try testing.expectEqual(@as(?doc.EntityId, 999), d.target_id);
            },
            else => {},
        }
    }
    try testing.expect(saw_axis);
    try testing.expect(saw_max_count);
    try testing.expect(saw_geom);
    try testing.expect(saw_range);
    try testing.expect(saw_unknown);
    try testing.expect(saw_dangling);
}
