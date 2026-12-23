//! Renderer-owned Tron digital derezzing VFX (`VfxState`, `VfxPass`) and procedural
//! geometric RGBA sprite-sheet atlas.
//!
//! Consumes `seq`-stamped `RenderSnapshot` events idempotently via `last_seen_seq` and steps
//! sprite-sheet `ClipPlayer`s, tumbling diamond/square derezzing shards, directional light-arc
//! sparks, dual-ring vector shockwaves, and screen shake using real display `frame_dt`.
const std = @import("std");
const gravity_sniper = @import("gravity_sniper");
const zrend = @import("zrend");
const world_pass = @import("world_pass.zig");
const background = @import("background.zig");
const style_mod = @import("style.zig");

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
pub const RenderStyle = style_mod.RenderStyle;

pub const ATLAS_COLS: u16 = 4;
pub const ATLAS_ROWS: u16 = 4;
pub const TILE_SIZE: u32 = 32;
pub const ATLAS_WIDTH: u32 = @as(u32, ATLAS_COLS) * TILE_SIZE;
pub const ATLAS_HEIGHT: u32 = @as(u32, ATLAS_ROWS) * TILE_SIZE;

/// 4-frame directional geometric Tron muzzle flare (row 0, cells 0..3).
pub const muzzle_flash_clip: ClipDesc = .{
    .layout = .{ .grid = .{ .cols = ATLAS_COLS, .rows = ATLAS_ROWS, .start_frame = 0, .frame_count = 4 } },
    .fps = 24.0,
    .loop = .once,
};

/// 6-frame geometric derezzing burst (cells 4..9).
pub const impact_burst_clip: ClipDesc = .{
    .layout = .{ .grid = .{ .cols = ATLAS_COLS, .rows = ATLAS_ROWS, .start_frame = 4, .frame_count = 6 } },
    .fps = 20.0,
    .loop = .once,
};

/// 4-frame looping Tron Identity Disc / Grid reticle emblem (row 3, cells 12..15).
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

        // Row 0 (cells 0..3): Directional geometric Tron muzzle flare frames
        for (0..4) |f| {
            const t = @as(f32, @floatFromInt(f)) / 3.0;
            paintMuzzleFrame(pixels, @intCast(f), 0, t);
        }

        // Cells 4..9: Digital derezzing burst frames
        for (0..6) |f| {
            const cell = 4 + f;
            const t = @as(f32, @floatFromInt(f)) / 5.0;
            paintImpactFrame(pixels, @intCast(cell % ATLAS_COLS), @intCast(cell / ATLAS_COLS), t);
        }

        // Row 3 (cells 12..15): Animated Tron reticle / Identity Disc UI emblem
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
    const fade = 1.0 - t * 0.84;
    for (0..TILE_SIZE) |py| {
        for (0..TILE_SIZE) |px| {
            const nx = (@as(f32, @floatFromInt(px)) + 0.5) / @as(f32, @floatFromInt(TILE_SIZE));
            const ny = (@as(f32, @floatFromInt(py)) + 0.5) / @as(f32, @floatFromInt(TILE_SIZE));
            const dx = nx - 0.22;
            const dy = ny - 0.50;

            // Sharp elongated geometric diamond spear pointing right (+X)
            const spear_d = @abs(dx / (0.48 + t * 0.30)) + @abs(dy / (0.24 - t * 0.11));
            const spear = std.math.clamp(1.0 - spear_d, 0.0, 1.0);

            // Transverse cross-spike at muzzle origin
            const cross_d = @abs(dx / 0.12) + @abs(dy / (0.38 - t * 0.14));
            const cross = std.math.clamp(1.0 - cross_d, 0.0, 1.0) * 0.85;

            // Crisp chevron wave advancing forward
            const chev_x = 0.28 + t * 0.44;
            const chev_dist = @abs((nx - chev_x) + @abs(dy) * 0.72);
            const chev = if (dx > 0.0 and @abs(dy) < 0.32)
                std.math.clamp(1.0 - chev_dist / 0.065, 0.0, 1.0) * 0.80
            else
                0.0;

            const core = @max(@max(spear * spear, cross * cross), chev);
            const alpha = std.math.clamp(core * fade, 0.0, 1.0);
            if (alpha > 0.01) {
                putPixel(
                    pixels,
                    ox + @as(u32, @intCast(px)),
                    oy + @as(u32, @intCast(py)),
                    255,
                    f32ToU8(0.88 + 0.12 * core),
                    f32ToU8(0.68 + 0.32 * core),
                    f32ToU8(alpha),
                );
            }
        }
    }
}

