//! Hand-crafted, pure-data target and destructible block formation templates.
//!
//! Each `TemplateKind` stamps a purposeful tactical silhouette (blocks + targets +
//! optional `patrol`/`orbit` motion paths) around a target-zone anchor `(ax, ay)`.
const std = @import("std");
const types = @import("types.zig");

const Vec2 = types.Vec2;
const MotionPath = types.MotionPath;
const BlockSpec = types.BlockSpec;
const TargetSpec = types.TargetSpec;
const TemplateKind = types.TemplateKind;

/// Axis-aligned swept bounding envelope covering every block and target across all `stage_time`.
pub const FormationBounds = struct {
    min_x: f32,
    max_x: f32,
    min_y: f32,
    max_y: f32,

    pub fn center(self: FormationBounds) Vec2 {
        return .{
            .x = (self.min_x + self.max_x) * 0.5,
            .y = (self.min_y + self.max_y) * 0.5,
        };
    }

    pub fn halfExtents(self: FormationBounds) Vec2 {
        return .{
            .x = (self.max_x - self.min_x) * 0.5,
            .y = (self.max_y - self.min_y) * 0.5,
        };
    }

    /// Shortest Euclidean distance from point `p` to this axis-aligned box (0 if inside).
    pub fn distanceToPoint(self: FormationBounds, p: Vec2) f32 {
        const cx = std.math.clamp(p.x, self.min_x, self.max_x);
        const cy = std.math.clamp(p.y, self.min_y, self.max_y);
        return p.dist(.{ .x = cx, .y = cy });
    }

    pub fn fitsInsideArena(self: FormationBounds, margin: f32) bool {
        return self.min_x >= margin and
            self.max_x <= types.WORLD_WIDTH - margin and
            self.min_y >= margin and
            self.max_y <= types.WORLD_HEIGHT - margin;
    }
};

pub const AnchorLimits = struct {
    min_x: f32,
    max_x: f32,
    min_y: f32,
    max_y: f32,
};

pub const Formation = struct {
    kind: TemplateKind,
    anchor: Vec2,
    blocks: [types.MAX_BLOCKS]BlockSpec = undefined,
    block_count: usize = 0,
    targets: [types.MAX_TARGETS]TargetSpec = undefined,
    target_count: usize = 0,

    pub fn blockSlice(self: *const Formation) []const BlockSpec {
        return self.blocks[0..self.block_count];
    }

    pub fn targetSlice(self: *const Formation) []const TargetSpec {
        return self.targets[0..self.target_count];
    }

    pub fn hasMovingBlock(self: *const Formation) bool {
        for (self.blockSlice()) |b| {
            if (b.motion.isMoving()) return true;
        }
        return false;
    }

    pub fn hasMovingEntity(self: *const Formation) bool {
        if (self.hasMovingBlock()) return true;
        for (self.targetSlice()) |t| {
            if (t.motion.isMoving()) return true;
        }
        return false;
    }

    fn pushBlock(self: *Formation, spec: BlockSpec) void {
        if (self.block_count < types.MAX_BLOCKS) {
            self.blocks[self.block_count] = spec;
            self.block_count += 1;
        }
    }

    fn pushTarget(self: *Formation, spec: TargetSpec) void {
        if (self.target_count < types.MAX_TARGETS) {
            self.targets[self.target_count] = spec;
            self.target_count += 1;
        }
    }
};

/// Returns the stage-appropriate pool of unlocked formation templates.
pub fn unlockedPool(stage_index: u32) []const TemplateKind {
    const s = @max(stage_index, 1);
    if (s == 1) {
        return &.{.front_wall};
    } else if (s <= 3) {
        return &.{ .front_wall, .layered_bunker, .open_vault, .twin_pods };
    } else {
        return &.{
            .front_wall,
            .layered_bunker,
            .open_vault,
            .shutter_gate,
            .orbital_guard,
            .twin_pods,
        };
    }
}

