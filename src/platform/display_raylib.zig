//! Raylib desktop window mode, monitor query, and display resolution synchronization.
//!
//! Isolates all Raylib window/monitor API calls behind a cohesive `DisplayManager`
//! so `src/ui/display.zig` stays strictly platform-free and unit-testable.
const std = @import("std");
const clay = @import("clay");
const rl = @import("c.zig").rl;
const ui_display = @import("../ui/display.zig");

pub const WindowMode = ui_display.WindowMode;
pub const Resolution = ui_display.Resolution;
pub const DisplayConfig = ui_display.DisplayConfig;

// Raylib's bundled desktop GLFW owns the current context. Use its public APIs
// where Raylib exposes only optimistic window sizes or cached motion events.
const GLFWwindow = opaque {};
extern fn glfwGetPlatform() c_int;
const GLFW_PLATFORM_WAYLAND = 0x00060003;
extern fn glfwGetCurrentContext() *GLFWwindow;
extern fn glfwSetWindowSize(window: *GLFWwindow, width: c_int, height: c_int) void;
extern fn glfwGetCursorPos(window: *GLFWwindow, x: *f64, y: *f64) void;

pub const MonitorInfo = struct {
    width: u32 = ui_display.DEFAULT_WINDOW_WIDTH,
    height: u32 = ui_display.DEFAULT_WINDOW_HEIGHT,
    dpi_scale: f32 = 1.0,
};

/// Per-frame physical window surface dimensions, monitor bounds, filtered standard
/// resolutions, and resolved logical UI display metrics.
pub const FrameSurface = struct {
    width: u32,
    height: u32,
    mode: WindowMode,
    pointer: clay.Vector2,
    monitor: MonitorInfo,
    metrics: ui_display.DisplayMetrics,
    avail_res_buf: [ui_display.STANDARD_RESOLUTIONS.len]ui_display.Resolution = undefined,
    avail_res_len: usize = 0,

    pub fn screenWidthF32(self: *const FrameSurface) f32 {
        return @floatFromInt(self.width);
    }

    pub fn screenHeightF32(self: *const FrameSurface) f32 {
        return @floatFromInt(self.height);
    }

    pub fn availableResolutions(self: *const FrameSurface) []const ui_display.Resolution {
        return self.avail_res_buf[0..self.avail_res_len];
    }

    pub fn monitorResolution(self: *const FrameSurface) Resolution {
        return .{ .width = self.monitor.width, .height = self.monitor.height };
    }
};

pub const WindowOptions = struct {
    width: u32 = ui_display.DEFAULT_WINDOW_WIDTH,
    height: u32 = ui_display.DEFAULT_WINDOW_HEIGHT,
    title: [:0]const u8 = "Gravity Sniper",
    target_fps: ?u32 = 60,
    resizable: bool = true,
    msaa_4x: bool = true,
    hidden: bool = false,
};

/// Opens a Raylib window with the requested hints, verifies readiness, and disables
/// Raylib's default ESC-to-quit key so Escape cleanly drives Pause / Back navigation.
pub fn openWindow(opts: WindowOptions) error{WindowInitFailed}!void {
    // Leave FLAG_WINDOW_HIGHDPI off. Raylib then uses an identity screen
    // matrix and GLFW window coordinates are framebuffer pixels. Clay owns
    // the sole UI scale, including the inverse transform for hit testing.
    var flags: c_uint = 0;
    if (opts.msaa_4x) flags |= rl.FLAG_MSAA_4X_HINT;
    if (opts.hidden) {
        flags |= rl.FLAG_WINDOW_HIDDEN;
    } else if (opts.resizable) {
        flags |= rl.FLAG_WINDOW_RESIZABLE;
    }
    rl.SetConfigFlags(flags);
    rl.InitWindow(@intCast(@max(opts.width, 1)), @intCast(@max(opts.height, 1)), opts.title.ptr);
    if (!rl.IsWindowReady()) {
        return error.WindowInitFailed;
    }
    rl.SetExitKey(rl.KEY_NULL);
    if (opts.target_fps) |fps| {
        rl.SetTargetFPS(@intCast(@max(fps, 1)));
    }
}

pub fn closeWindow() void {
    if (rl.IsWindowReady()) rl.CloseWindow();
}

pub fn shouldClose() bool {
    return rl.WindowShouldClose();
}

pub fn frameTime() f32 {
    return rl.GetFrameTime();
}

pub fn wallTime() f64 {
    return rl.GetTime();
}

pub fn currentFps() i32 {
    return rl.GetFPS();
}

fn windowMode() WindowMode {
    if (rl.IsWindowFullscreen()) return .fullscreen;
    if (rl.IsWindowState(rl.FLAG_BORDERLESS_WINDOWED_MODE)) return .borderless;
    return .windowed;
}

