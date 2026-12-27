//! Ordered set of unique selected entity IDs.
//!
//! The last-added ID is the primary member; removing it falls back to the member
//! added before it. Selection lives outside `Level` history and dirty state, so
//! changes only advance `revision` for cached canvas visuals.
const std = @import("std");
const format = @import("../format/root.zig");

pub const EntityId = format.EntityId;

/// Capacity reserved up front so single-entity selection can never fail.
const MIN_CAPACITY: usize = 16;

pub const Selection = struct {
    ids: std.ArrayList(EntityId) = .empty,
    revision: u64 = 1,

    pub fn init(allocator: std.mem.Allocator) std.mem.Allocator.Error!Selection {
        return .{ .ids = try .initCapacity(allocator, MIN_CAPACITY) };
    }

    pub fn deinit(self: *Selection, allocator: std.mem.Allocator) void {
        self.ids.deinit(allocator);
        self.* = undefined;
    }

    pub fn slice(self: *const Selection) []const EntityId {
        return self.ids.items;
    }

    pub fn count(self: *const Selection) usize {
        return self.ids.items.len;
    }

    pub fn isEmpty(self: *const Selection) bool {
        return self.ids.items.len == 0;
    }

    pub fn primary(self: *const Selection) ?EntityId {
        return self.ids.getLastOrNull();
    }

    /// The selected ID when exactly one entity is selected.
    pub fn single(self: *const Selection) ?EntityId {
        return if (self.ids.items.len == 1) self.ids.items[0] else null;
    }

    pub fn contains(self: *const Selection, id: EntityId) bool {
        return std.mem.indexOfScalar(EntityId, self.ids.items, id) != null;
    }

    pub fn ensureCapacity(self: *Selection, allocator: std.mem.Allocator, capacity: usize) std.mem.Allocator.Error!void {
        try self.ids.ensureTotalCapacity(allocator, @max(capacity, MIN_CAPACITY));
    }

    pub fn clear(self: *Selection) void {
        if (self.ids.items.len == 0) return;
        self.ids.clearRetainingCapacity();
        self.revision += 1;
    }

    pub fn setSingle(self: *Selection, id: EntityId) void {
        self.assignAssumeCapacity(&.{id});
    }

    /// Adds `id` as the primary member. Adding an existing member is a no-op.
    pub fn add(self: *Selection, allocator: std.mem.Allocator, id: EntityId) std.mem.Allocator.Error!void {
        if (self.contains(id)) return;
        try self.ids.append(allocator, id);
        self.revision += 1;
    }

    pub fn remove(self: *Selection, id: EntityId) void {
        const idx = std.mem.indexOfScalar(EntityId, self.ids.items, id) orelse return;
        _ = self.ids.orderedRemove(idx);
        self.revision += 1;
    }

    /// Replaces the whole set with `ids`, which must be unique and must not alias this
    /// set. Capacity must already be reserved (any previously held set always fits).
    pub fn assignAssumeCapacity(self: *Selection, ids: []const EntityId) void {
        if (std.mem.eql(EntityId, self.ids.items, ids)) return;
        self.ids.clearRetainingCapacity();
        self.ids.appendSliceAssumeCapacity(ids);
        self.revision += 1;
    }

    /// Drops members that no longer exist in `level`, preserving the order of the rest.
    pub fn reconcile(self: *Selection, level: *const format.Level) void {
        var kept: usize = 0;
        for (self.ids.items) |id| {
            if (level.findEntity(id) == null) continue;
            self.ids.items[kept] = id;
            kept += 1;
        }
        if (kept == self.ids.items.len) return;
        self.ids.shrinkRetainingCapacity(kept);
        self.revision += 1;
    }
};

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

test "Selection keeps unique ordered IDs with deterministic primary fallback" {
    const alloc = testing.allocator;
    var sel = try Selection.init(alloc);
    defer sel.deinit(alloc);
    try testing.expect(sel.primary() == null and sel.single() == null);

    try sel.add(alloc, 4);
    try testing.expectEqual(@as(?EntityId, 4), sel.single());
    try sel.add(alloc, 9);
    try sel.add(alloc, 2);
    const rev = sel.revision;
    try sel.add(alloc, 9); // duplicate neither reorders nor changes the revision
    try testing.expectEqual(rev, sel.revision);
    try testing.expectEqualSlices(EntityId, &.{ 4, 9, 2 }, sel.slice());
    try testing.expectEqual(@as(?EntityId, 2), sel.primary());
    try testing.expect(sel.single() == null);

    sel.remove(2);
    try testing.expectEqual(@as(?EntityId, 9), sel.primary());
    sel.remove(9);
    try testing.expectEqual(@as(?EntityId, 4), sel.single());
    try testing.expect(sel.revision > rev);
}
