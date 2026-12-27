//! Right sidebar: Tier 2 Pinned Test-Shot controls and schema-driven Entity/Level Inspector,
//! as independent accordion sections in one clipped, scrollable column.
const std = @import("std");
const clay = @import("clay");
const gravity_sniper = @import("gravity_sniper");
const zlevel = @import("zlevel_editor");
const theme = @import("../../theme.zig");
const widgets = @import("../../widgets.zig");
const shell = @import("../../shell.zig");
const contract = @import("../../editor_contract.zig");
const chrome = @import("chrome.zig");
const commands = @import("commands.zig");
const ew = @import("widgets.zig");
const sidebar = @import("sidebar.zig");

const UiShell = shell.UiShell;
const EditorView = contract.EditorView;
const colors = theme.colors;
const types = gravity_sniper.types;

pub const RIGHT_PANEL_WIDTH: f32 = 258.0;
const PADDING: u16 = 8;
const TEXT_WIDTH: f32 = RIGHT_PANEL_WIDTH - 2.0 * @as(f32, PADDING) - 8.0;

pub const DragTracker = struct {
    was_dragging: bool,
    emitted_begin: bool = false,
    any_dragging: bool = false,

    fn noteSlider(self: *DragTracker, ui: *UiShell, slider_dragging: bool) void {
        if (!slider_dragging) return;
        self.any_dragging = true;
        if (!self.was_dragging and !self.emitted_begin) {
            ui.emitEditor(.{ .inspector_drag_state = true });
            self.emitted_begin = true;
        }
    }
};

pub fn build(ui: *UiShell, view: EditorView, tracker: *DragTracker) void {
    clay.open(clay.ElementId.initStatic("ed_right_panel"), .{
        .layout = .{
            .layout_direction = .top_to_bottom,
            .sizing = .{ .width = clay.SizingAxis.fixed(RIGHT_PANEL_WIDTH), .height = clay.SizingAxis.grow(.{}) },
            .padding = .{ .left = PADDING, .right = PADDING, .bottom = PADDING },
        },
        .background_color = colors.bar_bg,
        .border = .{ .color = colors.border_subtle, .width = .{ .left = 1 } },
    });
    defer clay.close();

    {
        sidebar.openHeader("INSPECTOR");
        defer clay.close();
        if (ew.iconButton(ui, clay.ElementId.initStatic("ed_right_hide"), .{
            .icon = .sidebar_right,
            .hint = "Hide Inspector (Ctrl+Alt+B)",
            .hint_side = .below_left,
        })) commands.Command.toggle_right_sidebar.run(ui);
    }

    const area = &ui.chrome.inspector_area;
    area.open(ui, chrome.INSPECTOR_SCROLL_ID, null, 6);
    defer area.close(chrome.INSPECTOR_SCROLL_ID);

    buildPinnedShotSection(ui, view);
    widgets.divider();
    switch (view.selected_ids.len) {
        0 => buildLevelInspector(ui, view),
        1 => if (view.level.findEntity(view.selected_ids[0])) |ent| buildEntityInspector(ui, view, ent, tracker),
        else => buildSelectionSummary(ui, view),
    }
}