/// Deterministically selects a template archetype for `(run_seed, stage_index)`.
pub fn selectTemplate(run_seed: u64, stage_index: u32) TemplateKind {
    const pool = unlockedPool(stage_index);
    if (pool.len == 1) return pool[0];

    var h: u64 = run_seed ^ 0xA076_1D64_78BD_642F;
    h ^= @as(u64, stage_index) *% 0xE703_7ED1_A0B4_28DB;
    h = (h ^ (h >> 30)) *% 0xBF58_476D_1CE4_E5B9;
    h = (h ^ (h >> 27)) *% 0x94D0_49BB_1331_11EB;
    h ^= h >> 31;
    return pool[@intCast(h % pool.len)];
}

/// Safe target-zone anchor bounds keeping each template's entire swept envelope
/// comfortably inside the `1200 x 720` playfield and right of the gravity field.
pub fn anchorLimits(kind: TemplateKind) AnchorLimits {
    return switch (kind) {
        .front_wall => .{ .min_x = 1045.0, .max_x = 1105.0, .min_y = 145.0, .max_y = 575.0 },
        .layered_bunker => .{ .min_x = 1055.0, .max_x = 1105.0, .min_y = 145.0, .max_y = 575.0 },
        .open_vault => .{ .min_x = 1045.0, .max_x = 1100.0, .min_y = 145.0, .max_y = 575.0 },
        .shutter_gate => .{ .min_x = 1050.0, .max_x = 1105.0, .min_y = 165.0, .max_y = 555.0 },
        .orbital_guard => .{ .min_x = 1055.0, .max_x = 1090.0, .min_y = 155.0, .max_y = 565.0 },
        .twin_pods => .{ .min_x = 1055.0, .max_x = 1105.0, .min_y = 225.0, .max_y = 495.0 },
    };
}

/// Computes the exact axis-aligned swept bounding box covering every block and target
/// across all `stage_time`.
pub fn computeSweptBounds(blocks: []const BlockSpec, targets: []const TargetSpec) FormationBounds {
    var min_x: f32 = std.math.inf(f32);
    var max_x: f32 = -std.math.inf(f32);
    var min_y: f32 = std.math.inf(f32);
    var max_y: f32 = -std.math.inf(f32);

    for (blocks) |b| {
        const c = b.motion.anchorCenter();
        const ex = b.motion.axisExtent();
        min_x = @min(min_x, c.x - ex.x - b.half_extents.x);
        max_x = @max(max_x, c.x + ex.x + b.half_extents.x);
        min_y = @min(min_y, c.y - ex.y - b.half_extents.y);
        max_y = @max(max_y, c.y + ex.y + b.half_extents.y);
    }

    for (targets) |t| {
        const c = t.motion.anchorCenter();
        const ex = t.motion.axisExtent();
        min_x = @min(min_x, c.x - ex.x - t.radius);
        max_x = @max(max_x, c.x + ex.x + t.radius);
        min_y = @min(min_y, c.y - ex.y - t.radius);
        max_y = @max(max_y, c.y + ex.y + t.radius);
    }

    if (!std.math.isFinite(min_x)) {
        return .{ .min_x = 0.0, .max_x = 0.0, .min_y = 0.0, .max_y = 0.0 };
    }

    return .{
        .min_x = min_x,
        .max_x = max_x,
        .min_y = min_y,
        .max_y = max_y,
    };
}

