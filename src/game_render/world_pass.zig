//! Tidal Arcs playfield. Lens only the backdrop so all gameplay geometry stays in world space.
const std = @import("std");
const gravity_sniper = @import("gravity_sniper");
const zrend = @import("zrend");
const grid = @import("grid.zig");
const background = @import("background.zig");
const style_mod = @import("style.zig");
const editor_overlay = @import("editor_overlay.zig");

const types = gravity_sniper.types;
const physics = gravity_sniper.physics;
const RenderSnapshot = gravity_sniper.RenderSnapshot;

pub const Color = zrend.Color;
pub const Rect = zrend.Rect;
pub const WorldPos = zrend.WorldPos;
pub const ScreenPos = zrend.ScreenPos;
pub const ViewportTransform = zrend.ViewportTransform;
pub const SortedBatch = zrend.SortedBatch;
pub const RenderStyle = style_mod.RenderStyle;

pub const clear_color = style_mod.tidal_arcs.clear_color;

/// Keep the existing black_hole shader asset ID for live reload of both polarities.
pub const WellUniforms = struct {
    u_progress: f32,
    u_push: f32,
    u_extent: f32 = 2.45,

    fn at(time: f32, push: bool) WellUniforms {
        const phase = @mod(time / 4.2 + 0.47, 1.0);
        return .{ .u_progress = if (push) 1.0 - phase else phase, .u_push = if (push) 1 else 0 };
    }
};

/// Explicit back-to-front draw layers for `WorldPass`.
pub const Layer = struct {
    pub const arena_bg: u16 = 0;
    pub const warped_grid: u16 = 10;
    pub const warped_grid_major: u16 = 12;
    pub const speed_zones: u16 = 15;
    pub const ghost_trails: u16 = 30;
    pub const wormholes: u16 = 35;
    pub const gravity_wells: u16 = 40;
    pub const blocks: u16 = 45;
    pub const reflectors: u16 = 48;
    pub const target: u16 = 50;
    pub const preview_arc: u16 = 60;
    pub const sniper: u16 = 70;
    pub const projectile: u16 = 80;
    pub const arena_border: u16 = 90;
};

fn vecToWorld(v: types.Vec2) WorldPos {
    return .{ .x = v.x, .y = v.y };
}

/// Computes the uniform aspect-preserving viewport transform for the `1200 x 720` playfield
/// inside `slot`, scaling screen-shake proportionally so shake amplitude stays resolution-independent.
pub fn fitPlayfield(slot: Rect, shake_offset: [2]f32) ViewportTransform {
    const base = ViewportTransform.fitBox(slot, types.WORLD_WIDTH, types.WORLD_HEIGHT);
    return base.withOffset(shake_offset[0] * base.scale, shake_offset[1] * base.scale);
}

/// Resolves the active playfield `ViewportTransform`, honoring the editor camera when
/// an editor overlay is active and falling back to aspect-preserving `fitPlayfield`.
pub fn resolvePlayfieldViewport(
    slot: Rect,
    shake_offset: [2]f32,
    maybe_editor_overlay: ?*const editor_overlay.EditorRenderOverlay,
) ViewportTransform {
    if (maybe_editor_overlay) |ov| {
        return editor_overlay.cameraViewport(ov, slot);
    }
    return fitPlayfield(slot, shake_offset);
}

/// Cohesive per-frame rendering options shared by `drawBackdrop` and `drawWorld`.
pub const DrawWorldOpts = struct {
    slot: Rect,
    shake_offset: [2]f32 = .{ 0.0, 0.0 },
    display_time: f32 = 0.0,
    style: *const RenderStyle = &style_mod.tidal_arcs,
    editor_overlay: ?*const editor_overlay.EditorRenderOverlay = null,
    /// Ratio of `.scene` pixels to physical playfield pixels (`render_scale`) for screen-space editor gizmos.
    editor_pixel_scale: f32 = 1.0,
};