const WindowState = struct {
    render: Resolution,
    mode: WindowMode,
    pointer: clay.Vector2 = .{ .x = 0, .y = 0 },
};

fn resolveSurface(cfg: DisplayConfig, window: WindowState, mon: MonitorInfo) FrameSurface {
    const render = window.render;
    var out: FrameSurface = .{
        .width = render.width,
        .height = render.height,
        .mode = window.mode,
        .pointer = window.pointer,
        .monitor = mon,
        .metrics = ui_display.resolveDisplayMetrics(render.width, render.height, mon.dpi_scale, cfg),
    };
    out.avail_res_len = ui_display.filterResolutionsForMonitor(mon.width, mon.height, &out.avail_res_buf).len;
    return out;
}

/// Queries the active monitor's native dimensions and OS DPI scale factor.
fn queryCurrentMonitor() MonitorInfo {
    // Wayland has no global window coordinates. Raylib's position-based
    // GetCurrentMonitor falls back to the primary output there.
    const mon = if (glfwGetPlatform() == GLFW_PLATFORM_WAYLAND) 0 else rl.GetCurrentMonitor();
    const mw = rl.GetMonitorWidth(mon);
    const mh = rl.GetMonitorHeight(mon);
    const dpi = rl.GetWindowScaleDPI();
    const raw_dpi = @max(dpi.x, dpi.y);
    const safe_dpi: f32 = if (std.math.isFinite(raw_dpi) and raw_dpi >= 0.5 and raw_dpi <= 6.0)
        raw_dpi
    else
        1.0;
    return .{
        .width = if (mw > 0) @intCast(mw) else ui_display.DEFAULT_WINDOW_WIDTH,
        .height = if (mh > 0) @intCast(mh) else ui_display.DEFAULT_WINDOW_HEIGHT,
        .dpi_scale = safe_dpi,
    };
}

/// Pure helper clamping a requested resolution safely within monitor bounds.
pub fn clampResolutionToMonitor(requested: Resolution, monitor_w: u32, monitor_h: u32) Resolution {
    return requested.clampedToMonitor(monitor_w, monitor_h);
}

fn requestSize(res: Resolution) void {
    // Raylib SetWindowSize writes CORE.Window.screen before calling GLFW.
    // Submit the same request without that write so only a real framebuffer
    // callback changes Raylib's screen size, even on a tiling WM.
    glfwSetWindowSize(glfwGetCurrentContext(), @intCast(res.width), @intCast(res.height));
}

fn resizeWindowed(resolution: Resolution) void {
    const can_position = glfwGetPlatform() != GLFW_PLATFORM_WAYLAND;
    const mon = if (can_position) rl.GetCurrentMonitor() else 0;
    const mw = @max(rl.GetMonitorWidth(mon), 0);
    const mh = @max(rl.GetMonitorHeight(mon), 0);
    const res = clampResolutionToMonitor(resolution, @intCast(mw), @intCast(mh));
    // COSMIC can coalesce a subsequent move with the OLD window
    // dimensions. Position first so the size request wins.
    if (can_position and mw > 0 and mh > 0) {
        const pos = rl.GetMonitorPosition(mon);
        rl.SetWindowPosition(
            @as(c_int, @intFromFloat(pos.x)) + @divTrunc(mw - @as(c_int, @intCast(res.width)), 2),
            @as(c_int, @intFromFloat(pos.y)) + @divTrunc(mh - @as(c_int, @intCast(res.height)), 2),
        );
    }
    requestSize(res);
}

