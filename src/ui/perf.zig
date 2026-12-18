//! Pure-Zig, zero-allocation performance telemetry collector for frame timing and
//! per-phase CPU breakdown (Sim, VFX, Clay UI, Render).
//!
//! Designed to stay 100% free of Raylib/OS dependencies so all calculations and
//! UI rendering remain headlessly testable.
const std = @import("std");

/// Number of recent frames retained in the rolling history ring buffer.
pub const HISTORY_LEN: usize = 120;

/// Frame-time budget classification shared between the Performance window KPIs
/// and `ClayUiPass` frame-time graph bars.
pub const FrameBudgetTier = enum {
    good,
    warn,
    slow,
};

pub fn frameBudgetTier(ms: f32) FrameBudgetTier {
    if (ms <= 17.2) return .good;
    if (ms <= 34.0) return .warn;
    return .slow;
}

/// One frame's raw timing measurements in milliseconds.
pub const PerfSample = struct {
    /// Wall-clock frame duration (ms), including VSync / FPS limiter sleep.
    frame_ms: f32 = 0.0,
    /// CPU time spent stepping the fixed-timestep ECS simulation (ms).
    sim_ms: f32 = 0.0,
    /// CPU time spent updating cosmetic VFX state (ms).
    vfx_ms: f32 = 0.0,
    /// CPU time spent building Clay UI layout and handling UI events (ms).
    ui_ms: f32 = 0.0,
    /// CPU time spent executing zrend passes and flushing GPU batches (ms), excluding swap wait.
    render_ms: f32 = 0.0,

    pub fn cpuTotalMs(self: PerfSample) f32 {
        return self.sim_ms + self.vfx_ms + self.ui_ms + self.render_ms;
    }
};

/// Aggregated statistics over the rolling frame history.
pub const PerfSummary = struct {
    sample_count: usize = 0,
    /// Current (most recent) frame duration in ms.
    current_frame_ms: f32 = 0.0,
    /// Rolling average frame duration in ms.
    avg_frame_ms: f32 = 0.0,
    /// Minimum frame duration in the history window (ms).
    min_frame_ms: f32 = 0.0,
    /// Maximum frame duration in the history window (ms).
    max_frame_ms: f32 = 0.0,
    /// Average FPS derived from `avg_frame_ms`.
    fps_avg: f32 = 0.0,
    /// 1% low FPS derived from the average of the slowest 1% frames in the history window.
    fps_1pct_low: f32 = 0.0,
    /// 99th-percentile (slowest 1% average) frame duration in ms.
    p99_frame_ms: f32 = 0.0,

    /// Rolling average CPU phase durations (ms) over recent frames.
    avg_sim_ms: f32 = 0.0,
    avg_vfx_ms: f32 = 0.0,
    avg_ui_ms: f32 = 0.0,
    avg_render_ms: f32 = 0.0,
    avg_cpu_ms: f32 = 0.0,
};