/// Only the sky and warped grid are refracted.
pub fn drawBackdrop(
    snap: *const RenderSnapshot,
    starfield_shader: anytype,
    opts: DrawWorldOpts,
    batch: *SortedBatch,
) !void {
    const slot = opts.slot;
    if (slot.width <= 2.0 or slot.height <= 2.0) return;
    const vp = resolvePlayfieldViewport(slot, opts.shake_offset, opts.editor_overlay);
    const st = opts.style;

    batch.setScissor(slot);
    defer batch.setScissor(null);

    const arena_rect = vp.drawRect();
    try starfield_shader.bind(batch, background.buildStarfieldUniforms(snap, arena_rect, opts.shake_offset, opts.display_time, st));
    try batch.drawSprite(
        Layer.arena_bg,
        arena_rect,
        batch.white_texture,
        .full,
        Color.white,
        0.0,
        .{ 0.5, 0.5 },
    );
    try starfield_shader.unbind(batch);

    try drawWarpedGrid(vp, snap, st, batch);
}

/// Draw collision shapes, flight cues and editor handles in the same coordinate system.
pub fn drawWorld(
    snap: *const RenderSnapshot,
    well_shader: anytype,
    opts: DrawWorldOpts,
    batch: *SortedBatch,
) !void {
    const slot = opts.slot;
    if (slot.width <= 2.0 or slot.height <= 2.0) return;
    const vp = resolvePlayfieldViewport(slot, opts.shake_offset, opts.editor_overlay);
    const st = opts.style;

    batch.setScissor(slot);
    defer batch.setScissor(null);

    const arena_rect = vp.drawRect();
    try drawSpeedZones(vp, snap, st, batch);
    try drawGhostTrails(vp, snap, st, batch);
    try drawWormholes(vp, snap, st, batch);
    try drawGravityWells(vp, snap, opts.display_time, well_shader, st, batch);
    try drawBlocks(vp, snap, st, batch);
    try drawReflectors(vp, snap, st, batch);
    try drawTargets(vp, snap, st, batch);
    try drawAimRay(vp, snap, st, batch);
    try drawSniper(vp, snap, st, batch);
    try drawActiveProjectile(vp, snap, st, batch);
    try batch.drawRectOutline(Layer.arena_border, arena_rect, @max(1.0, vp.scale), st.border);

    if (opts.editor_overlay) |ov| {
        try editor_overlay.drawEditorOverlay(vp, ov, opts.editor_pixel_scale, batch);
    }
}

fn drawWarpedGrid(vp: ViewportTransform, snap: *const RenderSnapshot, st: *const RenderStyle, batch: *SortedBatch) !void {
    const gs = &st.grid;
    const wells = snap.wellSlice();
    const cols: usize = @intFromFloat(types.WORLD_WIDTH / grid.GRID_LINE_STEP);
    const rows: usize = @intFromFloat(types.WORLD_HEIGHT / grid.GRID_LINE_STEP);
    const samples_x: usize = @intFromFloat(types.WORLD_WIDTH / grid.GRID_SAMPLE_STEP);
    const samples_y: usize = @intFromFloat(types.WORLD_HEIGHT / grid.GRID_SAMPLE_STEP);
    const stride = @max(gs.major_stride, 1);

    const line_w = @max(1.0, vp.scaleLen(gs.line_width));

    for (1..cols) |ci| {
        const is_major = (ci % stride == 0);
        const layer = if (is_major) Layer.warped_grid_major else Layer.warped_grid;
        const gx = @as(f32, @floatFromInt(ci)) * grid.GRID_LINE_STEP;
        var prev = grid.projectGridVertex(.{ .x = gx, .y = 0.0 }, wells, snap.gravity);
        var prev_screen = vp.toScreen(prev.pos);

        for (1..samples_y + 1) |sy| {
            const gy = @min(@as(f32, @floatFromInt(sy)) * grid.GRID_SAMPLE_STEP, types.WORLD_HEIGHT);
            const curr = grid.projectGridVertex(.{ .x = gx, .y = gy }, wells, snap.gravity);
            const curr_screen = vp.toScreen(curr.pos);
            const col = grid.gridDepthColorStyled((prev.depth + curr.depth) * 0.5, is_major, gs);
            try batch.drawLine(layer, prev_screen, curr_screen, line_w, col);
            prev = curr;
            prev_screen = curr_screen;
        }
    }

    for (1..rows) |ri| {
        const is_major = (ri % stride == 0);
        const layer = if (is_major) Layer.warped_grid_major else Layer.warped_grid;
        const gy = @as(f32, @floatFromInt(ri)) * grid.GRID_LINE_STEP;
        var prev = grid.projectGridVertex(.{ .x = 0.0, .y = gy }, wells, snap.gravity);
        var prev_screen = vp.toScreen(prev.pos);

        for (1..samples_x + 1) |sx| {
            const gx = @min(@as(f32, @floatFromInt(sx)) * grid.GRID_SAMPLE_STEP, types.WORLD_WIDTH);
            const curr = grid.projectGridVertex(.{ .x = gx, .y = gy }, wells, snap.gravity);
            const curr_screen = vp.toScreen(curr.pos);
            const col = grid.gridDepthColorStyled((prev.depth + curr.depth) * 0.5, is_major, gs);
            try batch.drawLine(layer, prev_screen, curr_screen, line_w, col);
            prev = curr;
            prev_screen = curr_screen;
        }
    }
}

