//! Unified tabbed Settings modal (`Display` | `Audio` | `Controls`) styled as a clean PC-game
//! two-column horizontal settings panel (`Label | Control`) with a fixed footer action bar.
//!
//! In the `Display` tab:
//! - `Render Scale` and `UI Scale` apply immediately with live preview.
//! - `Display Mode` and `Resolution` stage a draft committed via the pinned footer `Apply Changes`
//!   button, triggering a 10-second `Keep / Revert` confirmation overlay.
//! In the `Audio` tab:
//! - `Master`, `Music`, and `SFX` volume levels and mute toggles apply immediately with live mix updates.
const std = @import("std");
const clay = @import("clay");
const ui_audio = @import("../audio.zig");
const ui_display = @import("../display.zig");
const ui_input = @import("../input.zig");
const theme = @import("../theme.zig");
const widgets = @import("../widgets.zig");
const shell = @import("../shell.zig");

const GameAction = ui_input.GameAction;
const UiShell = shell.UiShell;
const UiView = shell.UiView;
const colors = theme.colors;
const space = theme.space;
const radius = theme.radius;

const CARD_WIDTH: f32 = 680.0;
const CONTROL_COL_WIDTH: f32 = 380.0;

pub fn build(ui: *UiShell, view: UiView) void {
    widgets.openModalBackdrop("settings_backdrop");
    defer clay.close();

    if (view.display_confirm) |confirm| {
        buildDisplayConfirmCard(ui, confirm);
        return;
    }

    clay.open(clay.ElementId.initStatic("settings_card"), .{
        .layout = .{
            .layout_direction = .top_to_bottom,
            .sizing = .{ .width = clay.SizingAxis.fixed(CARD_WIDTH), .height = clay.SizingAxis.fit(.{}) },
            .padding = clay.Padding.axes(24, 18),
            .child_gap = 12,
        },
        .background_color = colors.card_bg,
        .corner_radius = clay.CornerRadius.all(radius.lg),
        .border = .{ .color = colors.border_accent, .width = clay.BorderWidth.outside(2) },
    });
    defer clay.close();

    // Header row: SETTINGS title on the left, inline tab buttons on the right.
    {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .left_to_right,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .child_gap = space.sm,
                .child_alignment = .{ .x = .left, .y = .center },
            },
        });
        defer clay.close();

        clay.textStatic("SETTINGS", theme.strongText(theme.font.heading, colors.accent_cyan));

        {
            clay.openAuto(.{ .layout = .{ .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(1) } } });
            defer clay.close();
        }

        if (tabButton(ui, "settings_tab_display", "Display", view.settings_tab == .display)) {
            ui.emit(.{ .select_settings_tab = .display });
        }
        if (tabButton(ui, "settings_tab_audio", "Audio", view.settings_tab == .audio)) {
            ui.emit(.{ .select_settings_tab = .audio });
        }
        if (tabButton(ui, "settings_tab_controls", "Controls", view.settings_tab == .controls)) {
            ui.emit(.{ .select_settings_tab = .controls });
        }
    }

    widgets.divider();

    switch (view.settings_tab) {
        .display => buildDisplayTab(ui, view),
        .audio => buildAudioTab(ui, view),
        .controls => buildControlsTab(ui, view),
    }
}

fn buildDisplayConfirmCard(ui: *UiShell, confirm: shell.DisplayConfirmView) void {
    widgets.openCard("confirm_display_card", 460);
    defer clay.close();

    const secs_left: u32 = @intFromFloat(@ceil(@max(0.0, confirm.remaining_sec)));

    {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .top_to_bottom,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .child_gap = space.xs,
                .child_alignment = .{ .x = .center, .y = .top },
            },
        });
        defer clay.close();

        clay.textStatic("KEEP DISPLAY SETTINGS?", theme.strongText(theme.font.heading, colors.accent_gold));
        clay.text(
            ui.fmt("Reverting to {s} ({d}x{d}) in {d}s...", .{
                confirm.previous_mode.label(),
                confirm.previous_resolution.width,
                confirm.previous_resolution.height,
                secs_left,
            }),
            theme.bodyText(),
        );
        clay.textStatic("Press ESC or click Revert if the display looks wrong.", theme.mutedText());
    }

    widgets.divider();

    {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .left_to_right,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .child_gap = space.sm,
            },
        });
        defer clay.close();

        if (widgets.fullButton(ui, "confirm_display_keep", "Keep Changes", .primary, .{ .preferred = true })) {
            ui.emit(.confirm_display_mode);
        }
        if (widgets.fullButton(ui, "confirm_display_revert", "Revert Now", .danger, .{})) {
            ui.emit(.revert_display_mode);
        }
    }
}

