//! Core game-agnostic 2D level document types (`Level`, `Entity`, `Shape`,
//! `PropValue`, `LinkEntry`, `MotionSpec`, `Bounds`).
//!
//! All owned slices and strings inside a `Level` are managed explicitly with
//! the `std.mem.Allocator` supplied to mutating operations and `deinit`.
const std = @import("std");

pub const CURRENT_SCHEMA_VERSION: u32 = 1;

pub const EntityId = u32;

pub const Vec2 = struct {
    x: f32 = 0.0,
    y: f32 = 0.0,

    pub fn add(a: Vec2, b: Vec2) Vec2 {
        return .{ .x = a.x + b.x, .y = a.y + b.y };
    }

    pub fn sub(a: Vec2, b: Vec2) Vec2 {
        return .{ .x = a.x - b.x, .y = a.y - b.y };
    }

    pub fn scale(v: Vec2, s: f32) Vec2 {
        return .{ .x = v.x * s, .y = v.y * s };
    }

    pub fn dot(a: Vec2, b: Vec2) f32 {
        return a.x * b.x + a.y * b.y;
    }

    pub fn lenSq(v: Vec2) f32 {
        return v.x * v.x + v.y * v.y;
    }

    pub fn len(v: Vec2) f32 {
        return @sqrt(v.lenSq());
    }

    pub fn dist(a: Vec2, b: Vec2) f32 {
        return sub(a, b).len();
    }

    pub fn distSq(a: Vec2, b: Vec2) f32 {
        return sub(a, b).lenSq();
    }

    pub fn approxEql(a: Vec2, b: Vec2, eps: f32) bool {
        return @abs(a.x - b.x) <= eps and @abs(a.y - b.y) <= eps;
    }
};

pub const Bounds = struct {
    width: f32 = 1200.0,
    height: f32 = 720.0,

    pub fn isValid(self: Bounds) bool {
        return std.math.isFinite(self.width) and std.math.isFinite(self.height) and
            self.width > 0.0 and self.height > 0.0;
    }
};

pub const ShapeKind = enum {
    point,
    circle,
    rect,
    segment,
};

pub const Shape = union(ShapeKind) {
    point: void,
    circle: struct {
        radius: f32,
    },
    rect: struct {
        half_w: f32,
        half_h: f32,
    },
    segment: struct {
        half_length: f32,
        thickness: f32 = 6.0,
    },

    pub fn kind(self: Shape) ShapeKind {
        return std.meta.activeTag(self);
    }

    pub fn isValid(self: Shape) bool {
        return switch (self) {
            .point => true,
            .circle => |c| std.math.isFinite(c.radius) and c.radius > 0.0,
            .rect => |r| std.math.isFinite(r.half_w) and std.math.isFinite(r.half_h) and
                r.half_w > 0.0 and r.half_h > 0.0,
            .segment => |s| std.math.isFinite(s.half_length) and std.math.isFinite(s.thickness) and
                s.half_length > 0.0 and s.thickness > 0.0,
        };
    }

    pub fn approxEql(a: Shape, b: Shape, eps: f32) bool {
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
        return switch (a) {
            .point => true,
            .circle => |ca| @abs(ca.radius - b.circle.radius) <= eps,
            .rect => |ra| @abs(ra.half_w - b.rect.half_w) <= eps and @abs(ra.half_h - b.rect.half_h) <= eps,
            .segment => |sa| @abs(sa.half_length - b.segment.half_length) <= eps and @abs(sa.thickness - b.segment.thickness) <= eps,
        };
    }
};

pub const PropType = enum {
    bool,
    int,
    float,
    string,
    enum_val,
    vec2,
};