/// A single quadratic stroke for speed glyphs and gate marks. Offset is the
/// horizontal distance to the control point measured from the two endpoints.
fn curvedMark(batch: *SortedBatch, layer: u16, center: ScreenPos, half_h: f32, offset: f32, width: f32, color: Color) !void {
    var prev: ScreenPos = .{ .x = center.x, .y = center.y - half_h };
    for (1..13) |i| {
        const t = @as(f32, @floatFromInt(i)) / 12.0;
        const next: ScreenPos = .{
            .x = center.x + 2 * t * (1 - t) * offset,
            .y = center.y + (2 * t - 1) * half_h,
        };
        try batch.drawLine(layer, prev, next, width, color);
        prev = next;
    }
}

fn drawSpeedZones(vp: ViewportTransform, snap: *const RenderSnapshot, st: *const RenderStyle, batch: *SortedBatch) !void {
    const layer = Layer.speed_zones;
    const width = @max(1.0, vp.scaleLen(1.25));
    for (snap.speedZoneSlice()) |z| {
        const boost = z.kind == .accelerator;
        const col = if (boost) st.accel else st.decel;
        const c = vp.toScreen(vecToWorld(z.pos));
        const size = switch (z.shape) {
            .circle => |radius| blk: {
                const r = vp.scaleLen(radius);
                try batch.drawCircle(layer, c, r, col.mulAlpha(0.07), 64);
                try batch.drawCircleOutline(layer, c, r, width, col.mulAlpha(0.72), 64);
                break :blk r;
            },
            .rect => |half| blk: {
                const w = vp.scaleLen(half.x);
                const h = vp.scaleLen(half.y);
                const rect: Rect = .{ .x = c.x - w, .y = c.y - h, .width = 2 * w, .height = 2 * h };
                try batch.drawRect(layer, rect, col.mulAlpha(0.07));
                try batch.drawRectOutline(layer, rect, width, col.mulAlpha(0.72));
                break :blk @min(w, h);
            },
        };
        // Symmetry makes it clear that either direction of travel works.
        const unit = @min(vp.scale, size / 22);
        const bend: f32 = if (boost) 14 else -9;
        for ([_]f32{ -1, 1 }) |side| {
            const anchor: ScreenPos = .{ .x = c.x + side * 9 * unit, .y = c.y };
            try curvedMark(batch, layer, anchor, 12 * unit, side * bend * unit, @max(1.0, 2.25 * unit), col);
        }
        const a = 3 * unit;
        const stroke = @max(1.0, 1.8 * unit);
        try batch.drawLine(layer, .{ .x = c.x - a, .y = c.y }, .{ .x = c.x + a, .y = c.y }, stroke, col);
        if (boost) try batch.drawLine(layer, .{ .x = c.x, .y = c.y - a }, .{ .x = c.x, .y = c.y + a }, stroke, col);
    }
}

fn drawWormholes(vp: ViewportTransform, snap: *const RenderSnapshot, st: *const RenderStyle, batch: *SortedBatch) !void {
    // Pair order is stable even when a level uses nonsequential IDs.
    for (snap.wormholeSlice(), 1..) |pair, marks| {
        const r = vp.scaleLen(pair.radius);
        for ([_]types.Vec2{ pair.pos_a, pair.pos_b }) |pos| {
            const c = vp.toScreen(vecToWorld(pos));
            try batch.drawCircle(Layer.wormholes, c, r, st.gate_core, 48);
            try batch.drawCircleOutline(Layer.wormholes, c, r, @max(1.2, vp.scaleLen(1.55)), st.gate, 48);
            for (0..marks) |i| {
                const x = c.x + centeredIndex(i, marks) * 0.31 * r - 0.10 * r;
                try curvedMark(batch, Layer.wormholes, .{ .x = x, .y = c.y }, 0.39 * r, 0.28 * r, @max(1.15, vp.scaleLen(2.2)), st.gate_mark);
            }
        }
    }
}

