//! Renderer-owned cosmetic VFX (`VfxState`, `VfxPass`) and procedural RGBA sprite-sheet atlas.
//!
//! Consumes `seq`-stamped `RenderSnapshot` events idempotently via `last_seen_seq` and steps
//! sprite-sheet `ClipPlayer`s, particle bursts, shockwave rings, and screen shake using real
//! display `frame_dt` so effects continue smoothly across simulation phase transitions.
const std = @import("std");
const gravity_sniper = @import("gravity_sniper");
const zrend = @import("zrend");
const world_pass = @import("world_pass.zig");

const types = gravity_sniper.types;
const RenderSnapshot = gravity_sniper.RenderSnapshot;

pub const Color = zrend.Color;
pub const Rect = zrend.Rect;
pub const UvRect = zrend.UvRect;
pub const WorldPos = zrend.WorldPos;
pub const ScreenPos = zrend.ScreenPos;
pub const ClipDesc = zrend.ClipDesc;
pub const ClipPlayer = zrend.ClipPlayer;
pub const SortedBatch = zrend.SortedBatch;

pub const ATLAS_COLS: u16 = 4;
pub const ATLAS_ROWS: u16 = 4;
pub const TILE_SIZE: u32 = 32;
pub const ATLAS_WIDTH: u32 = @as(u32, ATLAS_COLS) * TILE_SIZE;
pub const ATLAS_HEIGHT: u32 = @as(u32, ATLAS_ROWS) * TILE_SIZE;

/// 4-frame directional muzzle flash (row 0, cells 0..3).
pub const muzzle_flash_clip: ClipDesc = .{
    .layout = .{ .grid = .{ .cols = ATLAS_COLS, .rows = ATLAS_ROWS, .start_frame = 0, .frame_count = 4 } },
    .fps = 24.0,
    .loop = .once,
};

/// 6-frame plasma impact burst (cells 4..9).
pub const impact_burst_clip: ClipDesc = .{
    .layout = .{ .grid = .{ .cols = ATLAS_COLS, .rows = ATLAS_ROWS, .start_frame = 4, .frame_count = 6 } },
    .fps = 20.0,
    .loop = .once,
};

/// 4-frame looping UI reticle emblem (row 3, cells 12..15) for Clay custom sprite rendering.
pub const ui_badge_clip: ClipDesc = .{
    .layout = .{ .grid = .{ .cols = ATLAS_COLS, .rows = ATLAS_ROWS, .start_frame = 12, .frame_count = 4 } },
    .fps = 6.0,
    .loop = .repeat,
};

/// Pure-Zig procedural RGBA8 sprite-sheet atlas generator (no external PNG files required).
pub const ProceduralAtlas = struct {
    pixels: []u8,

    pub fn init(allocator: std.mem.Allocator) !ProceduralAtlas {
        const pixels = try allocator.alloc(u8, ATLAS_WIDTH * ATLAS_HEIGHT * 4);
        @memset(pixels, 0);

        // Row 0 (cells 0..3): Muzzle flash frames
        for (0..4) |f| {
            const t = @as(f32, @floatFromInt(f)) / 3.0;
            paintMuzzleFrame(pixels, @intCast(f), 0, t);
        }

        // Cells 4..9: Impact burst frames
        for (0..6) |f| {
            const cell = 4 + f;
            const t = @as(f32, @floatFromInt(f)) / 5.0;
            paintImpactFrame(pixels, @intCast(cell % ATLAS_COLS), @intCast(cell / ATLAS_COLS), t);
        }

        // Row 3 (cells 12..15): Pulsing UI target-reticle badge frames
        for (0..4) |f| {
            const phase = @as(f32, @floatFromInt(f)) * (std.math.pi * 0.5);
            paintUiBadgeFrame(pixels, @intCast(f), 3, phase);
        }

        return .{ .pixels = pixels };
    }

    pub fn deinit(self: *ProceduralAtlas, allocator: std.mem.Allocator) void {
        allocator.free(self.pixels);
        self.pixels = &.{};
    }

    pub fn textureDesc(self: *const ProceduralAtlas) zrend.TextureDesc {
        return .{
            .width = ATLAS_WIDTH,
            .height = ATLAS_HEIGHT,
            .pixels = self.pixels,
            .format = .rgba8,
            .filter = .linear,
        };
    }
};