/// Fixed-capacity ring buffer of per-frame performance samples.
pub const PerfMetrics = struct {
    samples: [HISTORY_LEN]PerfSample = @splat(.{}),
    head: usize = 0,
    count: usize = 0,
    summary: PerfSummary = .{},

    pub fn init() PerfMetrics {
        return .{};
    }

    pub fn reset(self: *PerfMetrics) void {
        self.* = .{};
    }

    /// Records a new frame sample and refreshes rolling summary statistics.
    pub fn record(self: *PerfMetrics, raw: PerfSample) void {
        const sample = sanitizeSample(raw);
        self.samples[self.head] = sample;
        self.head = (self.head + 1) % HISTORY_LEN;
        if (self.count < HISTORY_LEN) {
            self.count += 1;
        }
        self.recomputeSummary(sample);
    }

    /// Returns the sample at chronological index `idx` where `0` is the oldest retained
    /// sample and `count - 1` is the newest.
    pub fn sampleAt(self: *const PerfMetrics, idx: usize) PerfSample {
        std.debug.assert(idx < self.count);
        const oldest = if (self.count == HISTORY_LEN) self.head else 0;
        return self.samples[(oldest + idx) % HISTORY_LEN];
    }

    /// Picks a clean, readable vertical axis ceiling (ms) for the live frame-time graph.
    pub fn graphCeilingMs(self: *const PerfMetrics) f32 {
        const peak = self.summary.max_frame_ms;
        if (peak <= 2.0) return 2.5;
        if (peak <= 3.8) return 4.167;
        if (peak <= 7.5) return 8.333;
        if (peak <= 15.0) return 16.667;
        if (peak <= 30.0) return 33.333;
        if (peak <= 46.0) return 50.0;
        return @ceil(peak / 10.0) * 10.0;
    }

    fn recomputeSummary(self: *PerfMetrics, latest: PerfSample) void {
        const n = self.count;
        if (n == 0) {
            self.summary = .{};
            return;
        }

        var sum_frame: f64 = 0.0;
        var min_frame: f32 = std.math.floatMax(f32);
        var max_frame: f32 = 0.0;
        var sorted_frames: [HISTORY_LEN]f32 = undefined;

        for (0..n) |i| {
            const s = self.sampleAt(i);
            sum_frame += s.frame_ms;
            if (s.frame_ms < min_frame) min_frame = s.frame_ms;
            if (s.frame_ms > max_frame) max_frame = s.frame_ms;
            sorted_frames[i] = s.frame_ms;
        }

        const avg_frame: f32 = @floatCast(sum_frame / @as(f64, @floatFromInt(n)));

        // Sort ascending to compute 1% low FPS from the slowest 1% of frames.
        const slice = sorted_frames[0..n];
        std.mem.sort(f32, slice, {}, std.sort.asc(f32));
        const worst_count: usize = @max(@as(usize, 1), (n + 99) / 100);
        var sum_worst: f64 = 0.0;
        for (slice[n - worst_count .. n]) |ms| {
            sum_worst += ms;
        }
        const p99_ms: f32 = @floatCast(sum_worst / @as(f64, @floatFromInt(worst_count)));

        // Average phase CPU breakdown over the most recent 30 frames for smooth yet responsive readouts.
        const phase_window = @min(n, 30);
        const start = n - phase_window;
        var sum_sim: f64 = 0.0;
        var sum_vfx: f64 = 0.0;
        var sum_ui: f64 = 0.0;
        var sum_render: f64 = 0.0;
        for (start..n) |i| {
            const s = self.sampleAt(i);
            sum_sim += s.sim_ms;
            sum_vfx += s.vfx_ms;
            sum_ui += s.ui_ms;
            sum_render += s.render_ms;
        }
        const denom: f64 = @floatFromInt(phase_window);
        const avg_sim: f32 = @floatCast(sum_sim / denom);
        const avg_vfx: f32 = @floatCast(sum_vfx / denom);
        const avg_ui: f32 = @floatCast(sum_ui / denom);
        const avg_render: f32 = @floatCast(sum_render / denom);

        self.summary = .{
            .sample_count = n,
            .current_frame_ms = latest.frame_ms,
            .avg_frame_ms = avg_frame,
            .min_frame_ms = min_frame,
            .max_frame_ms = max_frame,
            .fps_avg = if (avg_frame > 0.0001) 1000.0 / avg_frame else 0.0,
            .fps_1pct_low = if (p99_ms > 0.0001) 1000.0 / p99_ms else 0.0,
            .p99_frame_ms = p99_ms,
            .avg_sim_ms = avg_sim,
            .avg_vfx_ms = avg_vfx,
            .avg_ui_ms = avg_ui,
            .avg_render_ms = avg_render,
            .avg_cpu_ms = avg_sim + avg_vfx + avg_ui + avg_render,
        };
    }
};

fn sanitizeMs(v: f32) f32 {
    if (!std.math.isFinite(v) or v < 0.0) return 0.0;
    return @min(v, 1000.0);
}

fn sanitizeSample(s: PerfSample) PerfSample {
    return .{
        .frame_ms = sanitizeMs(s.frame_ms),
        .sim_ms = sanitizeMs(s.sim_ms),
        .vfx_ms = sanitizeMs(s.vfx_ms),
        .ui_ms = sanitizeMs(s.ui_ms),
        .render_ms = sanitizeMs(s.render_ms),
    };
}

