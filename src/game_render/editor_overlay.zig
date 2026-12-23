//! Renders `zlevel_editor.core.GizmoList` primitives and Gravity Sniper's Tier 2
//! live pinned-shot trajectory curve inside `WorldPass` on top of the live warped
//! spacetime grid, shaders, and bloom.
//!
//! When `-Denable_editor=false`, compiles to a zero-cost no-op stub so editor-core
//! code is completely omitted from player binaries.
const std = @import("std");
const app_build_options = @import("app_build_options");
const gravity_sniper = @import("gravity_sniper");
const zrend = @import("zrend");

pub const ENABLED: bool = app_build_options.enable_editor;

const types = gravity_sniper.types;
const Color = zrend.Color;
const Rect = zrend.Rect;
const WorldPos = zrend.WorldPos;
const ScreenPos = zrend.ScreenPos;
const ViewportTransform = zrend.ViewportTransform;
const SortedBatch = zrend.SortedBatch;

pub const Layer = struct {
    pub const grid: u16 = 92;
    pub const motion_path: u16 = 93;
    pub const links: u16 = 94;
    pub const trajectory: u16 = 95;
    pub const selection: u16 = 96;
    pub const handles: u16 = 97;
    pub const ghost: u16 = 98;
};

pub const PinnedTrajectoryView = struct {
    points: []const types.Vec2 = &.{},
    outcome: types.ShotOutcome = .in_flight,
    final_pos: types.Vec2 = .{},
};

pub const EditorRenderOverlay = if (!ENABLED) struct {} else struct {
    const zlevel = @import("zlevel_editor");

    camera: zlevel.core.Camera,
    bounds: zlevel.format.Bounds,
    gizmos: []const zlevel.core.GizmoItem = &.{},
    pinned_trajectory: ?PinnedTrajectoryView = null,
};

pub fn cameraViewport(overlay: *const EditorRenderOverlay, slot: Rect) ViewportTransform {
    if (comptime !ENABLED) {
        return ViewportTransform.fitBox(slot, types.WORLD_WIDTH, types.WORLD_HEIGHT);
    } else {
        const zlevel = @import("zlevel_editor");
        const vp_rect: zlevel.core.ViewportRect = .{
            .x = slot.x,
            .y = slot.y,
            .w = slot.width,
            .h = slot.height,
        };
        const scale = overlay.camera.effectiveScale(vp_rect, overlay.bounds);
        const origin = overlay.camera.worldOriginScreen(vp_rect, overlay.bounds);
        return .{
            .origin_x = origin.x,
            .origin_y = origin.y,
            .scale = scale,
            .draw_width = overlay.bounds.width * scale,
            .draw_height = overlay.bounds.height * scale,
            .world_width = overlay.bounds.width,
            .world_height = overlay.bounds.height,
        };
    }
}

