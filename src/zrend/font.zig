const std = @import("std");
const types = @import("types.zig");
const tess = @import("tess.zig");

pub const Color = types.Color;
pub const Rect = types.Rect;
pub const UvRect = types.UvRect;
pub const ScreenPos = types.ScreenPos;
pub const Dimensions = types.Dimensions;
pub const TextureHandle = types.TextureHandle;
pub const Vertex2D = types.Vertex2D;

/// Metrics and UV rectangle for a single rasterized glyph inside a `FontAtlas`.
pub const GlyphMetric = struct {
    codepoint: u21 = 0,
    uv: UvRect = .{},
    width: f32 = 0.0,
    height: f32 = 0.0,
    offset_x: f32 = 0.0,
    offset_y: f32 = 0.0,
    advance_x: f32 = 0.0,
    present: bool = false,

    pub fn effectiveAdvance(self: GlyphMetric) f32 {
        return if (self.advance_x > 0.0) self.advance_x else self.width;
    }
};

/// Pure-Zig rasterized font atlas storing a backend texture handle plus CPU glyph metrics.
///
/// Supports O(1) lookup for printable ASCII (`32..126`) and binary-searched sparse storage
/// for Latin-1 and typographic Unicode codepoints (`—`, `•`, `‹`, `›`, etc.).
pub const FontAtlas = struct {
    pub const ascii_first: u21 = 32;
    pub const ascii_last: u21 = 126;
    pub const ascii_count: usize = (ascii_last - ascii_first) + 1;

    texture: TextureHandle = .invalid,
    base_size: f32 = 16.0,
    line_height: f32 = 16.0,
    fallback_advance: f32 = 8.0,
    ascii: [ascii_count]GlyphMetric = @splat(GlyphMetric{}),
    extra: []GlyphMetric = &.{},
    owns_extra: bool = false,

    /// Build a `FontAtlas` from a list of `GlyphMetric` records.
    /// Printable ASCII is stored inline; non-ASCII codepoints are copied and sorted.
    pub fn init(
        allocator: std.mem.Allocator,
        texture: TextureHandle,
        base_size: f32,
        line_height: f32,
        glyphs: []const GlyphMetric,
    ) !FontAtlas {
        const safe_base = @max(base_size, 1.0);
        const safe_line = if (line_height > 0.0) line_height else safe_base;

        var self: FontAtlas = .{
            .texture = texture,
            .base_size = safe_base,
            .line_height = safe_line,
            .fallback_advance = safe_base * 0.5,
        };

        var extra_count: usize = 0;
        for (glyphs) |g| {
            if (!g.present) continue;
            if (g.codepoint >= ascii_first and g.codepoint <= ascii_last) {
                self.ascii[g.codepoint - ascii_first] = g;
            } else {
                extra_count += 1;
            }
        }

        if (extra_count > 0) {
            const extra_buf = try allocator.alloc(GlyphMetric, extra_count);
            var idx: usize = 0;
            for (glyphs) |g| {
                if (!g.present) continue;
                if (g.codepoint < ascii_first or g.codepoint > ascii_last) {
                    extra_buf[idx] = g;
                    idx += 1;
                }
            }
            std.mem.sort(GlyphMetric, extra_buf, {}, struct {
                fn lessThan(_: void, a: GlyphMetric, b: GlyphMetric) bool {
                    return a.codepoint < b.codepoint;
                }
            }.lessThan);
            self.extra = extra_buf;
            self.owns_extra = true;
        }

        // Prefer space or '?' advance as fallback when available.
        if (self.lookupGlyph(' ')) |sp| {
            if (sp.effectiveAdvance() > 0.0) self.fallback_advance = sp.effectiveAdvance();
        } else if (self.lookupGlyph('?')) |q| {
            if (q.effectiveAdvance() > 0.0) self.fallback_advance = q.effectiveAdvance();
        }

        return self;
    }

    /// Build a deterministic synthetic monospace atlas (useful for headless UI & render tests).
    pub fn initMonospace(
        allocator: std.mem.Allocator,
        texture: TextureHandle,
        base_size: f32,
        char_width: f32,
    ) !FontAtlas {
        const extra_cps = [_]u21{ 0x00A0, 0x00B7, 0x2013, 0x2014, 0x2022, 0x2026, 0x2039, 0x203A };
        var list: [ascii_count + extra_cps.len]GlyphMetric = undefined;
        var n: usize = 0;
        for (ascii_first..ascii_last + 1) |cp_usize| {
            const cp: u21 = @intCast(cp_usize);
            const is_space = cp == ' ';
            list[n] = .{
                .codepoint = cp,
                .uv = .{ .u0 = 0.0, .v0 = 0.0, .u1 = 0.1, .v1 = 0.1 },
                .width = if (is_space) 0.0 else char_width,
                .height = if (is_space) 0.0 else base_size * 0.8,
                .offset_x = 0.0,
                .offset_y = base_size * 0.1,
                .advance_x = char_width,
                .present = true,
            };
            n += 1;
        }
        for (extra_cps) |cp| {
            const is_space = cp == 0x00A0;
            list[n] = .{
                .codepoint = cp,
                .uv = .{ .u0 = 0.1, .v0 = 0.0, .u1 = 0.2, .v1 = 0.1 },
                .width = if (is_space) 0.0 else char_width,
                .height = if (is_space) 0.0 else base_size * 0.8,
                .offset_x = 0.0,
                .offset_y = base_size * 0.1,
                .advance_x = char_width,
                .present = true,
            };
            n += 1;
        }
        return init(allocator, texture, base_size, base_size, &list);
    }

    pub fn deinit(self: *FontAtlas, allocator: std.mem.Allocator) void {
        if (self.owns_extra and self.extra.len > 0) {
            allocator.free(self.extra);
        }
        self.extra = &.{};
        self.owns_extra = false;
    }

    pub fn lookupGlyph(self: *const FontAtlas, cp: u21) ?GlyphMetric {
        if (cp >= ascii_first and cp <= ascii_last) {
            const g = self.ascii[cp - ascii_first];
            return if (g.present) g else null;
        }
        if (self.extra.len == 0) return null;
        var lo: usize = 0;
        var hi: usize = self.extra.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            const cur = self.extra[mid].codepoint;
            if (cur == cp) {
                return if (self.extra[mid].present) self.extra[mid] else null;
            } else if (cur < cp) {
                lo = mid + 1;
            } else {
                hi = mid;
            }
        }
        return null;
    }

    fn resolveGlyph(self: *const FontAtlas, cp: u21) ?GlyphMetric {
        if (self.lookupGlyph(cp)) |g| return g;
        if (cp != '?') {
            if (self.lookupGlyph('?')) |q| return q;
        }
        return null;
    }

    /// Pure-Zig UTF-8 text measurement matching glyph quad emission 1:1.
    pub fn measureText(self: *const FontAtlas, text: []const u8, font_size: f32, letter_spacing: f32) Dimensions {
        const size = if (font_size > 0.0) font_size else self.base_size;
        const scale = size / self.base_size;
        const line_h = self.line_height * scale;
        if (text.len == 0) {
            return .{ .width = 0.0, .height = line_h };
        }

        var max_width: f32 = 0.0;
        var cur_width: f32 = 0.0;
        var lines: u32 = 1;
        var glyphs_on_line: u32 = 0;

        var i: usize = 0;
        while (i < text.len) {
            const decoded = decodeNextCodepoint(text, i);
            i = decoded.next_index;

            if (decoded.codepoint == '\r') continue;
            if (decoded.codepoint == '\n') {
                max_width = @max(max_width, cur_width);
                cur_width = 0.0;
                glyphs_on_line = 0;
                lines += 1;
                continue;
            }

            if (glyphs_on_line > 0) {
                cur_width += letter_spacing;
            }
            const adv = if (self.resolveGlyph(decoded.codepoint)) |g|
                g.effectiveAdvance()
            else
                self.fallback_advance;
            cur_width += adv * scale;
            glyphs_on_line += 1;
        }

        max_width = @max(max_width, cur_width);
        return .{
            .width = max_width,
            .height = line_h * @as(f32, @floatFromInt(lines)),
        };
    }

    /// Emit textured glyph quads for a UTF-8 string into `verts`/`indices`.
    /// Snaps the origin to whole pixels so native-size font atlases stay crisp.
    /// Returns the number of visible glyph quads emitted.
    pub fn emitQuads(
        self: *const FontAtlas,
        allocator: std.mem.Allocator,
        verts: *std.ArrayListUnmanaged(Vertex2D),
        indices: *std.ArrayListUnmanaged(u32),
        text: []const u8,
        pos: ScreenPos,
        font_size: f32,
        letter_spacing: f32,
        color: Color,
    ) !u32 {
        if (text.len == 0 or color.a == 0) return 0;
        const size = if (font_size > 0.0) font_size else self.base_size;
        const scale = size / self.base_size;
        const line_h = self.line_height * scale;

        const origin_x = @round(pos.x);
        const origin_y = @round(pos.y);
        var pen_x: f32 = 0.0;
        var pen_y: f32 = 0.0;
        var glyphs_on_line: u32 = 0;
        var emitted: u32 = 0;

        var i: usize = 0;
        while (i < text.len) {
            const decoded = decodeNextCodepoint(text, i);
            i = decoded.next_index;

            if (decoded.codepoint == '\r') continue;
            if (decoded.codepoint == '\n') {
                pen_x = 0.0;
                pen_y += line_h;
                glyphs_on_line = 0;
                continue;
            }

            if (glyphs_on_line > 0) {
                pen_x += letter_spacing;
            }

            if (self.resolveGlyph(decoded.codepoint)) |g| {
                if (g.width > 0.0 and g.height > 0.0) {
                    const dest: Rect = .{
                        .x = origin_x + pen_x + g.offset_x * scale,
                        .y = origin_y + pen_y + g.offset_y * scale,
                        .width = g.width * scale,
                        .height = g.height * scale,
                    };
                    try tess.pushTexturedQuad(allocator, verts, indices, dest, g.uv, color);
                    emitted += 1;
                }
                pen_x += g.effectiveAdvance() * scale;
            } else {
                pen_x += self.fallback_advance * scale;
            }
            glyphs_on_line += 1;
        }

        return emitted;
    }
};

