//! Structural batch planning for delete, copy, cut, duplicate and paste.
//!
//! Every plan is a boolean mask over a document-ordered entity slice. Reciprocal pairs
//! are accepted or rejected together, malformed pairs are always rejected, and count
//! limits are reserved unit by unit. Planning never mutates a document, so callers can
//! stage fallible work first and then apply an accepted plan atomically.
const std = @import("std");
const format = @import("../format/root.zig");
const geometry = @import("geometry.zig");

const Allocator = std.mem.Allocator;
pub const Vec2 = format.Vec2;
pub const EntityId = format.EntityId;
pub const Entity = format.Entity;
pub const EntityKindDef = format.EntityKindDef;
pub const Level = format.Level;
pub const Schema = format.Schema;

/// Host-supplied instance limit shared by several kinds, such as two obstacle kinds
/// drawing from one fixed simulation buffer. Checked in addition to each kind's own
/// `max_count` when copied entities are inserted.
pub const SharedCapacity = struct {
    kinds: []const []const u8,
    max_count: u32,

    fn covers(self: SharedCapacity, kind: []const u8) bool {
        for (self.kinds) |k| {
            if (std.mem.eql(u8, k, kind)) return true;
        }
        return false;
    }
};

/// Free-standing deep copies of entities, still carrying their source IDs and links.
pub const Snapshot = struct {
    entities: std.ArrayList(Entity) = .empty,

    pub fn deinit(self: *Snapshot, allocator: Allocator) void {
        for (self.entities.items) |*e| e.deinit(allocator);
        self.entities.deinit(allocator);
        self.* = .{};
    }

    pub fn isEmpty(self: *const Snapshot) bool {
        return self.entities.items.len == 0;
    }

    /// Clones every entity accepted by `mask`, preserving document order.
    pub fn capture(allocator: Allocator, entities: []const Entity, mask: []const bool) Allocator.Error!Snapshot {
        var out: Snapshot = .{};
        errdefer out.deinit(allocator);
        try out.entities.ensureTotalCapacityPrecise(allocator, acceptedCount(mask));
        for (entities, mask) |*ent, accepted| {
            if (accepted) out.entities.appendAssumeCapacity(try ent.clone(allocator));
        }
        return out;
    }
};

pub fn acceptedCount(mask: []const bool) usize {
    return std.mem.count(bool, mask, &.{true});
}

const Unit = struct {
    first: usize,
    /// Reciprocal partner for pair kinds; always later in document order.
    second: ?usize = null,

    fn size(self: Unit) u32 {
        return if (self.second == null) 1 else 2;
    }

    fn mark(self: Unit, mask: []bool, value: bool) void {
        mask[self.first] = value;
        if (self.second) |s| mask[s] = value;
    }
};

const UnitLookup = union(enum) {
    unit: Unit,
    /// Second endpoint of a pair already represented by its first endpoint.
    covered,
    malformed,
};

fn indexOfId(entities: []const Entity, id: EntityId) ?usize {
    for (entities, 0..) |*e, i| {
        if (e.id == id) return i;
    }
    return null;
}

fn lookupUnit(schema: *const Schema, entities: []const Entity, index: usize) UnitLookup {
    const ent = &entities[index];
    const kdef = schema.findKind(ent.kind) orelse return .{ .unit = .{ .first = index } };
    const role = kdef.pair_link_role orelse return .{ .unit = .{ .first = index } };

    const partner_index = indexOfId(entities, ent.findLink(role) orelse return .malformed) orelse return .malformed;
    const partner = &entities[partner_index];
    if (partner_index == index or !std.mem.eql(u8, partner.kind, ent.kind)) return .malformed;
    if (partner.findLink(role) != ent.id) return .malformed;
    if (partner_index < index) return .covered;
    return .{ .unit = .{ .first = index, .second = partner_index } };
}

/// Well-formed units in document order, visiting each reciprocal pair exactly once.
const UnitIterator = struct {
    schema: *const Schema,
    entities: []const Entity,
    index: usize = 0,

    fn next(self: *UnitIterator) ?Unit {
        while (self.index < self.entities.len) {
            defer self.index += 1;
            switch (lookupUnit(self.schema, self.entities, self.index)) {
                .unit => |u| return u,
                .covered, .malformed => {},
            }
        }
        return null;
    }
};