fn drawGravityWells(vp: ViewportTransform, snap: *const RenderSnapshot, display_time: f32, shader: anytype, st: *const RenderStyle, batch: *SortedBatch) !void {
    for (snap.wellSlice()) |w| {
        const c = vp.toScreen(vecToWorld(w.pos));
        const uniforms = WellUniforms.at(display_time, w.isWhiteHole());
        const half = vp.scaleLen(w.core_radius) * uniforms.u_extent;
        const dest: Rect = .{ .x = c.x - half, .y = c.y - half, .width = 2 * half, .height = 2 * half };
        try shader.bind(batch, uniforms);
        try batch.drawSprite(Layer.gravity_wells, dest, batch.white_texture, .full, if (w.isWhiteHole()) st.push else st.pull, 0, .{ 0.5, 0.5 });
        try shader.unbind(batch);
    }
}

fn drawReflectors(vp: ViewportTransform, snap: *const RenderSnapshot, st: *const RenderStyle, batch: *SortedBatch) !void {
    for (snap.reflectorSlice()) |ref| {
        const dx = @cos(ref.angle) * ref.half_length;
        const dy = @sin(ref.angle) * ref.half_length;
        const a = vp.toScreen(.{ .x = ref.pos.x - dx, .y = ref.pos.y - dy });
        const b = vp.toScreen(.{ .x = ref.pos.x + dx, .y = ref.pos.y + dy });
        const r = vp.scaleLen(ref.thickness);
        try batch.drawLine(Layer.reflectors, a, b, 2 * r, st.reflector_body);
        try batch.drawLine(Layer.reflectors, a, b, @max(2.0, r * 0.85), st.reflector_bevel);
        try batch.drawLine(Layer.reflectors, a, b, @max(1.0, vp.scaleLen(1.5)), st.reflector_core);
        for ([_]ScreenPos{ a, b }) |cap| {
            try batch.drawCircle(Layer.reflectors, cap, r, st.reflector_body, 20);
            try batch.drawCircleOutline(Layer.reflectors, cap, r, @max(1.0, vp.scaleLen(1.5)), st.reflector_cap, 20);
        }
    }
}

fn centeredIndex(index: usize, count: usize) f32 {
    return @as(f32, @floatFromInt(index)) - 0.5 * @as(f32, @floatFromInt(count - 1));
}

/// Count only remaining hits. Wrap high-HP editor objects into two compact rows.
fn drawHits(batch: *SortedBatch, layer: u16, c: ScreenPos, hp: u8, area: [2]f32, scale: f32, color: Color) !void {
    if (hp == 0) return;
    const vertical = area[1] > area[0];
    const rows: usize = if (hp > 5) 2 else 1;
    const cols = std.math.divCeil(usize, hp, rows) catch unreachable;
    const pitch = @min(11 * scale, @max(area[0], area[1]) / @as(f32, @floatFromInt(cols)), @min(area[0], area[1]) / @as(f32, @floatFromInt(rows)));
    for (0..hp) |i| {
        const row = i / cols;
        const along = centeredIndex(i % cols, @min(cols, hp - row * cols)) * pitch;
        const across = centeredIndex(row, rows) * pitch;
        const pos: ScreenPos = .{ .x = c.x + if (vertical) across else along, .y = c.y + if (vertical) along else across };
        try batch.drawCircle(layer, pos, pitch * 0.35, color, 4);
    }
}

fn drawBlocks(vp: ViewportTransform, snap: *const RenderSnapshot, st: *const RenderStyle, batch: *SortedBatch) !void {
    for (snap.blockSlice()) |b| {
        const c = vp.toScreen(vecToWorld(b.pos));
        const w = vp.scaleLen(2 * b.half_extents.x);
        const h = vp.scaleLen(2 * b.half_extents.y);
        const rect: Rect = .{ .x = c.x - w / 2, .y = c.y - h / 2, .width = w, .height = h };
        const solid = b.max_hp == 0;
        try batch.drawRect(Layer.blocks, rect, st.block_fill);
        if (solid) {
            // Clip each diagonal to the wall. The spacing is independent of aspect ratio.
            const step = @max(4.0, vp.scaleLen(12));
            var d = step;
            while (d < w + h) : (d += step) {
                const a: ScreenPos = .{ .x = rect.x + @max(0, d - h), .y = rect.y + @min(h, d) };
                const z: ScreenPos = .{ .x = rect.x + @min(w, d), .y = rect.y + @max(0, d - w) };
                try batch.drawLine(Layer.blocks, a, z, @max(1.0, vp.scale), st.block_solid_detail);
            }
        } else {
            try drawHits(batch, Layer.blocks, c, b.hp, .{ w * 0.85, h * 0.85 }, vp.scale, st.block_pip);
        }
        try batch.drawRectOutline(Layer.blocks, rect, @max(1.0, vp.scaleLen(1.35)), if (solid) st.block_solid_border else st.block_breakable_border);
    }
}