/// Multi-selection panel: per-kind counts, structural commands and alignment.
fn buildSelectionSummary(ui: *UiShell, view: EditorView) void {
    if (ew.sectionHeader(ui, .selection, "SELECTION", colors.accent_cyan)) {
        clay.text(ui.fmt("{d} selected", .{view.selected_ids.len}), theme.strongText(theme.font.small, colors.text_primary));
        for (view.schema.entity_kinds) |kdef| {
            var count: usize = 0;
            for (view.selected_ids) |id| {
                const ent = view.level.findEntity(id) orelse continue;
                if (std.mem.eql(u8, ent.kind, kdef.kind)) count += 1;
            }
            if (count > 0) clay.text(ui.fmt("{d} x {s}", .{ count, kdef.label }), theme.mutedText());
        }
        openButtonRow();
        defer clay.close();
        if (ew.toolBtn(ui, "ed_sel_copy", "COPY", false, .ghost)) commands.Command.copy.run(ui);
        if (ew.toolBtn(ui, "ed_sel_dup", "DUPLICATE", false, .ghost)) commands.Command.duplicate.run(ui);
        if (ew.toolBtn(ui, "ed_sel_del", "DELETE", false, .danger)) commands.Command.delete.run(ui);
    }

    if (!ew.sectionHeader(ui, .alignment, "ALIGN", colors.accent_cyan)) return;
    {
        openButtonRow();
        defer clay.close();
        if (ew.toolBtn(ui, "ed_al_left", "LEFT", false, .ghost)) ui.emitEditor(.{ .align_selected = .left });
        if (ew.toolBtn(ui, "ed_al_cx", "CENTER X", false, .ghost)) ui.emitEditor(.{ .align_selected = .center_x });
        if (ew.toolBtn(ui, "ed_al_right", "RIGHT", false, .ghost)) ui.emitEditor(.{ .align_selected = .right });
    }
    {
        openButtonRow();
        defer clay.close();
        if (ew.toolBtn(ui, "ed_al_top", "TOP", false, .ghost)) ui.emitEditor(.{ .align_selected = .top });
        if (ew.toolBtn(ui, "ed_al_cy", "CENTER Y", false, .ghost)) ui.emitEditor(.{ .align_selected = .center_y });
        if (ew.toolBtn(ui, "ed_al_bottom", "BOTTOM", false, .ghost)) ui.emitEditor(.{ .align_selected = .bottom });
    }
}

fn openButtonRow() void {
    clay.openAuto(.{
        .layout = .{
            .layout_direction = .left_to_right,
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
            .child_gap = 4,
        },
    });
}

fn buildPinnedShotSection(ui: *UiShell, view: EditorView) void {
    const expanded = blk: {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .left_to_right,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .child_alignment = .{ .x = .left, .y = .center },
                .child_gap = 6,
            },
        });
        defer clay.close();

        const open = ew.sectionHeader(ui, .pinned_shot, "PINNED SHOT", colors.accent_gold);
        if (ew.toolBtn(ui, "ed_pin_tog", if (view.pinned_shot.enabled) "ON" else "OFF", view.pinned_shot.enabled, .ghost)) {
            var next = view.pinned_shot;
            next.enabled = !next.enabled;
            ui.emitEditor(.{ .set_pinned_shot = next });
        }
        break :blk open;
    };
    if (!expanded) return;
    if (!view.pinned_shot.enabled) {
        clay.textStatic("Off. Turn on to trace a test shot.", theme.mutedText());
        return;
    }

    const outcome_col = switch (view.pinned_outcome) {
        .hit_target => colors.accent_green,
        .hit_well, .hit_solid, .hit_block, .block_destroyed => colors.accent_coral,
        else => colors.accent_gold,
    };
    clay.text(
        ui.fmt("Outcome: {s} ({d}b/{d}w)", .{
            @tagName(view.pinned_outcome),
            view.pinned_bounces,
            view.pinned_warps,
        }),
        theme.strongText(theme.font.small, outcome_col),
    );

    const ang_res = widgets.slider(ui, "ed_pin_ang", view.pinned_shot.angle, .{
        .label = "Angle",
        .value_text = ui.fmt("{d:.2} rad", .{view.pinned_shot.angle}),
        .min = types.AIM_MIN_ANGLE,
        .max = types.AIM_MAX_ANGLE,
        .default = 0.0,
        .step = 0.01,
        .accent = colors.accent_gold,
    });
    if (ang_res.changed) {
        var next = view.pinned_shot;
        next.angle = ang_res.value;
        ui.emitEditor(.{ .set_pinned_shot = next });
    }

    const pwr_res = widgets.slider(ui, "ed_pin_pwr", view.pinned_shot.power, .{
        .label = "Power",
        .value_text = ui.fmt("{d}%", .{@as(u32, @intFromFloat(@round(view.pinned_shot.power * 100.0)))}),
        .min = 0.0,
        .max = 1.0,
        .default = types.DEFAULT_POWER,
        .step = 0.01,
        .accent = colors.accent_gold,
    });
    if (pwr_res.changed) {
        var next = view.pinned_shot;
        next.power = pwr_res.value;
        ui.emitEditor(.{ .set_pinned_shot = next });
    }

    const st_res = widgets.slider(ui, "ed_pin_t", view.pinned_shot.start_t, .{
        .label = "Fire Time",
        .value_text = ui.fmt("{d:.2}s", .{view.pinned_shot.start_t}),
        .min = 0.0,
        .max = 5.0,
        .default = 0.0,
        .step = 0.05,
        .accent = colors.accent_gold,
    });
    if (st_res.changed) {
        var next = view.pinned_shot;
        next.start_t = st_res.value;
        ui.emitEditor(.{ .set_pinned_shot = next });
    }
}

