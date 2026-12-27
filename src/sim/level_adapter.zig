//! Gravity Sniper declarative `zlevel_editor.format.Schema` and bidirectional
//! `Level <-> HoleSpec` adapter.
//!
//! Compiled into ALL builds (even when `-Denable_editor=false`) so player builds
//! can load `.level.json` files without pulling in editor UI or editor-core code.
const std = @import("std");
const zlevel = @import("zlevel_editor");
const types = @import("types.zig");

pub const fmt = zlevel.format;

pub const GAME_ID = "gravity_sniper";

pub const MIN_PAR: i64 = 1;
pub const MAX_PAR: i64 = 9;

pub fn clampPar(raw: i64) u32 {
    return @intCast(std.math.clamp(raw, MIN_PAR, MAX_PAR));
}

pub const SCHEMA: fmt.Schema = .{
    .game_id = GAME_ID,
    .display_name = "Gravity Sniper",
    .default_bounds = .{ .width = types.WORLD_WIDTH, .height = types.WORLD_HEIGHT },
    .meta_fields = &.{
        .{
            .name = "par",
            .label = "Par",
            .prop_type = .int,
            .default_value = .{ .int = 3 },
            .min_value = 1,
            .max_value = 9,
            .step = 1,
        },
    },
    .entity_kinds = &.{
        .{
            .kind = "tee",
            .label = "Tee",
            .default_shape = .point,
            .allowed_shapes = &.{.point},
            .color_hint = .{ .r = 82, .g = 221, .b = 245 },
            .axis_lock = .{ .lock_x = .{
                .value = types.SNIPER_RAIL_X,
                .min_y = types.SNIPER_MIN_Y,
                .max_y = types.SNIPER_MAX_Y,
            } },
            .min_count = 1,
            .max_count = 1,
            .supports_motion = false,
        },
        .{
            .kind = "black_hole",
            .label = "Black Hole",
            .default_shape = .{ .circle = .{ .radius = 24.0 } },
            .allowed_shapes = &.{.circle},
            .color_hint = .{ .r = 255, .g = 136, .b = 75 },
            .min_radius = 10.0,
            .max_radius = 80.0,
            .max_count = types.MAX_WELLS,
            .props = &.{
                .{
                    .name = "mass",
                    .label = "Mass",
                    .prop_type = .float,
                    .default_value = .{ .float = 2400.0 },
                    .min_value = 200.0,
                    .max_value = 8000.0,
                    .step = 100.0,
                },
            },
        },
        .{
            .kind = "white_hole",
            .label = "White Hole",
            .default_shape = .{ .circle = .{ .radius = 22.0 } },
            .allowed_shapes = &.{.circle},
            .color_hint = .{ .r = 134, .g = 219, .b = 255 },
            .min_radius = 10.0,
            .max_radius = 80.0,
            .max_count = types.MAX_WELLS,
            .props = &.{
                .{
                    .name = "mass",
                    .label = "Repulsion",
                    .prop_type = .float,
                    .default_value = .{ .float = 2200.0 },
                    .min_value = 200.0,
                    .max_value = 8000.0,
                    .step = 100.0,
                },
            },
        },
        .{
            .kind = "reflector",
            .label = "Reflector",
            .default_shape = .{ .segment = .{ .half_length = 100.0, .thickness = 6.0 } },
            .allowed_shapes = &.{.segment},
            .color_hint = .{ .r = 98, .g = 201, .b = 236 },
            .min_half_length = 20.0,
            .max_half_length = 300.0,
            .max_count = types.MAX_REFLECTORS,
            .supports_rotation = true,
        },
        .{
            .kind = "accelerator",
            .label = "Accelerator",
            .default_shape = .{ .circle = .{ .radius = 85.0 } },
            .allowed_shapes = &.{ .circle, .rect },
            .color_hint = .{ .r = 84, .g = 215, .b = 188 },
            .min_radius = 20.0,
            .max_radius = 240.0,
            .min_half_extent = 16.0,
            .max_half_extent = 240.0,
            .max_count = types.MAX_SPEED_ZONES,
            .props = &.{
                .{
                    .name = "rate",
                    .label = "Boost Rate",
                    .prop_type = .float,
                    .default_value = .{ .float = 2.0 },
                    .min_value = 0.2,
                    .max_value = 5.0,
                    .step = 0.1,
                },
            },
        },
        .{
            .kind = "decelerator",
            .label = "Decelerator",
            .default_shape = .{ .circle = .{ .radius = 85.0 } },
            .allowed_shapes = &.{ .circle, .rect },
            .color_hint = .{ .r = 245, .g = 165, .b = 100 },
            .min_radius = 20.0,
            .max_radius = 240.0,
            .min_half_extent = 16.0,
            .max_half_extent = 240.0,
            .max_count = types.MAX_SPEED_ZONES,
            .props = &.{
                .{
                    .name = "rate",
                    .label = "Drag Rate",
                    .prop_type = .float,
                    .default_value = .{ .float = 2.0 },
                    .min_value = 0.2,
                    .max_value = 5.0,
                    .step = 0.1,
                },
            },
        },
        .{
            .kind = "wormhole",
            .label = "Wormhole Pair",
            .default_shape = .{ .circle = .{ .radius = 26.0 } },
            .allowed_shapes = &.{.circle},
            .color_hint = .{ .r = 199, .g = 154, .b = 255 },
            .min_radius = 14.0,
            .max_radius = 60.0,
            .max_count = types.MAX_WORMHOLE_PAIRS * 2,
            .pair_link_role = "pair",
            .pair_spawn_offset = .{ .x = 220.0, .y = 0.0 },
            .link_rules = &.{
                .{ .role = "pair", .target_kind = "wormhole", .bidirectional = true, .required = true },
            },
        },
        .{
            .kind = "block",
            .label = "Wall Block",
            .default_shape = .{ .rect = .{ .half_w = 16.0, .half_h = 100.0 } },
            .allowed_shapes = &.{.rect},
            .color_hint = .{ .r = 144, .g = 166, .b = 192 },
            .min_half_extent = 8.0,
            .max_half_extent = 400.0,
            .max_count = types.MAX_BLOCKS,
            .props = &.{
                .{
                    .name = "max_hp",
                    .label = "HP (0=Wall)",
                    .prop_type = .int,
                    .default_value = .{ .int = 0 },
                    .min_value = 0,
                    .max_value = 10,
                    .step = 1,
                },
            },
        },
        .{
            .kind = "target",
            .label = "Target Goal",
            .default_shape = .{ .circle = .{ .radius = 28.0 } },
            .allowed_shapes = &.{.circle},
            .color_hint = .{ .r = 97, .g = 229, .b = 175 },
            .min_radius = 14.0,
            .max_radius = 80.0,
            .min_count = 1,
            .max_count = types.MAX_TARGETS,
            .props = &.{
                .{
                    .name = "max_hp",
                    .label = "Max HP",
                    .prop_type = .int,
                    .default_value = .{ .int = 1 },
                    .min_value = 1,
                    .max_value = 10,
                    .step = 1,
                },
            },
        },
    },
};

