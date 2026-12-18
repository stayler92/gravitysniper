const std = @import("std");
const types = @import("types.zig");

pub const UvRect = types.UvRect;

pub const LoopMode = enum {
    repeat,
    once,
    ping_pong,
};

pub const GridLayout = struct {
    cols: u16,
    rows: u16,
    start_frame: u16 = 0,
    frame_count: u16,
    /// Optional sub-rectangle within the texture atlas containing this grid.
    region: UvRect = UvRect.full,
};

pub const FrameLayout = union(enum) {
    grid: GridLayout,
    explicit: []const UvRect,
};

/// Pure-Zig sprite-sheet clip descriptor supporting grid and explicit UV frames.
pub const ClipDesc = struct {
    layout: FrameLayout,
    fps: f32 = 12.0,
    loop: LoopMode = .repeat,

    pub fn validateComptime(comptime self: ClipDesc) void {
        if (self.fps <= 0.0) {
            @compileError("zrend.ClipDesc: fps must be > 0");
        }
        switch (self.layout) {
            .grid => |g| {
                if (g.cols == 0 or g.rows == 0) {
                    @compileError("zrend.ClipDesc: grid cols and rows must be > 0");
                }
                if (g.frame_count == 0) {
                    @compileError("zrend.ClipDesc: grid frame_count must be > 0");
                }
                const total: u32 = @as(u32, g.cols) * @as(u32, g.rows);
                const end: u32 = @as(u32, g.start_frame) + @as(u32, g.frame_count);
                if (end > total) {
                    @compileError("zrend.ClipDesc: start_frame + frame_count exceeds grid cols * rows");
                }
            },
            .explicit => |frames| {
                if (frames.len == 0) {
                    @compileError("zrend.ClipDesc: explicit frames slice must be non-empty");
                }
            },
        }
    }

    pub fn frameCount(self: ClipDesc) u32 {
        return switch (self.layout) {
            .grid => |g| g.frame_count,
            .explicit => |frames| @intCast(frames.len),
        };
    }

    pub fn duration(self: ClipDesc) f32 {
        const count = self.frameCount();
        if (count == 0 or self.fps <= 0.0) return 0.0;
        return @as(f32, @floatFromInt(count)) / self.fps;
    }

    pub fn frameUv(self: ClipDesc, frame_index: u32) UvRect {
        const count = self.frameCount();
        if (count == 0) return UvRect.full;
        const clamped = @min(frame_index, count - 1);
        return switch (self.layout) {
            .grid => |g| {
                const cell = @as(u32, g.start_frame) + clamped;
                const col = cell % @as(u32, g.cols);
                const row = cell / @as(u32, g.cols);
                const cell_w = (g.region.u1 - g.region.u0) / @as(f32, @floatFromInt(g.cols));
                const cell_h = (g.region.v1 - g.region.v0) / @as(f32, @floatFromInt(g.rows));
                const u_min = g.region.u0 + @as(f32, @floatFromInt(col)) * cell_w;
                const v_min = g.region.v0 + @as(f32, @floatFromInt(row)) * cell_h;
                return .{
                    .u0 = u_min,
                    .v0 = v_min,
                    .u1 = u_min + cell_w,
                    .v1 = v_min + cell_h,
                };
            },
            .explicit => |frames| frames[clamped],
        };
    }

    /// Sample the clip frame UV at an elapsed time in seconds.
    pub fn sample(self: ClipDesc, elapsed: f32) UvRect {
        const count = self.frameCount();
        if (count <= 1 or self.fps <= 0.0) return self.frameUv(0);

        const clamped_elapsed = @max(elapsed, 0.0);
        const raw_step: u64 = @intFromFloat(@floor(clamped_elapsed * self.fps));

        const idx: u32 = switch (self.loop) {
            .once => @intCast(@min(raw_step, @as(u64, count - 1))),
            .repeat => @intCast(raw_step % @as(u64, count)),
            .ping_pong => blk: {
                const cycle: u64 = @as(u64, count) * 2 - 2;
                const pos: u64 = raw_step % cycle;
                break :blk if (pos < count)
                    @intCast(pos)
                else
                    @intCast(cycle - pos);
            },
        };
        return self.frameUv(idx);
    }

    /// Sample the clip by normalized progress `t` in `[0.0, 1.0]`.
    pub fn sampleNormalized(self: ClipDesc, t: f32) UvRect {
        const count = self.frameCount();
        if (count <= 1) return self.frameUv(0);
        const k = std.math.clamp(t, 0.0, 1.0);
        const raw: u32 = @intFromFloat(@floor(k * @as(f32, @floatFromInt(count))));
        return self.frameUv(@min(raw, count - 1));
    }

    pub fn isFinished(self: ClipDesc, elapsed: f32) bool {
        return self.loop == .once and elapsed >= self.duration();
    }
};

