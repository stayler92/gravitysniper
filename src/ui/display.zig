//! Pure-Zig display configuration, resolution presets, logical UI scaling policy,
//! and human-readable settings serialization (zero Raylib or platform imports).
const std = @import("std");

/// Default windowed desktop dimensions on first launch or fallback.
pub const DEFAULT_WINDOW_WIDTH: u32 = 1280;
pub const DEFAULT_WINDOW_HEIGHT: u32 = 800;

/// Safe minimum and maximum desktop window / render-surface bounds.
pub const MIN_WINDOW_WIDTH: u32 = 640;
pub const MIN_WINDOW_HEIGHT: u32 = 480;
pub const MAX_WINDOW_WIDTH: u32 = 7680;
pub const MAX_WINDOW_HEIGHT: u32 = 4320;

/// Minimum logical UI canvas dimensions guaranteed by `resolveDisplayMetrics`.
/// Prevents high UI scale presets (such as 250%) from clipping cards or HUD bars on small windows.
pub const MIN_LOGICAL_UI_WIDTH: f32 = 960.0;
pub const MIN_LOGICAL_UI_HEIGHT: f32 = 540.0;

/// Reference vertical resolution for `Auto` UI scaling (~100% at 720-900p, 125% at 1080p,
/// 150% at 1440p, 250% at 2160p).
pub const AUTO_SCALE_BASE_HEIGHT: f32 = 900.0;

/// Duration (seconds) before unconfirmed window mode / display resolution changes auto-revert.
pub const CONFIRM_REVERT_SECONDS: f32 = 10.0;

pub const WindowMode = enum {
    windowed,
    borderless,
    fullscreen,

    pub const all = [_]WindowMode{ .windowed, .borderless, .fullscreen };

    pub fn usesNativeResolution(self: WindowMode, fullscreen_native: bool) bool {
        return self == .borderless or (self == .fullscreen and fullscreen_native);
    }

    pub fn label(self: WindowMode) []const u8 {
        return switch (self) {
            .windowed => "Windowed",
            .borderless => "Borderless",
            .fullscreen => "Fullscreen",
        };
    }

    pub fn asKey(self: WindowMode) []const u8 {
        return switch (self) {
            .windowed => "windowed",
            .borderless => "borderless",
            .fullscreen => "fullscreen",
        };
    }

    pub fn parse(text: []const u8) ?WindowMode {
        if (std.ascii.eqlIgnoreCase(text, "windowed")) return .windowed;
        if (std.ascii.eqlIgnoreCase(text, "borderless")) return .borderless;
        if (std.ascii.eqlIgnoreCase(text, "fullscreen")) return .fullscreen;
        return null;
    }
};

pub const Resolution = struct {
    width: u32,
    height: u32,

    pub const default: Resolution = .{
        .width = DEFAULT_WINDOW_WIDTH,
        .height = DEFAULT_WINDOW_HEIGHT,
    };

    pub fn eql(a: Resolution, b: Resolution) bool {
        return a.width == b.width and a.height == b.height;
    }

    pub fn fitsWithin(self: Resolution, max_w: u32, max_h: u32) bool {
        if (max_w == 0 or max_h == 0) return true;
        return self.width <= max_w and self.height <= max_h;
    }

    pub fn clamped(self: Resolution) Resolution {
        return .{
            .width = std.math.clamp(self.width, MIN_WINDOW_WIDTH, MAX_WINDOW_WIDTH),
            .height = std.math.clamp(self.height, MIN_WINDOW_HEIGHT, MAX_WINDOW_HEIGHT),
        };
    }

    pub fn clampedToMonitor(self: Resolution, monitor_w: u32, monitor_h: u32) Resolution {
        const max_w = if (monitor_w >= MIN_WINDOW_WIDTH) @min(monitor_w, MAX_WINDOW_WIDTH) else MAX_WINDOW_WIDTH;
        const max_h = if (monitor_h >= MIN_WINDOW_HEIGHT) @min(monitor_h, MAX_WINDOW_HEIGHT) else MAX_WINDOW_HEIGHT;
        return .{
            .width = std.math.clamp(self.width, MIN_WINDOW_WIDTH, max_w),
            .height = std.math.clamp(self.height, MIN_WINDOW_HEIGHT, max_h),
        };
    }

    pub fn formatBuf(self: Resolution, buf: []u8) []const u8 {
        return std.fmt.bufPrint(buf, "{d}x{d}", .{ self.width, self.height }) catch "1280x800";
    }
};

