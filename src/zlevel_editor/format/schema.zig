//! Host-supplied declarative `Schema` model for `zlevel_editor`.
//!
//! Games describe their entity kinds, default/allowed shapes, axis/bounds locks,
//! typed properties with ranges/steps/enums, and link rules as static Zig data.
//! Both the validator and the editor UI/inspector are driven directly by this schema.
const std = @import("std");
const doc = @import("document.zig");

pub const ColorRgba = struct {
    r: u8,
    g: u8,
    b: u8,
    a: u8 = 255,
};

pub const AxisLock = union(enum) {
    none: void,
    lock_x: struct {
        value: f32,
        min_y: f32,
        max_y: f32,
    },
    lock_y: struct {
        value: f32,
        min_x: f32,
        max_x: f32,
    },

    pub fn clampPos(self: AxisLock, pos: doc.Vec2) doc.Vec2 {
        return switch (self) {
            .none => pos,
            .lock_x => |lx| .{
                .x = lx.value,
                .y = std.math.clamp(pos.y, lx.min_y, lx.max_y),
            },
            .lock_y => |ly| .{
                .x = std.math.clamp(pos.x, ly.min_x, ly.max_x),
                .y = ly.value,
            },
        };
    }

    pub fn violates(self: AxisLock, pos: doc.Vec2, eps: f32) bool {
        return switch (self) {
            .none => false,
            .lock_x => |lx| @abs(pos.x - lx.value) > eps or pos.y < lx.min_y - eps or pos.y > lx.max_y + eps,
            .lock_y => |ly| @abs(pos.y - ly.value) > eps or pos.x < ly.min_x - eps or pos.x > ly.max_x + eps,
        };
    }
};

pub const PropDef = struct {
    name: []const u8,
    label: []const u8,
    prop_type: doc.PropType,
    default_value: doc.PropValue,
    min_value: ?f64 = null,
    max_value: ?f64 = null,
    step: f64 = 1.0,
    enum_options: []const []const u8 = &.{},

    pub fn isEnumValid(self: *const PropDef, value: []const u8) bool {
        if (self.enum_options.len == 0) return true;
        for (self.enum_options) |opt| {
            if (std.mem.eql(u8, opt, value)) return true;
        }
        return false;
    }

    pub fn clampValue(self: *const PropDef, value: doc.PropValue) doc.PropValue {
        return switch (value) {
            .float => |v| blk: {
                var out = if (std.math.isFinite(v)) v else self.default_value.float;
                if (self.min_value) |mn| out = @max(out, mn);
                if (self.max_value) |mx| out = @min(out, mx);
                break :blk .{ .float = out };
            },
            .int => |v| blk: {
                var out = v;
                if (self.min_value) |mn| out = @max(out, @as(i64, @intFromFloat(mn)));
                if (self.max_value) |mx| out = @min(out, @as(i64, @intFromFloat(mx)));
                break :blk .{ .int = out };
            },
            else => value,
        };
    }
};

pub const LinkRule = struct {
    role: []const u8,
    target_kind: ?[]const u8 = null, // null allows any entity kind
    bidirectional: bool = false,
    required: bool = false,
};