/// Creates a minimal playable starter level (Tee + single Black Hole + Target).
pub fn createStarterLevel(allocator: std.mem.Allocator) std.mem.Allocator.Error!fmt.Level {
    var level = try fmt.Level.init(allocator, GAME_ID, "custom_01", "Custom Hole", SCHEMA.default_bounds);
    errdefer level.deinit(allocator);

    try level.setMeta(allocator, "par", .{ .int = 3 });

    _ = try level.addEntity(allocator, "tee", .{ .x = types.SNIPER_RAIL_X, .y = 360.0 }, .point);

    const bh = try level.addEntity(allocator, "black_hole", .{ .x = 580.0, .y = 280.0 }, .{ .circle = .{ .radius = 24.0 } });
    try bh.setProp(allocator, "mass", .{ .float = 2400.0 });

    const target = try level.addEntity(allocator, "target", .{ .x = 1020.0, .y = 360.0 }, .{ .circle = .{ .radius = 28.0 } });
    try target.setProp(allocator, "max_hp", .{ .int = 1 });

    return level;
}

/// Converts a Gravity Sniper `HoleSpec` into a generic `zlevel_editor.format.Level`.
pub fn holeSpecToLevel(allocator: std.mem.Allocator, hole: *const types.HoleSpec) std.mem.Allocator.Error!fmt.Level {
    var id_buf: [32]u8 = undefined;
    const id_str = std.fmt.bufPrint(&id_buf, "hole_{d:0>2}", .{hole.hole_index}) catch "hole_01";

    var level = try fmt.Level.init(allocator, GAME_ID, id_str, hole.nameSlice(), SCHEMA.default_bounds);
    errdefer level.deinit(allocator);

    try level.setMeta(allocator, "par", .{ .int = @intCast(hole.par) });

    // Tee
    _ = try level.addEntity(allocator, "tee", .{ .x = types.SNIPER_RAIL_X, .y = hole.tee_y }, .point);

    // Gravity wells
    for (hole.wellSlice()) |w| {
        const anchor = motionPathAnchor(w.motion);
        const kind: []const u8 = if (w.mass < 0.0) "white_hole" else "black_hole";
        const ent = try level.addEntity(allocator, kind, anchor, .{ .circle = .{ .radius = w.core_radius } });
        ent.motion = motionPathToSpec(w.motion);
        try ent.setProp(allocator, "mass", .{ .float = @floatCast(@abs(w.mass)) });
    }

    // Reflectors
    for (hole.reflectorSlice()) |r| {
        const anchor = motionPathAnchor(r.motion);
        const ent = try level.addEntity(allocator, "reflector", anchor, .{ .segment = .{
            .half_length = r.half_length,
            .thickness = r.thickness,
        } });
        ent.rot = r.angle;
        ent.motion = motionPathToSpec(r.motion);
    }

    // Speed zones
    for (hole.speedZoneSlice()) |z| {
        const anchor = motionPathAnchor(z.motion);
        const kind: []const u8 = switch (z.kind) {
            .accelerator => "accelerator",
            .decelerator => "decelerator",
        };
        const shape: fmt.Shape = switch (z.shape) {
            .circle => |rad| .{ .circle = .{ .radius = rad } },
            .rect => |he| .{ .rect = .{ .half_w = he.x, .half_h = he.y } },
        };
        const ent = try level.addEntity(allocator, kind, anchor, shape);
        ent.motion = motionPathToSpec(z.motion);
        try ent.setProp(allocator, "rate", .{ .float = @floatCast(z.rate) });
    }

    // Wormhole pairs
    for (hole.wormholeSlice()) |wh| {
        const ent_a = try level.addEntity(allocator, "wormhole", motionPathAnchor(wh.motion_a), .{ .circle = .{ .radius = wh.radius } });
        ent_a.motion = motionPathToSpec(wh.motion_a);
        const id_a = ent_a.id;

        const ent_b = try level.addEntity(allocator, "wormhole", motionPathAnchor(wh.motion_b), .{ .circle = .{ .radius = wh.radius } });
        ent_b.motion = motionPathToSpec(wh.motion_b);
        const id_b = ent_b.id;

        try level.findEntityMut(id_a).?.setLink(allocator, "pair", id_b);
        try level.findEntityMut(id_b).?.setLink(allocator, "pair", id_a);
    }

    // Blocks
    for (hole.blockSlice()) |b| {
        const ent = try level.addEntity(allocator, "block", motionPathAnchor(b.motion), .{ .rect = .{
            .half_w = b.half_extents.x,
            .half_h = b.half_extents.y,
        } });
        ent.motion = motionPathToSpec(b.motion);
        try ent.setProp(allocator, "max_hp", .{ .int = @intCast(b.max_hp) });
    }

    // Targets
    for (hole.targetSlice()) |t| {
        const ent = try level.addEntity(allocator, "target", motionPathAnchor(t.motion), .{ .circle = .{ .radius = t.radius } });
        ent.motion = motionPathToSpec(t.motion);
        try ent.setProp(allocator, "max_hp", .{ .int = @intCast(t.max_hp) });
    }

    return level;
}