fn putPixel(pixels: []u8, x: u32, y: u32, r: u8, g: u8, b: u8, a: u8) void {
    const idx = (@as(usize, y) * ATLAS_WIDTH + @as(usize, x)) * 4;
    pixels[idx + 0] = r;
    pixels[idx + 1] = g;
    pixels[idx + 2] = b;
    pixels[idx + 3] = a;
}

fn f32ToU8(v: f32) u8 {
    return @intFromFloat(std.math.clamp(@round(v * 255.0), 0.0, 255.0));
}

fn paintMuzzleFrame(pixels: []u8, col: u32, row: u32, t: f32) void {
    const ox = col * TILE_SIZE;
    const oy = row * TILE_SIZE;
    const fade = 1.0 - t * 0.85;
    for (0..TILE_SIZE) |py| {
        for (0..TILE_SIZE) |px| {
            // Directional flare pointing right from left-center (x = 0.25, y = 0.5)
            const nx = (@as(f32, @floatFromInt(px)) + 0.5) / @as(f32, @floatFromInt(TILE_SIZE));
            const ny = (@as(f32, @floatFromInt(py)) + 0.5) / @as(f32, @floatFromInt(TILE_SIZE));
            const dx = (nx - 0.25) / (0.35 + t * 0.45);
            const dy = (ny - 0.50) / (0.28 - t * 0.10);
            const dist = @sqrt(dx * dx + dy * dy);
            const core = std.math.clamp(1.0 - dist, 0.0, 1.0);
            const alpha = core * core * fade;
            if (alpha > 0.01) {
                putPixel(
                    pixels,
                    ox + @as(u32, @intCast(px)),
                    oy + @as(u32, @intCast(py)),
                    255,
                    f32ToU8(0.85 + 0.15 * core),
                    f32ToU8(0.45 + 0.55 * core),
                    f32ToU8(alpha),
                );
            }
        }
    }
}

fn paintImpactFrame(pixels: []u8, col: u32, row: u32, t: f32) void {
    const ox = col * TILE_SIZE;
    const oy = row * TILE_SIZE;
    const ring_r = 0.14 + t * 0.34;
    const ring_w = 0.14 * (1.0 - t * 0.65);
    const fade = 1.0 - t * 0.88;

    for (0..TILE_SIZE) |py| {
        for (0..TILE_SIZE) |px| {
            const nx = (@as(f32, @floatFromInt(px)) + 0.5) / @as(f32, @floatFromInt(TILE_SIZE)) - 0.5;
            const ny = (@as(f32, @floatFromInt(py)) + 0.5) / @as(f32, @floatFromInt(TILE_SIZE)) - 0.5;
            const r = @sqrt(nx * nx + ny * ny);
            const ring = std.math.clamp(1.0 - @abs(r - ring_r) / @max(ring_w, 0.02), 0.0, 1.0);
            const core = std.math.clamp(1.0 - r / (0.28 * (1.0 - t * 0.7) + 0.04), 0.0, 1.0);
            const angle = std.math.atan2(ny, nx);
            const rays = 0.65 + 0.35 * @cos(angle * 6.0);
            const intensity = std.math.clamp(@max(core, ring * rays) * fade, 0.0, 1.0);
            if (intensity > 0.01) {
                putPixel(
                    pixels,
                    ox + @as(u32, @intCast(px)),
                    oy + @as(u32, @intCast(py)),
                    255,
                    255,
                    255,
                    f32ToU8(intensity),
                );
            }
        }
    }
}

