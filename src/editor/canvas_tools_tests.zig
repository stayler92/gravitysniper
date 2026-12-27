//! Host-level tests for canvas authoring: keyboard routing, clipboard reuse across holes,
//! shared simulation capacities, gizmo caching, and start-phase parity with the simulation.
const std = @import("std");
const gravity_sniper = @import("gravity_sniper");
const zlevel = @import("zlevel_editor");
const zstorage = @import("zstorage");
const ui_input = @import("../ui/input.zig");
const host_mod = @import("host.zig");

const testing = std.testing;
const types = gravity_sniper.types;
const adapter = gravity_sniper.level_adapter;
const EditorHost = host_mod.EditorHost;
const EditorInput = ui_input.EditorInput;
const EntityId = zlevel.format.EntityId;
const Vec2 = zlevel.format.Vec2;

const vp: zlevel.core.ViewportRect = .{ .x = 0, .y = 0, .w = 1200, .h = 720 };

const Rig = struct {
    mem: *zstorage.MemoryBackend,
    host: EditorHost,

    fn init() !Rig {
        const mem = try testing.allocator.create(zstorage.MemoryBackend);
        errdefer testing.allocator.destroy(mem);
        mem.* = zstorage.MemoryBackend.init(testing.allocator);
        errdefer mem.deinit();
        var host = try EditorHost.init(.{ .allocator = testing.allocator, .io = testing.io, .backend = zstorage.backend(mem) });
        host.editor.camera.grid_snap = false;
        return .{ .mem = mem, .host = host };
    }

    fn deinit(self: *Rig) void {
        self.host.deinit();
        self.mem.deinit();
        testing.allocator.destroy(self.mem);
    }

    /// Runs one edit frame with the pointer at a world position.
    fn frame(self: *Rig, world: Vec2, input: EditorInput) !void {
        return self.frameBlocked(world, input, false);
    }

    fn frameBlocked(self: *Rig, world: Vec2, input: EditorInput, ui_blocked: bool) !void {
        const ed = &self.host.editor;
        const screen = ed.camera.worldToScreen(world, vp, ed.level.bounds);
        var in = input;
        in.mouse_pos = .{ .x = screen.x, .y = screen.y };
        try self.host.updateEdit(in, vp, ui_blocked, types.FIXED_DT);
    }

    fn drag(self: *Rig, from: Vec2, to: Vec2) !void {
        try self.frame(from, .{ .left_down = true, .left_pressed = true });
        try self.frame(to, .{ .left_down = true });
        try self.frame(to, .{ .left_released = true });
    }

    fn key(self: *Rig, input: EditorInput) !void {
        try self.frame(.{ .x = 600.0, .y = 700.0 }, input);
    }

    fn findKind(self: *Rig, kind: []const u8) EntityId {
        for (self.host.editor.level.entities.items) |*e| {
            if (std.mem.eql(u8, e.kind, kind)) return e.id;
        }
        unreachable;
    }

    fn count(self: *Rig) usize {
        return self.host.editor.level.entities.items.len;
    }
};