pub const ConversionResult = struct {
    hole: ?types.HoleSpec = null,
    /// Best-effort preview `HoleSpec` populated even when validation reports errors.
    preview_hole: types.HoleSpec = .{},
    report: fmt.ValidationReport = .{},

    pub fn deinit(self: *ConversionResult, allocator: std.mem.Allocator) void {
        self.report.deinit(allocator);
        self.* = undefined;
    }

    pub fn isValid(self: *const ConversionResult) bool {
        return self.hole != null and !self.report.hasErrors();
    }
};

/// Validates and converts a generic `Level` into a playable `HoleSpec` alongside
/// a best-effort `preview_hole` and full combined-limit diagnostics.
/// `HoleSpec.name` is value-owned so the returned `HoleSpec` safely outlives `level`.
pub fn levelToHoleSpec(allocator: std.mem.Allocator, level: *const fmt.Level) std.mem.Allocator.Error!ConversionResult {
    var report = try fmt.validateLevel(allocator, level, &SCHEMA);
    errdefer report.deinit(allocator);

    const hole = try populateHoleSpec(level, allocator, &report);

    return .{
        .hole = if (!report.hasErrors()) hole else null,
        .preview_hole = hole,
        .report = report,
    };
}

/// Best-effort allocation-free conversion for live editor preview even while the user is
/// mid-edit (e.g. if a tee/target is temporarily missing or over-capacity).
pub fn levelToPreviewHoleSpec(level: *const fmt.Level) types.HoleSpec {
    return populateHoleSpec(level, null, null) catch unreachable;
}