fn paintUiBadgeFrame(pixels: []u8, col: u32, row: u32, phase: f32) void {
    const ox = col * TILE_SIZE;
    const oy = row * TILE_SIZE;
    const pulse = 0.04 * @sin(phase);
    const outer_r = 0.36 + pulse;

    for (0..TILE_SIZE) |py| {
        for (0..TILE_SIZE) |px| {
            const nx = (@as(f32, @floatFromInt(px)) + 0.5) / @as(f32, @floatFromInt(TILE_SIZE)) - 0.5;
            const ny = (@as(f32, @floatFromInt(py)) + 0.5) / @as(f32, @floatFromInt(TILE_SIZE)) - 0.5;
            const r = @sqrt(nx * nx + ny * ny);
            const ring = std.math.clamp(1.0 - @abs(r - outer_r) / 0.08, 0.0, 1.0);
            const dot = std.math.clamp(1.0 - r / 0.14, 0.0, 1.0);
            const cross = if ((@abs(nx) < 0.045 or @abs(ny) < 0.045) and r < 0.44 and r > 0.18) @as(f32, 0.85) else 0.0;
            const a = std.math.clamp(@max(@max(ring, dot), cross), 0.0, 1.0);
            if (a > 0.01) {
                putPixel(
                    pixels,
                    ox + @as(u32, @intCast(px)),
                    oy + @as(u32, @intCast(py)),
                    f32ToU8(0.36 + 0.64 * dot),
                    f32ToU8(0.88 + 0.12 * ring),
                    255,
                    f32ToU8(a),
                );
            }
        }
    }
}

const ActiveSprite = struct {
    active: bool = false,
    pos: WorldPos = .{ .x = 0, .y = 0 },
    size_world: f32 = 48.0,
    rotation: f32 = 0.0,
    tint: Color = Color.white,
    player: ClipPlayer = ClipPlayer.init(muzzle_flash_clip),
};

const ShockwaveRing = struct {
    active: bool = false,
    pos: WorldPos = .{ .x = 0, .y = 0 },
    start_r: f32 = 6.0,
    end_r: f32 = 60.0,
    thickness: f32 = 3.0,
    age: f32 = 0.0,
    lifetime: f32 = 0.4,
    color: Color = Color.white,
};

const Particle = struct {
    active: bool = false,
    pos: WorldPos = .{ .x = 0, .y = 0 },
    vx: f32 = 0.0,
    vy: f32 = 0.0,
    size: f32 = 3.0,
    age: f32 = 0.0,
    lifetime: f32 = 0.5,
    color: Color = Color.white,
};