pub fn drawEditorOverlay(
    vp: ViewportTransform,
    overlay: *const EditorRenderOverlay,
    pixel_scale: f32,
    batch: *SortedBatch,
) !void {
    if (comptime !ENABLED) return;

    const zlevel = @import("zlevel_editor");
    const ps: f32 = if (std.math.isFinite(pixel_scale) and pixel_scale > 1e-3) pixel_scale else 1.0;

    // 1. Draw generic gizmo primitives from zlevel-editor
    for (overlay.gizmos) |item| {
        const layer: u16 = switch (item.layer) {
            .grid => Layer.grid,
            .motion_path => Layer.motion_path,
            .links => Layer.links,
            .selection => Layer.selection,
            .handles => Layer.handles,
            .ghost => Layer.ghost,
        };

        switch (item.primitive) {
            .line => |ln| {
                const a = vp.toScreen(.{ .x = ln.a.x, .y = ln.a.y });
                const b = vp.toScreen(.{ .x = ln.b.x, .y = ln.b.y });
                const col = toColor(ln.color);
                const w = @max(@as(f32, 1.0), ln.thickness * ps);
                if (ln.dashed) {
                    try drawDashedLine(batch, layer, a, b, w, col, 8.0 * ps, 5.0 * ps);
                } else {
                    try batch.drawLine(layer, a, b, w, col);
                }
            },
            .circle_outline => |co| {
                const c = vp.toScreen(.{ .x = co.center.x, .y = co.center.y });
                const r = if (co.screen_space)
                    @max(@as(f32, 2.0), co.radius * ps)
                else
                    @max(@as(f32, 2.0), vp.scaleLen(co.radius));
                const col = toColor(co.color);
                const w = @max(@as(f32, 1.0), co.thickness * ps);
                if (co.dashed) {
                    try drawDashedCircle(batch, layer, c, r, w, col);
                } else {
                    const segs: u32 = @intFromFloat(std.math.clamp(r * 0.65, 20.0, 64.0));
                    try batch.drawRing(layer, c, @max(0.0, r - w * 0.5), r + w * 0.5, 0.0, std.math.tau, segs, col);
                }
            },
            .circle_filled => |cf| {
                const c = vp.toScreen(.{ .x = cf.center.x, .y = cf.center.y });
                const r = if (cf.screen_space)
                    @max(@as(f32, 2.0), cf.radius * ps)
                else
                    @max(@as(f32, 2.0), vp.scaleLen(cf.radius));
                try batch.drawCircle(layer, c, r, toColor(cf.color), 16);
            },
            .rect_outline => |ro| {
                const col = toColor(ro.color);
                const w = @max(@as(f32, 1.0), ro.thickness * ps);
                const corners_local = [4]zlevel.format.Vec2{
                    .{ .x = -ro.half_w, .y = -ro.half_h },
                    .{ .x = ro.half_w, .y = -ro.half_h },
                    .{ .x = ro.half_w, .y = ro.half_h },
                    .{ .x = -ro.half_w, .y = ro.half_h },
                };
                var pts: [4]ScreenPos = undefined;
                for (corners_local, 0..) |cl, i| {
                    const wr = zlevel.core.handles.rotateVec(cl, ro.rot).add(ro.center);
                    pts[i] = vp.toScreen(.{ .x = wr.x, .y = wr.y });
                }
                for (0..4) |i| {
                    const a = pts[i];
                    const b = pts[(i + 1) % 4];
                    if (ro.dashed) {
                        try drawDashedLine(batch, layer, a, b, w, col, 8.0 * ps, 5.0 * ps);
                    } else {
                        try batch.drawLine(layer, a, b, w, col);
                    }
                }
            },
            .cross => |cr| {
                const c = vp.toScreen(.{ .x = cr.center.x, .y = cr.center.y });
                const sz = @max(@as(f32, 4.0), cr.size * ps);
                const w = @max(@as(f32, 1.0), cr.thickness * ps);
                const col = toColor(cr.color);
                try batch.drawLine(layer, .{ .x = c.x - sz, .y = c.y }, .{ .x = c.x + sz, .y = c.y }, w, col);
                try batch.drawLine(layer, .{ .x = c.x, .y = c.y - sz }, .{ .x = c.x, .y = c.y + sz }, w, col);
            },
        }
    }

    // 2. Draw Gravity Sniper Tier 2 Live Pinned Test-Shot Trajectory
    if (overlay.pinned_trajectory) |traj| {
        try drawPinnedTrajectory(vp, traj, ps, batch);
    }
}

