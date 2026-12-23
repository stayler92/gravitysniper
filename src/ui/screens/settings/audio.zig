//! Settings -> Audio tab (live Master, Music, and SFX volume steppers and mute toggles).
const clay = @import("clay");
const ui_audio = @import("../../audio.zig");
const theme = @import("../../theme.zig");
const widgets = @import("../../widgets.zig");
const root = @import("root.zig");

const UiShell = root.UiShell;
const UiView = root.UiView;
const colors = theme.colors;
const space = theme.space;
const radius = theme.radius;

pub fn build(ui: *UiShell, view: UiView) void {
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

        inline for (ui_audio.AudioChannel.all) |ch| {
            const tag = @tagName(ch);
            buildAudioRow(
                ui,
                ch,
                cfg,
                "audio_" ++ tag ++ "_picker",
                "audio_" ++ tag ++ "_prev",
                "audio_" ++ tag ++ "_next",
                "audio_" ++ tag ++ "_mute",
            );
        }
    }

    {
        root.openInfoStrip();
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
        root.openFooterBar();
        defer clay.close();
        widgets.spacer();

        if (root.footerButton(ui, "settings_back", "Back", .primary, .{ .preferred = true })) {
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
    root.openSettingRow(channel.label());
    defer root.closeSettingRow();

    const vol = cfg.volume(channel);
    const muted = cfg.isMuted(channel);
    const val_label = if (muted)
        ui.fmt("{d}% (Muted)", .{vol})
    else
        ui.fmt("{d}%", .{vol});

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

        const delta = widgets.stepperRow(ui, picker_id, prev_id, next_id, val_label, vol > 0, vol < 100);
        if (delta != 0) {
            const next_vol = cfg.steppedVolume(channel, delta);
            if (next_vol != vol) {
                ui.emit(.{ .set_audio_volume = .{ .channel = channel, .percent = next_vol } });
            }
        }

        if (widgets.styledButton(ui, mute_id, if (muted) "Muted" else "Mute", .{
            .width = 82,
            .height = 34,
            .variant = if (muted) .danger else .secondary,
            .active = muted,
            .muted_when_inactive = true,
            .corner_radius = radius.sm,
        })) {
            ui.emit(.{ .toggle_audio_mute = channel });
        }
    }
}