pub const STANDARD_RESOLUTIONS = [_]Resolution{
    .{ .width = 1280, .height = 720 },
    .{ .width = 1280, .height = 800 },
    .{ .width = 1600, .height = 900 },
    .{ .width = 1920, .height = 1080 },
    .{ .width = 2560, .height = 1440 },
    .{ .width = 3840, .height = 2160 },
};

/// Returns all standard resolutions that fit inside `(monitor_w, monitor_h)`.
/// Always yields at least one valid entry even when monitor dimensions are unknown (`0`).
pub fn filterResolutionsForMonitor(
    monitor_w: u32,
    monitor_h: u32,
    out: *[STANDARD_RESOLUTIONS.len]Resolution,
) []const Resolution {
    var count: usize = 0;
    for (STANDARD_RESOLUTIONS) |res| {
        if (res.fitsWithin(monitor_w, monitor_h)) {
            out[count] = res;
            count += 1;
        }
    }
    if (count == 0) {
        out[0] = .{
            .width = if (monitor_w > 0) @max(monitor_w, MIN_WINDOW_WIDTH) else DEFAULT_WINDOW_WIDTH,
            .height = if (monitor_h > 0) @max(monitor_h, MIN_WINDOW_HEIGHT) else DEFAULT_WINDOW_HEIGHT,
        };
        count = 1;
    }
    return out[0..count];
}

/// Finds the index of `target` in `list`, or the nearest resolution by pixel count if absent.
pub fn findOrNearestResolutionIndex(list: []const Resolution, target: Resolution) usize {
    if (list.len == 0) return 0;
    for (list, 0..) |r, idx| {
        if (r.eql(target)) return idx;
    }
    var best_idx: usize = 0;
    var best_err: u64 = std.math.maxInt(u64);
    const tw: i64 = @intCast(target.width);
    const th: i64 = @intCast(target.height);
    for (list, 0..) |r, idx| {
        const dw = @as(i64, @intCast(r.width)) - tw;
        const dh = @as(i64, @intCast(r.height)) - th;
        const err: u64 = @abs(dw) + @abs(dh);
        if (err < best_err) {
            best_err = err;
            best_idx = idx;
        }
    }
    return best_idx;
}