fn drawPinnedTrajectory(vp: ViewportTransform, traj: PinnedTrajectoryView, ps: f32, batch: *SortedBatch) !void {
    if (traj.points.len < 2) return;

    const base_col: Color = switch (traj.outcome) {
        .hit_target => Color.rgba(75, 255, 165, 235),
        .hit_well, .hit_solid, .hit_block, .block_destroyed => Color.rgba(255, 125, 95, 225),
        .out_of_bounds, .expired, .in_flight, .aborted => Color.rgba(255, 215, 90, 215),
    };
    const glow_col: Color = Color.rgba(base_col.r, base_col.g, base_col.b, 70);

    var i: usize = 0;
    while (i + 1 < traj.points.len) : (i += 1) {
        const wa = traj.points[i];
        const wb = traj.points[i + 1];
        // Break line cleanly across wormhole warps
        if (wa.distSq(wb) > 95.0 * 95.0) {
            const sa = vp.toScreen(.{ .x = wa.x, .y = wa.y });
            const sb = vp.toScreen(.{ .x = wb.x, .y = wb.y });
            try batch.drawRing(Layer.trajectory, sa, 4.0 * ps, 6.5 * ps, 0.0, std.math.tau, 16, Color.rgba(215, 130, 255, 220));
            try batch.drawRing(Layer.trajectory, sb, 4.0 * ps, 6.5 * ps, 0.0, std.math.tau, 16, Color.rgba(215, 130, 255, 220));
            continue;
        }
        const sa = vp.toScreen(.{ .x = wa.x, .y = wa.y });
        const sb = vp.toScreen(.{ .x = wb.x, .y = wb.y });
        try batch.drawLine(Layer.trajectory, sa, sb, @max(2.0, 5.0 * ps), glow_col);
        try batch.drawLine(Layer.trajectory, sa, sb, @max(1.0, 2.0 * ps), base_col);
    }

    // Impact / endpoint marker
    const end_s = vp.toScreen(.{ .x = traj.final_pos.x, .y = traj.final_pos.y });
    try batch.drawCircle(Layer.trajectory, end_s, 4.5 * ps, base_col, 14);
    try batch.drawRing(Layer.trajectory, end_s, 7.5 * ps, 9.5 * ps, 0.0, std.math.tau, 20, base_col);
}

fn toColor(c: anytype) Color {
    return Color.rgba(c.r, c.g, c.b, c.a);
}

fn drawDashedLine(
    batch: *SortedBatch,
    layer: u16,
    a: ScreenPos,
    b: ScreenPos,
    thickness: f32,
    color: Color,
    dash_len: f32,
    gap_len: f32,
) !void {
    const dx = b.x - a.x;
    const dy = b.y - a.y;
    const total = @sqrt(dx * dx + dy * dy);
    if (total <= 1e-3) return;
    const ux = dx / total;
    const uy = dy / total;
    const stride = dash_len + gap_len;

    var dist: f32 = 0.0;
    while (dist < total) : (dist += stride) {
        const end_d = @min(dist + dash_len, total);
        try batch.drawLine(
            layer,
            .{ .x = a.x + ux * dist, .y = a.y + uy * dist },
            .{ .x = a.x + ux * end_d, .y = a.y + uy * end_d },
            thickness,
            color,
        );
    }
}

fn drawDashedCircle(
    batch: *SortedBatch,
    layer: u16,
    center: ScreenPos,
    radius: f32,
    thickness: f32,
    color: Color,
) !void {
    const dashes: u32 = @intFromFloat(std.math.clamp(radius * 0.45, 12.0, 48.0));
    const step = std.math.tau / @as(f32, @floatFromInt(dashes));
    const arc = step * 0.55;
    for (0..dashes) |i| {
        const a0 = @as(f32, @floatFromInt(i)) * step;
        const a1 = a0 + arc;
        const p0: ScreenPos = .{ .x = center.x + @cos(a0) * radius, .y = center.y + @sin(a0) * radius };
        const p1: ScreenPos = .{ .x = center.x + @cos(a1) * radius, .y = center.y + @sin(a1) * radius };
        try batch.drawLine(layer, p0, p1, thickness, color);
    }
}

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