pub fn countKind(entities: []const Entity, kind: []const u8) u32 {
    var count: u32 = 0;
    for (entities) |*e| {
        if (std.mem.eql(u8, e.kind, kind)) count += 1;
    }
    return count;
}

fn countAccepted(entities: []const Entity, mask: []const bool, kind: []const u8) u32 {
    var count: u32 = 0;
    for (entities, mask) |*e, accepted| {
        if (accepted and std.mem.eql(u8, e.kind, kind)) count += 1;
    }
    return count;
}

fn emptyMask(allocator: Allocator, len: usize) Allocator.Error![]bool {
    const mask = try allocator.alloc(bool, len);
    @memset(mask, false);
    return mask;
}

/// Entities to copy: selected units, with either pair endpoint expanding to both.
pub fn planCopy(allocator: Allocator, schema: *const Schema, entities: []const Entity, ids: []const EntityId) Allocator.Error![]bool {
    const mask = try emptyMask(allocator, entities.len);
    var units: UnitIterator = .{ .schema = schema, .entities = entities };
    while (units.next()) |unit| {
        const selected = std.mem.indexOfScalar(EntityId, ids, entities[unit.first].id) != null or
            (if (unit.second) |s| std.mem.indexOfScalar(EntityId, ids, entities[s].id) != null else false);
        if (selected) unit.mark(mask, true);
    }
    return mask;
}

/// Entities to delete: selected units, keeping each kind's `min_count` survivors.
pub fn planRemoval(allocator: Allocator, schema: *const Schema, entities: []const Entity, ids: []const EntityId) Allocator.Error![]bool {
    const selected = try planCopy(allocator, schema, entities, ids);
    defer allocator.free(selected);
    const mask = try emptyMask(allocator, entities.len);
    var units: UnitIterator = .{ .schema = schema, .entities = entities };
    while (units.next()) |unit| {
        if (!selected[unit.first]) continue;
        const kind = entities[unit.first].kind;
        const min_count = if (schema.findKind(kind)) |k| k.min_count else 0;
        const remaining = countKind(entities, kind) - countAccepted(entities, mask, kind);
        if (remaining >= min_count + unit.size()) unit.mark(mask, true);
    }
    return mask;
}

/// Entities from `source` that fit into `existing` without exceeding any count limit or
/// leaving a required link unresolved.
pub fn planInsertion(
    allocator: Allocator,
    schema: *const Schema,
    shared: []const SharedCapacity,
    existing: []const Entity,
    source: []const Entity,
) Allocator.Error![]bool {
    const mask = try emptyMask(allocator, source.len);
    errdefer allocator.free(mask);
    const rejected = try emptyMask(allocator, source.len);
    defer allocator.free(rejected);

    // Rejecting a unit can strand a dependent or free capacity, so replan until stable.
    while (true) {
        @memset(mask, false);
        var units: UnitIterator = .{ .schema = schema, .entities = source };
        while (units.next()) |unit| {
            if (rejected[unit.first]) continue;
            if (fits(schema, shared, existing, source, mask, unit)) unit.mark(mask, true);
        }

        var stable = true;
        units = .{ .schema = schema, .entities = source };
        while (units.next()) |unit| {
            if (!mask[unit.first]) continue;
            if (requiredLinksResolve(schema, source, mask, unit.first) and
                (unit.second == null or requiredLinksResolve(schema, source, mask, unit.second.?))) continue;
            unit.mark(rejected, true);
            stable = false;
        }
        if (stable) return mask;
    }
}

fn fits(
    schema: *const Schema,
    shared: []const SharedCapacity,
    existing: []const Entity,
    source: []const Entity,
    mask: []const bool,
    unit: Unit,
) bool {
    const kind = source[unit.first].kind;
    if (schema.findKind(kind)) |kdef| {
        if (kdef.max_count) |max| {
            if (countKind(existing, kind) + countAccepted(source, mask, kind) + unit.size() > max) return false;
        }
    }
    for (shared) |capacity| {
        if (!capacity.covers(kind)) continue;
        var total = unit.size();
        for (capacity.kinds) |k| total += countKind(existing, k) + countAccepted(source, mask, k);
        if (total > capacity.max_count) return false;
    }
    return true;
}