fn drawTargets(vp: ViewportTransform, snap: *const RenderSnapshot, st: *const RenderStyle, batch: *SortedBatch) !void {
    const width = @max(1.3, vp.scaleLen(1.8));
    for (snap.targetSlice()) |target| {
        const c = vp.toScreen(vecToWorld(target.pos));
        const r = vp.scaleLen(target.radius);
        try batch.drawCircle(Layer.target, c, r, st.goal_fill, 56);
        try batch.drawCircleOutline(Layer.target, c, r, width, st.goal_primary, 56);
        for ([_]f32{ -1, 1 }) |side| {
            const a = side * (std.math.pi / 2.0);
            try batch.drawRing(Layer.target, c, r * 0.65 - width / 2, r * 0.65 + width / 2, a - 0.77, a + 0.77, 16, st.goal_primary);
        }
        try drawHits(batch, Layer.target, c, target.hp, .{ r * 1.55, r * 0.91 }, vp.scale, st.goal_hot);
    }
}

fn drawGhostTrails(vp: ViewportTransform, snap: *const RenderSnapshot, st: *const RenderStyle, batch: *SortedBatch) !void {
    // Space the dashes in world units, independent of shot speed and sample count.
    for (snap.ghostSlice()) |*trail| {
        const pts = trail.slice();
        if (pts.len < 2) continue;
        var phase: f32 = 0;
        for (1..pts.len) |i| {
            if (trail.breaks[i]) {
                phase = 0;
                continue;
            }
            const origin = pts[i - 1];
            const delta = pts[i].sub(origin);
            const len = delta.len();
            if (len < 0.001) continue;
            var d = -phase;
            while (d < len) : (d += 9) {
                if (d + 3 <= 0) continue;
                const a = origin.add(delta.scale(@max(0, d) / len));
                const b = origin.add(delta.scale(@min(len, d + 3) / len));
                try batch.drawLine(Layer.ghost_trails, vp.toScreen(vecToWorld(a)), vp.toScreen(vecToWorld(b)), @max(1.0, vp.scaleLen(1.35)), st.ghost_line);
            }
            phase = @mod(phase + len, 9);
        }
    }
}

fn drawAimRay(vp: ViewportTransform, snap: *const RenderSnapshot, st: *const RenderStyle, batch: *SortedBatch) !void {
    const pts = snap.previewSlice();
    if (snap.projectile.active or pts.len < 2) return;
    const ray = pts[1].sub(pts[0]);
    for (0..9) |i| {
        const t = @as(f32, @floatFromInt(i)) / 9;
        const a = pts[0].add(ray.scale(t));
        const b = pts[0].add(ray.scale(t + 0.62 / 9.0));
        try batch.drawLine(Layer.preview_arc, vp.toScreen(vecToWorld(a)), vp.toScreen(vecToWorld(b)), @max(1.1, vp.scaleLen(1.6)), st.kinetic_primary.mulAlpha(1 - 0.55 * t));
    }
    try batch.drawCircle(Layer.preview_arc, vp.toScreen(vecToWorld(pts[1])), @max(2.3, vp.scaleLen(3.2)), st.kinetic_primary, 4);
}