/// Internal offscreen playfield render scale (`.scene` target) relative to the physical playfield slot.
pub const RenderScale = enum {
    p50,
    p75,
    p100,
    p125,
    p150,
    p200,

    pub const all = [_]RenderScale{
        .p50,
        .p75,
        .p100,
        .p125,
        .p150,
        .p200,
    };

    pub fn label(self: RenderScale) []const u8 {
        return switch (self) {
            .p50 => "50%",
            .p75 => "75%",
            .p100 => "100% (Native)",
            .p125 => "125%",
            .p150 => "150%",
            .p200 => "200%",
        };
    }

    pub fn factor(self: RenderScale) f32 {
        return switch (self) {
            .p50 => 0.50,
            .p75 => 0.75,
            .p100 => 1.00,
            .p125 => 1.25,
            .p150 => 1.50,
            .p200 => 2.00,
        };
    }

    pub fn asKey(self: RenderScale) []const u8 {
        return switch (self) {
            .p50 => "50",
            .p75 => "75",
            .p100 => "100",
            .p125 => "125",
            .p150 => "150",
            .p200 => "200",
        };
    }

    pub fn parse(text: []const u8) ?RenderScale {
        if (std.mem.eql(u8, text, "50") or std.mem.eql(u8, text, "50%")) return .p50;
        if (std.mem.eql(u8, text, "75") or std.mem.eql(u8, text, "75%")) return .p75;
        if (std.ascii.eqlIgnoreCase(text, "native") or std.mem.eql(u8, text, "100") or std.mem.eql(u8, text, "100%")) return .p100;
        if (std.mem.eql(u8, text, "125") or std.mem.eql(u8, text, "125%")) return .p125;
        if (std.mem.eql(u8, text, "150") or std.mem.eql(u8, text, "150%")) return .p150;
        if (std.mem.eql(u8, text, "200") or std.mem.eql(u8, text, "200%")) return .p200;
        return null;
    }

    /// Resolves the exact pixel dimensions for the `.scene` render target given the
    /// physical swapchain playfield slot size, preserving the slot's exact aspect ratio.
    pub fn resolve(self: RenderScale, slot_w: u32, slot_h: u32) Resolution {
        const sw: f32 = @floatFromInt(@max(slot_w, 1));
        const sh: f32 = @floatFromInt(@max(slot_h, 1));
        const f = self.factor();
        const rw: u32 = @intFromFloat(std.math.clamp(@round(sw * f), 1.0, @as(f32, @floatFromInt(MAX_WINDOW_WIDTH))));
        const rh: u32 = @intFromFloat(std.math.clamp(@round(sh * f), 1.0, @as(f32, @floatFromInt(MAX_WINDOW_HEIGHT))));
        return .{ .width = rw, .height = rh };
    }
};

pub const UiScalePreset = enum {
    auto,
    p100,
    p125,
    p150,
    p175,
    p200,
    p250,

    pub const all = [_]UiScalePreset{
        .auto,
        .p100,
        .p125,
        .p150,
        .p175,
        .p200,
        .p250,
    };

    pub const discrete_factors = [_]f32{ 1.0, 1.25, 1.5, 1.75, 2.0, 2.5 };

    pub fn label(self: UiScalePreset) []const u8 {
        return switch (self) {
            .auto => "Auto",
            .p100 => "100%",
            .p125 => "125%",
            .p150 => "150%",
            .p175 => "175%",
            .p200 => "200%",
            .p250 => "250%",
        };
    }

    pub fn asKey(self: UiScalePreset) []const u8 {
        return switch (self) {
            .auto => "auto",
            .p100 => "100",
            .p125 => "125",
            .p150 => "150",
            .p175 => "175",
            .p200 => "200",
            .p250 => "250",
        };
    }

    pub fn parse(text: []const u8) ?UiScalePreset {
        if (std.ascii.eqlIgnoreCase(text, "auto")) return .auto;
        if (std.mem.eql(u8, text, "100") or std.mem.eql(u8, text, "100%")) return .p100;
        if (std.mem.eql(u8, text, "125") or std.mem.eql(u8, text, "125%")) return .p125;
        if (std.mem.eql(u8, text, "150") or std.mem.eql(u8, text, "150%")) return .p150;
        if (std.mem.eql(u8, text, "175") or std.mem.eql(u8, text, "175%")) return .p175;
        if (std.mem.eql(u8, text, "200") or std.mem.eql(u8, text, "200%")) return .p200;
        if (std.mem.eql(u8, text, "250") or std.mem.eql(u8, text, "250%")) return .p250;
        return null;
    }

    pub fn explicitScale(self: UiScalePreset) ?f32 {
        return switch (self) {
            .auto => null,
            .p100 => 1.0,
            .p125 => 1.25,
            .p150 => 1.5,
            .p175 => 1.75,
            .p200 => 2.0,
            .p250 => 2.5,
        };
    }

    /// Snaps a continuous scale factor to the nearest supported discrete UI scale preset.
    pub fn nearestDiscrete(raw: f32) f32 {
        var best: f32 = discrete_factors[0];
        var best_dist: f32 = @abs(raw - best);
        for (discrete_factors[1..]) |factor| {
            const d = @abs(raw - factor);
            if (d < best_dist) {
                best_dist = d;
                best = factor;
            }
        }
        return best;
    }
};

