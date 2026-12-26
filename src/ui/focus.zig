//! 2D spatial keyboard focus navigation and per-scope focus memory for Clay UI.
//!
//! Widgets register themselves during layout via `registerAndEval`; after `clay.endLayout()`,
//! `resolve` validates focus and computes Up/Down/Left/Right/Tab transitions spatially using
//! the freshly computed bounding boxes.
const std = @import("std");
const clay = @import("clay");
const contract = @import("contract.zig");

pub const FocusOpts = contract.FocusOpts;
pub const Interaction = contract.Interaction;
pub const NavInput = contract.NavInput;

pub const Focusable = struct {
    id: clay.ElementId,
    picker: bool,
    preferred: bool,
};

pub const MAX_FOCUSABLES = 48;
pub const MAX_FOCUS_SCOPES = 16;

const ScopeEntry = struct {
    key: u32 = 0,
    focused_id: u32 = 0,
};

pub const FocusNavigator = struct {
    focusables: [MAX_FOCUSABLES]Focusable = undefined,
    count: usize = 0,
    /// `ElementId.id` of the focused widget (`0` = none).
    focused_id: u32 = 0,
    /// Remembered focus per opaque focus scope key (e.g., active scene or sub-overlay).
    memory: [MAX_FOCUS_SCOPES]ScopeEntry = @splat(.{}),
    memory_count: usize = 0,
    last_scope: ?u32 = null,

    pub const FrameStart = struct {
        prev_focused_id: u32,
        scope_changed: bool,
    };

    fn saveScope(self: *FocusNavigator, key: u32, focused_id: u32) void {
        for (self.memory[0..self.memory_count]) |*entry| {
            if (entry.key == key) {
                entry.focused_id = focused_id;
                return;
            }
        }
        if (self.memory_count < MAX_FOCUS_SCOPES) {
            self.memory[self.memory_count] = .{ .key = key, .focused_id = focused_id };
            self.memory_count += 1;
        } else {
            // Bounded FIFO eviction when more than MAX_FOCUS_SCOPES distinct keys are visited.
            var i: usize = 1;
            while (i < MAX_FOCUS_SCOPES) : (i += 1) {
                self.memory[i - 1] = self.memory[i];
            }
            self.memory[MAX_FOCUS_SCOPES - 1] = .{ .key = key, .focused_id = focused_id };
        }
    }

    fn loadScope(self: *const FocusNavigator, key: u32) u32 {
        for (self.memory[0..self.memory_count]) |entry| {
            if (entry.key == key) return entry.focused_id;
        }
        return 0;
    }

    /// Syncs scope focus memory and optional pointer-hover focus transfer before layout,
    /// then resets the per-frame focusable registration list.
    pub fn beginFrame(
        self: *FocusNavigator,
        scope_key: u32,
        pointer_moved: bool,
        had_active_drag: bool,
    ) FrameStart {
        const prev_focused_id = self.focused_id;
        const scope_changed = self.last_scope == null or self.last_scope.? != scope_key;
        if (scope_changed) {
            if (self.last_scope) |ls| self.saveScope(ls, self.focused_id);
            self.focused_id = self.loadScope(scope_key);
            self.last_scope = scope_key;
        } else if (pointer_moved and !had_active_drag) {
            // Mouse movement over a focusable moves keyboard focus to it (single highlight).
            for (self.focusables[0..self.count]) |f| {
                if (clay.pointerOver(f.id)) {
                    self.focused_id = f.id.id;
                    break;
                }
            }
        }
        self.count = 0;
        return .{
            .prev_focused_id = prev_focused_id,
            .scope_changed = scope_changed,
        };
    }

    /// Registers `id` in declaration order and applies keyboard activation/picker deltas
    /// onto `result` when `id` is currently focused.
    pub fn registerAndEval(
        self: *FocusNavigator,
        id: clay.ElementId,
        opts: FocusOpts,
        nav: NavInput,
        result: *Interaction,
    ) void {
        if (!opts.focusable) return;

        if (self.count < self.focusables.len) {
            self.focusables[self.count] = .{
                .id = id,
                .picker = opts.picker,
                .preferred = opts.preferred,
            };
            self.count += 1;
        }

        if (self.focused_id != 0 and id.id == self.focused_id) {
            result.focused = true;
            if (opts.picker) {
                if (nav.left) result.delta -= 1;
                if (nav.right) result.delta += 1;
            } else if (nav.activate) {
                result.activated = true;
            }
        }
    }

    pub fn isFocused(self: *const FocusNavigator, id: clay.ElementId) bool {
        return self.focused_id != 0 and self.focused_id == id.id;
    }

    fn indexOfFocused(self: *const FocusNavigator) ?usize {
        if (self.focused_id == 0) return null;
        for (self.focusables[0..self.count], 0..) |f, i| {
            if (f.id.id == self.focused_id) return i;
        }
        return null;
    }

    /// Validates focus against this frame's focusables and applies navigation movement.
    pub fn resolve(self: *FocusNavigator, nav: NavInput) void {
        const list = self.focusables[0..self.count];
        if (list.len == 0) return;

        const cur = self.indexOfFocused() orelse blk: {
            var idx: usize = 0;
            for (list, 0..) |f, i| {
                if (f.preferred) {
                    idx = i;
                    break;
                }
            }
            self.focused_id = list[idx].id.id;
            break :blk idx;
        };

        const next: usize = if (nav.next)
            (cur + 1) % list.len
        else if (nav.prev)
            (cur + list.len - 1) % list.len
        else if (nav.up)
            self.spatialVertical(cur, .up)
        else if (nav.down)
            self.spatialVertical(cur, .down)
        else if ((nav.left or nav.right) and !list[cur].picker)
            self.spatialHorizontal(cur, if (nav.left) .left else .right)
        else
            cur;

        self.focused_id = list[next].id.id;
    }

    const Dir = enum { up, down, left, right };

    fn boxOf(f: Focusable) clay.BoundingBox {
        return clay.getElementData(f.id).bounding_box;
    }

    /// Picks the nearest focusable row above/below `cur`, breaking ties on that row by
    /// horizontal center alignment (and then declaration order). Wraps to the opposite
    /// extreme row when nothing lies in that direction.
    fn spatialVertical(self: *const FocusNavigator, cur: usize, dir: Dir) usize {
        const list = self.focusables[0..self.count];
        const a = boxOf(list[cur]);
        const a_cx = a.x + a.width * 0.5;
        const eps: f32 = 1.0;
        const row_tol: f32 = 4.0;

        var min_gap: f32 = std.math.floatMax(f32);
        var found_dir = false;
        for (list, 0..) |f, i| {
            if (i == cur) continue;
            const b = boxOf(f);
            const gap = switch (dir) {
                .down => b.y - (a.y + a.height),
                .up => a.y - (b.y + b.height),
                else => unreachable,
            };
            if (gap < -eps) continue;
            const clamped = @max(gap, 0.0);
            if (clamped < min_gap) {
                min_gap = clamped;
                found_dir = true;
            }
        }

        if (found_dir) {
            var best: ?usize = null;
            var best_dx: f32 = std.math.floatMax(f32);
            for (list, 0..) |f, i| {
                if (i == cur) continue;
                const b = boxOf(f);
                const gap = switch (dir) {
                    .down => b.y - (a.y + a.height),
                    .up => a.y - (b.y + b.height),
                    else => unreachable,
                };
                if (gap < -eps) continue;
                if (@max(gap, 0.0) > min_gap + row_tol) continue;
                const dx = @abs((b.x + b.width * 0.5) - a_cx);
                if (dx < best_dx - 0.5) {
                    best_dx = dx;
                    best = i;
                }
            }
            if (best) |b| return b;
        }

        var extreme_y: f32 = if (dir == .down) std.math.floatMax(f32) else -std.math.floatMax(f32);
        for (list, 0..) |f, i| {
            if (i == cur) continue;
            const b = boxOf(f);
            if (dir == .down) {
                if (b.y < extreme_y) extreme_y = b.y;
            } else {
                if (b.y > extreme_y) extreme_y = b.y;
            }
        }

        var best: ?usize = null;
        var best_dx: f32 = std.math.floatMax(f32);
        for (list, 0..) |f, i| {
            if (i == cur) continue;
            const b = boxOf(f);
            if (@abs(b.y - extreme_y) > row_tol) continue;
            const dx = @abs((b.x + b.width * 0.5) - a_cx);
            if (dx < best_dx - 0.5) {
                best_dx = dx;
                best = i;
            }
        }
        return best orelse cur;
    }

    /// Picks the nearest focusable to the left/right within the same row (no wrap).
    fn spatialHorizontal(self: *const FocusNavigator, cur: usize, dir: Dir) usize {
        const list = self.focusables[0..self.count];
        const a = boxOf(list[cur]);
        const a_cy = a.y + a.height * 0.5;
        const eps: f32 = 1.0;

        var best: ?usize = null;
        var best_score: f32 = std.math.floatMax(f32);
        for (list, 0..) |f, i| {
            if (i == cur) continue;
            const b = boxOf(f);
            const overlaps_row = b.y < a.y + a.height and b.y + b.height > a.y;
            if (!overlaps_row) continue;
            const gap = switch (dir) {
                .right => b.x - (a.x + a.width),
                .left => a.x - (b.x + b.width),
                else => unreachable,
            };
            if (gap < -eps) continue;
            const score = @max(gap, 0.0) + 2.0 * @abs((b.y + b.height * 0.5) - a_cy);
            if (score < best_score - 0.5) {
                best_score = score;
                best = i;
            }
        }
        return best orelse cur;
    }
};