fn buildDisplayTab(ui: *UiShell, view: UiView) void {
    const draft = view.display_draft;
    const active = view.display_config;
    const metrics = view.display_metrics;
    const mon_res = view.monitor_resolution;

    // Settings rows (Label | Control)
    {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .top_to_bottom,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .child_gap = 8,
            },
        });
        defer clay.close();

        // 1. Display Mode
        {
            openSettingRow("Display Mode");
            defer closeSettingRow();

            const it = widgets.openPicker(ui, "settings_mode_picker");
            defer widgets.closePicker(it);

            if (it.delta != 0) {
                const next_mode = widgets.stepEnum(ui_display.WindowMode, draft.window_mode, it.delta);
                if (next_mode != draft.window_mode) {
                    ui.emit(.{ .set_draft_window_mode = next_mode });
                }
            }

            if (widgets.segmentedOption(ui, "mode_windowed", "Windowed", draft.window_mode == .windowed)) {
                ui.emit(.{ .set_draft_window_mode = .windowed });
            }
            if (widgets.segmentedOption(ui, "mode_borderless", "Borderless", draft.window_mode == .borderless)) {
                ui.emit(.{ .set_draft_window_mode = .borderless });
            }
            if (widgets.segmentedOption(ui, "mode_fullscreen", "Fullscreen", draft.window_mode == .fullscreen)) {
                ui.emit(.{ .set_draft_window_mode = .fullscreen });
            }
        }

        // 2. Resolution (locked & muted in Borderless, never shifting row height)
        {
            openSettingRow("Resolution");
            defer closeSettingRow();

            if (draft.window_mode == .borderless) {
                clay.openAuto(.{
                    .layout = .{
                        .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(40) },
                        .padding = clay.Padding.axes(14, 6),
                        .child_alignment = .{ .x = .center, .y = .center },
                    },
                    .background_color = colors.bar_bg,
                    .corner_radius = clay.CornerRadius.all(radius.sm),
                    .border = .{ .color = colors.border_subtle, .width = clay.BorderWidth.outside(1) },
                });
                defer clay.close();

                clay.text(
                    ui.fmt("{d}x{d} (Native)", .{ mon_res.width, mon_res.height }),
                    theme.coloredText(theme.font.body, colors.text_muted),
                );
            } else {
                const list = if (view.available_resolutions.len > 0)
                    view.available_resolutions
                else
                    &ui_display.STANDARD_RESOLUTIONS;
                const cur_idx = ui_display.findOrNearestResolutionIndex(list, draft.window_resolution);
                const is_native = draft.window_resolution.eql(mon_res);
                const res_label = if (is_native)
                    ui.fmt("{d}x{d} (Native)", .{ draft.window_resolution.width, draft.window_resolution.height })
                else
                    ui.fmt("{d}x{d}", .{ draft.window_resolution.width, draft.window_resolution.height });

                const delta = stepperRow(ui, "settings_res_picker", "res_prev", "res_next", res_label, cur_idx > 0, cur_idx + 1 < list.len);
                if (delta != 0) {
                    const max_i: i64 = @intCast(list.len - 1);
                    const next_i: usize = @intCast(std.math.clamp(@as(i64, @intCast(cur_idx)) + delta, 0, max_i));
                    if (!list[next_i].eql(draft.window_resolution)) {
                        ui.emit(.{ .set_draft_resolution = list[next_i] });
                    }
                }
            }
        }

        // 3. Render Scale (live immediate apply -> scales offscreen .scene target)
        {
            openSettingRow("Render Scale");
            defer closeSettingRow();

            const vals = ui_display.RenderScale.all;
            const cur_idx = std.mem.indexOfScalar(ui_display.RenderScale, &vals, active.render_scale) orelse 0;
            const delta = stepperRow(
                ui,
                "settings_render_scale_picker",
                "render_scale_prev",
                "render_scale_next",
                active.render_scale.label(),
                cur_idx > 0,
                cur_idx + 1 < vals.len,
            );
            if (delta != 0) {
                const next_rs = widgets.stepEnum(ui_display.RenderScale, active.render_scale, delta);
                if (next_rs != active.render_scale) {
                    ui.emit(.{ .set_render_scale = next_rs });
                }
            }
        }

        // 4. UI Scale (live immediate apply -> Auto, 100%..250%)
        {
            openSettingRow("UI Scale");
            defer closeSettingRow();

            const vals = ui_display.UiScalePreset.all;
            const cur_idx = std.mem.indexOfScalar(ui_display.UiScalePreset, &vals, active.ui_scale) orelse 0;
            const scale_label = if (active.ui_scale == .auto)
                ui.fmt("Auto ({d}%)", .{metrics.effectivePercent()})
            else
                active.ui_scale.label();

            const delta = stepperRow(
                ui,
                "settings_ui_scale_picker",
                "ui_scale_prev",
                "ui_scale_next",
                scale_label,
                cur_idx > 0,
                cur_idx + 1 < vals.len,
            );
            if (delta != 0) {
                const next_sc = widgets.stepEnum(ui_display.UiScalePreset, active.ui_scale, delta);
                if (next_sc != active.ui_scale) {
                    ui.emit(.{ .set_ui_scale = next_sc });
                }
            }
        }
    }

    // Contextual info strip (fixed-height visual footer note — zero layout jumping)
    {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .top_to_bottom,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .padding = clay.Padding.axes(12, 8),
                .child_gap = 2,
            },
            .background_color = colors.bar_bg,
            .corner_radius = clay.CornerRadius.all(radius.sm),
            .border = .{ .color = colors.border_subtle, .width = clay.BorderWidth.outside(1) },
        });
        defer clay.close();

        const has_pending = !draft.modeOrResolutionEql(active);
        if (metrics.was_clamped) {
            const req_pct: u32 = @intFromFloat(@round(metrics.requested_scale * 100.0));
            clay.text(
                ui.fmt("UI Scale clamped to {d}% (from {d}%) to keep menus readable on {d}x{d}.", .{
                    metrics.effectivePercent(),
                    req_pct,
                    metrics.surface_width,
                    metrics.surface_height,
                }),
                theme.coloredText(theme.font.small, colors.accent_gold),
            );
        } else if (has_pending) {
            clay.textStatic(
                "Display Mode / Resolution changes require clicking Apply Changes (10s auto-revert safety).",
                theme.coloredText(theme.font.small, colors.accent_cyan),
            );
        } else {
            const log_w: u32 = @intFromFloat(@round(metrics.logical_width));
            const log_h: u32 = @intFromFloat(@round(metrics.logical_height));
            clay.text(
                ui.fmt("Surface {d}x{d}  |  Render Scale {s}  |  UI {d}% ({d}x{d} logical)", .{
                    metrics.surface_width,
                    metrics.surface_height,
                    active.render_scale.label(),
                    metrics.effectivePercent(),
                    log_w,
                    log_h,
                }),
                theme.mutedText(),
            );
        }
    }

    widgets.divider();

    // Pinned footer bar: [ Apply Changes ]  [ Back ] (zero vertical shift when editing!)
    const has_pending_window_change = !draft.modeOrResolutionEql(active);
    {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .left_to_right,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .child_gap = space.sm,
                .child_alignment = .{ .x = .right, .y = .center },
            },
        });
        defer clay.close();

        {
            clay.openAuto(.{ .layout = .{ .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(1) } } });
            defer clay.close();
        }

        if (applyButton(ui, has_pending_window_change)) {
            ui.emit(.apply_display_mode);
        }

        if (footerButton(ui, "settings_back", "Back", if (has_pending_window_change) .secondary else .primary, .{ .preferred = !has_pending_window_change })) {
            ui.emit(.close_settings);
        }
    }
}

