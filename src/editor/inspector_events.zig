//! Generic `zlevel_editor.core.Editor` inspector field-patch handler for `EditorEvent`.
//!
//! Translates entity transform, shape, property, and analytical-motion inspector events
//! into `zlevel.core.Editor` mutations without touching Gravity Sniper preview/solver state.
const std = @import("std");
const zlevel = @import("zlevel_editor");
const editor_contract = @import("../ui/editor_contract.zig");

pub const EditorEvent = editor_contract.EditorEvent;

/// Applies `ev` to `editor` if it is a pure inspector/document field mutation.
/// Returns `true` if handled, or `false` if `EditorHost` should handle it.
pub fn applyInspectorEvent(editor: *zlevel.core.Editor, ev: EditorEvent) !bool {
    switch (ev) {
        .metadata => |edit| {
            try editor.beginEditTransaction();
            errdefer _ = editor.history.rollbackTransaction(editor.allocator, &editor.level);
            switch (edit.field) {
                .name => try editor.level.setName(editor.allocator, edit.value),
                .id => try editor.level.setId(editor.allocator, edit.value),
            }
            _ = try editor.commitEditTransaction();
        },
        .inspector_drag_state => |dragging| {
            if (dragging) {
                if (!editor.history.hasActiveTransaction()) {
                    try editor.beginEditTransaction();
                }
            } else if (editor.history.hasActiveTransaction() and editor.drag == .none) {
                _ = try editor.commitEditTransaction();
            }
        },
        .set_selected_pos_x => |x| {
            if (editor.selectedEntity()) |ent| {
                _ = try editor.setSelectedPos(.{ .x = x, .y = ent.pos.y });
            }
        },
        .set_selected_pos_y => |y| {
            if (editor.selectedEntity()) |ent| {
                _ = try editor.setSelectedPos(.{ .x = ent.pos.x, .y = y });
            }
        },
        .set_selected_rot => |rot| _ = try editor.setSelectedRot(rot),
        .set_selected_shape_kind => |sk| _ = try editor.setSelectedShapeKind(sk),
        .set_selected_circle_radius => |rad| {
            if (editor.selectedEntity()) |ent| {
                if (ent.shape == .circle) {
                    _ = try editor.setSelectedShape(.{ .circle = .{ .radius = rad } });
                }
            }
        },
        .set_selected_rect_half_w => |hw| {
            if (editor.selectedEntity()) |ent| {
                if (ent.shape == .rect) {
                    _ = try editor.setSelectedShape(.{ .rect = .{ .half_w = hw, .half_h = ent.shape.rect.half_h } });
                }
            }
        },
        .set_selected_rect_half_h => |hh| {
            if (editor.selectedEntity()) |ent| {
                if (ent.shape == .rect) {
                    _ = try editor.setSelectedShape(.{ .rect = .{ .half_w = ent.shape.rect.half_w, .half_h = hh } });
                }
            }
        },
        .set_selected_segment_half_len => |hl| {
            if (editor.selectedEntity()) |ent| {
                if (ent.shape == .segment) {
                    _ = try editor.setSelectedShape(.{ .segment = .{ .half_length = hl, .thickness = ent.shape.segment.thickness } });
                }
            }
        },
        .set_selected_prop_float => |pf| _ = try editor.setSelectedProp(pf.name, .{ .float = pf.value }),
        .set_selected_prop_int => |pi| _ = try editor.setSelectedProp(pi.name, .{ .int = pi.value }),
        .set_selected_motion_kind => |mk| {
            if (editor.selectedEntity()) |ent| {
                if (std.meta.activeTag(ent.motion) != mk) {
                    const next_motion: zlevel.format.MotionSpec = switch (mk) {
                        .static => .static,
                        .patrol => .{ .patrol = .{ .dx = 0.0, .dy = 100.0, .freq_hz = 0.22, .phase = 0.0 } },
                        .orbit => .{ .orbit = .{ .radius = 65.0, .angular_vel = 0.85, .phase = 0.0 } },
                    };
                    _ = try editor.setSelectedMotion(next_motion);
                }
            }
        },
        .set_selected_patrol_dx => |dx| {
            if (editor.selectedEntity()) |ent| {
                if (ent.motion == .patrol) {
                    var p = ent.motion.patrol;
                    p.dx = dx;
                    _ = try editor.setSelectedMotion(.{ .patrol = p });
                }
            }
        },
        .set_selected_patrol_dy => |dy| {
            if (editor.selectedEntity()) |ent| {
                if (ent.motion == .patrol) {
                    var p = ent.motion.patrol;
                    p.dy = dy;
                    _ = try editor.setSelectedMotion(.{ .patrol = p });
                }
            }
        },
        .set_selected_patrol_freq => |freq| {
            if (editor.selectedEntity()) |ent| {
                if (ent.motion == .patrol) {
                    var p = ent.motion.patrol;
                    p.freq_hz = freq;
                    _ = try editor.setSelectedMotion(.{ .patrol = p });
                }
            }
        },
        .set_selected_orbit_radius => |r| {
            if (editor.selectedEntity()) |ent| {
                if (ent.motion == .orbit) {
                    var o = ent.motion.orbit;
                    o.radius = r;
                    _ = try editor.setSelectedMotion(.{ .orbit = o });
                }
            }
        },
        .set_selected_orbit_angular_vel => |w| {
            if (editor.selectedEntity()) |ent| {
                if (ent.motion == .orbit) {
                    var o = ent.motion.orbit;
                    o.angular_vel = w;
                    _ = try editor.setSelectedMotion(.{ .orbit = o });
                }
            }
        },
        .set_selected_start_phase_deg => |degrees| {
            if (editor.selectedEntity()) |ent| {
                const phase = zlevel.core.geometry.normalizeRadians(std.math.degreesToRadians(degrees));
                var motion = ent.motion;
                switch (motion) {
                    .static => {},
                    .patrol => |*p| p.phase = phase,
                    .orbit => |*o| o.phase = phase,
                }
                _ = try editor.setSelectedMotion(motion);
            }
        },
        else => return false,
    }
    return true;
}