fn buildLevelInspector(ui: *UiShell, view: EditorView) void {
    if (!ew.sectionHeader(ui, .level_settings, "LEVEL SETTINGS", colors.accent_cyan)) return;
    clay.textStatic("Level Name", theme.mutedText());
    if (widgets.TextField.draw(ui, clay.ElementId.initStatic("ed_name"), view.level.name) == .commit) ui.emitEditor(.{ .metadata = .{ .field = .name, .value = ui.field.text() } });
    clay.textStatic("Level ID", theme.mutedText());
    if (widgets.TextField.draw(ui, clay.ElementId.initStatic("ed_id"), view.level.id) == .commit) ui.emitEditor(.{ .metadata = .{ .field = .id, .value = ui.field.text() } });
    clay.textStatic("Clears stay under the old ID.", theme.coloredText(theme.font.small, colors.accent_gold));
    if (view.active_file_path) |fp| {
        ew.fitText(ui, fp, TEXT_WIDTH, theme.coloredText(theme.font.small, colors.accent_gold), .middle);
    } else {
        clay.textStatic("Path: Unsaved (Save creates in levels/)", theme.mutedText());
    }

    const par = view.level.getIntMeta("par", 3);
    if (ew.stepperRow(ui, "ed_meta_par", "Par", ui.fmt("{d}", .{par}))) |delta| {
        const next_par = std.math.clamp(par + delta, 1, 9);
        if (next_par != par) {
            ui.emitEditor(.{ .set_par = next_par });
        }
    }

    const grid_res = widgets.slider(ui, "ed_grid_step", view.camera.grid_spacing, .{
        .label = "Grid Spacing",
        .value_text = ui.fmt("{d:.0}px", .{view.camera.grid_spacing}),
        .min = 10.0,
        .max = 80.0,
        .default = 20.0,
        .step = 10.0,
        .accent = colors.accent_cyan,
    });
    if (grid_res.changed) {
        ui.emitEditor(.{ .set_grid_spacing = grid_res.value });
    }

    clay.textStatic("Tip: Scroll to zoom, Right-drag to pan, Alt bypasses snap.", theme.mutedText());
}

fn buildEntityInspector(
    ui: *UiShell,
    view: EditorView,
    ent: *const zlevel.format.Entity,
    tracker: *DragTracker,
) void {
    const kdef = view.schema.findKind(ent.kind);
    const kind_label = if (kdef) |k| k.label else ent.kind;

    // Header + Duplicate / Delete
    {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .left_to_right,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .child_gap = 4,
                .child_alignment = .{ .x = .left, .y = .center },
            },
        });
        defer clay.close();

        clay.text(ui.fmt("#{d} {s}", .{ ent.id, kind_label }), theme.strongText(theme.font.small, colors.text_primary));
        ew.spacer();
        if (ew.toolBtn(ui, "ed_ent_dup", "DUP", false, .ghost)) {
            ui.emitEditor(.duplicate_selected);
            return;
        }
        if (ew.toolBtn(ui, "ed_ent_del", "DEL", false, .danger)) {
            ui.emitEditor(.delete_selected);
            return;
        }
    }

    if (ew.sectionHeader(ui, .transform, "TRANSFORM", colors.accent_cyan)) buildTransform(ui, view, ent, kdef, tracker);

    const can_switch_shape = if (kdef) |k| k.allowed_shapes.len > 1 else false;
    if (ent.shape != .point or can_switch_shape) {
        if (ew.sectionHeader(ui, .shape, "SHAPE", colors.accent_cyan)) buildShape(ui, ent, kdef, tracker);
    }
    if (kdef) |k| {
        if (k.props.len > 0 and ew.sectionHeader(ui, .properties, "PROPERTIES", colors.accent_cyan)) {
            buildProperties(ui, ent, k, tracker);
        }
    }
    if (kdef == null or kdef.?.supports_motion) {
        if (ew.sectionHeader(ui, .motion, "MOTION", colors.accent_cyan)) buildMotion(ui, ent, tracker);
    }
}