fn buildAudioTab(ui: *UiShell, view: UiView) void {
    const cfg = view.audio_config;

    {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .top_to_bottom,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .child_gap = 8,
            },
        });
        defer clay.close();

        buildAudioRow(
            ui,
            .master,
            cfg,
            "audio_master_picker",
            "audio_master_prev",
            "audio_master_next",
            "audio_master_mute",
        );
        buildAudioRow(
            ui,
            .music,
            cfg,
            "audio_music_picker",
            "audio_music_prev",
            "audio_music_next",
            "audio_music_mute",
        );
        buildAudioRow(
            ui,
            .sfx,
            cfg,
            "audio_sfx_picker",
            "audio_sfx_prev",
            "audio_sfx_next",
            "audio_sfx_mute",
        );
    }

    // Contextual audio summary strip (matches Display tab rhythm)
    {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .top_to_bottom,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .padding = clay.Padding.axes(12, 8),
                .child_gap = 2,
            },
            .background_color = colors.bar_bg,
            .corner_radius = clay.CornerRadius.all(radius.sm),
            .border = .{ .color = colors.border_subtle, .width = clay.BorderWidth.outside(1) },
        });
        defer clay.close();

        if (cfg.master_muted) {
            clay.textStatic(
                "Master audio is muted. Volume changes apply live and save automatically.",
                theme.coloredText(theme.font.small, colors.accent_gold),
            );
        } else {
            clay.text(
                ui.fmt("Master {d}%  |  Music {d}%{s}  |  SFX {d}%{s}  (live apply)", .{
                    cfg.master_volume,
                    cfg.music_volume,
                    if (cfg.music_muted) " (Muted)" else "",
                    cfg.sfx_volume,
                    if (cfg.sfx_muted) " (Muted)" else "",
                }),
                theme.mutedText(),
            );
        }
    }

    widgets.divider();

    {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .left_to_right,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .child_gap = space.sm,
                .child_alignment = .{ .x = .right, .y = .center },
            },
        });
        defer clay.close();

        {
            clay.openAuto(.{ .layout = .{ .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(1) } } });
            defer clay.close();
        }

        if (footerButton(ui, "settings_back", "Back", .primary, .{ .preferred = true })) {
            ui.emit(.close_settings);
        }
    }
}