test "canvas workflow: digits draw, group copies across holes, save, reopen and undo" {
    var rig = try Rig.init();
    defer rig.deinit();
    const host = &rig.host;

    // Palette digits follow schema order: 8 = Wall Block, 5 = Accelerator, 4 = Reflector.
    try rig.key(.{ .palette_digit = 8 });
    try testing.expectEqualStrings("block", host.editor.tool.place);
    try rig.drag(.{ .x = 300.0, .y = 500.0 }, .{ .x = 380.0, .y = 540.0 });
    const block = host.editor.selection.single().?;
    try rig.key(.{ .palette_digit = 5 });
    try rig.drag(.{ .x = 600.0, .y = 600.0 }, .{ .x = 480.0, .y = 500.0 });
    const zone = host.editor.selection.single().?;
    try rig.key(.{ .palette_digit = 4 });
    try rig.drag(.{ .x = 700.0, .y = 500.0 }, .{ .x = 700.0, .y = 600.0 });

    // Drawn shapes reach the simulation axis-aligned through the unchanged adapter.
    try testing.expectEqual(@as(usize, 0), host.validation_errors);
    try testing.expectEqual(@as(f32, 40.0), host.current_hole_spec.blocks[0].half_extents.x);
    try testing.expectEqual(@as(f32, 20.0), host.current_hole_spec.blocks[0].half_extents.y);
    try testing.expectApproxEqAbs(@as(f32, 60.0), host.current_hole_spec.speed_zones[0].shape.rect.x, 1e-3);
    try testing.expectApproxEqAbs(@as(f32, std.math.pi / 2.0), host.current_hole_spec.reflectors[0].angle, 1e-4);
    try testing.expectEqual(@as(f32, 0.0), host.editor.level.findEntity(block).?.rot);
    try testing.expectEqual(@as(f32, 0.0), host.editor.level.findEntity(zone).?.rot);

    // Save, then marquee all three and carry them to another hole.
    try rig.key(.{ .key_select_tool = true });
    try rig.drag(.{ .x = 280.0, .y = 480.0 }, .{ .x = 760.0, .y = 640.0 });
    try testing.expectEqual(@as(usize, 3), host.buildUiView().selected_ids.len);
    try rig.key(.{ .key_save = true });
    try host.handleEvent(.{ .file = .{ .action = .save_as, .value = "canvas", .generation = host.library.generation } });
    const path = try testing.allocator.dupe(u8, host.active_file_path.?);
    defer testing.allocator.free(path);
    var saved = try host.editor.level.clone(testing.allocator);
    defer saved.deinit(testing.allocator);
    try rig.key(.{ .ctrl_down = true, .key_copy = true });
    try testing.expect(!host.editor.isDirty());

    try host.loadStarter();
    const before = rig.count();
    try rig.key(.{ .ctrl_down = true, .key_paste = true });
    try testing.expectEqual(before + 3, rig.count());
    try testing.expectEqual(@as(usize, 0), host.validation_errors);
    try rig.key(.{ .key_undo = true });
    try testing.expectEqual(before, rig.count());
    try testing.expect(!host.editor.isDirty());

    var reopened = try host.store.loadLevelJson(path);
    defer reopened.deinit(testing.allocator);
    try testing.expect(reopened.eql(&saved));
}