fn buildTransform(
    ui: *UiShell,
    view: EditorView,
    ent: *const zlevel.format.Entity,
    kdef: ?*const zlevel.format.EntityKindDef,
    tracker: *DragTracker,
) void {
    const x_locked = if (kdef) |k| k.axis_lock == .lock_x else false;
    if (!x_locked) {
        const x_res = widgets.slider(ui, "ed_pos_x", ent.pos.x, .{
            .label = "Anchor X",
            .value_text = ui.fmt("{d:.0}", .{ent.pos.x}),
            .min = 0.0,
            .max = view.level.bounds.width,
            .default = view.level.bounds.width * 0.5,
            .step = 5.0,
        });
        tracker.noteSlider(ui, x_res.dragging);
        if (x_res.changed) ui.emitEditor(.{ .set_selected_pos_x = x_res.value });
    } else {
        clay.text(ui.fmt("Anchor X: {d:.0} (locked)", .{ent.pos.x}), theme.mutedText());
    }

    const min_y: f32 = if (kdef) |k| switch (k.axis_lock) {
        .lock_x => |lx| lx.min_y,
        else => 0.0,
    } else 0.0;
    const max_y: f32 = if (kdef) |k| switch (k.axis_lock) {
        .lock_x => |lx| lx.max_y,
        else => view.level.bounds.height,
    } else view.level.bounds.height;

    const y_res = widgets.slider(ui, "ed_pos_y", ent.pos.y, .{
        .label = "Anchor Y",
        .value_text = ui.fmt("{d:.0}", .{ent.pos.y}),
        .min = min_y,
        .max = max_y,
        .default = view.level.bounds.height * 0.5,
        .step = 5.0,
    });
    tracker.noteSlider(ui, y_res.dragging);
    if (y_res.changed) ui.emitEditor(.{ .set_selected_pos_y = y_res.value });

    // Rotation (if supported)
    if (kdef != null and kdef.?.supports_rotation) {
        const rot_res = widgets.slider(ui, "ed_rot", ent.rot, .{
            .label = "Rotation",
            .value_text = ui.fmt("{d:.2} rad", .{ent.rot}),
            .min = -std.math.pi,
            .max = std.math.pi,
            .default = 0.0,
            .step = 0.02,
        });
        tracker.noteSlider(ui, rot_res.dragging);
        if (rot_res.changed) ui.emitEditor(.{ .set_selected_rot = rot_res.value });
    }
}