pub const DisplayConfig = struct {
    window_mode: WindowMode = .windowed,
    window_resolution: Resolution = Resolution.default,
    render_scale: RenderScale = .p100,
    ui_scale: UiScalePreset = .auto,

    pub fn eql(a: DisplayConfig, b: DisplayConfig) bool {
        return a.window_mode == b.window_mode and
            a.window_resolution.eql(b.window_resolution) and
            a.render_scale == b.render_scale and
            a.ui_scale == b.ui_scale;
    }

    pub fn modeOrResolutionEql(a: DisplayConfig, b: DisplayConfig) bool {
        return a.window_mode == b.window_mode and a.window_resolution.eql(b.window_resolution);
    }
};

pub const DisplayMetrics = struct {
    surface_width: u32,
    surface_height: u32,
    dpi_scale: f32,
    requested_scale: f32,
    effective_ui_scale: f32,
    was_clamped: bool,
    logical_width: f32,
    logical_height: f32,

    pub fn effectivePercent(self: DisplayMetrics) u32 {
        return @intFromFloat(@round(self.effective_ui_scale * 100.0));
    }
};

/// Resolves physical swapchain dimensions, OS DPI scale, and user `DisplayConfig` into
/// logical UI canvas dimensions and an `effective_ui_scale` guaranteed to maintain at least
/// `MIN_LOGICAL_UI_WIDTH x MIN_LOGICAL_UI_HEIGHT` (`960 x 540`) logical pixels.
pub fn resolveDisplayMetrics(
    surface_w: u32,
    surface_h: u32,
    dpi_scale: f32,
    config: DisplayConfig,
) DisplayMetrics {
    const safe_w = @max(surface_w, 1);
    const safe_h = @max(surface_h, 1);
    const sw: f32 = @floatFromInt(safe_w);
    const sh: f32 = @floatFromInt(safe_h);
    const safe_dpi: f32 = if (std.math.isFinite(dpi_scale) and dpi_scale >= 0.5 and dpi_scale <= 6.0)
        dpi_scale
    else
        1.0;

    const requested: f32 = config.ui_scale.explicitScale() orelse blk: {
        const raw = @max(safe_dpi, sh / AUTO_SCALE_BASE_HEIGHT);
        break :blk UiScalePreset.nearestDiscrete(raw);
    };

    const max_safe: f32 = @max(
        @as(f32, 1.0),
        @min(sw / MIN_LOGICAL_UI_WIDTH, sh / MIN_LOGICAL_UI_HEIGHT),
    );
    const effective = std.math.clamp(requested, 1.0, max_safe);

    return .{
        .surface_width = safe_w,
        .surface_height = safe_h,
        .dpi_scale = safe_dpi,
        .requested_scale = requested,
        .effective_ui_scale = effective,
        .was_clamped = (requested - effective) > 1e-3,
        .logical_width = sw / effective,
        .logical_height = sh / effective,
    };
}

/// Computes the rounded physical pixel rasterization size for a logical UI font size at `scale`.
pub fn scaledFontPixelSize(base_size: u16, scale: f32) u16 {
    const safe_scale = if (std.math.isFinite(scale) and scale >= 0.5) scale else 1.0;
    const raw = @round(@as(f32, @floatFromInt(base_size)) * safe_scale);
    return @intFromFloat(std.math.clamp(raw, 8.0, 160.0));
}

/// Writes `DisplayConfig` key=value lines into `writer`.
pub fn serializeDisplayConfig(config: DisplayConfig, writer: anytype) !void {
    try writer.print("window_mode={s}\n", .{config.window_mode.asKey()});
    try writer.print("window_width={d}\n", .{config.window_resolution.width});
    try writer.print("window_height={d}\n", .{config.window_resolution.height});
    try writer.print("render_scale={s}\n", .{config.render_scale.asKey()});
    try writer.print("ui_scale={s}\n", .{config.ui_scale.asKey()});
}

