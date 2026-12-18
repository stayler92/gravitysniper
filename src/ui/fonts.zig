//! Pure-Zig UI font catalog backed by `zrend.FontAtlas` (zero Raylib imports).
//!
//! Stores one `zrend.FontAtlas` per `(weight, size)` in `theme.font_sizes`, provides
//! Clay-compatible UTF-8 `measureText`, and supports deterministic headless test fonts.
const std = @import("std");
const clay = @import("clay");
const zrend = @import("zrend");
const theme = @import("theme.zig");

/// Glyph set rasterized into every UI font atlas: printable ASCII, Latin-1, and
/// typographic symbols used by the UI (en/em dash, bullet, ellipsis, single angle quotes).
pub const ui_codepoints = blk: {
    const extra = [_]u21{ 0x2013, 0x2014, 0x2022, 0x2026, 0x2039, 0x203A };
    var list: [(127 - 32) + (256 - 160) + extra.len]u21 = undefined;
    var n: usize = 0;
    for (32..127) |cp| {
        list[n] = @intCast(cp);
        n += 1;
    }
    for (160..256) |cp| {
        list[n] = @intCast(cp);
        n += 1;
    }
    for (extra) |cp| {
        list[n] = cp;
        n += 1;
    }
    break :blk list;
};

/// Returns the index of the atlas to use for `requested` px: an exact match, else the
/// smallest larger size (scaled down), else the largest available size.
pub fn pickSizeIndex(sizes: []const u16, requested: u16) usize {
    std.debug.assert(sizes.len > 0);
    for (sizes, 0..) |s, i| {
        if (s >= requested) return i;
    }
    return sizes.len - 1;
}

/// Matrix of native-size `zrend.FontAtlas`es indexed by `(weight, size)`.
pub const FontSet = struct {
    atlases: [theme.font_weight_count][theme.font_sizes.len]zrend.FontAtlas = undefined,
    initialized: bool = false,

    /// Build a deterministic monospace `FontSet` in pure Zig for headless tests.
    pub fn initMonospace(allocator: std.mem.Allocator, texture: zrend.TextureHandle) !FontSet {
        var self: FontSet = .{ .initialized = false };
        var built: usize = 0;
        errdefer {
            var idx: usize = 0;
            for (&self.atlases) |*row| {
                for (row) |*atlas| {
                    if (idx < built) atlas.deinit(allocator);
                    idx += 1;
                }
            }
        }

        for (&self.atlases) |*row| {
            for (row, theme.font_sizes) |*atlas, size| {
                const fsize: f32 = @floatFromInt(size);
                atlas.* = try zrend.FontAtlas.initMonospace(allocator, texture, fsize, fsize * 0.55);
                built += 1;
            }
        }
        self.initialized = true;
        return self;
    }

    /// Release CPU glyph tables and optionally destroy owned GPU textures on `backend`.
    pub fn deinit(self: *FontSet, allocator: std.mem.Allocator, backend: anytype) void {
        if (!self.initialized) return;
        for (&self.atlases) |*row| {
            for (row) |*atlas| {
                if (@TypeOf(backend) != @TypeOf(null)) {
                    if (atlas.texture.isValid()) {
                        backend.destroyTexture(atlas.texture);
                        atlas.texture = .invalid;
                    }
                }
                atlas.deinit(allocator);
            }
        }
        self.initialized = false;
    }

    pub fn pick(self: *const FontSet, font_id: u16, size: u16) *const zrend.FontAtlas {
        const w = @min(@as(usize, font_id), theme.font_weight_count - 1);
        return &self.atlases[w][pickSizeIndex(&theme.font_sizes, size)];
    }

    pub fn measureText(self: *const FontSet, text: []const u8, config: *clay.TextElementConfig) clay.Dimensions {
        const font_size: f32 = @floatFromInt(config.font_size);
        const line_h: f32 = if (config.line_height > 0) @floatFromInt(config.line_height) else font_size;
        if (text.len == 0) {
            return .{ .width = 0.0, .height = line_h };
        }
        const atlas = self.pick(config.font_id, config.font_size);
        const spacing: f32 = @floatFromInt(config.letter_spacing);
        const dim = atlas.measureText(text, font_size, spacing);
        return .{
            .width = dim.width,
            .height = @max(dim.height, line_h),
        };
    }
};

var active_fonts: ?*const FontSet = null;

/// Sets the active `FontSet` used by `clayMeasureText` (`null` uses deterministic fallback metrics).
pub fn setActiveFonts(fonts: ?*const FontSet) void {
    active_fonts = fonts;
}

/// Clay `setMeasureTextFunction` callback powered purely by `zrend.FontAtlas` (no Raylib).
pub fn clayMeasureText(text_slice: []const u8, config: *clay.TextElementConfig) clay.Dimensions {
    if (active_fonts) |fs| {
        return fs.measureText(text_slice, config);
    }
    const font_size: f32 = @floatFromInt(config.font_size);
    const line_h: f32 = if (config.line_height > 0) @floatFromInt(config.line_height) else font_size;
    if (text_slice.len == 0) {
        return .{ .width = 0.0, .height = line_h };
    }
    // Count UTF-8 codepoints for deterministic headless measurement without a loaded FontSet.
    var count: usize = 0;
    var i: usize = 0;
    while (i < text_slice.len) {
        const seq = std.unicode.utf8ByteSequenceLength(text_slice[i]) catch 1;
        i += @min(seq, text_slice.len - i);
        count += 1;
    }
    const spacing: f32 = @floatFromInt(config.letter_spacing);
    const adv = font_size * 0.55;
    const width = @as(f32, @floatFromInt(count)) * adv +
        if (count > 1) @as(f32, @floatFromInt(count - 1)) * spacing else 0.0;
    return .{ .width = width, .height = line_h };
}

test "pickSizeIndex selects exact, next larger, or largest available size" {
    const sizes = [_]u16{ 13, 16, 22, 30 };
    try std.testing.expectEqual(@as(usize, 0), pickSizeIndex(&sizes, 10));
    try std.testing.expectEqual(@as(usize, 0), pickSizeIndex(&sizes, 13));
    try std.testing.expectEqual(@as(usize, 1), pickSizeIndex(&sizes, 14));
    try std.testing.expectEqual(@as(usize, 2), pickSizeIndex(&sizes, 22));
    try std.testing.expectEqual(@as(usize, 3), pickSizeIndex(&sizes, 28));
    try std.testing.expectEqual(@as(usize, 3), pickSizeIndex(&sizes, 48));
}

test "ui_codepoints covers ASCII, Latin-1, and UI typographic symbols" {
    const required = [_]u21{ ' ', 'A', 'z', '~', 0x00A0, 0x00FF, 0x2013, 0x2014, 0x2022, 0x2026, 0x2039, 0x203A };
    for (required) |cp| {
        var found = false;
        for (ui_codepoints) |c| {
            if (c == cp) {
                found = true;
                break;
            }
        }
        try std.testing.expect(found);
    }
}

test "FontSet monospace measurement works headlessly with zero leaks" {
    const allocator = std.testing.allocator;
    var fs = try FontSet.initMonospace(allocator, @fromBackingInt(@intCast(1)));
    defer fs.deinit(allocator, null);

    var cfg = theme.bodyText();
    const dim = fs.measureText("Stage 1 — Ready • ‹GO›", &cfg);
    try std.testing.expect(dim.width > 0.0);
    try std.testing.expect(dim.height >= @as(f32, @floatFromInt(cfg.font_size)));
}