/// Renderer-owned cosmetic VFX state stepped by real `frame_dt`.
pub const VfxState = struct {
    last_seen_seq: u64 = 0,
    elapsed_time: f32 = 0.0,
    shake_trauma: f32 = 0.0,
    shake_phase: f32 = 0.0,

    sprites: [32]ActiveSprite = @splat(.{}),
    rings: [16]ShockwaveRing = @splat(.{}),
    particles: [96]Particle = @splat(.{}),

    pub fn init() VfxState {
        return .{};
    }

    pub fn clearTransient(self: *VfxState) void {
        for (&self.sprites) |*s| s.active = false;
        for (&self.rings) |*r| r.active = false;
        for (&self.particles) |*p| p.active = false;
        self.shake_trauma = 0.0;
    }

    /// Count of currently alive cosmetic effects (sprites + rings + particles).
    pub fn activeEffectCount(self: *const VfxState) usize {
        var count: usize = 0;
        for (self.sprites) |s| if (s.active) {
            count += 1;
        };
        for (self.rings) |r| if (r.active) {
            count += 1;
        };
        for (self.particles) |p| if (p.active) {
            count += 1;
        };
        return count;
    }

    /// Subtle damped screen-space shake offset in pixels.
    pub fn shakeOffset(self: *const VfxState) [2]f32 {
        if (self.shake_trauma <= 1e-4) return .{ 0.0, 0.0 };
        const mag = self.shake_trauma * self.shake_trauma * 7.0;
        return .{
            @sin(self.shake_phase * 47.0) * mag,
            @cos(self.shake_phase * 59.0) * mag,
        };
    }

    /// Consumes unseen `RenderSnapshot` events (`ev.seq > last_seen_seq`) and advances all
    /// cosmetic effects by real display `frame_dt` regardless of simulation phase.
    pub fn update(self: *VfxState, snap: *const RenderSnapshot, frame_dt: f32) void {
        const dt = std.math.clamp(frame_dt, 0.0, 0.1);
        self.elapsed_time += dt;

        for (snap.eventSlice()) |ev| {
            if (ev.seq <= self.last_seen_seq) continue;
            self.last_seen_seq = ev.seq;
            self.handleEvent(ev.payload);
        }

        // Advance active sprite-sheet animations
        for (&self.sprites) |*s| {
            if (!s.active) continue;
            if (!s.player.advance(dt)) {
                s.active = false;
            }
        }

        // Advance shockwave rings
        for (&self.rings) |*r| {
            if (!r.active) continue;
            r.age += dt;
            if (r.age >= r.lifetime) r.active = false;
        }

        // Advance radial particles with gentle drag
        const drag = std.math.clamp(1.0 - dt * 2.8, 0.0, 1.0);
        for (&self.particles) |*p| {
            if (!p.active) continue;
            p.age += dt;
            if (p.age >= p.lifetime) {
                p.active = false;
                continue;
            }
            p.pos.x += p.vx * dt;
            p.pos.y += p.vy * dt;
            p.vx *= drag;
            p.vy *= drag;
        }

        // Decay screen shake smoothly
        if (self.shake_trauma > 0.0) {
            self.shake_phase += dt;
            self.shake_trauma = @max(0.0, self.shake_trauma - dt * 1.9);
        }
    }

    fn handleEvent(self: *VfxState, payload: gravity_sniper.snapshot.RenderEventPayload) void {
        switch (payload) {
            .stage_loaded => {
                self.clearTransient();
            },
            .shot_fired => |sf| {
                const pos: WorldPos = .{ .x = sf.pos.x, .y = sf.pos.y };
                self.spawnSprite(pos, 34.0 + sf.power * 18.0, sf.aim_angle, Color.rgb(255, 224, 128), muzzle_flash_clip);
                self.spawnBurstParticles(pos, 8, 90.0 + sf.power * 80.0, sf.aim_angle, 0.55, Color.rgb(120, 228, 255), 0.28);
                self.shake_trauma = @min(1.0, self.shake_trauma + 0.22);
            },
            .reflected => |rf| {
                const pos: WorldPos = .{ .x = rf.pos.x, .y = rf.pos.y };
                const n_ang = std.math.atan2(rf.normal.y, rf.normal.x);
                self.spawnRing(pos, 4.0, 34.0, 2.2, 0.28, Color.rgb(140, 240, 255));
                self.spawnBurstParticles(pos, 10, 140.0, n_ang, 1.4, Color.rgb(218, 248, 255), 0.30);
                self.shake_trauma = @min(1.0, self.shake_trauma + 0.14);
            },
            .warped => |wp| {
                const p_from: WorldPos = .{ .x = wp.from_pos.x, .y = wp.from_pos.y };
                const p_to: WorldPos = .{ .x = wp.to_pos.x, .y = wp.to_pos.y };
                self.spawnRing(p_from, 26.0, 4.0, 2.6, 0.32, Color.rgb(96, 224, 255));
                self.spawnRing(p_to, 6.0, 44.0, 2.8, 0.36, Color.rgb(184, 148, 255));
                self.spawnBurstParticles(p_to, 12, 130.0, 0.0, std.math.pi * 2.0, Color.rgb(120, 232, 255), 0.34);
                self.shake_trauma = @min(1.0, self.shake_trauma + 0.18);
            },
            .impact => |imp| {
                const pos: WorldPos = .{ .x = imp.pos.x, .y = imp.pos.y };
                switch (imp.outcome) {
                    .hit_target => {
                        self.spawnSprite(pos, 96.0, 0.0, Color.rgb(92, 255, 176), impact_burst_clip);
                        self.spawnRing(pos, 10.0, 92.0, 4.0, 0.55, Color.rgb(86, 252, 168));
                        self.spawnRing(pos, 6.0, 56.0, 2.5, 0.35, Color.rgb(255, 224, 110));
                        self.spawnBurstParticles(pos, 22, 190.0, 0.0, std.math.pi * 2.0, Color.rgb(110, 255, 184), 0.65);
                        self.shake_trauma = @min(1.0, self.shake_trauma + 0.55);
                    },
                    .block_destroyed => {
                        self.spawnSprite(pos, 82.0, 0.0, Color.rgb(255, 188, 86), impact_burst_clip);
                        self.spawnRing(pos, 8.0, 74.0, 3.5, 0.48, Color.rgb(255, 164, 72));
                        self.spawnBurstParticles(pos, 18, 170.0, 0.0, std.math.pi * 2.0, Color.rgb(255, 196, 98), 0.55);
                        self.shake_trauma = @min(1.0, self.shake_trauma + 0.42);
                    },
                    .hit_block => {
                        self.spawnSprite(pos, 52.0, 0.0, Color.rgb(255, 210, 128), impact_burst_clip);
                        self.spawnRing(pos, 5.0, 38.0, 2.2, 0.30, Color.rgb(245, 178, 88));
                        self.spawnBurstParticles(pos, 10, 120.0, 0.0, std.math.pi * 2.0, Color.rgb(255, 216, 130), 0.34);
                        self.shake_trauma = @min(1.0, self.shake_trauma + 0.20);
                    },
                    .hit_well => {
                        self.spawnSprite(pos, 72.0, 0.0, Color.rgb(198, 132, 255), impact_burst_clip);
                        self.spawnRing(pos, 8.0, 54.0, 3.0, 0.40, Color.rgb(184, 120, 255));
                        self.spawnBurstParticles(pos, 14, 140.0, 0.0, std.math.pi * 2.0, Color.rgb(255, 116, 138), 0.45);
                        self.shake_trauma = @min(1.0, self.shake_trauma + 0.40);
                    },
                    .hit_solid => {
                        self.spawnSprite(pos, 56.0, 0.0, Color.rgb(218, 230, 244), impact_burst_clip);
                        self.spawnRing(pos, 5.0, 42.0, 2.4, 0.32, Color.rgb(196, 214, 234));
                        self.spawnBurstParticles(pos, 12, 135.0, 0.0, std.math.pi * 2.0, Color.rgb(228, 238, 248), 0.36);
                        self.shake_trauma = @min(1.0, self.shake_trauma + 0.24);
                    },
                    else => {
                        self.spawnSprite(pos, 48.0, 0.0, Color.rgb(150, 200, 255), impact_burst_clip);
                        self.spawnRing(pos, 4.0, 34.0, 2.0, 0.30, Color.rgb(148, 204, 255));
                        self.spawnBurstParticles(pos, 8, 90.0, 0.0, std.math.pi * 2.0, Color.rgb(170, 210, 255), 0.32);
                        self.shake_trauma = @min(1.0, self.shake_trauma + 0.16);
                    },
                }
            },
        }
    }

    fn spawnSprite(self: *VfxState, pos: WorldPos, size_world: f32, rotation: f32, tint: Color, desc: ClipDesc) void {
        for (&self.sprites) |*s| {
            if (!s.active) {
                s.* = .{
                    .active = true,
                    .pos = pos,
                    .size_world = size_world,
                    .rotation = rotation,
                    .tint = tint,
                    .player = ClipPlayer.init(desc),
                };
                return;
            }
        }
    }

    fn spawnRing(self: *VfxState, pos: WorldPos, start_r: f32, end_r: f32, thickness: f32, lifetime: f32, color: Color) void {
        for (&self.rings) |*r| {
            if (!r.active) {
                r.* = .{
                    .active = true,
                    .pos = pos,
                    .start_r = start_r,
                    .end_r = end_r,
                    .thickness = thickness,
                    .age = 0.0,
                    .lifetime = lifetime,
                    .color = color,
                };
                return;
            }
        }
    }

    fn spawnBurstParticles(
        self: *VfxState,
        pos: WorldPos,
        count: usize,
        speed: f32,
        center_angle: f32,
        spread: f32,
        color: Color,
        lifetime: f32,
    ) void {
        var spawned: usize = 0;
        for (&self.particles) |*p| {
            if (spawned >= count) break;
            if (!p.active) {
                const frac = if (count > 1)
                    (@as(f32, @floatFromInt(spawned)) / @as(f32, @floatFromInt(count))) - 0.5
                else
                    0.0;
                const angle = center_angle + frac * spread;
                const speed_var = 0.55 + 0.45 * @as(f32, @floatFromInt((spawned * 7 + 3) % 11)) / 10.0;
                p.* = .{
                    .active = true,
                    .pos = pos,
                    .vx = @cos(angle) * speed * speed_var,
                    .vy = @sin(angle) * speed * speed_var,
                    .size = 2.4 + 2.2 * speed_var,
                    .age = 0.0,
                    .lifetime = lifetime * (0.75 + 0.45 * speed_var),
                    .color = color,
                };
                spawned += 1;
            }
        }
    }

    /// Emits all live cosmetic VFX (shockwaves, radial particles, animated sprite-sheet clips)
    /// into `batch` with additive blending.
    pub fn draw(
        self: *const VfxState,
        slot: Rect,
        shake_offset: [2]f32,
        atlas_tex: zrend.TextureHandle,
        batch: *SortedBatch,
    ) !void {
        if (slot.width <= 2.0 or slot.height <= 2.0) return;
        const vp = world_pass.fitPlayfield(slot, shake_offset);

        batch.setScissor(slot);
        batch.setBlendMode(.additive);
        defer {
            batch.setBlendMode(.alpha);
            batch.setScissor(null);
        }

        // Layer 10: expanding shockwave rings
        const tau = std.math.pi * 2.0;
        for (self.rings) |r| {
            if (!r.active) continue;
            const t = std.math.clamp(r.age / r.lifetime, 0.0, 1.0);
            const eased = 1.0 - (1.0 - t) * (1.0 - t);
            const radius = vp.scaleLen(r.start_r + (r.end_r - r.start_r) * eased);
            const thick = @max(@as(f32, 1.2), vp.scaleLen(r.thickness * (1.0 - t * 0.6)));
            const col = r.color.mulAlpha(1.0 - t);
            try batch.drawRing(10, vp.toScreen(r.pos), @max(0.0, radius - thick), radius, 0.0, tau, 28, col);
        }

        // Layer 20: glowing radial particles
        for (self.particles) |p| {
            if (!p.active) continue;
            const t = std.math.clamp(p.age / p.lifetime, 0.0, 1.0);
            const rad = @max(@as(f32, 1.5), vp.scaleLen(p.size * (1.0 - t * 0.55)));
            const col = p.color.mulAlpha(1.0 - t);
            try batch.drawCircle(20, vp.toScreen(p.pos), rad, col, 10);
        }

        // Layer 30: animated sprite-sheet quads
        for (self.sprites) |s| {
            if (!s.active) continue;
            const center = vp.toScreen(s.pos);
            const sz = vp.scaleLen(s.size_world);
            const dest: Rect = .{
                .x = center.x - sz * 0.5,
                .y = center.y - sz * 0.5,
                .width = sz,
                .height = sz,
            };
            try batch.drawSprite(30, dest, atlas_tex, s.player.currentUv(), s.tint, s.rotation, .{ 0.5, 0.5 });
        }
    }
};