fn buildShape(
    ui: *UiShell,
    ent: *const zlevel.format.Entity,
    kdef: ?*const zlevel.format.EntityKindDef,
    tracker: *DragTracker,
) void {
    if (kdef) |kd| {
        if (kd.allowed_shapes.len > 1) {
            clay.openAuto(.{
                .layout = .{
                    .layout_direction = .left_to_right,
                    .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                    .child_gap = 4,
                },
            });
            defer clay.close();

            if (ew.toolBtn(ui, "ed_sh_circ", "Circle", ent.shape == .circle, .ghost) and ent.shape != .circle) {
                ui.emitEditor(.{ .set_selected_shape_kind = .circle });
            }
            if (ew.toolBtn(ui, "ed_sh_rect", "Rect", ent.shape == .rect, .ghost) and ent.shape != .rect) {
                ui.emitEditor(.{ .set_selected_shape_kind = .rect });
            }
        }
    }

    switch (ent.shape) {
        .point => {},
        .circle => |c| {
            const min_r = if (kdef) |k| k.min_radius else 8.0;
            const max_r = if (kdef) |k| k.max_radius else 240.0;
            const r_res = widgets.slider(ui, "ed_sh_rad", c.radius, .{
                .label = "Radius",
                .value_text = ui.fmt("{d:.0}", .{c.radius}),
                .min = min_r,
                .max = max_r,
                .default = 24.0,
                .step = 1.0,
            });
            tracker.noteSlider(ui, r_res.dragging);
            if (r_res.changed) ui.emitEditor(.{ .set_selected_circle_radius = r_res.value });
        },
        .rect => |r| {
            const min_e = if (kdef) |k| k.min_half_extent else 8.0;
            const max_e = if (kdef) |k| k.max_half_extent else 400.0;
            const hw_res = widgets.slider(ui, "ed_sh_hw", r.half_w, .{
                .label = "Half W",
                .value_text = ui.fmt("{d:.0}", .{r.half_w}),
                .min = min_e,
                .max = max_e,
                .default = 16.0,
                .step = 2.0,
            });
            tracker.noteSlider(ui, hw_res.dragging);
            if (hw_res.changed) ui.emitEditor(.{ .set_selected_rect_half_w = hw_res.value });

            const hh_res = widgets.slider(ui, "ed_sh_hh", r.half_h, .{
                .label = "Half H",
                .value_text = ui.fmt("{d:.0}", .{r.half_h}),
                .min = min_e,
                .max = max_e,
                .default = 100.0,
                .step = 2.0,
            });
            tracker.noteSlider(ui, hh_res.dragging);
            if (hh_res.changed) ui.emitEditor(.{ .set_selected_rect_half_h = hh_res.value });
        },
        .segment => |s| {
            const min_l = if (kdef) |k| k.min_half_length else 20.0;
            const max_l = if (kdef) |k| k.max_half_length else 300.0;
            const len_res = widgets.slider(ui, "ed_sh_len", s.half_length, .{
                .label = "Half Len",
                .value_text = ui.fmt("{d:.0}", .{s.half_length}),
                .min = min_l,
                .max = max_l,
                .default = 100.0,
                .step = 2.0,
            });
            tracker.noteSlider(ui, len_res.dragging);
            if (len_res.changed) ui.emitEditor(.{ .set_selected_segment_half_len = len_res.value });
        },
    }
}

/// Schema-driven typed properties.
fn buildProperties(
    ui: *UiShell,
    ent: *const zlevel.format.Entity,
    kd: *const zlevel.format.EntityKindDef,
    tracker: *DragTracker,
) void {
    for (kd.props, 0..) |pdef, pidx| {
        switch (pdef.prop_type) {
            .float => {
                const cur = ent.getFloatProp(pdef.name, @floatCast(pdef.default_value.float));
                const min_v: f32 = if (pdef.min_value) |v| @floatCast(v) else 0.0;
                const max_v: f32 = if (pdef.max_value) |v| @floatCast(v) else 1000.0;
                const res = widgets.sliderIndexed(ui, "ed_prop_fl", @intCast(pidx), cur, .{
                    .label = pdef.label,
                    .value_text = ui.fmt("{d:.1}", .{cur}),
                    .min = min_v,
                    .max = max_v,
                    .default = @floatCast(pdef.default_value.float),
                    .step = @floatCast(pdef.step),
                    .accent = colors.accent_cyan,
                });
                tracker.noteSlider(ui, res.dragging);
                if (res.changed) {
                    ui.emitEditor(.{ .set_selected_prop_float = .{
                        .name = pdef.name,
                        .value = @floatCast(res.value),
                    } });
                }
            },
            .int => {
                const cur = ent.getIntProp(pdef.name, pdef.default_value.int);
                const min_i: i64 = if (pdef.min_value) |v| @intFromFloat(v) else 0;
                const max_i: i64 = if (pdef.max_value) |v| @intFromFloat(v) else 100;
                if (ew.stepperRowIndexed(ui, "ed_prop_int", @intCast(pidx), pdef.label, ui.fmt("{d}", .{cur}))) |delta| {
                    const next = std.math.clamp(cur + delta, min_i, max_i);
                    if (next != cur) {
                        ui.emitEditor(.{ .set_selected_prop_int = .{
                            .name = pdef.name,
                            .value = next,
                        } });
                    }
                }
            },
            else => {},
        }
    }
}