fn drawSniper(vp: ViewportTransform, snap: *const RenderSnapshot, st: *const RenderStyle, batch: *SortedBatch) !void {
    if (!snap.sniper.present) return;
    const base = snap.sniper.pos;
    const center = vp.toScreen(vecToWorld(base));
    const muzzle = physics.muzzlePosition(base, snap.sniper.aim_angle);
    const tip = vp.toScreen(vecToWorld(muzzle));
    const start = vp.toScreen(vecToWorld(base.add(muzzle.sub(base).scale(0.25))));
    const r = vp.scaleLen(14.5);
    try batch.drawCircle(Layer.sniper, center, r, st.player_chassis, 36);
    try batch.drawCircleOutline(Layer.sniper, center, r, @max(1.25, vp.scaleLen(1.8)), st.player_primary, 36);
    try batch.drawLine(Layer.sniper, start, tip, vp.scaleLen(6), st.player_primary);
    try batch.drawLine(Layer.sniper, start, tip, @max(1.0, vp.scaleLen(1.7)), st.player_hot);
    try batch.drawCircle(Layer.sniper, center, vp.scaleLen(5.2), st.player_primary, 20);
    try batch.drawCircle(Layer.sniper, center, vp.scaleLen(2.5), st.player_hot, 16);
}

fn drawActiveProjectile(vp: ViewportTransform, snap: *const RenderSnapshot, st: *const RenderStyle, batch: *SortedBatch) !void {
    if (!snap.projectile.active) return;
    const head = snap.projectile.pos;
    var trail = snap.active_trail.slice();
    // The most recent physics sample can be ahead of the interpolated head.
    // Never trim a gate exit, since it separates disconnected parts of the path.
    if (trail.len > 0) {
        const end = trail.len - 1;
        if (!snap.active_trail.breaks[end] and trail[end].sub(head).dot(snap.projectile.vel) > 0) {
            trail = trail[0..end];
        }
    }
    // Six samples at 30 Hz. Include the live position on ticks between samples.
    const max_samples = 6;
    const fade_step = 1.0 / @as(f32, max_samples);
    const first = trail.len -| max_samples;
    for (first..trail.len) |i| {
        const last = i + 1 == trail.len;
        if (!last and snap.active_trail.breaks[i + 1]) continue;
        const a = vp.toScreen(vecToWorld(trail[i]));
        const b = vp.toScreen(vecToWorld(if (last) head else trail[i + 1]));
        const t = 1.0 - @as(f32, @floatFromInt(trail.len - i)) * fade_step;
        const tail = st.kinetic_primary.mulAlpha(t);
        const front = if (last) st.kinetic_hot else st.kinetic_primary.mulAlpha(t + fade_step);
        try batch.drawLineGradient(Layer.projectile, a, b, @max(1.2, vp.scaleLen(2.1)), tail, front);
    }
    const p = vp.toScreen(vecToWorld(head));
    const r = @max(2.5, vp.scaleLen(3.9));
    try batch.drawCircle(Layer.projectile, p, r + vp.scaleLen(1), st.kinetic_primary, 24);
    try batch.drawCircle(Layer.projectile, p, r, st.kinetic_hot, 24);
}

/// Comptime-typed pass constructor parameterized by the application's `FrameCtx` and `SchemaType`.
/// Prepare the background for lensing.
pub fn BackdropPass(comptime FrameCtx: type, comptime SchemaType: type) type {
    return struct {
        pub fn run(
            ctx: *const FrameCtx,
            out: zrend.WriteTarget(.scene_raw, .{ .load = .clear, .clear_color = clear_color }),
            starfield: zrend.UseShader(SchemaType, .starfield),
            batch: *SortedBatch,
        ) !void {
            const scene_rect: Rect = .{
                .x = 0.0,
                .y = 0.0,
                .width = @floatFromInt(@max(out.width, 1)),
                .height = @floatFromInt(@max(out.height, 1)),
            };
            try drawBackdrop(ctx.snapshot, starfield, .{
                .slot = scene_rect,
                .shake_offset = ctx.shake_offset,
                .display_time = ctx.display_time,
                .style = ctx.style,
                .editor_overlay = ctx.editor_overlay,
            }, batch);
        }
    };
}

/// Composite gameplay and editor geometry after lensing.
pub fn WorldPass(comptime FrameCtx: type, comptime SchemaType: type) type {
    return struct {
        pub fn run(
            ctx: *const FrameCtx,
            out: zrend.WriteTarget(.scene, .{ .load = .load }),
            black_hole: zrend.UseShader(SchemaType, .black_hole),
            batch: *SortedBatch,
        ) !void {
            const scene_rect: Rect = .{
                .x = 0.0,
                .y = 0.0,
                .width = @floatFromInt(@max(out.width, 1)),
                .height = @floatFromInt(@max(out.height, 1)),
            };
            const editor_pixel_scale: f32 = if (ctx.playfield_slot) |pf|
                if (pf.width > 1.0) scene_rect.width / pf.width else 1.0
            else
                1.0;
            try drawWorld(ctx.snapshot, black_hole, .{
                .slot = scene_rect,
                .shake_offset = ctx.shake_offset,
                .display_time = ctx.display_time,
                .style = ctx.style,
                .editor_overlay = ctx.editor_overlay,
                .editor_pixel_scale = editor_pixel_scale,
            }, batch);
        }
    };
}