/// Instantiates a pure-data formation stamped around `anchor` with stage-appropriate
/// durability and motion speed scaling.
pub fn instantiate(
    kind: TemplateKind,
    anchor: Vec2,
    stage_index: u32,
    phase_offset: f32,
    orbit_cw: bool,
) Formation {
    const s = @max(stage_index, 1);
    const speed_scale: f32 = if (s <= 4)
        0.85
    else
        @min(@as(f32, 1.45), 0.90 + @as(f32, @floatFromInt(s - 4)) * 0.07);
    const heavy_hp: u8 = if (s >= 6) 3 else 2;

    var f: Formation = .{
        .kind = kind,
        .anchor = anchor,
    };

    switch (kind) {
        .front_wall => {
            // Vertical shield column of 4 static blocks (1-2 HP) protecting 1 target behind it.
            f.pushTarget(.{
                .radius = 24.0,
                .max_hp = 1,
                .motion = .{ .static = .{ .x = anchor.x + 24.0, .y = anchor.y } },
            });
            const ys = [_]f32{ -66.0, -22.0, 22.0, 66.0 };
            const hps = [_]u8{ 1, 2, 2, 1 };
            for (ys, hps) |dy, hp| {
                f.pushBlock(.{
                    .half_extents = .{ .x = 12.0, .y = 19.0 },
                    .max_hp = hp,
                    .motion = .{ .static = .{ .x = anchor.x - 42.0, .y = anchor.y + dy } },
                });
            }
        },
        .layered_bunker => {
            // Two columns: outer soft shell (1 HP) + inner heavy armor (2-3 HP) guarding 2 stacked targets.
            f.pushTarget(.{
                .radius = 20.0,
                .max_hp = 1,
                .motion = .{ .static = .{ .x = anchor.x + 26.0, .y = anchor.y - 34.0 } },
            });
            f.pushTarget(.{
                .radius = 20.0,
                .max_hp = 1,
                .motion = .{ .static = .{ .x = anchor.x + 26.0, .y = anchor.y + 34.0 } },
            });

            // Inner heavy armor column
            const inner_ys = [_]f32{ -44.0, 0.0, 44.0 };
            for (inner_ys, 0..) |dy, i| {
                f.pushBlock(.{
                    .half_extents = .{ .x = 12.0, .y = 20.0 },
                    .max_hp = if (i == 1) heavy_hp else 2,
                    .motion = .{ .static = .{ .x = anchor.x - 24.0, .y = anchor.y + dy } },
                });
            }

            // Outer soft shell column
            const outer_ys = [_]f32{ -64.0, -22.0, 22.0, 64.0 };
            for (outer_ys) |dy| {
                f.pushBlock(.{
                    .half_extents = .{ .x = 10.0, .y = 18.0 },
                    .max_hp = 1,
                    .motion = .{ .static = .{ .x = anchor.x - 60.0, .y = anchor.y + dy } },
                });
            }
        },
        .open_vault => {
            // Top, front, and bottom 2 HP enclosure around 2 targets with an open rear entrance.
            f.pushTarget(.{
                .radius = 19.0,
                .max_hp = 1,
                .motion = .{ .static = .{ .x = anchor.x + 12.0, .y = anchor.y - 26.0 } },
            });
            f.pushTarget(.{
                .radius = 19.0,
                .max_hp = 1,
                .motion = .{ .static = .{ .x = anchor.x + 12.0, .y = anchor.y + 26.0 } },
            });

            // Front vertical wall
            const front_ys = [_]f32{ -38.0, 0.0, 38.0 };
            for (front_ys) |dy| {
                f.pushBlock(.{
                    .half_extents = .{ .x = 12.0, .y = 17.0 },
                    .max_hp = 2,
                    .motion = .{ .static = .{ .x = anchor.x - 44.0, .y = anchor.y + dy } },
                });
            }

            // Top roof & bottom floor (rear left open for deep gravity hooks)
            const cap_xs = [_]f32{ -16.0, 24.0 };
            for (cap_xs) |dx| {
                f.pushBlock(.{
                    .half_extents = .{ .x = 18.0, .y = 10.0 },
                    .max_hp = 2,
                    .motion = .{ .static = .{ .x = anchor.x + dx, .y = anchor.y - 68.0 } },
                });
                f.pushBlock(.{
                    .half_extents = .{ .x = 18.0, .y = 10.0 },
                    .max_hp = 2,
                    .motion = .{ .static = .{ .x = anchor.x + dx, .y = anchor.y + 68.0 } },
                });
            }
        },
        .shutter_gate => {
            // Static top/bottom gate posts flanking a patrolling central shield block guarding 2 targets.
            f.pushTarget(.{
                .radius = 20.0,
                .max_hp = 1,
                .motion = .{ .static = .{ .x = anchor.x + 24.0, .y = anchor.y - 30.0 } },
            });
            f.pushTarget(.{
                .radius = 20.0,
                .max_hp = 1,
                .motion = .{ .static = .{ .x = anchor.x + 24.0, .y = anchor.y + 30.0 } },
            });

            // Static frame posts
            f.pushBlock(.{
                .half_extents = .{ .x = 13.0, .y = 22.0 },
                .max_hp = 2,
                .motion = .{ .static = .{ .x = anchor.x - 42.0, .y = anchor.y - 84.0 } },
            });
            f.pushBlock(.{
                .half_extents = .{ .x = 13.0, .y = 22.0 },
                .max_hp = 2,
                .motion = .{ .static = .{ .x = anchor.x - 42.0, .y = anchor.y + 84.0 } },
            });

            // Moving shutter block patrolling across the gate aperture
            f.pushBlock(.{
                .half_extents = .{ .x = 13.0, .y = 26.0 },
                .max_hp = heavy_hp,
                .motion = .{ .patrol = .{
                    .origin = .{ .x = anchor.x - 42.0, .y = anchor.y },
                    .delta = .{ .x = 0.0, .y = 44.0 },
                    .freq_hz = 0.28 * speed_scale,
                    .phase = phase_offset,
                } },
            });
        },
        .orbital_guard => {
            // 3 synchronized orbiting blocks circling a central target.
            f.pushTarget(.{
                .radius = 22.0,
                .max_hp = 1,
                .motion = .{ .static = anchor },
            });

            const dir: f32 = if (orbit_cw) 1.0 else -1.0;
            const ang_vel = dir * 0.92 * speed_scale;
            const guard_count: usize = 3;
            for (0..guard_count) |i| {
                const offset = (@as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(guard_count))) * std.math.tau;
                f.pushBlock(.{
                    .half_extents = .{ .x = 14.0, .y = 14.0 },
                    .max_hp = 2,
                    .motion = .{ .orbit = .{
                        .center = anchor,
                        .radius = 62.0,
                        .angular_vel = ang_vel,
                        .phase = phase_offset + offset,
                    } },
                });
            }
        },
        .twin_pods => {
            // Two vertically separated mini-bunkers, each pairing cover blocks with its own target.
            const pod_offsets = [_]f32{ -116.0, 116.0 };
            for (pod_offsets, 0..) |pod_dy, idx| {
                const py = anchor.y + pod_dy;
                f.pushTarget(.{
                    .radius = 20.0,
                    .max_hp = 1,
                    .motion = .{ .static = .{ .x = anchor.x + 20.0, .y = py } },
                });
                f.pushBlock(.{
                    .half_extents = .{ .x = 11.0, .y = 18.0 },
                    .max_hp = if (idx == 0) 2 else 1,
                    .motion = .{ .static = .{ .x = anchor.x - 32.0, .y = py - 20.0 } },
                });
                f.pushBlock(.{
                    .half_extents = .{ .x = 11.0, .y = 18.0 },
                    .max_hp = if (idx == 0) 1 else 2,
                    .motion = .{ .static = .{ .x = anchor.x - 32.0, .y = py + 20.0 } },
                });
                const cap_dy: f32 = if (idx == 0) -40.0 else 40.0;
                f.pushBlock(.{
                    .half_extents = .{ .x = 20.0, .y = 10.0 },
                    .max_hp = 1,
                    .motion = .{ .static = .{ .x = anchor.x + 2.0, .y = py + cap_dy } },
                });
            }
        },
    }

    return f;
}