// ====================================================================
// TESTS
// ====================================================================

const testing = std.testing;

test "PerfMetrics - computes avg FPS, 1% low FPS, and phase averages cleanly" {
    var m = PerfMetrics.init();
    try testing.expectEqual(@as(usize, 0), m.count);

    // Push 98 steady 10ms frames (100 FPS) and 2 spike 50ms frames (20 FPS).
    for (0..98) |_| {
        m.record(.{
            .frame_ms = 10.0,
            .sim_ms = 0.5,
            .vfx_ms = 0.2,
            .ui_ms = 0.3,
            .render_ms = 1.0,
        });
    }
    m.record(.{ .frame_ms = 50.0, .sim_ms = 0.5, .vfx_ms = 0.2, .ui_ms = 0.3, .render_ms = 1.0 });
    m.record(.{ .frame_ms = 50.0, .sim_ms = 0.5, .vfx_ms = 0.2, .ui_ms = 0.3, .render_ms = 1.0 });

    try testing.expectEqual(@as(usize, 100), m.count);
    // Avg frame ms = (98*10 + 2*50) / 100 = 10.8 ms -> ~92.59 FPS
    try testing.expectApproxEqAbs(@as(f32, 10.8), m.summary.avg_frame_ms, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 1000.0 / 10.8), m.summary.fps_avg, 0.1);
    // Slowest 1% (1 frame out of 100) = 50ms -> 20 FPS
    try testing.expectApproxEqAbs(@as(f32, 50.0), m.summary.p99_frame_ms, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 20.0), m.summary.fps_1pct_low, 0.05);
    try testing.expectApproxEqAbs(@as(f32, 10.0), m.summary.min_frame_ms, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 50.0), m.summary.max_frame_ms, 0.001);

    try testing.expectApproxEqAbs(@as(f32, 0.5), m.summary.avg_sim_ms, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 0.2), m.summary.avg_vfx_ms, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 0.3), m.summary.avg_ui_ms, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 1.0), m.summary.avg_render_ms, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 2.0), m.summary.avg_cpu_ms, 0.001);
}

test "PerfMetrics - ring buffer wraps chronologically after HISTORY_LEN" {
    var m = PerfMetrics.init();
    for (0..HISTORY_LEN + 25) |i| {
        m.record(.{ .frame_ms = @floatFromInt(i + 1) });
    }
    try testing.expectEqual(HISTORY_LEN, m.count);
    // Oldest retained sample should be frame 26, newest should be HISTORY_LEN + 25.
    try testing.expectApproxEqAbs(@as(f32, 26.0), m.sampleAt(0).frame_ms, 0.001);
    try testing.expectApproxEqAbs(@as(f32, @floatFromInt(HISTORY_LEN + 25)), m.sampleAt(m.count - 1).frame_ms, 0.001);
}

test "PerfMetrics - graphCeilingMs selects clean discrete scales" {
    var m = PerfMetrics.init();
    m.record(.{ .frame_ms = 4.17 });
    try testing.expectApproxEqAbs(@as(f32, 8.333), m.graphCeilingMs(), 0.01);

    m.record(.{ .frame_ms = 12.0 });
    try testing.expectApproxEqAbs(@as(f32, 16.667), m.graphCeilingMs(), 0.01);

    m.record(.{ .frame_ms = 22.0 });
    try testing.expectApproxEqAbs(@as(f32, 33.333), m.graphCeilingMs(), 0.01);

    m.record(.{ .frame_ms = 63.0 });
    try testing.expectApproxEqAbs(@as(f32, 70.0), m.graphCeilingMs(), 0.01);
}

test "frameBudgetTier classifies good, warn, and slow thresholds" {
    try testing.expectEqual(FrameBudgetTier.good, frameBudgetTier(8.33));
    try testing.expectEqual(FrameBudgetTier.good, frameBudgetTier(17.2));
    try testing.expectEqual(FrameBudgetTier.warn, frameBudgetTier(17.3));
    try testing.expectEqual(FrameBudgetTier.warn, frameBudgetTier(34.0));
    try testing.expectEqual(FrameBudgetTier.slow, frameBudgetTier(34.1));
}