pub const EntityKindDef = struct {
    kind: []const u8,
    label: []const u8,
    default_shape: doc.Shape,
    allowed_shapes: []const doc.ShapeKind,
    color_hint: ColorRgba = .{ .r = 200, .g = 220, .b = 255, .a = 255 },
    min_radius: f32 = 8.0,
    max_radius: f32 = 240.0,
    min_half_extent: f32 = 8.0,
    max_half_extent: f32 = 400.0,
    min_half_length: f32 = 20.0,
    max_half_length: f32 = 360.0,
    axis_lock: AxisLock = .none,
    min_count: u32 = 0,
    max_count: ?u32 = null,
    supports_rotation: bool = false,
    supports_motion: bool = true,
    /// When set, placing this kind automatically spawns two linked instances with this role.
    pair_link_role: ?[]const u8 = null,
    pair_spawn_offset: doc.Vec2 = .{ .x = 120.0, .y = 0.0 },
    props: []const PropDef = &.{},
    link_rules: []const LinkRule = &.{},

    pub fn allowsShape(self: *const EntityKindDef, shape_kind: doc.ShapeKind) bool {
        for (self.allowed_shapes) |allowed| {
            if (allowed == shape_kind) return true;
        }
        return false;
    }

    pub fn findProp(self: *const EntityKindDef, name: []const u8) ?*const PropDef {
        for (self.props) |*p| {
            if (std.mem.eql(u8, p.name, name)) return p;
        }
        return null;
    }

    pub fn findLinkRule(self: *const EntityKindDef, role: []const u8) ?*const LinkRule {
        for (self.link_rules) |*r| {
            if (std.mem.eql(u8, r.role, role)) return r;
        }
        return null;
    }

    pub fn clampShape(self: *const EntityKindDef, shape: doc.Shape) doc.Shape {
        return switch (shape) {
            .point => .point,
            .circle => |c| .{ .circle = .{
                .radius = std.math.clamp(c.radius, self.min_radius, self.max_radius),
            } },
            .rect => |r| .{ .rect = .{
                .half_w = std.math.clamp(r.half_w, self.min_half_extent, self.max_half_extent),
                .half_h = std.math.clamp(r.half_h, self.min_half_extent, self.max_half_extent),
            } },
            .segment => |s| .{ .segment = .{
                .half_length = std.math.clamp(s.half_length, self.min_half_length, self.max_half_length),
                .thickness = @max(1.0, s.thickness),
            } },
        };
    }
};

pub const Schema = struct {
    game_id: []const u8,
    display_name: []const u8,
    default_bounds: doc.Bounds = .{ .width = 1200.0, .height = 720.0 },
    meta_fields: []const PropDef = &.{},
    entity_kinds: []const EntityKindDef = &.{},

    pub fn findKind(self: *const Schema, kind: []const u8) ?*const EntityKindDef {
        for (self.entity_kinds) |*k| {
            if (std.mem.eql(u8, k.kind, kind)) return k;
        }
        return null;
    }

    pub fn findMetaField(self: *const Schema, name: []const u8) ?*const PropDef {
        for (self.meta_fields) |*m| {
            if (std.mem.eql(u8, m.name, name)) return m;
        }
        return null;
    }
};

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

test "Schema lookup helpers and axis/shape clamping" {
    const schema: Schema = .{
        .game_id = "test_game",
        .display_name = "Test Game",
        .meta_fields = &.{
            .{ .name = "par", .label = "Par", .prop_type = .int, .default_value = .{ .int = 3 }, .min_value = 1, .max_value = 9 },
        },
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
                .label = "Gravity Well",
                .default_shape = .{ .circle = .{ .radius = 24.0 } },
                .allowed_shapes = &.{.circle},
                .min_radius = 10.0,
                .max_radius = 80.0,
                .props = &.{
                    .{ .name = "mass", .label = "Mass", .prop_type = .float, .default_value = .{ .float = 2000.0 }, .min_value = 100.0, .max_value = 8000.0, .step = 100.0 },
                },
            },
        },
    };

    try testing.expect(schema.findKind("unknown") == null);
    const tee = schema.findKind("tee").?;
    try testing.expect(tee.allowsShape(.point));
    try testing.expect(!tee.allowsShape(.circle));
    const clamped_tee = tee.axis_lock.clampPos(.{ .x = 500.0, .y = 900.0 });
    try testing.expectEqual(@as(f32, 72.0), clamped_tee.x);
    try testing.expectEqual(@as(f32, 640.0), clamped_tee.y);
    try testing.expect(tee.axis_lock.violates(.{ .x = 100.0, .y = 300.0 }, 0.01));
    try testing.expect(!tee.axis_lock.violates(.{ .x = 72.0, .y = 300.0 }, 0.01));

    const well = schema.findKind("well").?;
    try testing.expect(well.findProp("mass") != null);
    try testing.expect(well.findProp("missing") == null);
    const clamped_circle = well.clampShape(.{ .circle = .{ .radius = 2.0 } });
    try testing.expectEqual(@as(f32, 10.0), clamped_circle.circle.radius);

    try testing.expect(schema.findMetaField("par") != null);
}