pub const PropValue = union(PropType) {
    bool: bool,
    int: i64,
    float: f64,
    string: []const u8,
    enum_val: []const u8,
    vec2: Vec2,

    pub fn clone(self: PropValue, allocator: std.mem.Allocator) std.mem.Allocator.Error!PropValue {
        return switch (self) {
            .bool => |v| .{ .bool = v },
            .int => |v| .{ .int = v },
            .float => |v| .{ .float = v },
            .string => |s| .{ .string = try allocator.dupe(u8, s) },
            .enum_val => |s| .{ .enum_val = try allocator.dupe(u8, s) },
            .vec2 => |v| .{ .vec2 = v },
        };
    }

    pub fn deinit(self: PropValue, allocator: std.mem.Allocator) void {
        switch (self) {
            .string => |s| allocator.free(s),
            .enum_val => |s| allocator.free(s),
            else => {},
        }
    }

    pub fn eql(a: PropValue, b: PropValue) bool {
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
        return switch (a) {
            .bool => |v| v == b.bool,
            .int => |v| v == b.int,
            .float => |v| @abs(v - b.float) <= 1e-6,
            .string => |s| std.mem.eql(u8, s, b.string),
            .enum_val => |s| std.mem.eql(u8, s, b.enum_val),
            .vec2 => |v| v.approxEql(b.vec2, 1e-5),
        };
    }
};

pub const PropEntry = struct {
    key: []const u8,
    value: PropValue,

    pub fn clone(self: PropEntry, allocator: std.mem.Allocator) std.mem.Allocator.Error!PropEntry {
        const key_copy = try allocator.dupe(u8, self.key);
        errdefer allocator.free(key_copy);
        const val_copy = try self.value.clone(allocator);
        return .{ .key = key_copy, .value = val_copy };
    }

    pub fn deinit(self: PropEntry, allocator: std.mem.Allocator) void {
        allocator.free(self.key);
        self.value.deinit(allocator);
    }
};

pub const LinkEntry = struct {
    role: []const u8,
    target_id: EntityId,

    pub fn clone(self: LinkEntry, allocator: std.mem.Allocator) std.mem.Allocator.Error!LinkEntry {
        return .{
            .role = try allocator.dupe(u8, self.role),
            .target_id = self.target_id,
        };
    }

    pub fn deinit(self: LinkEntry, allocator: std.mem.Allocator) void {
        allocator.free(self.role);
    }
};

pub const MotionKind = enum {
    static,
    patrol,
    orbit,
};

/// Analytical motion path always anchored at the entity's `pos`.
/// Translating `pos` translates the entire trajectory with no duplicate coordinates.
pub const MotionSpec = union(MotionKind) {
    static: void,
    patrol: struct {
        dx: f32 = 0.0,
        dy: f32 = 0.0,
        freq_hz: f32 = 0.25,
        phase: f32 = 0.0,
    },
    orbit: struct {
        radius: f32 = 60.0,
        angular_vel: f32 = 1.0,
        phase: f32 = 0.0,
    },

    pub fn evalPos(self: MotionSpec, anchor: Vec2, t: f32) Vec2 {
        return switch (self) {
            .static => anchor,
            .patrol => |pat| {
                const s = @sin(std.math.tau * pat.freq_hz * t + pat.phase);
                return .{
                    .x = anchor.x + pat.dx * s,
                    .y = anchor.y + pat.dy * s,
                };
            },
            .orbit => |orb| {
                const ang = orb.angular_vel * t + orb.phase;
                return .{
                    .x = anchor.x + @cos(ang) * orb.radius,
                    .y = anchor.y + @sin(ang) * orb.radius,
                };
            },
        };
    }

    pub fn isMoving(self: MotionSpec) bool {
        return switch (self) {
            .static => false,
            .patrol => |pat| (pat.dx * pat.dx + pat.dy * pat.dy) > 0.0 and pat.freq_hz != 0.0,
            .orbit => |orb| orb.radius != 0.0 and orb.angular_vel != 0.0,
        };
    }

    pub fn approxEql(a: MotionSpec, b: MotionSpec, eps: f32) bool {
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
        return switch (a) {
            .static => true,
            .patrol => |pa| @abs(pa.dx - b.patrol.dx) <= eps and
                @abs(pa.dy - b.patrol.dy) <= eps and
                @abs(pa.freq_hz - b.patrol.freq_hz) <= eps and
                @abs(pa.phase - b.patrol.phase) <= eps,
            .orbit => |oa| @abs(oa.radius - b.orbit.radius) <= eps and
                @abs(oa.angular_vel - b.orbit.angular_vel) <= eps and
                @abs(oa.phase - b.orbit.phase) <= eps,
        };
    }
};