test "BackdropPass and WorldPass render Hole 10 with all six obstacle types in minimal sorted batches" {
    const allocator = std.testing.allocator;
    const TestSchema = zrend.Schema(.{
        .shaders = .{
            .starfield = .{ .Uniforms = background.StarfieldUniforms },
            .black_hole = .{ .Uniforms = WellUniforms },
        },
    });
    const StarfieldBinding = zrend.UseShader(TestSchema, .starfield);
    const WellBinding = zrend.UseShader(TestSchema, .black_hole);

    var nb = zrend.NullBackend.init(allocator);
    defer nb.deinit();

    const sf_handle = try nb.createShader(.{});
    defer nb.destroyShader(sf_handle);
    const bh_handle = try nb.createShader(.{});
    defer nb.destroyShader(bh_handle);
    const sf_shader: StarfieldBinding = .{ .handle = sf_handle };
    const bh_shader: WellBinding = .{ .handle = bh_handle };

    var game = try gravity_sniper.Game.init(allocator, .{});
    defer game.deinit();
    var test_pack = try gravity_sniper.test_fixtures.createTestPack(allocator);
    defer test_pack.deinit(allocator);
    try game.setCoursePack(&test_pack);
    try game.startPractice(10);

    var batch = try SortedBatch.init(allocator, .{});
    defer batch.deinit();

    const snap = game.renderSnapshot();
    try std.testing.expectEqual(@as(usize, 2), snap.wellSlice().len); // 1 Black Hole + 1 White Hole
    try std.testing.expectEqual(@as(usize, 1), snap.reflectorSlice().len);
    try std.testing.expectEqual(@as(usize, 2), snap.speedZoneSlice().len);
    try std.testing.expectEqual(@as(usize, 1), snap.wormholeSlice().len);

    const slot: Rect = .{ .x = 0, .y = 48, .width = 1280, .height = 636 };

    nb.beginFrame(1280, 720);
    nb.beginPass(null, clear_color);
    batch.reset(nb.whiteTexture());
    try drawBackdrop(snap, sf_shader, .{
        .slot = slot,
        .shake_offset = .{ 1.0, -0.5 },
        .display_time = 1.25,
    }, &batch);
    try batch.flush(&nb);
    nb.endPass();

    nb.beginPass(null, null);
    batch.reset(nb.whiteTexture());
    try drawWorld(snap, bh_shader, .{
        .slot = slot,
        .display_time = 1.25,
    }, &batch);
    try batch.flush(&nb);
    nb.endPass();
    nb.endFrame();

    // Sky, grid, fields, two well shader bindings, then the remaining geometry.
    try std.testing.expectEqual(@as(u32, 6), nb.stats.batch_count);
    const expected_uniforms: u32 = @intCast(
        zrend.backend.uniformFieldCount(background.StarfieldUniforms) +
            snap.wellSlice().len * zrend.backend.uniformFieldCount(WellUniforms),
    );
    try std.testing.expectEqual(expected_uniforms, nb.stats.uniform_uploads);
    try std.testing.expect(nb.stats.triangle_count > 4000);
    try std.testing.expectEqual(@as(u32, 0), nb.unbalanced_scissor_passes);
    try std.testing.expectEqual(@as(u32, 0), nb.invalid_handle_uses);
    _ = grid;
}

test "Tidal arcs share a 4.2 second cycle and reverse travel at the same fixed radius" {
    for ([_]f32{ 0, 0.8, 1.9, 3.2 }) |t| {
        const pull = WellUniforms.at(t, false);
        const push = WellUniforms.at(t, true);
        try std.testing.expectApproxEqAbs(@as(f32, 1), pull.u_progress + push.u_progress, 1e-5);
        try std.testing.expectApproxEqAbs(pull.u_progress, WellUniforms.at(t + 4.2, false).u_progress, 1e-5);
        try std.testing.expectEqual(pull.u_extent, push.u_extent);
        try std.testing.expectEqual(@as(f32, 1), push.u_push);
        try std.testing.expectEqual(@as(f32, 0), pull.u_push);
    }
    try std.testing.expect(WellUniforms.at(0, false).u_progress < WellUniforms.at(1, false).u_progress);
}