/// Single-source `Level -> HoleSpec` entity converter shared by strict validation/playtest
/// (`levelToHoleSpec`) and best-effort preview (`levelToPreviewHoleSpec`).
fn populateHoleSpec(
    level: *const fmt.Level,
    maybe_alloc: ?std.mem.Allocator,
    maybe_report: ?*fmt.ValidationReport,
) std.mem.Allocator.Error!types.HoleSpec {
    var hole: types.HoleSpec = .{
        .name = types.HoleName.fromSlice(level.name),
        .par = clampPar(level.getIntMeta("par", 3)),
        .tee_y = 360.0,
    };

    var tee_count: usize = 0;
    var paired_wormholes: [types.MAX_WORMHOLE_PAIRS * 2]fmt.EntityId = undefined;
    var paired_count: usize = 0;

    for (level.entities.items) |*ent| {
        if (!ent.shape.isValid()) continue;

        if (std.mem.eql(u8, ent.kind, "tee")) {
            tee_count += 1;
            if (tee_count == 1) {
                hole.tee_y = std.math.clamp(ent.pos.y, types.SNIPER_MIN_Y, types.SNIPER_MAX_Y);
            }
        } else if (std.mem.eql(u8, ent.kind, "black_hole") or std.mem.eql(u8, ent.kind, "white_hole")) {
            if (hole.well_count >= types.MAX_WELLS) {
                if (maybe_report) |r| {
                    try r.add(maybe_alloc.?, .err, .entity_count_above_max, ent.id, null, "wells", "exceeded MAX_WELLS ({d}) across black + white holes", .{types.MAX_WELLS});
                }
                continue;
            }
            if (ent.shape != .circle) continue;
            const raw_mass = @abs(ent.getFloatProp("mass", 2400.0));
            hole.wells[hole.well_count] = .{
                .core_radius = ent.shape.circle.radius,
                .mass = if (std.mem.eql(u8, ent.kind, "white_hole")) -raw_mass else raw_mass,
                .motion = specToMotionPath(ent.pos, ent.motion),
            };
            hole.well_count += 1;
        } else if (std.mem.eql(u8, ent.kind, "reflector")) {
            if (hole.reflector_count >= types.MAX_REFLECTORS) {
                if (maybe_report) |r| {
                    try r.add(maybe_alloc.?, .err, .entity_count_above_max, ent.id, null, "reflectors", "exceeded MAX_REFLECTORS ({d})", .{types.MAX_REFLECTORS});
                }
                continue;
            }
            if (ent.shape != .segment) continue;
            hole.reflectors[hole.reflector_count] = .{
                .half_length = ent.shape.segment.half_length,
                .angle = ent.rot,
                .thickness = ent.shape.segment.thickness,
                .motion = specToMotionPath(ent.pos, ent.motion),
            };
            hole.reflector_count += 1;
        } else if (std.mem.eql(u8, ent.kind, "accelerator") or std.mem.eql(u8, ent.kind, "decelerator")) {
            if (hole.speed_zone_count >= types.MAX_SPEED_ZONES) {
                if (maybe_report) |r| {
                    try r.add(maybe_alloc.?, .err, .entity_count_above_max, ent.id, null, "speed_zones", "exceeded MAX_SPEED_ZONES ({d})", .{types.MAX_SPEED_ZONES});
                }
                continue;
            }
            const shape: types.ColliderShape = switch (ent.shape) {
                .circle => |c| .{ .circle = c.radius },
                .rect => |r| .{ .rect = .{ .x = r.half_w, .y = r.half_h } },
                else => continue,
            };
            hole.speed_zones[hole.speed_zone_count] = .{
                .kind = if (std.mem.eql(u8, ent.kind, "accelerator")) .accelerator else .decelerator,
                .shape = shape,
                .rate = ent.getFloatProp("rate", 2.0),
                .motion = specToMotionPath(ent.pos, ent.motion),
            };
            hole.speed_zone_count += 1;
        } else if (std.mem.eql(u8, ent.kind, "wormhole")) {
            // Skip if already paired as partner of an earlier endpoint
            var already_seen = false;
            for (paired_wormholes[0..paired_count]) |seen_id| {
                if (seen_id == ent.id) {
                    already_seen = true;
                    break;
                }
            }
            if (already_seen) continue;

            const partner_id = ent.findLink("pair") orelse continue;
            const partner = level.findEntity(partner_id) orelse continue;
            if (!std.mem.eql(u8, partner.kind, "wormhole") or partner.id == ent.id) continue;
            if (ent.shape != .circle) continue;

            if (hole.wormhole_count >= types.MAX_WORMHOLE_PAIRS) {
                if (maybe_report) |r| {
                    try r.add(maybe_alloc.?, .err, .entity_count_above_max, ent.id, null, "wormholes", "exceeded MAX_WORMHOLE_PAIRS ({d})", .{types.MAX_WORMHOLE_PAIRS});
                }
                continue;
            }

            hole.wormholes[hole.wormhole_count] = .{
                .pair_id = @intCast(hole.wormhole_count),
                .radius = ent.shape.circle.radius,
                .motion_a = specToMotionPath(ent.pos, ent.motion),
                .motion_b = specToMotionPath(partner.pos, partner.motion),
            };
            hole.wormhole_count += 1;
            if (paired_count + 2 <= paired_wormholes.len) {
                paired_wormholes[paired_count] = ent.id;
                paired_wormholes[paired_count + 1] = partner.id;
                paired_count += 2;
            }
        } else if (std.mem.eql(u8, ent.kind, "block")) {
            if (hole.block_count >= types.MAX_BLOCKS) {
                if (maybe_report) |r| {
                    try r.add(maybe_alloc.?, .err, .entity_count_above_max, ent.id, null, "blocks", "exceeded MAX_BLOCKS ({d})", .{types.MAX_BLOCKS});
                }
                continue;
            }
            if (ent.shape != .rect) continue;
            const hp = std.math.clamp(ent.getIntProp("max_hp", 0), 0, 255);
            hole.blocks[hole.block_count] = .{
                .half_extents = .{ .x = ent.shape.rect.half_w, .y = ent.shape.rect.half_h },
                .max_hp = @intCast(hp),
                .motion = specToMotionPath(ent.pos, ent.motion),
            };
            hole.block_count += 1;
        } else if (std.mem.eql(u8, ent.kind, "target")) {
            if (hole.target_count >= types.MAX_TARGETS) {
                if (maybe_report) |r| {
                    try r.add(maybe_alloc.?, .err, .entity_count_above_max, ent.id, null, "targets", "exceeded MAX_TARGETS ({d})", .{types.MAX_TARGETS});
                }
                continue;
            }
            if (ent.shape != .circle) continue;
            const hp = std.math.clamp(ent.getIntProp("max_hp", 1), 1, 255);
            hole.targets[hole.target_count] = .{
                .radius = ent.shape.circle.radius,
                .max_hp = @intCast(hp),
                .motion = specToMotionPath(ent.pos, ent.motion),
            };
            hole.target_count += 1;
        }
    }

    return hole;
}