/// Comptime-typed VFX render pass parameterized by the application's `FrameCtx`.
/// Composites additive cosmetic VFX into the offscreen `.scene` target over `WorldPass`.
pub fn VfxPass(comptime FrameCtx: type) type {
    return struct {
        pub fn run(
            ctx: *const FrameCtx,
            out: zrend.WriteTarget(.scene, .{ .load = .load }),
            atlas: zrend.UseAtlas(.vfx),
            batch: *SortedBatch,
        ) !void {
            const scene_rect: Rect = .{
                .x = 0.0,
                .y = 0.0,
                .width = @floatFromInt(@max(out.width, 1)),
                .height = @floatFromInt(@max(out.height, 1)),
            };
            try ctx.vfx.draw(scene_rect, ctx.shake_offset, atlas.handle, batch);
        }
    };
}

const testing = std.testing;

test "VfxState consumes RenderEvents idempotently and advances impact VFX across playing -> hole_clear" {
    var game = try gravity_sniper.Game.init(testing.allocator, .{});
    defer game.deinit();
    try game.startCourse();

    var spec: types.HoleSpec = .{
        .hole_index = 1,
        .name = "VFX Test",
        .par = 2,
        .tee_y = 360.0,
        .target_count = 1,
    };
    spec.targets[0] = .{ .radius = 28.0, .motion = .{ .static = .{ .x = 900.0, .y = 360.0 } } };
    try game.loadHoleSpec(spec);

    var vfx = VfxState.init();
    vfx.update(game.renderSnapshot(), 0.016);
    const seq_after_load = vfx.last_seen_seq;
    try testing.expect(seq_after_load > 0);
    try testing.expectEqual(@as(usize, 0), vfx.activeEffectCount());

    vfx.update(game.renderSnapshot(), 0.016);
    try testing.expectEqual(seq_after_load, vfx.last_seen_seq);

    game.setInput(.{ .fire = true });
    _ = try game.stepFrame(types.FIXED_DT);
    vfx.update(game.renderSnapshot(), types.FIXED_DT);
    game.setInput(.{});
    for (0..180) |_| {
        _ = try game.stepFrame(types.FIXED_DT);
        vfx.update(game.renderSnapshot(), types.FIXED_DT);
        if (game.runState().phase == .hole_clear) break;
    }

    try testing.expectEqual(types.RunPhase.hole_clear, game.runState().phase);
    const active_at_clear = vfx.activeEffectCount();
    try testing.expect(active_at_clear > 10);
    const shake_at_clear = vfx.shake_trauma;
    try testing.expect(shake_at_clear > 0.1);

    const seq_at_clear = vfx.last_seen_seq;
    vfx.update(game.renderSnapshot(), 0.05);
    try testing.expectEqual(seq_at_clear, vfx.last_seen_seq);
    try testing.expect(vfx.shake_trauma < shake_at_clear);

    for (0..30) |_| {
        vfx.update(game.renderSnapshot(), 0.05);
    }
    try testing.expectEqual(@as(usize, 0), vfx.activeEffectCount());
    try testing.expectEqual(@as(f32, 0.0), vfx.shake_trauma);
}