fn requiredLinksResolve(schema: *const Schema, source: []const Entity, mask: []const bool, index: usize) bool {
    const ent = &source[index];
    const kdef = schema.findKind(ent.kind) orelse return true;
    for (kdef.link_rules) |rule| {
        if (!rule.required) continue;
        const target = indexOfId(source, ent.findLink(rule.role) orelse return false) orelse return false;
        if (!mask[target]) return false;
    }
    return true;
}

/// Clones accepted entities under fresh sequential IDs starting at `first_id`, offsets
/// them within `bounds`, and rewrites links. Links leaving the accepted set are dropped
/// rather than bound to a coincidentally matching ID in the destination.
pub fn stageInsertion(
    allocator: Allocator,
    schema: *const Schema,
    bounds: format.Bounds,
    source: []const Entity,
    mask: []const bool,
    first_id: EntityId,
    offset: Vec2,
) Allocator.Error!Snapshot {
    const staged = try Snapshot.capture(allocator, source, mask);
    for (staged.entities.items, 0..) |*ent, i| {
        ent.id = first_id + @as(EntityId, @intCast(i));
        ent.pos = geometry.clampAnchor(schema.findKind(ent.kind), bounds, ent.pos.add(offset));

        var kept: usize = 0;
        for (ent.links.items) |link| {
            const target = indexOfId(source, link.target_id);
            if (target != null and mask[target.?]) {
                const rank = acceptedCount(mask[0..target.?]);
                ent.links.items[kept] = .{ .role = link.role, .target_id = first_id + @as(EntityId, @intCast(rank)) };
                kept += 1;
            } else {
                link.deinit(allocator);
            }
        }
        ent.links.shrinkRetainingCapacity(kept);
    }
    return staged;
}

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

const batch_schema: Schema = .{
    .game_id = "batch",
    .display_name = "Batch",
    .entity_kinds = &.{
        .{ .kind = "goal", .label = "Goal", .default_shape = .point, .allowed_shapes = &.{.point}, .min_count = 1, .max_count = 3 },
        .{ .kind = "red", .label = "Red", .default_shape = .point, .allowed_shapes = &.{.point} },
        .{ .kind = "blue", .label = "Blue", .default_shape = .point, .allowed_shapes = &.{.point} },
        .{
            .kind = "portal",
            .label = "Portal",
            .default_shape = .point,
            .allowed_shapes = &.{.point},
            .max_count = 4,
            .pair_link_role = "pair",
            .link_rules = &.{.{ .role = "pair", .target_kind = "portal", .bidirectional = true, .required = true }},
        },
        .{
            .kind = "switch",
            .label = "Switch",
            .default_shape = .point,
            .allowed_shapes = &.{.point},
            .link_rules = &.{
                .{ .role = "door", .required = true },
                .{ .role = "hint" },
            },
        },
    },
};

fn testLevel(kinds: []const []const u8) !Level {
    var level = try Level.init(testing.allocator, "batch", "l", "L", .{});
    errdefer level.deinit(testing.allocator);
    for (kinds, 0..) |kind, i| {
        _ = try level.addEntity(testing.allocator, kind, .{ .x = 100.0 + 50.0 * @as(f32, @floatFromInt(i)), .y = 100.0 }, .point);
    }
    return level;
}

fn connect(level: *Level, from: EntityId, role: []const u8, to: EntityId) !void {
    try level.findEntityMut(from).?.setLink(testing.allocator, role, to);
}

fn expectMask(expected: []const bool, mask: []bool) !void {
    defer testing.allocator.free(mask);
    try testing.expectEqualSlices(bool, expected, mask);
}