fn motionPathAnchor(mp: types.MotionPath) fmt.Vec2 {
    const c = mp.anchorCenter();
    return .{ .x = c.x, .y = c.y };
}

fn motionPathToSpec(mp: types.MotionPath) fmt.MotionSpec {
    return switch (mp) {
        .static => .static,
        .patrol => |p| .{ .patrol = .{
            .dx = p.delta.x,
            .dy = p.delta.y,
            .freq_hz = p.freq_hz,
            .phase = p.phase,
        } },
        .orbit => |o| .{ .orbit = .{
            .radius = o.radius,
            .angular_vel = o.angular_vel,
            .phase = o.phase,
        } },
    };
}

fn specToMotionPath(anchor: fmt.Vec2, ms: fmt.MotionSpec) types.MotionPath {
    const a: types.Vec2 = .{ .x = anchor.x, .y = anchor.y };
    return switch (ms) {
        .static => .{ .static = a },
        .patrol => |p| .{ .patrol = .{
            .origin = a,
            .delta = .{ .x = p.dx, .y = p.dy },
            .freq_hz = p.freq_hz,
            .phase = p.phase,
        } },
        .orbit => |o| .{ .orbit = .{
            .center = a,
            .radius = o.radius,
            .angular_vel = o.angular_vel,
            .phase = o.phase,
        } },
    };
}

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

