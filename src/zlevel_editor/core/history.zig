//! Bounded snapshot-based Undo/Redo history with transaction coalescing and
//! dirty-state tracking.
const std = @import("std");
const format = @import("../format/root.zig");

pub const MAX_HISTORY: usize = 64;

const Entry = struct {
    state_id: u64,
    level: format.Level,

    fn deinit(self: *Entry, allocator: std.mem.Allocator) void {
        self.level.deinit(allocator);
    }
};

pub const History = struct {
    undo_stack: std.ArrayList(Entry) = .empty,
    redo_stack: std.ArrayList(Entry) = .empty,
    pending: ?Entry = null,
    current_state_id: u64 = 1,
    saved_state_id: ?u64 = 1,
    next_state_id: u64 = 2,

    pub fn init() History {
        return .{};
    }

    pub fn deinit(self: *History, allocator: std.mem.Allocator) void {
        self.clear(allocator);
        self.undo_stack.deinit(allocator);
        self.redo_stack.deinit(allocator);
        self.* = undefined;
    }

    pub fn clear(self: *History, allocator: std.mem.Allocator) void {
        for (self.undo_stack.items) |*e| e.deinit(allocator);
        self.undo_stack.clearRetainingCapacity();
        for (self.redo_stack.items) |*e| e.deinit(allocator);
        self.redo_stack.clearRetainingCapacity();
        if (self.pending) |*p| {
            p.deinit(allocator);
            self.pending = null;
        }
    }

    /// Resets history for a freshly loaded or newly created clean document.
    pub fn resetClean(self: *History, allocator: std.mem.Allocator) void {
        self.clear(allocator);
        self.current_state_id = self.next_state_id;
        self.next_state_id += 1;
        self.saved_state_id = self.current_state_id;
    }

    pub fn markSaved(self: *History) void {
        self.saved_state_id = self.current_state_id;
    }

    pub fn isDirty(self: *const History) bool {
        if (self.saved_state_id) |saved| {
            return saved != self.current_state_id;
        }
        return true;
    }

    pub fn canUndo(self: *const History) bool {
        return self.undo_stack.items.len > 0;
    }

    pub fn canRedo(self: *const History) bool {
        return self.redo_stack.items.len > 0;
    }

    pub fn undoCount(self: *const History) usize {
        return self.undo_stack.items.len;
    }

    pub fn redoCount(self: *const History) usize {
        return self.redo_stack.items.len;
    }

    pub fn hasActiveTransaction(self: *const History) bool {
        return self.pending != null;
    }

    /// Pre-edit snapshot of the open transaction, if any. Gestures recompute from it so
    /// repeated pointer updates never accumulate drift.
    pub fn pendingLevel(self: *const History) ?*const format.Level {
        return if (self.pending) |*p| &p.level else null;
    }

    /// Captures a pre-edit snapshot at the start of a continuous gesture (drag or slider).
    /// Nested calls while a transaction is already open are no-ops so the entire gesture
    /// coalesces into a single undo entry.
    pub fn beginTransaction(self: *History, allocator: std.mem.Allocator, current: *const format.Level) std.mem.Allocator.Error!void {
        if (self.pending != null) return;
        self.pending = .{
            .state_id = self.current_state_id,
            .level = try current.clone(allocator),
        };
    }

    /// Finalizes an open transaction. If `current` actually differs from the captured
    /// pre-edit snapshot, pushes the pre-edit snapshot onto the undo stack, clears redo,
    /// and advances `current_state_id`. Returns `true` if a history entry was committed.
    /// On allocation failure the transaction stays open so the caller may still roll back.
    pub fn commitTransaction(self: *History, allocator: std.mem.Allocator, current: *const format.Level) std.mem.Allocator.Error!bool {
        var pre = self.pending orelse return false;
        if (pre.level.eql(current)) {
            self.pending = null;
            pre.deinit(allocator);
            return false;
        }
        try self.pushUndoEntry(allocator, pre);
        self.pending = null;
        self.clearRedo(allocator);
        self.current_state_id = self.next_state_id;
        self.next_state_id += 1;
        return true;
    }

    /// Discards an open transaction and restores `current` to the captured pre-edit
    /// snapshot without pushing an undo entry or dirtying the document.
    pub fn rollbackTransaction(self: *History, allocator: std.mem.Allocator, current: *format.Level) bool {
        const pre = self.pending orelse return false;
        self.pending = null;
        current.deinit(allocator);
        current.* = pre.level;
        self.current_state_id = pre.state_id;
        return true;
    }

    /// Convenience helper for discrete one-shot mutations (add/delete/duplicate):
    /// records `before` immediately if no transaction is active. On allocation failure
    /// history is unchanged, so callers that stage fallible work first are atomic.
    pub fn pushDiscreteBefore(self: *History, allocator: std.mem.Allocator, before: *const format.Level) std.mem.Allocator.Error!void {
        if (self.pending != null) return;
        var entry: Entry = .{
            .state_id = self.current_state_id,
            .level = try before.clone(allocator),
        };
        errdefer entry.deinit(allocator);
        try self.pushUndoEntry(allocator, entry);
        self.clearRedo(allocator);
        self.current_state_id = self.next_state_id;
        self.next_state_id += 1;
    }

    /// Restores the previous snapshot from the undo stack and pushes `current` onto redo.
    pub fn undo(self: *History, allocator: std.mem.Allocator, current: *format.Level) std.mem.Allocator.Error!bool {
        // Cancel any uncommitted transient snapshot before undoing.
        if (self.pending) |*p| {
            p.deinit(allocator);
            self.pending = null;
        }
        if (self.undo_stack.items.len == 0) return false;

        const redo_entry: Entry = .{
            .state_id = self.current_state_id,
            .level = try current.clone(allocator),
        };
        errdefer {
            var tmp = redo_entry;
            tmp.deinit(allocator);
        }
        try self.redo_stack.append(allocator, redo_entry);

        const prev = self.undo_stack.pop().?;
        current.deinit(allocator);
        current.* = prev.level;
        self.current_state_id = prev.state_id;
        return true;
    }

    /// Reapplies the top snapshot from the redo stack and pushes `current` back onto undo.
    pub fn redo(self: *History, allocator: std.mem.Allocator, current: *format.Level) std.mem.Allocator.Error!bool {
        if (self.redo_stack.items.len == 0) return false;

        const undo_entry: Entry = .{
            .state_id = self.current_state_id,
            .level = try current.clone(allocator),
        };
        errdefer {
            var tmp = undo_entry;
            tmp.deinit(allocator);
        }
        try self.pushUndoEntry(allocator, undo_entry);

        const next = self.redo_stack.pop().?;
        current.deinit(allocator);
        current.* = next.level;
        self.current_state_id = next.state_id;
        return true;
    }

    /// Takes ownership of `entry` only on success.
    fn pushUndoEntry(self: *History, allocator: std.mem.Allocator, entry: Entry) std.mem.Allocator.Error!void {
        if (self.undo_stack.items.len >= MAX_HISTORY) {
            var oldest = self.undo_stack.orderedRemove(0);
            if (self.saved_state_id != null and self.saved_state_id.? == oldest.state_id) {
                self.saved_state_id = null;
            }
            oldest.deinit(allocator);
        }
        try self.undo_stack.append(allocator, entry);
    }

    fn clearRedo(self: *History, allocator: std.mem.Allocator) void {
        for (self.redo_stack.items) |*e| {
            if (self.saved_state_id != null and self.saved_state_id.? == e.state_id) {
                self.saved_state_id = null;
            }
            e.deinit(allocator);
        }
        self.redo_stack.clearRetainingCapacity();
    }
};

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