test "keyboard commands respect widget capture, overlays, playtest and gestures" {
    var rig = try Rig.init();
    defer rig.deinit();
    const host = &rig.host;
    const target = rig.findKind("target");
    const start = host.editor.level.findEntity(target).?.pos;
    host.editor.selectEntity(target);
    const nudge: EditorInput = .{ .nudge = .{ .x = 0, .y = 1 } };

    try rig.key(nudge);
    try testing.expectApproxEqAbs(start.y + 20.0, host.editor.level.findEntity(target).?.pos.y, 1e-3);

    // A widget owning the pointer also owns the keyboard.
    const rev = host.editor.revision;
    try rig.frameBlocked(start, nudge, true);
    try rig.frameBlocked(start, .{ .key_select_all = true, .key_delete = true, .palette_digit = 2 }, true);
    // Modal overlays swallow everything except Escape.
    host.overlay = .menu;
    try rig.key(.{ .key_select_all = true, .palette_digit = 2, .nudge = .{ .x = 1, .y = 0 } });
    host.overlay = .none;
    try testing.expectEqual(rev, host.editor.revision);
    try testing.expectEqual(@as(usize, 1), host.editor.selection.count());
    try testing.expect(host.editor.tool == .select);

    // Saving and playtesting wait for the gesture to finish.
    const grab = host.editor.level.findEntity(target).?.pos;
    try rig.frame(grab, .{ .left_down = true, .left_pressed = true });
    try rig.frame(grab.add(.{ .x = 40.0, .y = 0.0 }), .{ .left_down = true, .key_save = true, .key_toggle_playtest = true });
    try testing.expect(host.submode == .edit and host.active_file_path == null);
    // Releasing over chrome still counts as captured, so the UI ignores that click.
    try rig.frame(.{ .x = 1500.0, .y = grab.y }, .{ .left_released = true });
    try testing.expect(!host.editor.isCapturing());
    try testing.expect(host.buildUiView().canvas_captured);
    try rig.key(.{});
    try testing.expect(!host.buildUiView().canvas_captured);

    // Playtest keeps the document and selection untouched.
    const edited = host.editor.revision;
    try rig.key(.{ .key_toggle_playtest = true });
    try testing.expect(host.submode == .playtest);
    try host.updatePlaytest(.{ .aim_cw = true }, .none, types.FIXED_DT);
    try host.exitPlaytest();
    try testing.expectEqual(edited, host.editor.revision);
    try testing.expectEqual(@as(?EntityId, target), host.editor.selection.single());

    // Existing pan gestures still work and never touch the selection.
    const center = host.editor.camera.center;
    try rig.frame(.{ .x = 300.0, .y = 600.0 }, .{ .left_down = true, .left_pressed = true, .space_down = true });
    try rig.frame(.{ .x = 360.0, .y = 600.0 }, .{ .left_down = true, .space_down = true });
    try testing.expect(host.editor.drag == .pan);
    try rig.frame(.{ .x = 360.0, .y = 600.0 }, .{ .left_released = true });
    try testing.expect(host.editor.camera.center.x < center.x);
    try testing.expectEqual(@as(?EntityId, target), host.editor.selection.single());
}

test "copies respect well and speed-zone capacity shared across kinds" {
    var rig = try Rig.init();
    defer rig.deinit();
    const host = &rig.host;
    const cases = .{
        .{ "black_hole", "white_hole", types.MAX_WELLS },
        .{ "accelerator", "decelerator", types.MAX_SPEED_ZONES },
    };
    inline for (cases) |case| {
        try host.loadStarter();
        const existing: usize = if (std.mem.eql(u8, case[0], "black_hole")) 1 else 0;
        // Fill all but one shared slot, alternating kinds so neither kind is near its own limit.
        for (existing..case[2] - 1) |i| {
            const kind = if (i % 2 == 0) case[0] else case[1];
            _ = (try host.editor.placeEntityAt(kind, .{ .x = 200.0 + 90.0 * @as(f32, @floatFromInt(i)), .y = 200.0 }, true)).?;
        }
        host.editor.selectEntity(null);
        for (host.editor.level.entities.items) |*e| {
            if (std.mem.eql(u8, e.kind, case[0]) or std.mem.eql(u8, e.kind, case[1])) {
                try host.editor.selection.add(testing.allocator, e.id);
            }
        }
        const before = rig.count();
        try host.handleEvents(&.{.duplicate_selected});
        try testing.expectEqual(before + 1, rig.count());
        try testing.expectEqual(@as(usize, 0), host.validation_errors);

        const undo = host.editor.history.undoCount();
        try host.handleEvents(&.{.duplicate_selected});
        try testing.expectEqual(before + 1, rig.count());
        try testing.expectEqual(undo, host.editor.history.undoCount());
    }
}