fn expectMotionEql(a: types.MotionPath, b: types.MotionPath) !void {
    try testing.expectEqual(std.meta.activeTag(a), std.meta.activeTag(b));
    for ([_]f32{ 0.0, 0.75, 1.5, 2.3 }) |t| {
        const pa = a.positionAt(t);
        const pb = b.positionAt(t);
        try testing.expectApproxEqAbs(pa.x, pb.x, 1e-3);
        try testing.expectApproxEqAbs(pa.y, pb.y, 1e-3);
    }
}

test "level_adapter round-trips all 10 fixture TEST_HOLES through JSON as standalone levels" {
    const fixtures = @import("test_fixtures.zig");
    const alloc = testing.allocator;

    for (fixtures.TEST_HOLES) |orig| {
        var lvl = try holeSpecToLevel(alloc, &orig);
        defer lvl.deinit(alloc);

        const json_bytes = try fmt.json.serializeLevel(alloc, &lvl);
        defer alloc.free(json_bytes);

        var parsed = try fmt.json.parseLevel(alloc, json_bytes);
        defer parsed.deinit(alloc);

        var conv = try levelToHoleSpec(alloc, &parsed);
        defer conv.deinit(alloc);

        try testing.expect(conv.isValid());
        const got = conv.hole.?;

        try testing.expectEqual(1, got.hole_index);
        try testing.expect(std.mem.indexOf(u8, json_bytes, "hole_index") == null);
        try testing.expectEqualStrings(orig.nameSlice(), got.nameSlice());
        try testing.expectEqual(orig.par, got.par);
        try testing.expectApproxEqAbs(orig.tee_y, got.tee_y, 1e-3);

        try testing.expectEqual(orig.well_count, got.well_count);
        for (orig.wellSlice(), got.wellSlice()) |ow, gw| {
            try testing.expectApproxEqAbs(ow.core_radius, gw.core_radius, 1e-3);
            try testing.expectApproxEqAbs(ow.mass, gw.mass, 1e-3);
            try expectMotionEql(ow.motion, gw.motion);
        }

        try testing.expectEqual(orig.reflector_count, got.reflector_count);
        for (orig.reflectorSlice(), got.reflectorSlice()) |or_, gr| {
            try testing.expectApproxEqAbs(or_.half_length, gr.half_length, 1e-3);
            try testing.expectApproxEqAbs(or_.angle, gr.angle, 1e-3);
            try testing.expectApproxEqAbs(or_.thickness, gr.thickness, 1e-3);
            try expectMotionEql(or_.motion, gr.motion);
        }

        try testing.expectEqual(orig.speed_zone_count, got.speed_zone_count);
        for (orig.speedZoneSlice(), got.speedZoneSlice()) |oz, gz| {
            try testing.expectEqual(oz.kind, gz.kind);
            try testing.expectApproxEqAbs(oz.rate, gz.rate, 1e-3);
            try expectMotionEql(oz.motion, gz.motion);
        }

        try testing.expectEqual(orig.wormhole_count, got.wormhole_count);
        for (orig.wormholeSlice(), got.wormholeSlice()) |owh, gwh| {
            try testing.expectApproxEqAbs(owh.radius, gwh.radius, 1e-3);
            try expectMotionEql(owh.motion_a, gwh.motion_a);
            try expectMotionEql(owh.motion_b, gwh.motion_b);
        }

        try testing.expectEqual(orig.block_count, got.block_count);
        for (orig.blockSlice(), got.blockSlice()) |ob, gb| {
            try testing.expectApproxEqAbs(ob.half_extents.x, gb.half_extents.x, 1e-3);
            try testing.expectApproxEqAbs(ob.half_extents.y, gb.half_extents.y, 1e-3);
            try testing.expectEqual(ob.max_hp, gb.max_hp);
            try expectMotionEql(ob.motion, gb.motion);
        }

        try testing.expectEqual(orig.target_count, got.target_count);
        for (orig.targetSlice(), got.targetSlice()) |ot, gt| {
            try testing.expectApproxEqAbs(ot.radius, gt.radius, 1e-3);
            try testing.expectEqual(ot.max_hp, gt.max_hp);
            try expectMotionEql(ot.motion, gt.motion);
        }
    }
}

