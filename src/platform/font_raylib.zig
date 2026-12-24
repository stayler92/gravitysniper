//! Raylib TTF font rasterization and Gravity Sniper `ui_fonts.FontSet` loader.
//!
//! Separated from `render_raylib.zig` so the core `zrend` Raylib backend stays
//! completely free of game asset and UI theme imports.
const std = @import("std");
const AssetStore = @import("storage.zig").AssetStore;
const zrend = @import("zrend");
const rl = @import("c.zig").rl;
const render_raylib = @import("render_raylib.zig");
const ui_display = @import("../ui/display.zig");
const ui_fonts = @import("../ui/fonts.zig");
const ui_theme = @import("../ui/theme.zig");

pub const RaylibBackend = render_raylib.RaylibBackend;

const rl_ui_codepoints: [ui_fonts.ui_codepoints.len]c_int = blk: {
    var out: [ui_fonts.ui_codepoints.len]c_int = undefined;
    for (ui_fonts.ui_codepoints, 0..) |cp, i| {
        out[i] = @intCast(cp);
    }
    break :blk out;
};

/// Rasterizes embedded TTF bytes at `pixel_size` using Raylib's stb_truetype loader,
/// copies every glyph's UV rect and metrics into a pure-Zig `zrend.FontAtlas`,
/// registers the GPU atlas texture on `backend`, and immediately frees CPU glyph data.
pub fn loadFontAtlasFromTtf(
    allocator: std.mem.Allocator,
    backend: *RaylibBackend,
    ttf_bytes: []const u8,
    pixel_size: u16,
) !zrend.FontAtlas {
    const f = rl.LoadFontFromMemory(
        ".ttf",
        ttf_bytes.ptr,
        @intCast(ttf_bytes.len),
        @intCast(pixel_size),
        @constCast(&rl_ui_codepoints),
        @intCast(rl_ui_codepoints.len),
    );
    if (!rl.IsFontValid(f) or f.texture.id == 0) {
        return error.FontLoadFailed;
    }
    defer {
        rl.UnloadFontData(f.glyphs, f.glyphCount);
        rl.MemFree(f.recs);
    }

    rl.SetTextureFilter(f.texture, rl.TEXTURE_FILTER_BILINEAR);

    const tex_w: f32 = @floatFromInt(@max(f.texture.width, 1));
    const tex_h: f32 = @floatFromInt(@max(f.texture.height, 1));
    const pad: f32 = @floatFromInt(f.glyphPadding);
    const glyph_count: usize = @intCast(@max(f.glyphCount, 0));

    const metrics = try allocator.alloc(zrend.GlyphMetric, glyph_count);
    defer allocator.free(metrics);

    for (0..glyph_count) |i| {
        const g = f.glyphs[i];
        const rec = f.recs[i];
        const cp_raw = g.value;
        const cp: u21 = if (cp_raw >= 0 and cp_raw <= 0x10FFFF) @intCast(cp_raw) else '?';
        const is_whitespace = (cp == ' ' or cp == 0x00A0 or cp == '\t');
        const adv: f32 = if (g.advanceX != 0)
            @floatFromInt(g.advanceX)
        else
            rec.width + @as(f32, @floatFromInt(g.offsetX));

        if (is_whitespace) {
            metrics[i] = .{
                .codepoint = cp,
                .uv = .{},
                .width = 0.0,
                .height = 0.0,
                .offset_x = 0.0,
                .offset_y = 0.0,
                .advance_x = adv,
                .present = true,
            };
        } else {
            const sx = rec.x - pad;
            const sy = rec.y - pad;
            const sw = rec.width + 2.0 * pad;
            const sh = rec.height + 2.0 * pad;
            metrics[i] = .{
                .codepoint = cp,
                .uv = .{
                    .u0 = sx / tex_w,
                    .v0 = sy / tex_h,
                    .u1 = (sx + sw) / tex_w,
                    .v1 = (sy + sh) / tex_h,
                },
                .width = sw,
                .height = sh,
                .offset_x = @as(f32, @floatFromInt(g.offsetX)) - pad,
                .offset_y = @as(f32, @floatFromInt(g.offsetY)) - pad,
                .advance_x = adv,
                .present = true,
            };
        }
    }

    const tex_handle = try backend.registerTexture(f.texture, true);
    errdefer backend.destroyTexture(tex_handle);

    const base_size: f32 = @floatFromInt(@max(f.baseSize, 1));
    return zrend.FontAtlas.init(allocator, tex_handle, base_size, base_size, metrics);
}

/// Rasterizes Gravity Sniper's Open Sans Regular & Semibold fonts across
/// every size in `theme.font_sizes` scaled by `raster_scale` into a pure-Zig `FontSet`.
/// Must be called after `InitWindow`.
pub fn loadFontSet(allocator: std.mem.Allocator, backend: *RaylibBackend, assets: AssetStore, raster_scale: f32) !ui_fonts.FontSet {
    const safe_scale = if (std.math.isFinite(raster_scale) and raster_scale >= 0.5) raster_scale else 1.0;
    var set: ui_fonts.FontSet = .{ .raster_scale = safe_scale, .initialized = false };
    var built: usize = 0;
    errdefer {
        var idx: usize = 0;
        for (&set.atlases) |*row| {
            for (row) |*atlas| {
                if (idx < built) {
                    if (atlas.texture.isValid()) backend.destroyTexture(atlas.texture);
                    atlas.deinit(allocator);
                }
                idx += 1;
            }
        }
    }

    for (AssetStore.fonts, 0..) |key, w| {
        const ttf_bytes = try assets.backend.readAll(assets.io, allocator, key, .{});
        defer allocator.free(ttf_bytes);
        for (ui_theme.font_sizes, 0..) |size, s| {
            const phys_px = ui_display.scaledFontPixelSize(size, safe_scale);
            set.atlases[w][s] = try loadFontAtlasFromTtf(allocator, backend, ttf_bytes, phys_px);
            built += 1;
        }
    }
    set.initialized = true;
    return set;
}

/// Re-rasterizes `fonts` at `scale` when `scale` differs from `fonts.raster_scale`,
/// updating `ui_fonts.setActiveFonts` atomically and returning `true` when swapped
/// (caller should invalidate Clay's text measurement cache).
pub fn syncFontSetForScale(
    allocator: std.mem.Allocator,
    backend: *RaylibBackend,
    assets: AssetStore,
    fonts: *ui_fonts.FontSet,
    scale: f32,
) !bool {
    if (@abs(scale - fonts.raster_scale) <= 1e-3) return false;
    const new_fonts = try loadFontSet(allocator, backend, assets, scale);
    ui_fonts.setActiveFonts(null);
    fonts.deinit(allocator, backend);
    fonts.* = new_fonts;
    ui_fonts.setActiveFonts(fonts);
    return true;
}

test "FontSet extraction helpers cover size selection, scaling, and full UI codepoint table" {
    try std.testing.expectEqual(@as(usize, ui_fonts.ui_codepoints.len), rl_ui_codepoints.len);
    try std.testing.expectEqual(@as(usize, 0), ui_fonts.pickSizeIndex(&ui_theme.font_sizes, 13));
    try std.testing.expectEqual(@as(usize, 1), ui_fonts.pickSizeIndex(&ui_theme.font_sizes, 15));
    try std.testing.expectEqual(@as(usize, 3), ui_fonts.pickSizeIndex(&ui_theme.font_sizes, 64));
    try std.testing.expectEqual(@as(u16, 20), ui_display.scaledFontPixelSize(13, 1.5));
    try std.testing.expectEqual(@as(u16, 75), ui_display.scaledFontPixelSize(30, 2.5));
}