pub const Entity = struct {
    id: EntityId,
    kind: []const u8,
    pos: Vec2 = .{},
    rot: f32 = 0.0,
    shape: Shape = .point,
    props: std.ArrayList(PropEntry) = .empty,
    links: std.ArrayList(LinkEntry) = .empty,
    motion: MotionSpec = .static,

    pub fn init(
        allocator: std.mem.Allocator,
        id: EntityId,
        kind: []const u8,
        pos: Vec2,
        shape: Shape,
    ) std.mem.Allocator.Error!Entity {
        return .{
            .id = id,
            .kind = try allocator.dupe(u8, kind),
            .pos = pos,
            .rot = 0.0,
            .shape = shape,
            .props = .empty,
            .links = .empty,
            .motion = .static,
        };
    }

    pub fn deinit(self: *Entity, allocator: std.mem.Allocator) void {
        allocator.free(self.kind);
        for (self.props.items) |p| p.deinit(allocator);
        self.props.deinit(allocator);
        for (self.links.items) |l| l.deinit(allocator);
        self.links.deinit(allocator);
        self.* = undefined;
    }

    pub fn clone(self: *const Entity, allocator: std.mem.Allocator) std.mem.Allocator.Error!Entity {
        const kind_copy = try allocator.dupe(u8, self.kind);
        errdefer allocator.free(kind_copy);

        var props_copy: std.ArrayList(PropEntry) = .empty;
        errdefer {
            for (props_copy.items) |p| p.deinit(allocator);
            props_copy.deinit(allocator);
        }
        try props_copy.ensureTotalCapacity(allocator, self.props.items.len);
        for (self.props.items) |p| {
            props_copy.appendAssumeCapacity(try p.clone(allocator));
        }

        var links_copy: std.ArrayList(LinkEntry) = .empty;
        errdefer {
            for (links_copy.items) |l| l.deinit(allocator);
            links_copy.deinit(allocator);
        }
        try links_copy.ensureTotalCapacity(allocator, self.links.items.len);
        for (self.links.items) |l| {
            links_copy.appendAssumeCapacity(try l.clone(allocator));
        }

        return .{
            .id = self.id,
            .kind = kind_copy,
            .pos = self.pos,
            .rot = self.rot,
            .shape = self.shape,
            .props = props_copy,
            .links = links_copy,
            .motion = self.motion,
        };
    }

    pub fn evalPos(self: *const Entity, t: f32) Vec2 {
        return self.motion.evalPos(self.pos, t);
    }

    pub fn findProp(self: *const Entity, key: []const u8) ?PropValue {
        for (self.props.items) |p| {
            if (std.mem.eql(u8, p.key, key)) return p.value;
        }
        return null;
    }

    pub fn getFloatProp(self: *const Entity, key: []const u8, default: f32) f32 {
        const v = self.findProp(key) orelse return default;
        return switch (v) {
            .float => |f| @floatCast(f),
            .int => |i| @floatFromInt(i),
            else => default,
        };
    }

    pub fn getIntProp(self: *const Entity, key: []const u8, default: i64) i64 {
        const v = self.findProp(key) orelse return default;
        return switch (v) {
            .int => |i| i,
            .float => |f| @intFromFloat(@round(f)),
            else => default,
        };
    }

    pub fn getBoolProp(self: *const Entity, key: []const u8, default: bool) bool {
        const v = self.findProp(key) orelse return default;
        return switch (v) {
            .bool => |b| b,
            else => default,
        };
    }

    pub fn setProp(self: *Entity, allocator: std.mem.Allocator, key: []const u8, value: PropValue) std.mem.Allocator.Error!void {
        const cloned_val = try value.clone(allocator);
        errdefer cloned_val.deinit(allocator);
        for (self.props.items) |*p| {
            if (std.mem.eql(u8, p.key, key)) {
                p.value.deinit(allocator);
                p.value = cloned_val;
                return;
            }
        }
        const key_copy = try allocator.dupe(u8, key);
        errdefer allocator.free(key_copy);
        try self.props.append(allocator, .{ .key = key_copy, .value = cloned_val });
    }

    pub fn findLink(self: *const Entity, role: []const u8) ?EntityId {
        for (self.links.items) |l| {
            if (std.mem.eql(u8, l.role, role)) return l.target_id;
        }
        return null;
    }

    pub fn setLink(self: *Entity, allocator: std.mem.Allocator, role: []const u8, target_id: EntityId) std.mem.Allocator.Error!void {
        for (self.links.items) |*l| {
            if (std.mem.eql(u8, l.role, role)) {
                l.target_id = target_id;
                return;
            }
        }
        const role_copy = try allocator.dupe(u8, role);
        errdefer allocator.free(role_copy);
        try self.links.append(allocator, .{ .role = role_copy, .target_id = target_id });
    }

    pub fn removeLink(self: *Entity, allocator: std.mem.Allocator, role: []const u8) bool {
        for (self.links.items, 0..) |l, i| {
            if (std.mem.eql(u8, l.role, role)) {
                l.deinit(allocator);
                _ = self.links.orderedRemove(i);
                return true;
            }
        }
        return false;
    }

    pub fn eql(a: *const Entity, b: *const Entity) bool {
        if (a.id != b.id) return false;
        if (!std.mem.eql(u8, a.kind, b.kind)) return false;
        if (!a.pos.approxEql(b.pos, 1e-5)) return false;
        if (@abs(a.rot - b.rot) > 1e-5) return false;
        if (!a.shape.approxEql(b.shape, 1e-5)) return false;
        if (!a.motion.approxEql(b.motion, 1e-5)) return false;
        if (a.props.items.len != b.props.items.len) return false;
        for (a.props.items, b.props.items) |pa, pb| {
            if (!std.mem.eql(u8, pa.key, pb.key)) return false;
            if (!pa.value.eql(pb.value)) return false;
        }
        if (a.links.items.len != b.links.items.len) return false;
        for (a.links.items, b.links.items) |la, lb| {
            if (!std.mem.eql(u8, la.role, lb.role)) return false;
            if (la.target_id != lb.target_id) return false;
        }
        return true;
    }
};