test "level_adapter reports actionable diagnostics for missing tee/target and over-capacity wells" {
    const alloc = testing.allocator;
    var lvl = try fmt.Level.init(alloc, GAME_ID, "broken", "Broken", SCHEMA.default_bounds);
    defer lvl.deinit(alloc);

    // Add MAX_WELLS + 1 wells across black + white holes, and omit tee and target
    for (0..types.MAX_WELLS + 1) |i| {
        const kind: []const u8 = if (i % 2 == 0) "black_hole" else "white_hole";
        const w = try lvl.addEntity(alloc, kind, .{ .x = 200.0 + @as(f32, @floatFromInt(i)) * 50.0, .y = 300.0 }, .{ .circle = .{ .radius = 20.0 } });
        try w.setProp(alloc, "mass", .{ .float = 1500.0 });
    }

    var conv = try levelToHoleSpec(alloc, &lvl);
    defer conv.deinit(alloc);

    try testing.expect(!conv.isValid());
    try testing.expect(conv.hole == null);
    try testing.expect(conv.report.errorCount() >= 3); // missing tee, missing target, exceeded MAX_WELLS

    // Best-effort preview_hole matches levelToPreviewHoleSpec and caps wells cleanly at MAX_WELLS
    const preview = levelToPreviewHoleSpec(&lvl);
    try testing.expectEqual(@as(usize, types.MAX_WELLS), conv.preview_hole.well_count);
    try testing.expectEqual(preview.well_count, conv.preview_hole.well_count);
}

test "level_adapter HoleSpec name is value-owned and survives Level.deinit in Game.startPracticeSpec" {
    const game_mod = @import("game.zig");
    const alloc = testing.allocator;

    const hole: types.HoleSpec = blk: {
        var lvl = try createStarterLevel(alloc);
        defer lvl.deinit(alloc);
        var conv = try levelToHoleSpec(alloc, &lvl);
        defer conv.deinit(alloc);
        try testing.expect(conv.isValid());
        break :blk conv.hole.?;
    };

    // `lvl` is freed above; `hole.nameSlice()` and `Game.renderSnapshot().holeNameSlice()` remain valid.
    try testing.expectEqualStrings("Custom Hole", hole.nameSlice());

    var game = try game_mod.Game.init(alloc, .{});
    defer game.deinit();
    try game.startPracticeSpec(hole);
    try testing.expectEqualStrings("Custom Hole", game.renderSnapshot().holeNameSlice());
}

test "legacy positions are ignored until CoursePack assigns publication order" {
    const a = testing.allocator;
    var starter = try createStarterLevel(a);
    defer starter.deinit(a);
    const fresh = try fmt.json.serializeLevel(a, &starter);
    defer a.free(fresh);
    try testing.expect(std.mem.indexOf(u8, fresh, "hole_index") == null);

    try starter.setMeta(a, "hole_index", .{ .int = 8 });
    try starter.setMeta(a, "extra", .{ .int = 42 });
    const bytes = try fmt.json.serializeLevel(a, &starter);
    defer a.free(bytes);
    var legacy = try fmt.json.parseLevel(a, bytes);
    defer legacy.deinit(a);
    try testing.expectEqual(42, legacy.getIntMeta("extra", 0));
    var result = try levelToHoleSpec(a, &legacy);
    defer result.deinit(a);
    try testing.expect(result.isValid());
    try testing.expectEqual(1, result.hole.?.hole_index);
    try testing.expectEqual(1, levelToPreviewHoleSpec(&legacy).hole_index);
    var course = try @import("course.zig").CoursePack.init(a, "test", "Test", 1, &.{ result.hole.?, result.hole.? });
    defer course.deinit(a);
    try testing.expectEqual(1, course.holes[0].hole_index);
    try testing.expectEqual(2, course.holes[1].hole_index);
}