test "editor_overlay renders GizmoList (with screen-space handle rims across zoom & render_scale) cleanly on NullBackend" {
    if (comptime !ENABLED) return;

    const zlevel = @import("zlevel_editor");
    const adapter = gravity_sniper.level_adapter;
    const alloc = testing.allocator;

    var ed = try zlevel.core.Editor.init(alloc, &adapter.SCHEMA);
    defer ed.deinit();

    const hole9 = gravity_sniper.test_fixtures.holeByIndex(9);
    var lvl = try adapter.holeSpecToLevel(alloc, &hole9);
    defer lvl.deinit(alloc);
    try ed.loadLevel(&lvl);
    // Select moving target so handles + motion path + links all emit
    ed.selectEntity(ed.level.entities.items[ed.level.entities.items.len - 1].id);

    var gizmos: zlevel.core.GizmoList = .{};
    defer gizmos.deinit(alloc);
    try zlevel.core.buildGizmos(alloc, &ed, &gizmos);

    // Verify handle fill and rim both mark `screen_space = true` so zoom cannot detach them
    var handle_fills: usize = 0;
    var handle_rims: usize = 0;
    for (gizmos.items.items) |item| {
        if (item.layer == .handles) {
            switch (item.primitive) {
                .circle_filled => |cf| {
                    try testing.expect(cf.screen_space);
                    handle_fills += 1;
                },
                .circle_outline => |co| {
                    try testing.expect(co.screen_space);
                    handle_rims += 1;
                },
                else => {},
            }
        }
    }
    try testing.expect(handle_fills > 0 and handle_fills == handle_rims);

    const win = gravity_sniper.course.findWinningShot(&hole9, .{}).?;
    var bufs: gravity_sniper.physics.FieldBuffers = .{};
    const field = gravity_sniper.physics.packHoleBodies(&hole9, types.GravityParams.defaults, &bufs);
    const start_pos = gravity_sniper.physics.muzzlePosition(.{ .x = types.SNIPER_RAIL_X, .y = hole9.tee_y }, win.angle);
    const start_vel = types.Vec2.fromAngle(win.angle, types.launchSpeedFromPower(win.power));
    const sim = gravity_sniper.physics.simulateShot(start_pos, start_vel, win.start_t, field, .{ .record_points = true });

    var nb = zrend.NullBackend.init(alloc);
    defer nb.deinit();
    var batch = try SortedBatch.init(alloc, .{});
    defer batch.deinit();

    for ([_]struct { zoom: f32, pixel_scale: f32 }{
        .{ .zoom = 1.0, .pixel_scale = 1.0 },
        .{ .zoom = 3.0, .pixel_scale = 0.5 },
        .{ .zoom = 2.0, .pixel_scale = 1.5 },
    }) |cfg| {
        var cam = ed.camera;
        cam.zoom = cfg.zoom;
        const ov: EditorRenderOverlay = .{
            .camera = cam,
            .bounds = ed.level.bounds,
            .gizmos = gizmos.items.items,
            .pinned_trajectory = .{
                .points = sim.pointSlice(),
                .outcome = sim.outcome,
                .final_pos = sim.final_pos,
            },
        };
        const slot: Rect = .{ .x = 0, .y = 0, .width = 900.0 * cfg.pixel_scale, .height = 600.0 * cfg.pixel_scale };
        const vp = cameraViewport(&ov, slot);

        nb.beginFrame(@intFromFloat(slot.width), @intFromFloat(slot.height));
        nb.beginPass(null, Color.black);
        batch.reset(nb.whiteTexture());
        try drawEditorOverlay(vp, &ov, cfg.pixel_scale, &batch);
        try batch.flush(&nb);
        nb.endPass();
        nb.endFrame();

        try testing.expect(nb.stats.triangle_count > 100);
        try testing.expectEqual(@as(u32, 0), nb.unbalanced_scissor_passes);
        try testing.expectEqual(@as(u32, 0), nb.invalid_handle_uses);
    }
}