test "VfxState emits non-terminal feedback for reflected and warped events" {
    var snap: RenderSnapshot = .{};
    snap.events[0] = .{
        .seq = 1,
        .payload = .{ .reflected = .{ .pos = .{ .x = 420.0, .y = 200.0 }, .normal = .{ .x = 0.0, .y = 1.0 } } },
    };
    snap.events[1] = .{
        .seq = 2,
        .payload = .{ .warped = .{ .from_pos = .{ .x = 500.0, .y = 200.0 }, .to_pos = .{ .x = 800.0, .y = 480.0 }, .pair_id = 0 } },
    };
    snap.event_count = 2;

    var vfx = VfxState.init();
    vfx.update(&snap, 0.016);
    try testing.expect(vfx.activeEffectCount() >= 20);
}

test "VfxState emits distinct feedback for hit_block versus block_destroyed" {
    var snap_hit: RenderSnapshot = .{};
    snap_hit.events[0] = .{
        .seq = 1,
        .payload = .{ .impact = .{ .pos = .{ .x = 600.0, .y = 360.0 }, .outcome = .hit_block } },
    };
    snap_hit.event_count = 1;

    var vfx_hit = VfxState.init();
    vfx_hit.update(&snap_hit, 0.016);

    var snap_shatter: RenderSnapshot = .{};
    snap_shatter.events[0] = .{
        .seq = 1,
        .payload = .{ .impact = .{ .pos = .{ .x = 600.0, .y = 360.0 }, .outcome = .block_destroyed } },
    };
    snap_shatter.event_count = 1;

    var vfx_shatter = VfxState.init();
    vfx_shatter.update(&snap_shatter, 0.016);

    try testing.expect(vfx_hit.activeEffectCount() > 0);
    try testing.expect(vfx_shatter.activeEffectCount() > vfx_hit.activeEffectCount());
    try testing.expect(vfx_shatter.shake_trauma > vfx_hit.shake_trauma);
}