fn buildMotion(ui: *UiShell, ent: *const zlevel.format.Entity, tracker: *DragTracker) void {
    {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .left_to_right,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .child_gap = 4,
            },
        });
        defer clay.close();

        if (ew.toolBtn(ui, "ed_mot_static", "Static", ent.motion == .static, .ghost) and ent.motion != .static) {
            ui.emitEditor(.{ .set_selected_motion_kind = .static });
        }
        if (ew.toolBtn(ui, "ed_mot_patrol", "Patrol", ent.motion == .patrol, .ghost) and ent.motion != .patrol) {
            ui.emitEditor(.{ .set_selected_motion_kind = .patrol });
        }
        if (ew.toolBtn(ui, "ed_mot_orbit", "Orbit", ent.motion == .orbit, .ghost) and ent.motion != .orbit) {
            ui.emitEditor(.{ .set_selected_motion_kind = .orbit });
        }
    }

    switch (ent.motion) {
        .static => {},
        .patrol => |p| {
            const dx_r = widgets.slider(ui, "ed_pat_dx", p.dx, .{
                .label = "Patrol dX",
                .value_text = ui.fmt("{d:.0}", .{p.dx}),
                .min = -260.0,
                .max = 260.0,
                .default = 0.0,
                .step = 5.0,
            });
            tracker.noteSlider(ui, dx_r.dragging);
            if (dx_r.changed) ui.emitEditor(.{ .set_selected_patrol_dx = dx_r.value });

            const dy_r = widgets.slider(ui, "ed_pat_dy", p.dy, .{
                .label = "Patrol dY",
                .value_text = ui.fmt("{d:.0}", .{p.dy}),
                .min = -260.0,
                .max = 260.0,
                .default = 100.0,
                .step = 5.0,
            });
            tracker.noteSlider(ui, dy_r.dragging);
            if (dy_r.changed) ui.emitEditor(.{ .set_selected_patrol_dy = dy_r.value });

            const f_r = widgets.slider(ui, "ed_pat_f", p.freq_hz, .{
                .label = "Freq (Hz)",
                .value_text = ui.fmt("{d:.2}", .{p.freq_hz}),
                .min = 0.05,
                .max = 1.5,
                .default = 0.22,
                .step = 0.02,
            });
            tracker.noteSlider(ui, f_r.dragging);
            if (f_r.changed) ui.emitEditor(.{ .set_selected_patrol_freq = f_r.value });

            buildStartPhaseSlider(ui, p.phase, tracker);
        },
        .orbit => |o| {
            const r_r = widgets.slider(ui, "ed_orb_r", o.radius, .{
                .label = "Orbit Radius",
                .value_text = ui.fmt("{d:.0}", .{o.radius}),
                .min = 10.0,
                .max = 240.0,
                .default = 65.0,
                .step = 5.0,
            });
            tracker.noteSlider(ui, r_r.dragging);
            if (r_r.changed) ui.emitEditor(.{ .set_selected_orbit_radius = r_r.value });

            const w_r = widgets.slider(ui, "ed_orb_w", o.angular_vel, .{
                .label = "Angular Vel",
                .value_text = ui.fmt("{d:.2}", .{o.angular_vel}),
                .min = -3.0,
                .max = 3.0,
                .default = 0.85,
                .step = 0.05,
            });
            tracker.noteSlider(ui, w_r.dragging);
            if (w_r.changed) ui.emitEditor(.{ .set_selected_orbit_angular_vel = w_r.value });

            buildStartPhaseSlider(ui, o.phase, tracker);
        },
    }
}

/// Starting angle shared by both motions, shown as normalized degrees.
fn buildStartPhaseSlider(ui: *UiShell, phase: f32, tracker: *DragTracker) void {
    const degrees = std.math.radiansToDegrees(zlevel.core.geometry.normalizeRadians(phase));
    const res = widgets.slider(ui, "ed_mot_phase", degrees, .{
        .label = "Start Phase",
        .value_text = ui.fmt("{d:.0} deg", .{degrees}),
        .min = 0.0,
        .max = 360.0,
        .default = 0.0,
        .step = 1.0,
    });
    tracker.noteSlider(ui, res.dragging);
    if (res.changed) ui.emitEditor(.{ .set_selected_start_phase_deg = res.value });
}