fn buildAudioRow(
    ui: *UiShell,
    channel: ui_audio.AudioChannel,
    cfg: ui_audio.AudioConfig,
    comptime picker_id: []const u8,
    comptime prev_id: []const u8,
    comptime next_id: []const u8,
    comptime mute_id: []const u8,
) void {
    openSettingRow(channel.label());
    defer closeSettingRow();

    const vol = cfg.volume(channel);
    const muted = cfg.isMuted(channel);
    const val_label = if (muted)
        ui.fmt("{d}% (Muted)", .{vol})
    else
        ui.fmt("{d}%", .{vol});

    // Left part of control column: volume stepper
    {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .left_to_right,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .child_gap = space.sm,
                .child_alignment = .{ .x = .left, .y = .center },
            },
        });
        defer clay.close();

        const delta = stepperRow(ui, picker_id, prev_id, next_id, val_label, vol > 0, vol < 100);
        if (delta != 0) {
            const next_vol = cfg.steppedVolume(channel, delta);
            if (next_vol != vol) {
                ui.emit(.{ .set_audio_volume = .{ .channel = channel, .percent = next_vol } });
            }
        }

        if (muteToggleButton(ui, mute_id, muted)) {
            ui.emit(.{ .toggle_audio_mute = channel });
        }
    }
}

