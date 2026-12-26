//! Settings -> Display tab (Window Mode, Resolution, live Render Scale & UI Scale, Apply/Back).
const std = @import("std");
const clay = @import("clay");
const ui_display = @import("../../display.zig");
const theme = @import("../../theme.zig");
const widgets = @import("../../widgets.zig");
const root = @import("root.zig");

const UiShell = root.UiShell;
const UiView = root.UiView;
const colors = theme.colors;
const radius = theme.radius;

pub fn build(ui: *UiShell, view: UiView) void {
    const draft = view.display_draft;
    const active = view.display_config;
    const metrics = view.display_metrics;
    const mon_res = view.monitor_resolution;
    const native = draft.window_mode.usesNativeResolution(view.fullscreen_native);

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
            root.openSettingRow("Display Mode");
            defer root.closeSettingRow();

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

        // 2. Resolution (locked & muted when the compositor owns the resolution, never shifting row height)
        {
            root.openSettingRow("Resolution");
            defer root.closeSettingRow();

            if (native) {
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

                // A scaled compositor can expose a smaller surface than the
                // monitor's video mode. Show the actual size once active.
                const size: ui_display.Resolution = if (draft.window_mode == active.window_mode)
                    .{ .width = metrics.surface_width, .height = metrics.surface_height }
                else
                    mon_res;
                clay.text(
                    ui.fmt("{d}x{d} ({s})", .{ size.width, size.height, if (size.eql(mon_res)) "Native" else "Desktop" }),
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

                const delta = widgets.stepperRow(ui, "settings_res_picker", "res_prev", "res_next", res_label, cur_idx > 0, cur_idx + 1 < list.len);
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
            root.openSettingRow("Render Scale");
            defer root.closeSettingRow();

            const vals = ui_display.RenderScale.all;
            const cur_idx = std.mem.indexOfScalar(ui_display.RenderScale, &vals, active.render_scale) orelse 0;
            const delta = widgets.stepperRow(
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
            root.openSettingRow("UI Scale");
            defer root.closeSettingRow();

            const vals = ui_display.UiScalePreset.all;
            const cur_idx = std.mem.indexOfScalar(ui_display.UiScalePreset, &vals, active.ui_scale) orelse 0;
            const scale_label = if (active.ui_scale == .auto)
                ui.fmt("Auto ({d}%)", .{metrics.effectivePercent()})
            else
                active.ui_scale.label();

            const delta = widgets.stepperRow(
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

    const has_pending = draft.window_mode != active.window_mode or (!native and !draft.window_resolution.eql(active.window_resolution));
    {
        root.openInfoStrip();
        defer clay.close();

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

    {
        root.openFooterBar();
        defer clay.close();
        widgets.spacer();

        if (widgets.styledButton(ui, "settings_apply_display", "Apply Changes", .{
            .width = 176,
            .height = 38,
            .variant = .primary,
            .focus = .{ .focusable = has_pending, .preferred = has_pending },
            .enabled = has_pending,
        })) {
            ui.emit(.apply_display_mode);
        }

        if (root.footerButton(ui, "settings_back", "Back", if (has_pending) .secondary else .primary, .{ .preferred = !has_pending })) {
            ui.emit(.close_settings);
        }
    }
}