// ====================================================================
// TESTS
// ====================================================================

const testing = std.testing;

test "FocusNavigator saves and restores focus across multiple opaque u32 scopes" {
    var nav: FocusNavigator = .{};

    const scope_title: u32 = 100;
    const scope_pause: u32 = 200;
    const scope_settings: u32 = 300;

    const id_a = clay.ElementId.initStatic("focus_scope_a");
    const id_b = clay.ElementId.initStatic("focus_scope_b");
    const id_c = clay.ElementId.initStatic("focus_scope_c");
    const id_d = clay.ElementId.initStatic("focus_scope_d");

    // 1. Enter Title scope -> defaults to preferred control (`id_a`), then Tab advances to `id_b`.
    const f0 = nav.beginFrame(scope_title, false, false);
    try testing.expect(f0.scope_changed);
    var r: Interaction = .{};
    nav.registerAndEval(id_a, .{ .preferred = true }, .{}, &r);
    nav.registerAndEval(id_b, .{}, .{}, &r);
    nav.resolve(.{});
    try testing.expect(nav.isFocused(id_a));

    _ = nav.beginFrame(scope_title, false, false);
    nav.registerAndEval(id_a, .{ .preferred = true }, .{}, &r);
    nav.registerAndEval(id_b, .{}, .{}, &r);
    nav.resolve(.{ .next = true });
    try testing.expect(nav.isFocused(id_b));

    // 2. Switch to Pause scope -> selects `id_c`.
    const f1 = nav.beginFrame(scope_pause, false, false);
    try testing.expect(f1.scope_changed);
    try testing.expectEqual(@as(u32, 0), nav.focused_id);
    nav.registerAndEval(id_c, .{ .preferred = true }, .{}, &r);
    nav.resolve(.{});
    try testing.expect(nav.isFocused(id_c));

    // 3. Push Settings scope -> selects `id_d`.
    const f2 = nav.beginFrame(scope_settings, false, false);
    try testing.expect(f2.scope_changed);
    nav.registerAndEval(id_d, .{ .preferred = true }, .{}, &r);
    nav.resolve(.{});
    try testing.expect(nav.isFocused(id_d));

    // 4. Pop back to Pause -> restores `id_c` immediately before resolve.
    const f3 = nav.beginFrame(scope_pause, false, false);
    try testing.expect(f3.scope_changed);
    try testing.expect(nav.isFocused(id_c));

    // 5. Return to Title -> restores `id_b` immediately before resolve.
    const f4 = nav.beginFrame(scope_title, false, false);
    try testing.expect(f4.scope_changed);
    try testing.expect(nav.isFocused(id_b));
}