fn muteToggleButton(ui: *UiShell, comptime id_label: []const u8, muted: bool) bool {
    const elem_id = clay.ElementId.initStatic(id_label);
    const it = ui.interact(elem_id, .{});
    const bg = if (muted)
        (if (it.focused) colors.danger_hover else colors.danger)
    else if (it.focused)
        colors.surface_hover
    else
        colors.surface;
    const border_col = if (it.focused)
        colors.focus_ring
    else if (muted)
        colors.accent_coral
    else
        colors.border_subtle;

    clay.open(elem_id, .{
        .layout = .{
            .sizing = clay.Sizing.fixed(82, 34),
            .child_alignment = .{ .x = .center, .y = .center },
        },
        .background_color = bg,
        .corner_radius = clay.CornerRadius.all(radius.sm),
        .border = .{ .color = border_col, .width = clay.BorderWidth.outside(if (it.focused) 2 else 1) },
    });
    defer clay.close();

    clay.text(
        if (muted) "Muted" else "Mute",
        if (muted) theme.labelText() else theme.coloredText(theme.font.body, colors.text_muted),
    );
    return it.activated;
}

fn buildControlsTab(ui: *UiShell, view: UiView) void {
    if (view.capturing_action) |act| {
        clay.text(
            ui.fmt("Press a new key for '{s}' (ESC to cancel)", .{act.label()}),
            theme.coloredText(theme.font.small, colors.accent_gold),
        );
    } else {
        clay.textStatic("Select an action and press Enter (or click) to rebind its key.", theme.mutedText());
    }

    {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .top_to_bottom,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .child_gap = 6,
            },
        });
        defer clay.close();

        for (GameAction.all, 0..) |action, idx| {
            const is_capturing = (view.capturing_action != null and view.capturing_action.? == action);
            if (widgets.keybindRow(
                ui,
                @intCast(idx),
                action.label(),
                view.bindings.keyName(action),
                is_capturing,
            )) {
                ui.emit(.{ .begin_rebind = action });
            }
        }
    }

    widgets.divider();

    {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .left_to_right,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .child_gap = space.sm,
                .child_alignment = .{ .x = .right, .y = .center },
            },
        });
        defer clay.close();

        if (footerButton(ui, "controls_reset", "Reset Defaults", .secondary, .{})) {
            ui.emit(.reset_bindings);
        }

        {
            clay.openAuto(.{ .layout = .{ .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(1) } } });
            defer clay.close();
        }

        if (footerButton(ui, "settings_back", "Back", .primary, .{})) {
            ui.emit(.close_settings);
        }
    }
}

/// Opens a two-column horizontal setting row: left label + fixed-width right control column.
/// Pair with `closeSettingRow()`.
fn openSettingRow(label: []const u8) void {
    clay.openAuto(.{
        .layout = .{
            .layout_direction = .left_to_right,
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(44) },
            .child_gap = space.md,
            .child_alignment = .{ .x = .left, .y = .center },
        },
    });
    clay.text(label, theme.labelText());

    // Flex spacer pushing control column cleanly to the right edge.
    {
        clay.openAuto(.{ .layout = .{ .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(1) } } });
        defer clay.close();
    }

    clay.openAuto(.{
        .layout = .{
            .layout_direction = .left_to_right,
            .sizing = .{ .width = clay.SizingAxis.fixed(CONTROL_COL_WIDTH), .height = clay.SizingAxis.fit(.{}) },
            .child_alignment = .{ .x = .left, .y = .center },
        },
    });
}

fn closeSettingRow() void {
    clay.close(); // control column
    clay.close(); // outer row
}

fn tabButton(ui: *UiShell, comptime id_label: []const u8, label: []const u8, active: bool) bool {
    const elem_id = clay.ElementId.initStatic(id_label);
    const it = ui.interact(elem_id, .{});
    const bg = if (active)
        (if (it.focused) colors.primary_hover else colors.primary)
    else if (it.focused)
        colors.surface_hover
    else
        colors.surface;
    const border_col = if (it.focused) colors.focus_ring else if (active) colors.border_accent else colors.border_subtle;

    clay.open(elem_id, .{
        .layout = .{
            .sizing = .{ .width = clay.SizingAxis.fixed(102), .height = clay.SizingAxis.fixed(34) },
            .child_alignment = .{ .x = .center, .y = .center },
        },
        .background_color = bg,
        .corner_radius = clay.CornerRadius.all(radius.sm),
        .border = .{ .color = border_col, .width = clay.BorderWidth.outside(if (it.focused) 2 else 1) },
    });
    defer clay.close();

    clay.text(label, if (active) theme.labelText() else theme.coloredText(theme.font.body, colors.text_muted));
    return it.activated;
}