fn paintImpactFrame(pixels: []u8, col: u32, row: u32, t: f32) void {
    const ox = col * TILE_SIZE;
    const oy = row * TILE_SIZE;
    const ring_r = 0.12 + t * 0.34;
    const ring_w = 0.085 * (1.0 - t * 0.55);
    const fade = 1.0 - t * 0.86;

    for (0..TILE_SIZE) |py| {
        for (0..TILE_SIZE) |px| {
            const nx = (@as(f32, @floatFromInt(px)) + 0.5) / @as(f32, @floatFromInt(TILE_SIZE)) - 0.5;
            const ny = (@as(f32, @floatFromInt(py)) + 0.5) / @as(f32, @floatFromInt(TILE_SIZE)) - 0.5;
            const ax = @abs(nx);
            const ay = @abs(ny);

            // Octagonal Tron vector metric (crisp 8-sided geometric derez ring)
            const oct_r = @max(@max(ax, ay), (ax + ay) * 0.70710678);
            const ring = std.math.clamp(1.0 - @abs(oct_r - ring_r) / @max(ring_w, 0.018), 0.0, 1.0);

            // Crisp diamond center flash shrinking rapidly
            const diamond_r = ax + ay;
            const core = std.math.clamp(1.0 - diamond_r / (0.28 * (1.0 - t * 0.72) + 0.03), 0.0, 1.0);

            // 8 sharp cardinal + diagonal vector rays
            const diag_d = @min(@abs(ax - ay), @min(ax, ay));
            const rays = if (oct_r > 0.05 and oct_r < ring_r + 0.10)
                std.math.clamp(1.0 - diag_d / 0.032, 0.0, 1.0) * 0.82
            else
                0.0;

            const intensity = std.math.clamp(@max(@max(core, ring), rays) * fade, 0.0, 1.0);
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
    const cos_p = @cos(phase * 0.5);
    const sin_p = @sin(phase * 0.5);

    for (0..TILE_SIZE) |py| {
        for (0..TILE_SIZE) |px| {
            const nx = (@as(f32, @floatFromInt(px)) + 0.5) / @as(f32, @floatFromInt(TILE_SIZE)) - 0.5;
            const ny = (@as(f32, @floatFromInt(py)) + 0.5) / @as(f32, @floatFromInt(TILE_SIZE)) - 0.5;
            const r = @sqrt(nx * nx + ny * ny);
            const ang = std.math.atan2(ny, nx);

            // Outer Tron Identity Disc ring
            const outer_ring = std.math.clamp(1.0 - @abs(r - 0.41) / 0.055, 0.0, 1.0);

            // Inner rotating 4-segment precision lock-on ring
            const seg_wave = @cos(4.0 * (ang - phase * 0.5));
            const inner_ring = if (seg_wave > -0.15)
                std.math.clamp(1.0 - @abs(r - 0.27) / 0.045, 0.0, 1.0) * 0.92
            else
                0.0;

            // Rotated crisp center diamond core
            const rx = nx * cos_p - ny * sin_p;
            const ry = nx * sin_p + ny * cos_p;
            const diamond = std.math.clamp(1.0 - (@abs(rx) + @abs(ry)) / 0.14, 0.0, 1.0);

            // 4 cardinal reticle ticks
            const tick = if ((@abs(nx) < 0.036 or @abs(ny) < 0.036) and r > 0.30 and r < 0.48)
                @as(f32, 0.95)
            else
                0.0;

            const a = std.math.clamp(@max(@max(outer_ring, inner_ring), @max(diamond, tick)), 0.0, 1.0);
            if (a > 0.01) {
                const hot = std.math.clamp(diamond * 1.1 + outer_ring * 0.35, 0.0, 1.0);
                putPixel(
                    pixels,
                    ox + @as(u32, @intCast(px)),
                    oy + @as(u32, @intCast(py)),
                    f32ToU8(0.18 + 0.82 * hot),
                    f32ToU8(0.92 + 0.08 * hot),
                    255,
                    f32ToU8(a),
                );
            }
        }
    }
}

const ParticleKind = enum(u8) {
    diamond,
    square_shard,
    spark_arc,
};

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
    segments: u32 = 8,
    rotation: f32 = 0.0,
    color: Color = Color.white,
};

const Particle = struct {
    active: bool = false,
    pos: WorldPos = .{ .x = 0, .y = 0 },
    vx: f32 = 0.0,
    vy: f32 = 0.0,
    size: f32 = 3.5,
    age: f32 = 0.0,
    lifetime: f32 = 0.5,
    rotation: f32 = 0.0,
    spin: f32 = 0.0,
    kind: ParticleKind = .diamond,
    color: Color = Color.white,
};

/// Renderer-owned cosmetic VFX state stepped by real `frame_dt`.
pub const VfxState = struct {
    last_seen_seq: u64 = 0,
    elapsed_time: f32 = 0.0,
    shake_trauma: f32 = 0.0,
    shake_phase: f32 = 0.0,
    parallax: background.ParallaxState = .{},

    sprites: [32]ActiveSprite = @splat(.{}),
    rings: [24]ShockwaveRing = @splat(.{}),
    particles: [128]Particle = @splat(.{}),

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

    /// Smooth focal parallax offset in normalized world-height units for the starfield backdrop.
    pub fn parallaxOffset(self: *const VfxState) [2]f32 {
        return self.parallax.focal_offset;
    }

    /// Consumes unseen `RenderSnapshot` events (`ev.seq > last_seen_seq`) using the default
    /// `style.tron` palette and advances all cosmetic effects by real display `frame_dt`.
    pub fn update(self: *VfxState, snap: *const RenderSnapshot, frame_dt: f32) void {
        self.updateStyled(snap, frame_dt, &style_mod.tron);
    }

    /// Consumes unseen `RenderSnapshot` events using `st` and advances all cosmetic effects.
    pub fn updateStyled(self: *VfxState, snap: *const RenderSnapshot, frame_dt: f32, st: *const RenderStyle) void {
        const dt = std.math.clamp(frame_dt, 0.0, 0.1);
        self.elapsed_time += dt;
        self.parallax.update(snap, dt, &st.starfield);

        for (snap.eventSlice()) |ev| {
            if (ev.seq <= self.last_seen_seq) continue;
            self.last_seen_seq = ev.seq;
            self.handleEvent(ev.payload, st);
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

        // Advance derezzing shards & sparks with crisp drag and tumble spin
        const drag = std.math.clamp(1.0 - dt * 2.6, 0.0, 1.0);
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
            p.rotation += p.spin * dt;
        }

        // Decay screen shake smoothly
        if (self.shake_trauma > 0.0) {
            self.shake_phase += dt;
            self.shake_trauma = @max(0.0, self.shake_trauma - dt * 1.9);
        }
    }

    fn handleEvent(self: *VfxState, payload: gravity_sniper.snapshot.RenderEventPayload, st: *const RenderStyle) void {
        switch (payload) {
            .stage_loaded => {
                self.clearTransient();
            },
            .shot_fired => |sf| {
                const pos: WorldPos = .{ .x = sf.pos.x, .y = sf.pos.y };
                self.spawnSprite(pos, 38.0 + sf.power * 20.0, sf.aim_angle, st.vfx_muzzle, muzzle_flash_clip);
                self.spawnRing(pos, 4.0, 26.0 + sf.power * 10.0, 2.0, 0.22, 8, sf.aim_angle, st.vfx_muzzle_sparks);
                self.spawnBurstParticles(pos, 6, 120.0 + sf.power * 90.0, sf.aim_angle, 0.55, .spark_arc, st.vfx_muzzle, 0.24);
                self.spawnBurstParticles(pos, 4, 95.0 + sf.power * 60.0, sf.aim_angle, 0.72, .diamond, st.vfx_muzzle_sparks, 0.28);
                self.shake_trauma = @min(1.0, self.shake_trauma + 0.22);
            },
            .reflected => |rf| {
                const pos: WorldPos = .{ .x = rf.pos.x, .y = rf.pos.y };
                const n_ang = std.math.atan2(rf.normal.y, rf.normal.x);
                self.spawnRing(pos, 4.0, 36.0, 2.4, 0.28, 8, n_ang, st.vfx_reflect_ring);
                self.spawnRing(pos, 2.0, 22.0, 1.5, 0.20, 4, n_ang + 0.4, st.vfx_reflect_sparks);
                self.spawnBurstParticles(pos, 8, 175.0, n_ang, 1.35, .spark_arc, st.vfx_reflect_sparks, 0.28);
                self.spawnBurstParticles(pos, 4, 110.0, n_ang, 1.50, .diamond, st.vfx_reflect_ring, 0.30);
                self.shake_trauma = @min(1.0, self.shake_trauma + 0.14);
            },
            .warped => |wp| {
                const p_from: WorldPos = .{ .x = wp.from_pos.x, .y = wp.from_pos.y };
                const p_to: WorldPos = .{ .x = wp.to_pos.x, .y = wp.to_pos.y };
                const pair_col = st.wormholeColor(wp.pair_id);
                // Imploding entry ring + dual expanding exit derez rings
                self.spawnRing(p_from, 28.0, 3.0, 2.6, 0.30, 8, 0.0, pair_col);
                self.spawnRing(p_to, 5.0, 46.0, 2.8, 0.36, 8, 0.39, pair_col);
                self.spawnRing(p_to, 3.0, 30.0, 1.8, 0.26, 24, 0.0, st.vfx_warp_exit);
                self.spawnBurstParticles(p_to, 8, 150.0, 0.0, std.math.pi * 2.0, .diamond, pair_col, 0.34);
                self.spawnBurstParticles(p_to, 6, 130.0, 0.25, std.math.pi * 2.0, .spark_arc, st.vfx_warp_exit, 0.28);
                self.shake_trauma = @min(1.0, self.shake_trauma + 0.18);
            },
            .impact => |imp| {
                const pos: WorldPos = .{ .x = imp.pos.x, .y = imp.pos.y };
                switch (imp.outcome) {
                    .hit_target => {
                        self.spawnSprite(pos, 102.0, 0.0, st.vfx_goal_primary, impact_burst_clip);
                        self.spawnRing(pos, 10.0, 96.0, 4.0, 0.56, 32, 0.0, st.vfx_goal_primary);
                        self.spawnRing(pos, 6.0, 62.0, 2.6, 0.38, 8, 0.39, st.vfx_goal_secondary);
                        self.spawnBurstParticles(pos, 14, 210.0, 0.0, std.math.pi * 2.0, .diamond, st.vfx_goal_primary, 0.65);
                        self.spawnBurstParticles(pos, 10, 185.0, 0.2, std.math.pi * 2.0, .spark_arc, st.vfx_goal_secondary, 0.50);
                        self.shake_trauma = @min(1.0, self.shake_trauma + 0.55);
                    },
                    .block_destroyed => {
                        self.spawnSprite(pos, 86.0, 0.0, st.vfx_shatter_primary, impact_burst_clip);
                        self.spawnRing(pos, 8.0, 78.0, 3.4, 0.48, 8, 0.0, st.vfx_shatter_primary);
                        self.spawnRing(pos, 5.0, 48.0, 2.0, 0.32, 4, 0.785, st.vfx_shatter_hot);
                        // Digital derezzing cube/square voxels + glowing sparks!
                        self.spawnBurstParticles(pos, 14, 175.0, 0.0, std.math.pi * 2.0, .square_shard, st.vfx_shatter_primary, 0.58);
                        self.spawnBurstParticles(pos, 8, 195.0, 0.35, std.math.pi * 2.0, .spark_arc, st.vfx_shatter_hot, 0.42);
                        self.shake_trauma = @min(1.0, self.shake_trauma + 0.42);
                    },
                    .hit_block => {
                        self.spawnSprite(pos, 54.0, 0.0, st.vfx_hit_block, impact_burst_clip);
                        self.spawnRing(pos, 5.0, 40.0, 2.2, 0.30, 8, 0.0, st.vfx_hit_block);
                        self.spawnBurstParticles(pos, 6, 130.0, 0.0, std.math.pi * 2.0, .square_shard, st.vfx_hit_block, 0.34);
                        self.spawnBurstParticles(pos, 5, 145.0, 0.3, std.math.pi * 2.0, .spark_arc, st.vfx_shatter_hot, 0.28);
                        self.shake_trauma = @min(1.0, self.shake_trauma + 0.20);
                    },
                    .hit_well => {
                        self.spawnSprite(pos, 76.0, 0.0, st.vfx_hit_well_ring, impact_burst_clip);
                        self.spawnRing(pos, 8.0, 58.0, 3.2, 0.42, 8, 0.0, st.vfx_hit_well_ring);
                        self.spawnRing(pos, 5.0, 36.0, 2.0, 0.30, 4, 0.785, st.vfx_hit_well_sparks);
                        self.spawnBurstParticles(pos, 10, 155.0, 0.0, std.math.pi * 2.0, .diamond, st.vfx_hit_well_ring, 0.45);
                        self.spawnBurstParticles(pos, 6, 170.0, 0.25, std.math.pi * 2.0, .spark_arc, st.vfx_hit_well_sparks, 0.36);
                        self.shake_trauma = @min(1.0, self.shake_trauma + 0.40);
                    },
                    .hit_solid => {
                        self.spawnSprite(pos, 56.0, 0.0, st.vfx_hit_solid, impact_burst_clip);
                        self.spawnRing(pos, 5.0, 42.0, 2.4, 0.32, 8, 0.0, st.vfx_hit_solid);
                        self.spawnBurstParticles(pos, 8, 150.0, 0.0, std.math.pi * 2.0, .spark_arc, st.vfx_hit_solid, 0.34);
                        self.spawnBurstParticles(pos, 4, 110.0, 0.4, std.math.pi * 2.0, .square_shard, st.vfx_reflect_sparks, 0.36);
                        self.shake_trauma = @min(1.0, self.shake_trauma + 0.24);
                    },
                    else => {
                        self.spawnSprite(pos, 48.0, 0.0, st.vfx_fallback, impact_burst_clip);
                        self.spawnRing(pos, 4.0, 34.0, 2.0, 0.30, 8, 0.0, st.vfx_fallback);
                        self.spawnBurstParticles(pos, 8, 100.0, 0.0, std.math.pi * 2.0, .diamond, st.vfx_fallback, 0.32);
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

    fn spawnRing(
        self: *VfxState,
        pos: WorldPos,
        start_r: f32,
        end_r: f32,
        thickness: f32,
        lifetime: f32,
        segments: u32,
        rotation: f32,
        color: Color,
    ) void {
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
                    .segments = segments,
                    .rotation = rotation,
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
        kind: ParticleKind,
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
                const spin_dir: f32 = if ((spawned & 1) == 0) 1.0 else -1.0;
                p.* = .{
                    .active = true,
                    .pos = pos,
                    .vx = @cos(angle) * speed * speed_var,
                    .vy = @sin(angle) * speed * speed_var,
                    .size = switch (kind) {
                        .square_shard => 3.6 + 2.8 * speed_var,
                        .diamond => 3.2 + 2.4 * speed_var,
                        .spark_arc => 2.2 + 1.8 * speed_var,
                    },
                    .age = 0.0,
                    .lifetime = lifetime * (0.75 + 0.45 * speed_var),
                    .rotation = if (kind == .diamond) std.math.pi * 0.25 else angle,
                    .spin = spin_dir * (3.5 + 4.0 * speed_var),
                    .kind = kind,
                    .color = color,
                };
                spawned += 1;
            }
        }
    }

    /// Emits all live cosmetic Tron derezzing VFX (vector shockwaves, geometric shards/sparks,
    /// animated sprite-sheet clips) into `batch` with additive blending.
    pub fn draw(
        self: *const VfxState,
        slot: Rect,
        vp: zrend.ViewportTransform,
        atlas_tex: zrend.TextureHandle,
        batch: *SortedBatch,
    ) !void {
        if (slot.width <= 2.0 or slot.height <= 2.0) return;

        batch.setScissor(slot);
        batch.setBlendMode(.additive);
        defer {
            batch.setBlendMode(.alpha);
            batch.setScissor(null);
        }

        // Layer 10: expanding geometric vector shockwave rings
        const tau = std.math.pi * 2.0;
        for (self.rings) |r| {
            if (!r.active) continue;
            const t = std.math.clamp(r.age / r.lifetime, 0.0, 1.0);
            const eased = 1.0 - (1.0 - t) * (1.0 - t);
            const radius = vp.scaleLen(r.start_r + (r.end_r - r.start_r) * eased);
            const thick = @max(@as(f32, 1.2), vp.scaleLen(r.thickness * (1.0 - t * 0.6)));
            const col = r.color.mulAlpha(1.0 - t);
            try batch.drawRing(10, vp.toScreen(r.pos), @max(0.0, radius - thick), radius, r.rotation, r.rotation + tau, r.segments, col);
        }

        // Layer 20: geometric derezzing shards (tumbling squares, diamonds) & directional light-arc sparks
        for (self.particles) |p| {
            if (!p.active) continue;
            const t = std.math.clamp(p.age / p.lifetime, 0.0, 1.0);
            const alpha_fade = 1.0 - t;
            const col = p.color.mulAlpha(alpha_fade);
            const pos_s = vp.toScreen(p.pos);

            switch (p.kind) {
                .square_shard, .diamond => {
                    const sz = @max(@as(f32, 2.2), vp.scaleLen(p.size * (1.0 - t * 0.45) * 1.6));
                    const dest: Rect = .{
                        .x = pos_s.x - sz * 0.5,
                        .y = pos_s.y - sz * 0.5,
                        .width = sz,
                        .height = sz,
                    };
                    try batch.drawSprite(20, dest, batch.white_texture, UvRect.solid(0.5, 0.5), col, p.rotation, .{ 0.5, 0.5 });
                },
                .spark_arc => {
                    const speed_sq = p.vx * p.vx + p.vy * p.vy;
                    const inv_spd = if (speed_sq > 1e-4) 1.0 / @sqrt(speed_sq) else 0.0;
                    const streak_len = @max(@as(f32, 5.0), vp.scaleLen(p.size * 3.8 * (1.0 - t * 0.4)));
                    const tail: ScreenPos = .{
                        .x = pos_s.x - p.vx * inv_spd * streak_len,
                        .y = pos_s.y - p.vy * inv_spd * streak_len,
                    };
                    const thick = @max(@as(f32, 1.2), vp.scaleLen(p.size * 0.45 * (1.0 - t * 0.5)));
                    try batch.drawLineGradient(20, tail, pos_s, thick, col.mulAlpha(0.15), col);
                },
            }
        }

        // Layer 30: animated geometric sprite-sheet bursts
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
/// Composites additive cosmetic VFX into the pre-lens `.scene_raw` target over `WorldPass`
/// so sparks, flashes, and shockwaves refract naturally through nearby gravity lenses.
pub fn VfxPass(comptime FrameCtx: type) type {
    return struct {
        pub fn run(
            ctx: *const FrameCtx,
            out: zrend.WriteTarget(.scene_raw, .{ .load = .load }),
            atlas: zrend.UseAtlas(.vfx),
            batch: *SortedBatch,
        ) !void {
            const scene_rect: Rect = .{
                .x = 0.0,
                .y = 0.0,
                .width = @floatFromInt(@max(out.width, 1)),
                .height = @floatFromInt(@max(out.height, 1)),
            };
            const vp = world_pass.resolvePlayfieldViewport(scene_rect, ctx.shake_offset, ctx.editor_overlay);
            try ctx.vfx.draw(scene_rect, vp, atlas.handle, batch);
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
        .name = types.HoleName.fromSlice("VFX Test"),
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

test "VfxState emits distinct steel sparks for hit_solid versus CLU orange-red hit_well" {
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
    try testing.expect(!vfx_solid.rings[0].color.eql(vfx_well.rings[0].color));
    try testing.expect(vfx_solid.shake_trauma < vfx_well.shake_trauma);
}

test "ProceduralAtlas builds valid 128x128 RGBA8 texture buffer with non-empty Tron sprite frames" {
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