const DecodedCodepoint = struct {
    codepoint: u21,
    next_index: usize,
};

fn decodeNextCodepoint(bytes: []const u8, index: usize) DecodedCodepoint {
    const seq_len = std.unicode.utf8ByteSequenceLength(bytes[index]) catch {
        return .{ .codepoint = '?', .next_index = index + 1 };
    };
    if (index + seq_len > bytes.len) {
        return .{ .codepoint = '?', .next_index = bytes.len };
    }
    const cp = std.unicode.utf8Decode(bytes[index .. index + seq_len]) catch {
        return .{ .codepoint = '?', .next_index = index + 1 };
    };
    return .{ .codepoint = cp, .next_index = index + seq_len };
}

test "FontAtlas measures and emits quads for ASCII, UTF-8 punctuation, and empty strings" {
    const allocator = std.testing.allocator;
    var atlas = try FontAtlas.initMonospace(allocator, @fromBackingInt(@intCast(7)), 16.0, 9.0);
    defer atlas.deinit(allocator);

    // Empty string
    const empty_dim = atlas.measureText("", 16.0, 0.0);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), empty_dim.width, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 16.0), empty_dim.height, 1e-5);

    // ASCII string with space ("A B" -> 3 chars * 9px = 27px, 2 visible quads)
    const ascii_dim = atlas.measureText("A B", 16.0, 0.0);
    try std.testing.expectApproxEqAbs(@as(f32, 27.0), ascii_dim.width, 1e-5);

    var verts: std.ArrayListUnmanaged(Vertex2D) = .empty;
    defer verts.deinit(allocator);
    var indices: std.ArrayListUnmanaged(u32) = .empty;
    defer indices.deinit(allocator);

    const emitted_ascii = try atlas.emitQuads(allocator, &verts, &indices, "A B", .{ .x = 10.4, .y = 20.6 }, 16.0, 0.0, Color.white);
    try std.testing.expectEqual(@as(u32, 2), emitted_ascii);
    try std.testing.expectEqual(@as(usize, 8), verts.items.len);
    try std.testing.expectEqual(@as(usize, 12), indices.items.len);
    // Origin snapped to whole pixels: round(10.4) = 10
    try std.testing.expectApproxEqAbs(@as(f32, 10.0), verts.items[0].x, 1e-5);

    // UTF-8 typographic punctuation (em dash, bullet, angle quotes)
    const utf8_text = "‹A — B • C›";
    const utf8_dim = atlas.measureText(utf8_text, 16.0, 1.0);
    // 11 codepoints: 11 * 9 + 10 * 1 = 109
    try std.testing.expectApproxEqAbs(@as(f32, 109.0), utf8_dim.width, 1e-5);

    verts.clearRetainingCapacity();
    indices.clearRetainingCapacity();
    const emitted_utf8 = try atlas.emitQuads(allocator, &verts, &indices, utf8_text, .{ .x = 0, .y = 0 }, 16.0, 1.0, Color.white);
    // 11 codepoints minus 4 spaces = 7 visible glyph quads
    try std.testing.expectEqual(@as(u32, 7), emitted_utf8);
    try std.testing.expectEqual(@as(usize, 7 * 4), verts.items.len);
    try std.testing.expectEqual(@as(usize, 7 * 6), indices.items.len);
}