fn applyButton(ui: *UiShell, enabled: bool) bool {
    const elem_id = clay.ElementId.initStatic("settings_apply_display");
    const it = ui.interact(elem_id, .{ .focusable = enabled, .preferred = enabled });

    const bg = if (!enabled)
        colors.bar_bg
    else if (it.focused)
        colors.primary_hover
    else
        colors.primary;
    const border_col = if (!enabled)
        colors.border_subtle
    else if (it.focused)
        colors.focus_ring
    else
        colors.border_accent;

    clay.open(elem_id, .{
        .layout = .{
            .sizing = .{ .width = clay.SizingAxis.fixed(176), .height = clay.SizingAxis.fixed(38) },
            .child_alignment = .{ .x = .center, .y = .center },
        },
        .background_color = bg,
        .corner_radius = clay.CornerRadius.all(radius.md),
        .border = .{ .color = border_col, .width = clay.BorderWidth.outside(if (enabled and it.focused) 2 else 1) },
    });
    defer clay.close();

    clay.text(
        "Apply Changes",
        if (enabled) theme.labelText() else theme.coloredText(theme.font.body, colors.text_muted),
    );
    return enabled and it.activated;
}

fn footerButton(
    ui: *UiShell,
    comptime id_label: []const u8,
    label: []const u8,
    variant: widgets.ButtonVariant,
    opts: shell.FocusOpts,
) bool {
    return widgets.sizedButton(ui, id_label, label, 140, 38, variant, opts);
}

/// Focusable horizontal stepper row with Left/Right keyboard stepping and clickable `<` / `>` controls.
fn stepperRow(
    ui: *UiShell,
    comptime picker_id: []const u8,
    comptime prev_id: []const u8,
    comptime next_id: []const u8,
    value_label: []const u8,
    can_prev: bool,
    can_next: bool,
) i32 {
    const it = widgets.openPicker(ui, picker_id);
    defer widgets.closePicker(it);

    var delta: i32 = it.delta;

    if (stepButton(ui, prev_id, "-", can_prev)) {
        delta -= 1;
    }

    {
        clay.openAuto(.{
            .layout = .{
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(34) },
                .child_alignment = .{ .x = .center, .y = .center },
            },
            .background_color = colors.surface,
            .corner_radius = clay.CornerRadius.all(radius.sm),
            .border = .{
                .color = if (it.focused) colors.border_accent else colors.border_subtle,
                .width = clay.BorderWidth.outside(1),
            },
        });
        defer clay.close();

        clay.text(value_label, theme.labelText());
    }

    if (stepButton(ui, next_id, "+", can_next)) {
        delta += 1;
    }

    return delta;
}

fn stepButton(ui: *UiShell, comptime id_label: []const u8, glyph: []const u8, enabled: bool) bool {
    const elem_id = clay.ElementId.initStatic(id_label);
    const it = ui.interact(elem_id, .{ .focusable = false });

    const bg = if (!enabled)
        colors.bar_bg
    else if (it.hovered)
        colors.surface_hover
    else
        colors.surface;

    clay.open(elem_id, .{
        .layout = .{
            .sizing = clay.Sizing.fixed(38, 34),
            .child_alignment = .{ .x = .center, .y = .center },
        },
        .background_color = bg,
        .corner_radius = clay.CornerRadius.all(radius.sm),
        .border = .{
            .color = if (enabled and it.hovered) colors.border_accent else colors.border_subtle,
            .width = clay.BorderWidth.outside(1),
        },
    });
    defer clay.close();

    clay.text(
        glyph,
        theme.strongText(theme.font.body, if (enabled) colors.text_primary else colors.text_muted),
    );
    return enabled and it.activated;
}