test "VfxState emits neutral steel sparks for hit_solid distinct from purple hit_well" {
    var snap_solid: RenderSnapshot = .{};
    snap_solid.events[0] = .{
        .seq = 1,
        .payload = .{ .impact = .{ .pos = .{ .x = 600.0, .y = 360.0 }, .outcome = .hit_solid } },
    };
    snap_solid.event_count = 1;

    var vfx_solid = VfxState.init();
    vfx_solid.update(&snap_solid, 0.016);

    var snap_well: RenderSnapshot = .{};
    snap_well.events[0] = .{
        .seq = 1,
        .payload = .{ .impact = .{ .pos = .{ .x = 600.0, .y = 360.0 }, .outcome = .hit_well } },
    };
    snap_well.event_count = 1;

    var vfx_well = VfxState.init();
    vfx_well.update(&snap_well, 0.016);

    try testing.expect(vfx_solid.activeEffectCount() > 0);
    try testing.expect(vfx_solid.rings[0].active);
    try testing.expect(vfx_well.rings[0].active);
    try testing.expect(vfx_solid.rings[0].color.r != vfx_well.rings[0].color.r or
        vfx_solid.rings[0].color.g != vfx_well.rings[0].color.g or
        vfx_solid.rings[0].color.b != vfx_well.rings[0].color.b);
    try testing.expect(vfx_solid.shake_trauma < vfx_well.shake_trauma);
}

test "ProceduralAtlas builds valid 128x128 RGBA8 texture buffer with non-empty sprite frames" {
    var atlas = try ProceduralAtlas.init(testing.allocator);
    defer atlas.deinit(testing.allocator);

    const desc = atlas.textureDesc();
    try testing.expectEqual(ATLAS_WIDTH, desc.width);
    try testing.expectEqual(ATLAS_HEIGHT, desc.height);
    try testing.expectEqual(@as(usize, ATLAS_WIDTH * ATLAS_HEIGHT * 4), desc.pixels.len);

    var non_zero_alpha: usize = 0;
    var i: usize = 3;
    while (i < desc.pixels.len) : (i += 4) {
        if (desc.pixels[i] > 0) non_zero_alpha += 1;
    }
    try testing.expect(non_zero_alpha > 500);
}
