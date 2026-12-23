//! Startup procedural RGBA8 sprite-sheet atlas (`ProceduralAtlas`) and shared
//! animation clip descriptors for VFX and UI (`muzzle_flash_clip`, `impact_burst_clip`,
//! `ui_badge_clip`).
//!
//! Separated from per-frame zero-allocation `VfxState` (`vfx.zig`) so startup heap
//! synthesis and shared UI sprite definitions stay decoupled from runtime effect pools.
const std = @import("std");
const zrend = @import("zrend");

pub const ClipDesc = zrend.ClipDesc;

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

            const spear_d = @abs(dx / (0.48 + t * 0.30)) + @abs(dy / (0.24 - t * 0.11));
            const spear = std.math.clamp(1.0 - spear_d, 0.0, 1.0);

            const cross_d = @abs(dx / 0.12) + @abs(dy / (0.38 - t * 0.14));
            const cross = std.math.clamp(1.0 - cross_d, 0.0, 1.0) * 0.85;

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

            const oct_r = @max(@max(ax, ay), (ax + ay) * 0.70710678);
            const ring = std.math.clamp(1.0 - @abs(oct_r - ring_r) / @max(ring_w, 0.018), 0.0, 1.0);

            const diamond_r = ax + ay;
            const core = std.math.clamp(1.0 - diamond_r / (0.28 * (1.0 - t * 0.72) + 0.03), 0.0, 1.0);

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

            const outer_ring = std.math.clamp(1.0 - @abs(r - 0.41) / 0.055, 0.0, 1.0);

            const seg_wave = @cos(4.0 * (ang - phase * 0.5));
            const inner_ring = if (seg_wave > -0.15)
                std.math.clamp(1.0 - @abs(r - 0.27) / 0.045, 0.0, 1.0) * 0.92
            else
                0.0;

            const rx = nx * cos_p - ny * sin_p;
            const ry = nx * sin_p + ny * cos_p;
            const diamond = std.math.clamp(1.0 - (@abs(rx) + @abs(ry)) / 0.14, 0.0, 1.0);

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

test "ProceduralAtlas builds valid 128x128 RGBA8 texture buffer with non-empty Tron sprite frames" {
    const testing = std.testing;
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
