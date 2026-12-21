//! Raylib desktop window mode, monitor query, and display resolution synchronization.
//!
//! Isolates all Raylib window/monitor API calls behind a cohesive `DisplayManager`
//! so `src/ui/display.zig` stays strictly platform-free and unit-testable.
const std = @import("std");
const rl = @import("c.zig").rl;
const ui_display = @import("../ui/display.zig");

pub const WindowMode = ui_display.WindowMode;
pub const Resolution = ui_display.Resolution;
pub const DisplayConfig = ui_display.DisplayConfig;

pub const MonitorInfo = struct {
    width: u32 = ui_display.DEFAULT_WINDOW_WIDTH,
    height: u32 = ui_display.DEFAULT_WINDOW_HEIGHT,
    dpi_scale: f32 = 1.0,
};

/// Queries the active monitor's native dimensions and OS DPI scale factor.
pub fn queryCurrentMonitor() MonitorInfo {
    const mon = rl.GetCurrentMonitor();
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
    const min_w: u32 = 640;
    const min_h: u32 = 480;
    const max_w = if (monitor_w >= min_w) monitor_w else 7680;
    const max_h = if (monitor_h >= min_h) monitor_h else 4320;
    return .{
        .width = std.math.clamp(requested.width, min_w, max_w),
        .height = std.math.clamp(requested.height, min_h, max_h),
    };
}

pub const DisplayManager = struct {
    active_mode: WindowMode = .windowed,
    last_windowed_res: Resolution = Resolution.default,

    pub fn init(initial_cfg: DisplayConfig) DisplayManager {
        return .{
            .active_mode = .windowed,
            .last_windowed_res = initial_cfg.window_resolution,
        };
    }

    /// Transitions the Raylib desktop window cleanly into `cfg.window_mode` and `cfg.window_resolution`.
    /// Always leaves any prior fullscreen or borderless state before entering the new mode so
    /// cross-platform GLFW/Raylib window flags never conflict.
    pub fn applyConfig(self: *DisplayManager, cfg: DisplayConfig) void {
        const mon = rl.GetCurrentMonitor();
        const mw_raw = rl.GetMonitorWidth(mon);
        const mh_raw = rl.GetMonitorHeight(mon);
        const mon_w: u32 = if (mw_raw > 0) @intCast(mw_raw) else 0;
        const mon_h: u32 = if (mh_raw > 0) @intCast(mh_raw) else 0;

        // 1. Exit any active fullscreen/borderless mode if switching away from it.
        if (cfg.window_mode != .fullscreen and rl.IsWindowFullscreen()) {
            rl.ToggleFullscreen();
        }
        if (cfg.window_mode != .borderless and rl.IsWindowState(rl.FLAG_BORDERLESS_WINDOWED_MODE)) {
            rl.ToggleBorderlessWindowed();
        }

        // 2. Apply target mode.
        switch (cfg.window_mode) {
            .windowed => {
                const clamped = clampResolutionToMonitor(cfg.window_resolution, mon_w, mon_h);
                self.last_windowed_res = clamped;
                rl.SetWindowSize(@intCast(clamped.width), @intCast(clamped.height));
                if (mon_w > 0 and mon_h > 0) {
                    const mpos = rl.GetMonitorPosition(mon);
                    const wx: c_int = @as(c_int, @intFromFloat(mpos.x)) + @divTrunc(@as(c_int, @intCast(mon_w)) - @as(c_int, @intCast(clamped.width)), 2);
                    const wy: c_int = @as(c_int, @intFromFloat(mpos.y)) + @divTrunc(@as(c_int, @intCast(mon_h)) - @as(c_int, @intCast(clamped.height)), 2);
                    rl.SetWindowPosition(wx, wy);
                }
            },
            .borderless => {
                if (!rl.IsWindowState(rl.FLAG_BORDERLESS_WINDOWED_MODE)) {
                    rl.ToggleBorderlessWindowed();
                }
            },
            .fullscreen => {
                const clamped = clampResolutionToMonitor(cfg.window_resolution, mon_w, mon_h);
                rl.SetWindowSize(@intCast(clamped.width), @intCast(clamped.height));
                if (!rl.IsWindowFullscreen()) {
                    rl.ToggleFullscreen();
                }
            },
        }

        self.active_mode = cfg.window_mode;
    }

    /// Handles `F11` / `Alt+Enter` fullscreen toggle, syncing both active config and draft.
    pub fn toggleFullscreenShortcut(
        self: *DisplayManager,
        active_cfg: *DisplayConfig,
        draft_cfg: *DisplayConfig,
    ) void {
        const next_mode: WindowMode = if (active_cfg.window_mode == .windowed) .borderless else .windowed;
        active_cfg.window_mode = next_mode;
        draft_cfg.window_mode = next_mode;
        if (next_mode == .windowed) {
            active_cfg.window_resolution = self.last_windowed_res;
            draft_cfg.window_resolution = self.last_windowed_res;
        }
        self.applyConfig(active_cfg.*);
    }

    /// Synchronizes manual user window-border resizes back into `DisplayConfig` while in Windowed mode.
    pub fn syncFromWindow(
        self: *DisplayManager,
        active_cfg: *DisplayConfig,
        draft_cfg: *DisplayConfig,
        confirm_active: bool,
    ) void {
        if (confirm_active) return;
        if (active_cfg.window_mode != .windowed) return;
        if (!rl.IsWindowResized()) return;

        const w = rl.GetScreenWidth();
        const h = rl.GetScreenHeight();
        if (w < 640 or h < 480) return;

        const res: Resolution = .{ .width = @intCast(w), .height = @intCast(h) };
        const draft_matched = draft_cfg.window_resolution.eql(active_cfg.window_resolution);
        self.last_windowed_res = res;
        active_cfg.window_resolution = res;
        if (draft_matched) {
            draft_cfg.window_resolution = res;
        }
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