pub const Level = struct {
    schema_version: u32 = CURRENT_SCHEMA_VERSION,
    game: []const u8,
    id: []const u8,
    name: []const u8,
    bounds: Bounds = .{},
    meta: std.ArrayList(PropEntry) = .empty,
    entities: std.ArrayList(Entity) = .empty,
    next_entity_id: EntityId = 1,

    pub fn init(
        allocator: std.mem.Allocator,
        game: []const u8,
        id: []const u8,
        name: []const u8,
        bounds: Bounds,
    ) std.mem.Allocator.Error!Level {
        const game_copy = try allocator.dupe(u8, game);
        errdefer allocator.free(game_copy);
        const id_copy = try allocator.dupe(u8, id);
        errdefer allocator.free(id_copy);
        const name_copy = try allocator.dupe(u8, name);
        errdefer allocator.free(name_copy);

        return .{
            .schema_version = CURRENT_SCHEMA_VERSION,
            .game = game_copy,
            .id = id_copy,
            .name = name_copy,
            .bounds = bounds,
            .meta = .empty,
            .entities = .empty,
            .next_entity_id = 1,
        };
    }

    pub fn deinit(self: *Level, allocator: std.mem.Allocator) void {
        allocator.free(self.game);
        allocator.free(self.id);
        allocator.free(self.name);
        for (self.meta.items) |m| m.deinit(allocator);
        self.meta.deinit(allocator);
        for (self.entities.items) |*e| e.deinit(allocator);
        self.entities.deinit(allocator);
        self.* = undefined;
    }

    pub fn clone(self: *const Level, allocator: std.mem.Allocator) std.mem.Allocator.Error!Level {
        var out = try Level.init(allocator, self.game, self.id, self.name, self.bounds);
        errdefer out.deinit(allocator);
        out.schema_version = self.schema_version;
        out.next_entity_id = self.next_entity_id;

        try out.meta.ensureTotalCapacity(allocator, self.meta.items.len);
        for (self.meta.items) |m| {
            out.meta.appendAssumeCapacity(try m.clone(allocator));
        }

        try out.entities.ensureTotalCapacity(allocator, self.entities.items.len);
        for (self.entities.items) |*e| {
            out.entities.appendAssumeCapacity(try e.clone(allocator));
        }
        return out;
    }

    pub fn setName(self: *Level, allocator: std.mem.Allocator, name: []const u8) std.mem.Allocator.Error!void {
        const copy = try allocator.dupe(u8, name);
        allocator.free(self.name);
        self.name = copy;
    }

    pub fn setId(self: *Level, allocator: std.mem.Allocator, id: []const u8) std.mem.Allocator.Error!void {
        const copy = try allocator.dupe(u8, id);
        allocator.free(self.id);
        self.id = copy;
    }

    pub fn allocateId(self: *Level) EntityId {
        self.syncNextEntityId();
        const allocated = self.next_entity_id;
        self.next_entity_id += 1;
        return allocated;
    }

    pub fn syncNextEntityId(self: *Level) void {
        var max_existing: EntityId = 0;
        for (self.entities.items) |e| {
            if (e.id > max_existing) max_existing = e.id;
        }
        if (self.next_entity_id <= max_existing) {
            self.next_entity_id = max_existing + 1;
        }
        if (self.next_entity_id == 0) self.next_entity_id = 1;
    }

    /// Removes every link across all entities whose `target_id` equals `target_id`.
    pub fn removeLinksTo(self: *Level, allocator: std.mem.Allocator, target_id: EntityId) void {
        for (self.entities.items) |*other| {
            var i: usize = 0;
            while (i < other.links.items.len) {
                if (other.links.items[i].target_id == target_id) {
                    other.links.items[i].deinit(allocator);
                    _ = other.links.orderedRemove(i);
                } else {
                    i += 1;
                }
            }
        }
    }

    pub fn addEntity(
        self: *Level,
        allocator: std.mem.Allocator,
        kind: []const u8,
        pos: Vec2,
        shape: Shape,
    ) std.mem.Allocator.Error!*Entity {
        const id = self.allocateId();
        var entity = try Entity.init(allocator, id, kind, pos, shape);
        errdefer entity.deinit(allocator);
        try self.entities.append(allocator, entity);
        return &self.entities.items[self.entities.items.len - 1];
    }

    pub fn findEntity(self: *const Level, id: EntityId) ?*const Entity {
        for (self.entities.items) |*e| {
            if (e.id == id) return e;
        }
        return null;
    }

    pub fn findEntityMut(self: *Level, id: EntityId) ?*Entity {
        for (self.entities.items) |*e| {
            if (e.id == id) return e;
        }
        return null;
    }

    pub fn removeEntity(self: *Level, allocator: std.mem.Allocator, id: EntityId) bool {
        for (self.entities.items, 0..) |*e, idx| {
            if (e.id == id) {
                e.deinit(allocator);
                _ = self.entities.orderedRemove(idx);
                return true;
            }
        }
        return false;
    }

    pub fn findMeta(self: *const Level, key: []const u8) ?PropValue {
        for (self.meta.items) |m| {
            if (std.mem.eql(u8, m.key, key)) return m.value;
        }
        return null;
    }

    pub fn getIntMeta(self: *const Level, key: []const u8, default: i64) i64 {
        const v = self.findMeta(key) orelse return default;
        return switch (v) {
            .int => |i| i,
            .float => |f| @intFromFloat(@round(f)),
            else => default,
        };
    }

    pub fn setMeta(self: *Level, allocator: std.mem.Allocator, key: []const u8, value: PropValue) std.mem.Allocator.Error!void {
        const cloned_val = try value.clone(allocator);
        errdefer cloned_val.deinit(allocator);
        for (self.meta.items) |*m| {
            if (std.mem.eql(u8, m.key, key)) {
                m.value.deinit(allocator);
                m.value = cloned_val;
                return;
            }
        }
        const key_copy = try allocator.dupe(u8, key);
        errdefer allocator.free(key_copy);
        try self.meta.append(allocator, .{ .key = key_copy, .value = cloned_val });
    }

    pub fn eql(a: *const Level, b: *const Level) bool {
        if (a.schema_version != b.schema_version) return false;
        if (!std.mem.eql(u8, a.game, b.game)) return false;
        if (!std.mem.eql(u8, a.id, b.id)) return false;
        if (!std.mem.eql(u8, a.name, b.name)) return false;
        if (@abs(a.bounds.width - b.bounds.width) > 1e-4 or @abs(a.bounds.height - b.bounds.height) > 1e-4) return false;
        if (a.meta.items.len != b.meta.items.len) return false;
        for (a.meta.items, b.meta.items) |ma, mb| {
            if (!std.mem.eql(u8, ma.key, mb.key)) return false;
            if (!ma.value.eql(mb.value)) return false;
        }
        if (a.entities.items.len != b.entities.items.len) return false;
        for (a.entities.items, b.entities.items) |*ea, *eb| {
            if (!ea.eql(eb)) return false;
        }
        return true;
    }
};

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