pub const DisplayManager = struct {
    last_windowed_res: Resolution = Resolution.default,
    fullscreen_native: bool = false,
    // GetMonitorWidth/Height report the selected video mode in exclusive
    // fullscreen. Keep the original bounds so larger presets remain available.
    exclusive_monitor: ?MonitorInfo = null,
    restore_polls: u8 = 0,

    pub fn init(initial_cfg: DisplayConfig, env: ?*const std.process.Environ.Map) DisplayManager {
        // A Wayland compositor owns the video mode, including for XWayland
        // clients. Avoid XRandR mode emulation on that path.
        const wayland = if (@import("builtin").os.tag == .linux and env != null)
            std.mem.eql(u8, env.?.get("XDG_SESSION_TYPE") orelse "", "wayland") or
                env.?.get("WAYLAND_DISPLAY") != null
        else
            false;
        return .{
            .last_windowed_res = initial_cfg.window_resolution,
            .fullscreen_native = wayland,
        };
    }

    /// Sample between frames, outside BeginTextureMode. GetRender* matches the
    /// viewport and scissors even when a requested window size never takes effect.
    pub fn queryFrameSurface(self: *const DisplayManager, cfg: DisplayConfig) FrameSurface {
        const width = rl.GetRenderWidth();
        const height = rl.GetRenderHeight();
        // Moving/resizing under a stationary pointer need not deliver a motion
        // event. Sample once in the new client area for both the editor and UI.
        var x: f64 = 0;
        var y: f64 = 0;
        glfwGetCursorPos(glfwGetCurrentContext(), &x, &y);
        return resolveSurface(cfg, .{
            .render = .{ .width = @intCast(@max(width, 1)), .height = @intCast(@max(height, 1)) },
            .mode = windowMode(),
            .pointer = .{ .x = @floatCast(x), .y = @floatCast(y) },
        }, self.exclusive_monitor orelse queryCurrentMonitor());
    }

    /// Returns true while applying a change. Wait for EndDrawing to poll
    /// events before reconciling settings, even for a rejected resize.
    pub fn updateWindow(self: *DisplayManager, cfg: DisplayConfig, apply: bool) bool {
        if (!apply) {
            if (self.restore_polls == 0) return false;
            self.restore_polls -= 1;
            if (self.restore_polls == 0) resizeWindowed(cfg.window_resolution);
            return true;
        }
        // A new request (including Revert) supersedes any pending restore.
        self.restore_polls = 0;
        const current = windowMode();
        if (current != cfg.window_mode) switch (current) {
            .fullscreen => {
                rl.ToggleFullscreen();
                self.exclusive_monitor = null;
            },
            .borderless => rl.ToggleBorderlessWindowed(),
            .windowed => {},
        };

        switch (cfg.window_mode) {
            .windowed => {
                const maximized = rl.IsWindowMaximized();
                if (maximized) rl.RestoreWindow();
                // COSMIC can send the old restored bounds after the first
                // poll. Give it a short, bounded settling period, then make
                // exactly one size request. Never fight a tiling WM.
                if (current != .windowed or maximized) {
                    self.restore_polls = 3;
                } else resizeWindowed(cfg.window_resolution);
            },
            .borderless => {
                if (current != .borderless) rl.ToggleBorderlessWindowed();
            },
            .fullscreen => {
                // ToggleFullscreen always enters at the current monitor mode.
                if (current != .fullscreen) {
                    if (!self.fullscreen_native) self.exclusive_monitor = queryCurrentMonitor();
                    rl.ToggleFullscreen();
                }
                if (self.exclusive_monitor) |mon| {
                    if (rl.IsWindowFullscreen()) {
                        requestSize(cfg.window_resolution.clampedToMonitor(mon.width, mon.height));
                    } else self.exclusive_monitor = null;
                }
            },
        }
        return true;
    }

    pub fn toggleFullscreenShortcut(self: *const DisplayManager, active: *DisplayConfig, draft: *DisplayConfig) void {
        active.window_mode = if (active.window_mode == .windowed) .borderless else .windowed;
        active.window_resolution = self.last_windowed_res;
        draft.* = active.*;
    }

    /// Observe every frame, including when the WM rejects a request without
    /// sending a resize event. Keep sees the actual size, while Revert and F11
    /// retain the last committed windowed bounds throughout the trial.
    pub fn syncFromWindow(
        self: *DisplayManager,
        surface: *const FrameSurface,
        active: *DisplayConfig,
        draft: *DisplayConfig,
        confirming: bool,
    ) bool {
        const previous = active.*;
        active.window_mode = surface.mode;
        if (surface.mode.usesNativeResolution(self.fullscreen_native)) {
            active.window_resolution = self.last_windowed_res;
        } else if (surface.width >= ui_display.MIN_WINDOW_WIDTH and surface.height >= ui_display.MIN_WINDOW_HEIGHT) {
            active.window_resolution = .{ .width = surface.width, .height = surface.height };
            if (surface.mode == .windowed and !confirming) self.last_windowed_res = active.window_resolution;
        }
        if (draft.window_mode == previous.window_mode) draft.window_mode = active.window_mode;
        if (draft.window_resolution.eql(previous.window_resolution)) draft.window_resolution = active.window_resolution;
        return !confirming and !active.modeOrResolutionEql(previous);
    }
};

const testing = std.testing;

test "clampResolutionToMonitor enforces safe floor and monitor ceiling" {
    const c1 = clampResolutionToMonitor(.{ .width = 3840, .height = 2160 }, 1920, 1080);
    try testing.expect(c1.eql(.{ .width = 1920, .height = 1080 }));

    const c2 = clampResolutionToMonitor(.{ .width = 320, .height = 200 }, 1920, 1080);
    try testing.expect(c2.eql(.{ .width = 640, .height = 480 }));

    const c3 = clampResolutionToMonitor(.{ .width = 1600, .height = 900 }, 2560, 1440);
    try testing.expect(c3.eql(.{ .width = 1600, .height = 900 }));
}