// ====================================================================
// TESTS
// ====================================================================

const testing = std.testing;

test "templates - all 6 archetypes stay within arena bounds across their full motion cycle" {
    const all_kinds = [_]TemplateKind{
        .front_wall,
        .layered_bunker,
        .open_vault,
        .shutter_gate,
        .orbital_guard,
        .twin_pods,
    };

    for (all_kinds) |kind| {
        const lim = anchorLimits(kind);
        const corners = [_]Vec2{
            .{ .x = lim.min_x, .y = lim.min_y },
            .{ .x = lim.max_x, .y = lim.min_y },
            .{ .x = lim.min_x, .y = lim.max_y },
            .{ .x = lim.max_x, .y = lim.max_y },
        };

        for (corners) |anchor| {
            const form = instantiate(kind, anchor, 6, 0.35, true);
            try testing.expect(form.target_count >= 1);
            try testing.expect(form.block_count >= 3);

            const bounds = computeSweptBounds(form.blockSlice(), form.targetSlice());
            try testing.expect(bounds.fitsInsideArena(18.0));

            // Sample across time and confirm every block/target stays strictly inside swept bounds.
            var step: u32 = 0;
            while (step < 40) : (step += 1) {
                const t = @as(f32, @floatFromInt(step)) * 0.25;
                for (form.blockSlice()) |b| {
                    const p = b.motion.positionAt(t);
                    try testing.expect(p.x - b.half_extents.x >= bounds.min_x - 1e-3);
                    try testing.expect(p.x + b.half_extents.x <= bounds.max_x + 1e-3);
                    try testing.expect(p.y - b.half_extents.y >= bounds.min_y - 1e-3);
                    try testing.expect(p.y + b.half_extents.y <= bounds.max_y + 1e-3);
                }
                for (form.targetSlice()) |tgt| {
                    const p = tgt.motion.positionAt(t);
                    try testing.expect(p.x - tgt.radius >= bounds.min_x - 1e-3);
                    try testing.expect(p.x + tgt.radius <= bounds.max_x + 1e-3);
                    try testing.expect(p.y - tgt.radius >= bounds.min_y - 1e-3);
                    try testing.expect(p.y + tgt.radius <= bounds.max_y + 1e-3);
                }
            }
        }
    }
}