test "MotionSpec.evalPos evaluates static, patrol, and orbit relative to anchor" {
    const anchor: Vec2 = .{ .x = 500.0, .y = 300.0 };

    const static_m: MotionSpec = .static;
    try testing.expect(static_m.evalPos(anchor, 0.0).approxEql(anchor, 1e-5));
    try testing.expect(static_m.evalPos(anchor, 4.5).approxEql(anchor, 1e-5));

    const patrol_m: MotionSpec = .{ .patrol = .{ .dx = 0.0, .dy = 120.0, .freq_hz = 0.25, .phase = 0.0 } };
    // t = 0 -> sin(0) = 0 -> anchor
    try testing.expect(patrol_m.evalPos(anchor, 0.0).approxEql(.{ .x = 500.0, .y = 300.0 }, 1e-4));
    // t = 1 -> sin(pi/2) = 1 -> anchor + (0, 120)
    try testing.expect(patrol_m.evalPos(anchor, 1.0).approxEql(.{ .x = 500.0, .y = 420.0 }, 1e-4));
    // t = 3 -> sin(3pi/2) = -1 -> anchor - (0, 120)
    try testing.expect(patrol_m.evalPos(anchor, 3.0).approxEql(.{ .x = 500.0, .y = 180.0 }, 1e-4));

    const orbit_m: MotionSpec = .{ .orbit = .{ .radius = 80.0, .angular_vel = std.math.pi * 0.5, .phase = 0.0 } };
    // t = 0 -> cos(0)=1, sin(0)=0 -> (580, 300)
    try testing.expect(orbit_m.evalPos(anchor, 0.0).approxEql(.{ .x = 580.0, .y = 300.0 }, 1e-4));
    // t = 1 -> cos(pi/2)=0, sin(pi/2)=1 -> (500, 380)
    try testing.expect(orbit_m.evalPos(anchor, 1.0).approxEql(.{ .x = 500.0, .y = 380.0 }, 1e-4));

    // Moving anchor shifts the entire trajectory by (dx, dy) at every t
    const delta: Vec2 = .{ .x = 45.0, .y = -30.0 };
    const shifted = anchor.add(delta);
    for ([_]f32{ 0.0, 0.37, 1.25, 2.9 }) |t| {
        try testing.expect(patrol_m.evalPos(shifted, t).approxEql(patrol_m.evalPos(anchor, t).add(delta), 1e-4));
        try testing.expect(orbit_m.evalPos(shifted, t).approxEql(orbit_m.evalPos(anchor, t).add(delta), 1e-4));
    }
}