/// Parses a single `key=value` settings line into `config`. Returns `true` if recognized.
pub fn parseDisplayLine(config: *DisplayConfig, key: []const u8, val: []const u8) bool {
    if (std.mem.eql(u8, key, "window_mode")) {
        if (WindowMode.parse(val)) |m| config.window_mode = m;
        return true;
    }
    if (std.mem.eql(u8, key, "window_width")) {
        if (std.fmt.parseInt(u32, val, 10)) |w| {
            if (w >= MIN_WINDOW_WIDTH and w <= MAX_WINDOW_WIDTH) config.window_resolution.width = w;
        } else |_| {}
        return true;
    }
    if (std.mem.eql(u8, key, "window_height")) {
        if (std.fmt.parseInt(u32, val, 10)) |h| {
            if (h >= MIN_WINDOW_HEIGHT and h <= MAX_WINDOW_HEIGHT) config.window_resolution.height = h;
        } else |_| {}
        return true;
    }
    if (std.mem.eql(u8, key, "render_scale")) {
        if (RenderScale.parse(val)) |rs| config.render_scale = rs;
        return true;
    }
    if (std.mem.eql(u8, key, "ui_scale")) {
        if (UiScalePreset.parse(val)) |sc| config.ui_scale = sc;
        return true;
    }
    return false;
}

/// Deserializes a multi-line text buffer into a `DisplayConfig`, safely ignoring
/// unrecognized or malformed lines and preserving defaults for omitted fields.
pub fn deserializeDisplayConfig(bytes: []const u8) DisplayConfig {
    var cfg: DisplayConfig = .{};
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..eq], " \t");
        const val = std.mem.trim(u8, line[eq + 1 ..], " \t");
        _ = parseDisplayLine(&cfg, key, val);
    }
    return cfg;
}

// ====================================================================
// TESTS
// ====================================================================

const testing = std.testing;

test "resolveDisplayMetrics covers 720p through 4K across Auto and 100%-250% with safety floor" {
    // Auto scaling across common monitor heights (DPI = 1.0)
    const m720 = resolveDisplayMetrics(1280, 720, 1.0, .{ .ui_scale = .auto });
    try testing.expectApproxEqAbs(@as(f32, 1.0), m720.effective_ui_scale, 1e-4);
    try testing.expect(!m720.was_clamped);

    const m800 = resolveDisplayMetrics(1280, 800, 1.0, .{ .ui_scale = .auto });
    try testing.expectApproxEqAbs(@as(f32, 1.0), m800.effective_ui_scale, 1e-4);

    const m1080 = resolveDisplayMetrics(1920, 1080, 1.0, .{ .ui_scale = .auto });
    try testing.expectApproxEqAbs(@as(f32, 1.25), m1080.effective_ui_scale, 1e-4);

    const m1440 = resolveDisplayMetrics(2560, 1440, 1.0, .{ .ui_scale = .auto });
    try testing.expectApproxEqAbs(@as(f32, 1.5), m1440.effective_ui_scale, 1e-4);

    const m4k = resolveDisplayMetrics(3840, 2160, 1.0, .{ .ui_scale = .auto });
    try testing.expectApproxEqAbs(@as(f32, 2.5), m4k.effective_ui_scale, 1e-4);

    // Explicit 250% clamps safely on 1280x800 so logical canvas never drops below 960x540
    const clamped_800 = resolveDisplayMetrics(1280, 800, 1.0, .{ .ui_scale = .p250 });
    try testing.expect(clamped_800.was_clamped);
    try testing.expect(clamped_800.logical_width >= MIN_LOGICAL_UI_WIDTH - 0.1);
    try testing.expect(clamped_800.logical_height >= MIN_LOGICAL_UI_HEIGHT - 0.1);
    try testing.expectApproxEqAbs(@as(f32, 1280.0 / 960.0), clamped_800.effective_ui_scale, 1e-4);

    // Explicit 250% applies fully on 2560x1440 and 3840x2160
    const full_1440 = resolveDisplayMetrics(2560, 1440, 1.0, .{ .ui_scale = .p250 });
    try testing.expect(!full_1440.was_clamped);
    try testing.expectApproxEqAbs(@as(f32, 2.5), full_1440.effective_ui_scale, 1e-4);

    const full_4k = resolveDisplayMetrics(3840, 2160, 1.0, .{ .ui_scale = .p250 });
    try testing.expect(!full_4k.was_clamped);
    try testing.expectApproxEqAbs(@as(f32, 2.5), full_4k.effective_ui_scale, 1e-4);

    // Auto respects HiDPI scale when higher than height heuristic
    const hidpi = resolveDisplayMetrics(1920, 1080, 2.0, .{ .ui_scale = .auto });
    try testing.expectApproxEqAbs(@as(f32, 2.0), hidpi.effective_ui_scale, 1e-4);
}