test "Targets and breakable walls show a diamond per remaining hit and solids have none" {
    var batch = try SortedBatch.init(std.testing.allocator, .{});
    defer batch.deinit();
    const vp = fitPlayfield(.{ .x = 0, .y = 0, .width = 1200, .height = 720 }, .{ 0, 0 });
    var snap: RenderSnapshot = .{};
    snap.block_count = 1;
    snap.target_count = 1;
    snap.targets[0] = .{ .radius = 28, .max_hp = 10 };
    snap.blocks[0] = .{ .half_extents = .{ .x = 14, .y = 32 }, .max_hp = 10 };
    const st = &style_mod.tidal_arcs;
    for ([_]u8{ 1, 2, 3, 6, 10, 0 }) |hp| {
        batch.reset(.invalid);
        snap.blocks[0].hp = hp;
        if (hp == 0) snap.blocks[0].max_hp = 0;
        snap.targets[0].hp = hp;
        try drawBlocks(vp, &snap, st, &batch);
        try drawTargets(vp, &snap, st, &batch);
        var block_verts: usize = 0;
        var target_verts: usize = 0;
        for (batch.verts.items) |v| {
            if (v.color.eql(st.block_pip)) block_verts += 1;
            if (v.color.eql(st.goal_hot)) target_verts += 1;
        }
        // Each diamond is a four-sided fan with one center vertex.
        try std.testing.expectEqual(@as(usize, hp) * 5, block_verts);
        try std.testing.expectEqual(block_verts, target_verts);
    }
}

test "Both trails break at gates and the live shot suppresses the aim ray" {
    var batch = try SortedBatch.init(std.testing.allocator, .{});
    defer batch.deinit();
    const vp = fitPlayfield(.{ .x = 0, .y = 0, .width = 1200, .height = 720 }, .{ 0, 0 });
    const st = &style_mod.tidal_arcs;
    var snap: RenderSnapshot = .{};
    snap.preview_count = 2;
    snap.preview_points[0] = .{ .x = 10 };
    snap.preview_points[1] = .{ .x = 500 };
    snap.projectile = .{ .active = true, .pos = .{ .x = 860 } };
    snap.active_trail.push(.{ .x = 50 });
    snap.active_trail.push(.{ .x = 100 });
    snap.active_trail.pushBreak(.{ .x = 800 });
    snap.active_trail.push(.{ .x = 840 });
    snap.ghost_count = 1;
    snap.ghost_trails[0] = snap.active_trail;
    try drawAimRay(vp, &snap, st, &batch);
    try std.testing.expectEqual(0, batch.items.items.len);
    try drawActiveProjectile(vp, &snap, st, &batch);
    try drawGhostTrails(vp, &snap, st, &batch);
    try std.testing.expectEqual(2, batch.items.items.len);
    // Check triangles, since the batch merges all geometry on each layer.
    const indices = batch.raw_indices.items;
    var i: usize = 0;
    while (i < indices.len) : (i += 3) {
        const x = batch.verts.items[indices[i]].x;
        for (indices[i..][1..3]) |vi| try std.testing.expect(@abs(batch.verts.items[vi].x - x) <= 50);
    }
}

test "A physics sample ahead of the interpolated shot cannot protrude past its head" {
    var batch = try SortedBatch.init(std.testing.allocator, .{});
    defer batch.deinit();
    const vp = fitPlayfield(.{ .x = 0, .y = 0, .width = 1200, .height = 720 }, .{ 0, 0 });
    for ([_]f32{ -1, 1 }) |dir| {
        batch.reset(.invalid);
        var snap: RenderSnapshot = .{};
        snap.projectile = .{ .active = true, .pos = .{ .x = 600 }, .vel = .{ .x = dir * 600 } };
        snap.active_trail.push(.{ .x = 600 - dir * 12 });
        snap.active_trail.push(.{ .x = 600 + dir * 8 });
        try drawActiveProjectile(vp, &snap, &style_mod.tidal_arcs, &batch);
        var has_tail = false;
        for (batch.verts.items) |v| {
            const along = dir * (v.x - 600);
            try std.testing.expect(along <= 5);
            if (along < -10) has_tail = true;
        }
        try std.testing.expect(has_tail);
    }
}