test "render size drives layout and pointer scale independently of the requested resolution" {
    const pointer: clay.Vector2 = .{ .x = 960, .y = 540 };
    const actual: Resolution = .{ .width = 1920, .height = 1080 };
    for (WindowMode.all) |mode| {
        for ([_]f32{ 1.0, 2.0 }) |dpi| {
            const surface = resolveSurface(.{ .window_mode = mode }, .{ .render = actual, .mode = mode, .pointer = pointer }, .{ .dpi_scale = dpi });
            const metrics = surface.metrics;
            try testing.expectEqual(actual.width, metrics.surface_width);
            try testing.expectEqual(actual.height, metrics.surface_height);
            try testing.expectEqual(metrics.logical_width / 2, surface.pointer.x / metrics.effective_ui_scale);
            try testing.expectEqual(metrics.logical_height / 2, surface.pointer.y / metrics.effective_ui_scale);
        }
    }
}

test "rejected, delayed and constrained window sizes reconcile without a resize event or losing a draft" {
    var mgr = DisplayManager.init(.{}, null);
    const requested: Resolution = .{ .width = 1600, .height = 900 };
    var active: DisplayConfig = .{ .window_resolution = requested };
    var draft = active;
    const original = resolveSurface(active, .{ .render = .default, .mode = .windowed }, .{});
    try testing.expect(!mgr.syncFromWindow(&original, &active, &draft, true));
    try testing.expect(active.window_resolution.eql(.default));
    try testing.expect(active.eql(draft));

    const rounded: Resolution = .{ .width = 1601, .height = 900 };
    const adjusted = resolveSurface(active, .{ .render = rounded, .mode = .windowed }, .{});
    try testing.expect(!mgr.syncFromWindow(&adjusted, &active, &draft, true));
    try testing.expect(active.window_resolution.eql(rounded));
    try testing.expect(active.eql(draft));
    try testing.expect(mgr.last_windowed_res.eql(.default));

    // Keep marks settings dirty in the shell. The next observation commits
    // shortcut restore bounds without another write.
    try testing.expect(!mgr.syncFromWindow(&adjusted, &active, &draft, false));
    try testing.expect(mgr.last_windowed_res.eql(rounded));
    draft.window_resolution = requested;
    try testing.expect(mgr.syncFromWindow(&original, &active, &draft, false));
    try testing.expect(draft.window_resolution.eql(requested));
    try testing.expect(active.window_resolution.eql(.default));
}

test "native modes preserve the windowed size through shortcuts and rejected mode changes" {
    var mgr: DisplayManager = .{ .fullscreen_native = true };
    var active: DisplayConfig = .{};
    var draft = active;
    const native: Resolution = .{ .width = 3840, .height = 2160 };
    mgr.toggleFullscreenShortcut(&active, &draft);
    try testing.expectEqual(WindowMode.borderless, active.window_mode);
    for ([_]WindowMode{ .borderless, .fullscreen }) |mode| {
        const surface = resolveSurface(active, .{ .render = native, .mode = mode }, .{});
        _ = mgr.syncFromWindow(&surface, &active, &draft, true);
        try testing.expectEqual(mode, active.window_mode);
        try testing.expect(active.window_resolution.eql(.default));
        try testing.expect(draft.eql(active));
    }
    mgr.toggleFullscreenShortcut(&active, &draft);
    try testing.expect(active.eql(.{}));
    try testing.expect(draft.eql(active));

    mgr.fullscreen_native = false;
    const exclusive = resolveSurface(active, .{ .render = native, .mode = .fullscreen }, .{});
    try testing.expect(mgr.syncFromWindow(&exclusive, &active, &draft, false));
    try testing.expect(active.window_resolution.eql(native));
    try testing.expect(mgr.last_windowed_res.eql(.default));
}

test "Wayland and XWayland sessions leave fullscreen resolution to the compositor" {
    if (@import("builtin").os.tag != .linux) return error.SkipZigTest;
    var env = std.process.Environ.Map.init(testing.allocator);
    defer env.deinit();
    try env.put("XDG_SESSION_TYPE", "x11");
    try testing.expect(!DisplayManager.init(.{}, &env).fullscreen_native);
    try env.put("XDG_SESSION_TYPE", "wayland");
    try testing.expect(DisplayManager.init(.{}, &env).fullscreen_native);
    env.clearRetainingCapacity();
    try env.put("WAYLAND_DISPLAY", "wayland-1");
    try testing.expect(DisplayManager.init(.{}, &env).fullscreen_native);
}