test "removal plans keep minimum survivors and expand each reciprocal pair once" {
    const alloc = testing.allocator;
    var level = try testLevel(&.{ "goal", "portal", "goal", "portal", "red" });
    defer level.deinit(alloc);
    try connect(&level, 2, "pair", 4);
    try connect(&level, 4, "pair", 2);
    const ents = level.entities.items;

    // Selecting both goals and one endpoint removes one goal and the entire pair.
    try expectMask(&.{ true, true, false, true, false }, try planRemoval(alloc, &batch_schema, ents, &.{ 1, 3, 4 }));
    // Selecting both endpoints is the same unit, not two.
    try expectMask(&.{ false, true, false, true, false }, try planRemoval(alloc, &batch_schema, ents, &.{ 4, 2 }));
    // Copying includes protected entities.
    try expectMask(&.{ true, false, true, false, false }, try planCopy(alloc, &batch_schema, ents, &.{ 1, 3 }));
}

test "malformed pairs are rejected as units" {
    const alloc = testing.allocator;
    var level = try testLevel(&.{ "portal", "portal", "portal", "portal", "portal", "red" });
    defer level.deinit(alloc);
    // 1 <-> 2 is well formed; 3 claims an endpoint already paired, 4 is unlinked, 5 is a self link.
    try connect(&level, 1, "pair", 2);
    try connect(&level, 2, "pair", 1);
    try connect(&level, 3, "pair", 1);
    try connect(&level, 5, "pair", 5);

    const all: []const EntityId = &.{ 1, 2, 3, 4, 5, 6 };
    try expectMask(&.{ true, true, false, false, false, true }, try planCopy(alloc, &batch_schema, level.entities.items, all));
    try expectMask(&.{ true, true, false, false, false, true }, try planRemoval(alloc, &batch_schema, level.entities.items, all));
}

test "insertion plans honor kind, pair and shared capacity" {
    const alloc = testing.allocator;
    var dest = try testLevel(&.{ "goal", "goal", "goal", "portal", "portal", "portal", "red", "blue" });
    defer dest.deinit(alloc);
    var clip = try testLevel(&.{ "goal", "portal", "portal", "red", "blue", "red" });
    defer clip.deinit(alloc);
    try connect(&clip, 2, "pair", 3);
    try connect(&clip, 3, "pair", 2);

    // Goals are full and one portal slot cannot hold a pair.
    try expectMask(
        &.{ false, false, false, true, true, true },
        try planInsertion(alloc, &batch_schema, &.{}, dest.entities.items, clip.entities.items),
    );
    // Red and blue share four slots, two of which are taken.
    try expectMask(
        &.{ false, false, false, true, true, false },
        try planInsertion(alloc, &batch_schema, &.{.{ .kinds = &.{ "red", "blue" }, .max_count = 4 }}, dest.entities.items, clip.entities.items),
    );
}

test "insertion skips unresolved required links and drops external optional ones" {
    const alloc = testing.allocator;
    var clip = try testLevel(&.{ "red", "switch", "switch", "goal" });
    defer clip.deinit(alloc);
    try connect(&clip, 2, "door", 1);
    try connect(&clip, 2, "hint", 77);
    try connect(&clip, 3, "door", 4);

    // Switch 3 depends on a goal that has no capacity, so it is skipped with it.
    var dest = try testLevel(&.{ "goal", "goal", "goal" });
    defer dest.deinit(alloc);
    const mask = try planInsertion(alloc, &batch_schema, &.{}, dest.entities.items, clip.entities.items);
    defer alloc.free(mask);
    try testing.expectEqualSlices(bool, &.{ true, true, false, false }, mask);

    var staged = try stageInsertion(alloc, &batch_schema, .{}, clip.entities.items, mask, 40, .{ .x = 5.0, .y = 7.0 });
    defer staged.deinit(alloc);
    try testing.expectEqual(@as(usize, 2), staged.entities.items.len);
    const copy = &staged.entities.items[1];
    try testing.expectEqual(@as(EntityId, 41), copy.id);
    try testing.expectEqual(@as(?EntityId, 40), copy.findLink("door"));
    try testing.expect(copy.findLink("hint") == null);
    try testing.expect(copy.pos.approxEql(.{ .x = 155.0, .y = 107.0 }, 1e-4));
}