test "History coalesces multi-frame drag transaction into a single undo step" {
    const alloc = testing.allocator;
    var level = try format.Level.init(alloc, "g", "1", "L", .{});
    defer level.deinit(alloc);
    const e = try level.addEntity(alloc, "well", .{ .x = 100, .y = 100 }, .{ .circle = .{ .radius = 20 } });
    const eid = e.id;

    var hist = History.init();
    defer hist.deinit(alloc);
    hist.resetClean(alloc);
    try testing.expect(!hist.isDirty());

    // Simulate multi-frame drag
    try hist.beginTransaction(alloc, &level);
    level.findEntityMut(eid).?.pos = .{ .x = 120, .y = 110 };
    try hist.beginTransaction(alloc, &level); // nested begin is a no-op
    level.findEntityMut(eid).?.pos = .{ .x = 160, .y = 140 };
    level.findEntityMut(eid).?.pos = .{ .x = 240, .y = 180 };
    const committed = try hist.commitTransaction(alloc, &level);
    try testing.expect(committed);
    try testing.expectEqual(@as(usize, 1), hist.undoCount());
    try testing.expect(hist.isDirty());

    // Single undo returns all the way to (100, 100) and restores clean state
    try testing.expect(try hist.undo(alloc, &level));
    try testing.expect(level.findEntity(eid).?.pos.approxEql(.{ .x = 100, .y = 100 }, 1e-5));
    try testing.expect(!hist.isDirty());
    try testing.expect(hist.canRedo());

    // Redo restores (240, 180)
    try testing.expect(try hist.redo(alloc, &level));
    try testing.expect(level.findEntity(eid).?.pos.approxEql(.{ .x = 240, .y = 180 }, 1e-5));
    try testing.expect(hist.isDirty());

    // Undo then new mutation truncates redo stack
    try testing.expect(try hist.undo(alloc, &level));
    try testing.expect(hist.canRedo());
    try hist.pushDiscreteBefore(alloc, &level);
    level.findEntityMut(eid).?.pos = .{ .x = 500, .y = 500 };
    try testing.expect(!hist.canRedo());
    try testing.expect(hist.isDirty());

    // markSaved clears dirty flag
    hist.markSaved();
    try testing.expect(!hist.isDirty());
}

test "History no-op transaction does not push undo entry or dirty document" {
    const alloc = testing.allocator;
    var level = try format.Level.init(alloc, "g", "1", "L", .{});
    defer level.deinit(alloc);

    var hist = History.init();
    defer hist.deinit(alloc);
    hist.resetClean(alloc);

    try hist.beginTransaction(alloc, &level);
    const committed = try hist.commitTransaction(alloc, &level);
    try testing.expect(!committed);
    try testing.expect(!hist.canUndo());
    try testing.expect(!hist.isDirty());
}