test "templates - shutter_gate uses patrol motion and orbital_guard uses orbit motion" {
    const sg = instantiate(.shutter_gate, .{ .x = 1070.0, .y = 360.0 }, 5, 0.0, true);
    try testing.expect(sg.hasMovingBlock());
    var saw_patrol = false;
    for (sg.blockSlice()) |b| {
        if (b.motion == .patrol and b.motion.isMoving()) saw_patrol = true;
    }
    try testing.expect(saw_patrol);

    const og = instantiate(.orbital_guard, .{ .x = 1070.0, .y = 360.0 }, 5, 0.0, false);
    try testing.expect(og.hasMovingBlock());
    var orbit_count: usize = 0;
    for (og.blockSlice()) |b| {
        if (b.motion == .orbit and b.motion.isMoving()) orbit_count += 1;
    }
    try testing.expectEqual(@as(usize, 3), orbit_count);
}

test "templates - deterministic stage-scaled selection unlocks moving templates at stage 4+" {
    // Stage 1 always selects static front_wall.
    for ([_]u64{ 1, 42, 999, 0xCAFE_BABE }) |seed| {
        try testing.expectEqual(TemplateKind.front_wall, selectTemplate(seed, 1));
    }

    // Stages 2-3 never select moving templates.
    for ([_]u64{ 1, 2, 3, 4, 5, 99, 777 }) |seed| {
        for ([_]u32{ 2, 3 }) |stage_idx| {
            const kind = selectTemplate(seed, stage_idx);
            try testing.expect(kind != .shutter_gate and kind != .orbital_guard);
            try testing.expectEqual(kind, selectTemplate(seed, stage_idx));
        }
    }

    // Stage 4+ unlocks all 6 archetypes including shutter_gate and orbital_guard.
    var seen: [6]bool = @splat(false);
    var s: u32 = 4;
    while (s <= 40) : (s += 1) {
        const k = selectTemplate(12345, s);
        seen[@backingInt(k)] = true;
    }
    for (seen) |was_seen| {
        try testing.expect(was_seen);
    }
}