test "filterResolutionsForMonitor and RenderScale.resolve behave across monitor sizes" {
    var buf: [STANDARD_RESOLUTIONS.len]Resolution = undefined;
    const fhd = filterResolutionsForMonitor(1920, 1080, &buf);
    try testing.expectEqual(@as(usize, 4), fhd.len);
    try testing.expect(fhd[fhd.len - 1].eql(.{ .width = 1920, .height = 1080 }));

    const uhd = filterResolutionsForMonitor(3840, 2160, &buf);
    try testing.expectEqual(STANDARD_RESOLUTIONS.len, uhd.len);

    // Unknown monitor (0x0) exposes all standard presets.
    const unknown = filterResolutionsForMonitor(0, 0, &buf);
    try testing.expectEqual(STANDARD_RESOLUTIONS.len, unknown.len);

    // RenderScale resolution tracks playfield slot aspect ratio proportionally.
    try testing.expect(RenderScale.p100.resolve(1920, 990).eql(.{ .width = 1920, .height = 990 }));
    try testing.expect(RenderScale.p50.resolve(1920, 1000).eql(.{ .width = 960, .height = 500 }));
    try testing.expect(RenderScale.p150.resolve(1280, 720).eql(.{ .width = 1920, .height = 1080 }));
    try testing.expect(RenderScale.p200.resolve(1280, 720).eql(.{ .width = 2560, .height = 1440 }));
}

test "DisplayConfig serialization round-trips and ignores corrupt lines safely" {
    const cfg: DisplayConfig = .{
        .window_mode = .fullscreen,
        .window_resolution = .{ .width = 2560, .height = 1440 },
        .render_scale = .p150,
        .ui_scale = .p175,
    };

    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try serializeDisplayConfig(cfg, &out.writer);

    const parsed = deserializeDisplayConfig(out.written());
    try testing.expect(cfg.eql(parsed));

    // Corrupt / unknown / out-of-range lines safely fall back to defaults.
    const garbage =
        \\# header comment
        \\window_mode=invalid_mode
        \\window_width=12
        \\window_height=400
        \\render_scale=999%
        \\ui_scale=999%
        \\future_setting=enabled
        \\broken_line_without_equals
    ;
    const fallback = deserializeDisplayConfig(garbage);
    try testing.expect(fallback.eql(.{}));

    // Resolution.clamped enforces shared MIN/MAX window bounds consistently.
    try testing.expect((Resolution{ .width = 320, .height = 200 }).clamped().eql(.{
        .width = MIN_WINDOW_WIDTH,
        .height = MIN_WINDOW_HEIGHT,
    }));
    try testing.expect((Resolution{ .width = 9999, .height = 9999 }).clamped().eql(.{
        .width = MAX_WINDOW_WIDTH,
        .height = MAX_WINDOW_HEIGHT,
    }));
}

test "scaledFontPixelSize rounds and clamps font rasterization sizes cleanly" {
    try testing.expectEqual(@as(u16, 16), scaledFontPixelSize(16, 1.0));
    try testing.expectEqual(@as(u16, 20), scaledFontPixelSize(16, 1.25));
    try testing.expectEqual(@as(u16, 24), scaledFontPixelSize(16, 1.5));
    try testing.expectEqual(@as(u16, 40), scaledFontPixelSize(16, 2.5));
    try testing.expectEqual(@as(u16, 75), scaledFontPixelSize(30, 2.5));
}