/// Lightweight stateful sprite-sheet playback helper.
pub const ClipPlayer = struct {
    desc: ClipDesc,
    elapsed: f32 = 0.0,
    playing: bool = true,

    pub fn init(desc: ClipDesc) ClipPlayer {
        return .{ .desc = desc, .elapsed = 0.0, .playing = true };
    }

    pub fn reset(self: *ClipPlayer) void {
        self.elapsed = 0.0;
        self.playing = true;
    }

    /// Advance playback by `dt` seconds. Returns `true` while still active,
    /// or `false` once a `.once` clip has completed.
    pub fn advance(self: *ClipPlayer, dt: f32) bool {
        if (!self.playing) return false;
        self.elapsed += @max(dt, 0.0);
        if (self.desc.loop == .once) {
            const total = self.desc.duration();
            if (self.elapsed >= total) {
                self.elapsed = total;
                self.playing = false;
                return false;
            }
        }
        return true;
    }

    pub fn currentUv(self: ClipPlayer) UvRect {
        return self.desc.sample(self.elapsed);
    }

    pub fn isFinished(self: ClipPlayer) bool {
        return !self.playing or self.desc.isFinished(self.elapsed);
    }
};

test "ClipDesc grid layout repeat, once clamping, ping_pong, and normalized sampling" {
    const grid_clip: ClipDesc = .{
        .layout = .{ .grid = .{ .cols = 4, .rows = 2, .start_frame = 0, .frame_count = 4 } },
        .fps = 4.0, // 0.25s per frame, 1.0s total
        .loop = .once,
    };

    // Frame 0: u [0.0, 0.25], v [0.0, 0.5]
    const f0 = grid_clip.sample(0.0);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), f0.u0, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), f0.u1, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), f0.v0, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), f0.v1, 1e-6);

    // Past duration clamps to final frame (frame 3: u [0.75, 1.0])
    const f_end = grid_clip.sample(5.0);
    try std.testing.expectApproxEqAbs(@as(f32, 0.75), f_end.u0, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), f_end.u1, 1e-6);
    try std.testing.expect(grid_clip.isFinished(1.0));

    // Normalized sampling
    const n0 = grid_clip.sampleNormalized(0.0);
    const n_mid = grid_clip.sampleNormalized(0.51);
    const n1 = grid_clip.sampleNormalized(1.0);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), n0.u0, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), n_mid.u0, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.75), n1.u0, 1e-6);

    // ClipPlayer advances and reports completion on .once
    var player = ClipPlayer.init(grid_clip);
    try std.testing.expect(player.advance(0.5));
    try std.testing.expect(!player.isFinished());
    try std.testing.expect(!player.advance(0.6));
    try std.testing.expect(player.isFinished());
    try std.testing.expectApproxEqAbs(@as(f32, 0.75), player.currentUv().u0, 1e-6);

    // Ping-pong sequence for 3 frames: 0, 1, 2, 1, 0, ...
    const explicit_frames = [_]UvRect{
        .{ .u0 = 0.0, .v0 = 0.0, .u1 = 0.1, .v1 = 1.0 },
        .{ .u0 = 0.1, .v0 = 0.0, .u1 = 0.2, .v1 = 1.0 },
        .{ .u0 = 0.2, .v0 = 0.0, .u1 = 0.3, .v1 = 1.0 },
    };
    const pp_clip: ClipDesc = .{
        .layout = .{ .explicit = &explicit_frames },
        .fps = 1.0,
        .loop = .ping_pong,
    };
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), pp_clip.sample(0.1).u0, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.1), pp_clip.sample(1.1).u0, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.2), pp_clip.sample(2.1).u0, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.1), pp_clip.sample(3.1).u0, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), pp_clip.sample(4.1).u0, 1e-6);
}