test "Level clone, props, links, and monotonic ID allocation" {
    const alloc = testing.allocator;
    var level = try Level.init(alloc, "gravity_sniper", "lvl_01", "Test Level", .{ .width = 1200, .height = 720 });
    defer level.deinit(alloc);

    try level.setMeta(alloc, "par", .{ .int = 3 });
    const a = try level.addEntity(alloc, "wormhole", .{ .x = 300, .y = 200 }, .{ .circle = .{ .radius = 22 } });
    const a_id = a.id;
    try a.setProp(alloc, "label", .{ .string = "Alpha" });

    const b = try level.addEntity(alloc, "wormhole", .{ .x = 800, .y = 500 }, .{ .circle = .{ .radius = 22 } });
    const b_id = b.id;
    try testing.expect(b_id > a_id);

    try level.findEntityMut(a_id).?.setLink(alloc, "pair", b_id);
    try level.findEntityMut(b_id).?.setLink(alloc, "pair", a_id);

    var copy = try level.clone(alloc);
    defer copy.deinit(alloc);

    try testing.expect(level.eql(&copy));
    try testing.expectEqual(@as(i64, 3), copy.getIntMeta("par", 0));
    try testing.expectEqual(b_id, copy.findEntity(a_id).?.findLink("pair").?);
}