test "gizmos rebuild for selection membership and live gestures but not idle cursor movement" {
    var rig = try Rig.init();
    defer rig.deinit();
    const host = &rig.host;
    const target = rig.findKind("target");
    const well = rig.findKind("black_hole");
    host.editor.selectEntity(well);
    try host.editor.selection.add(testing.allocator, target);
    try host.syncPreview();
    const doc_revision = host.editor.revision;

    // Removing a member while the primary stays the same still refreshes the outlines.
    const grouped = host.last_gizmo_key.?;
    host.editor.selection.remove(well);
    try testing.expectEqual(@as(?EntityId, target), host.editor.selection.primary());
    try host.syncPreview();
    try testing.expect(!std.meta.eql(grouped, host.last_gizmo_key.?));

    try rig.frame(.{ .x = 200.0, .y = 600.0 }, .{});
    const idle = host.last_gizmo_key.?;
    try rig.frame(.{ .x = 260.0, .y = 640.0 }, .{});
    try testing.expect(std.meta.eql(idle, host.last_gizmo_key.?));

    // The same movement in Select mode refreshes every frame while a marquee is live.
    try rig.frame(.{ .x = 200.0, .y = 600.0 }, .{ .left_down = true, .left_pressed = true });
    try rig.frame(.{ .x = 240.0, .y = 640.0 }, .{ .left_down = true });
    const first = host.last_gizmo_key.?;
    try rig.frame(.{ .x = 260.0, .y = 650.0 }, .{ .left_down = true });
    try testing.expect(!std.meta.eql(first, host.last_gizmo_key.?));
    try testing.expectEqual(doc_revision, host.editor.revision);
}

test "Start Phase slider coalesces to one undo, persists radians and matches MotionPath" {
    var rig = try Rig.init();
    defer rig.deinit();
    const host = &rig.host;
    const target = rig.findKind("target");
    const motions = [_]zlevel.format.MotionSpec{
        .{ .patrol = .{ .dx = 30.0, .dy = 90.0, .freq_hz = 0.22, .phase = 0.4 } },
        .{ .orbit = .{ .radius = 65.0, .angular_vel = -0.85, .phase = 0.4 } },
    };
    for (motions) |motion| {
        host.editor.selectEntity(target);
        _ = try host.editor.setSelectedMotion(motion);
        const Case = struct { degrees: f32, radians: f32 };
        for ([_]Case{
            .{ .degrees = 90.0, .radians = std.math.pi / 2.0 },
            .{ .degrees = 0.0, .radians = 0.0 },
            .{ .degrees = 360.0, .radians = 0.0 },
        }) |case| {
            const undo_before = host.editor.history.undoCount();
            try host.handleEvents(&.{
                .{ .inspector_drag_state = true },
                .{ .set_selected_start_phase_deg = 45.0 },
                .{ .set_selected_start_phase_deg = case.degrees },
                .{ .inspector_drag_state = false },
            });
            try testing.expectEqual(undo_before + 1, host.editor.history.undoCount());

            // Only phase changed, and it is still stored in radians after a round trip.
            const json = try zlevel.format.json.serializeLevel(testing.allocator, &host.editor.level);
            defer testing.allocator.free(json);
            var reloaded = try zlevel.format.json.parseLevel(testing.allocator, json);
            defer reloaded.deinit(testing.allocator);
            const ent = reloaded.findEntity(target).?;
            var expected = motion;
            switch (expected) {
                .static => unreachable,
                .patrol => |*p| p.phase = case.radians,
                .orbit => |*o| o.phase = case.radians,
            }
            try testing.expect(ent.motion.approxEql(expected, 1e-5));

            // The authored start is exactly where the simulation places the target.
            var conv = try adapter.levelToHoleSpec(testing.allocator, &reloaded);
            defer conv.deinit(testing.allocator);
            const path = conv.hole.?.targets[0].motion;
            for ([_]f32{ 0.0, 0.7, 3.1 }) |t| {
                const sim = path.positionAt(t);
                try testing.expect(ent.evalPos(t).approxEql(.{ .x = sim.x, .y = sim.y }, 1e-3));
            }
            if (case.degrees == 90.0 and motion == .patrol) {
                const start = path.positionAt(0.0);
                try testing.expectApproxEqAbs(ent.pos.y + 90.0, start.y, 1e-3); // positive turnaround
            }

            try host.handleEvents(&.{.undo});
            try testing.expect(host.editor.level.findEntity(target).?.motion.approxEql(motion, 1e-6));
        }
    }
}
