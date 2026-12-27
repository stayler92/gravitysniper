//! Draggable floating performance metrics window (toggled with F3 or the HUD FPS pill).
//! Displays live FPS, frame time, 1% low FPS, a real-time frame-time graph, and
//! per-phase CPU breakdown (Sim, VFX, Clay UI, Render).
const std = @import("std");
const clay = @import("clay");
const theme = @import("../theme.zig");
const widgets = @import("../widgets.zig");
const shell = @import("../shell.zig");
const perf = @import("../perf.zig");

const UiShell = shell.UiShell;
const PerfMetrics = perf.PerfMetrics;
const colors = theme.colors;
const space = theme.space;
const radius = theme.radius;

pub const WINDOW_ID = "perf_window";
pub const TITLE_BAR_ID = "perf_title_bar";
pub const CLOSE_BTN_ID = "perf_close_btn";
pub const GRAPH_ID = "perf_frame_graph";
pub const PHASE_BAR_ID = "perf_phase_bar";

pub const WINDOW_WIDTH: f32 = 316.0;
const INITIAL_MARGIN_RIGHT: f32 = 14.0;
const INITIAL_TOP_Y: f32 = 66.0;
const DEFAULT_ESTIMATED_HEIGHT: f32 = 290.0;

fn fpsColor(fps: f32) clay.Color {
    if (fps >= 58.0) return colors.accent_green;
    if (fps >= 30.0) return colors.accent_gold;
    return colors.accent_coral;
}

fn frameMsColor(ms: f32) clay.Color {
    return switch (perf.frameBudgetTier(ms)) {
        .good => colors.accent_cyan,
        .warn => colors.accent_gold,
        .slow => colors.accent_coral,
    };
}

pub fn build(ui: *UiShell, metrics: *const PerfMetrics) void {
    const sum = metrics.summary;
    const has_samples = sum.sample_count > 0;

    const close_clicked = widgets.openFloatingWindow(ui, &ui.perf_window, .{
        .window_id = clay.ElementId.initStatic(WINDOW_ID),
        .title_bar_id = clay.ElementId.initStatic(TITLE_BAR_ID),
        .close_btn_id = clay.ElementId.initStatic(CLOSE_BTN_ID),
        .title = "PERFORMANCE",
        .shortcut = "F3",
        .accent = colors.accent_cyan,
        .border_active_color = colors.border_accent,
        .width = WINDOW_WIDTH,
        .estimated_height = DEFAULT_ESTIMATED_HEIGHT,
        .initial_x = @max(0.0, ui.screen_dims.width - WINDOW_WIDTH - INITIAL_MARGIN_RIGHT),
        .initial_y = INITIAL_TOP_Y,
        .z_index = 40,
    });
    defer clay.close();

    if (close_clicked) {
        ui.emit(.toggle_perf);
    }

    // Window body
    {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .top_to_bottom,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .padding = clay.Padding.all(10),
                .child_gap = space.sm,
            },
        });
        defer clay.close();

        // 1. Headline KPI tiles: FPS, Frame ms, 1% Low FPS
        {
            clay.openAuto(.{
                .layout = .{
                    .layout_direction = .left_to_right,
                    .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                    .child_gap = 6,
                },
            });
            defer clay.close();

            if (has_samples) {
                kpiTile(ui, "FPS", ui.fmt("{d:.0}", .{sum.fps_avg}), fpsColor(sum.fps_avg));
                kpiTile(ui, "FRAME", ui.fmt("{d:.2} ms", .{sum.avg_frame_ms}), frameMsColor(sum.avg_frame_ms));
                kpiTile(ui, "1% LOW", ui.fmt("{d:.0}", .{sum.fps_1pct_low}), fpsColor(sum.fps_1pct_low));
            } else {
                kpiTile(ui, "FPS", "--", colors.text_muted);
                kpiTile(ui, "FRAME", "-- ms", colors.text_muted);
                kpiTile(ui, "1% LOW", "--", colors.text_muted);
            }
        }

        // 2. Live Frame-Time Graph
        {
            const ceiling = metrics.graphCeilingMs();

            clay.openAuto(.{
                .layout = .{
                    .layout_direction = .top_to_bottom,
                    .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                    .child_gap = space.xs,
                },
            });
            defer clay.close();

            // Graph header
            {
                clay.openAuto(.{
                    .layout = .{
                        .layout_direction = .left_to_right,
                        .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                        .child_alignment = .{ .x = .left, .y = .center },
                    },
                });
                defer clay.close();

                clay.textStatic("FRAME TIME", theme.mutedText());
                {
                    clay.openAuto(.{ .layout = .{ .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(1) } } });
                    defer clay.close();
                }
                if (has_samples) {
                    clay.text(
                        ui.fmt("min {d:.1}  max {d:.1} ms", .{ sum.min_frame_ms, sum.max_frame_ms }),
                        theme.mutedText(),
                    );
                } else {
                    clay.textStatic("waiting...", theme.mutedText());
                }
            }

            // Custom graph canvas rendered via ClayUiPass -> zrend.OrderedBatch
            {
                clay.open(clay.ElementId.initStatic(GRAPH_ID), .{
                    .layout = .{
                        .sizing = .{
                            .width = clay.SizingAxis.grow(.{}),
                            .height = clay.SizingAxis.fixed(76),
                        },
                    },
                    .background_color = colors.perf_graph_bg,
                    .corner_radius = clay.CornerRadius.all(radius.sm),
                    .border = .{ .color = colors.border_subtle, .width = clay.BorderWidth.outside(1) },
                    .custom = .{
                        .custom_data = ui.allocCustom(.{
                            .perf_graph = .{
                                .metrics = metrics,
                                .ceiling_ms = ceiling,
                            },
                        }),
                    },
                });
                defer clay.close();
            }

            // Graph legend / scale footer
            {
                clay.openAuto(.{
                    .layout = .{
                        .layout_direction = .left_to_right,
                        .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                        .child_alignment = .{ .x = .left, .y = .center },
                    },
                });
                defer clay.close();

                clay.text(ui.fmt("0 - {d:.1} ms scale", .{ceiling}), theme.mutedText());
                {
                    clay.openAuto(.{ .layout = .{ .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(1) } } });
                    defer clay.close();
                }
                if (has_samples) {
                    clay.text(ui.fmt("now {d:.2} ms", .{sum.current_frame_ms}), theme.mutedText());
                }
            }
        }

        widgets.divider();

        // 3. Phase CPU Breakdown (Sim, VFX, Clay UI, Render)
        {
            clay.openAuto(.{
                .layout = .{
                    .layout_direction = .top_to_bottom,
                    .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                    .child_gap = 6,
                },
            });
            defer clay.close();

            // Section header
            {
                clay.openAuto(.{
                    .layout = .{
                        .layout_direction = .left_to_right,
                        .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                        .child_alignment = .{ .x = .left, .y = .center },
                    },
                });
                defer clay.close();

                clay.textStatic("CPU PHASES", theme.mutedText());
                {
                    clay.openAuto(.{ .layout = .{ .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(1) } } });
                    defer clay.close();
                }
                clay.text(
                    ui.fmt("Total {d:.2} ms", .{sum.avg_cpu_ms}),
                    theme.strongText(theme.font.small, colors.text_primary),
                );
            }

            // Stacked proportional phase bar
            {
                clay.open(clay.ElementId.initStatic(PHASE_BAR_ID), .{
                    .layout = .{
                        .sizing = .{
                            .width = clay.SizingAxis.grow(.{}),
                            .height = clay.SizingAxis.fixed(8),
                        },
                    },
                    .background_color = colors.perf_graph_bg,
                    .corner_radius = clay.CornerRadius.all(radius.sm),
                    .border = .{ .color = colors.border_subtle, .width = clay.BorderWidth.outside(1) },
                    .custom = .{
                        .custom_data = ui.allocCustom(.{
                            .perf_phase_bar = .{
                                .sim_ms = sum.avg_sim_ms,
                                .vfx_ms = sum.avg_vfx_ms,
                                .ui_ms = sum.avg_ui_ms,
                                .render_ms = sum.avg_render_ms,
                            },
                        }),
                    },
                });
                defer clay.close();
            }

            const total_cpu = @max(sum.avg_cpu_ms, 0.0001);
            phaseRow(ui, "Sim", sum.avg_sim_ms, sum.avg_sim_ms / total_cpu, colors.perf_sim);
            phaseRow(ui, "VFX", sum.avg_vfx_ms, sum.avg_vfx_ms / total_cpu, colors.perf_vfx);
            phaseRow(ui, "Clay UI", sum.avg_ui_ms, sum.avg_ui_ms / total_cpu, colors.perf_ui);
            phaseRow(ui, "Render", sum.avg_render_ms, sum.avg_render_ms / total_cpu, colors.perf_render);
        }

        // 4. Per-Pass Render Breakdown (when pipeline telemetry is populated)
        if (sum.pass_count > 0) {
            widgets.divider();

            clay.openAuto(.{
                .layout = .{
                    .layout_direction = .top_to_bottom,
                    .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                    .child_gap = 4,
                },
            });
            defer clay.close();

            // Section header with aggregate Build / Flush / FBO-IO split
            {
                clay.openAuto(.{
                    .layout = .{
                        .layout_direction = .left_to_right,
                        .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                        .child_alignment = .{ .x = .left, .y = .center },
                    },
                });
                defer clay.close();

                clay.textStatic("RENDER PASSES", theme.mutedText());
                {
                    clay.openAuto(.{ .layout = .{ .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(1) } } });
                    defer clay.close();
                }
                clay.text(
                    ui.fmt("B {d:.2}  F {d:.2}  IO {d:.2}", .{
                        sum.avg_render_build_ms,
                        sum.avg_render_flush_ms,
                        sum.avg_render_io_ms,
                    }),
                    theme.mutedText(),
                );
            }

            const pass_denom = @max(sum.avg_render_passes_ms, 0.0001);
            for (sum.passSlice()) |p| {
                passRow(ui, p, p.total_ms / pass_denom);
            }

            // Geometry totals footer
            {
                clay.openAuto(.{
                    .layout = .{
                        .layout_direction = .left_to_right,
                        .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                        .child_alignment = .{ .x = .left, .y = .center },
                    },
                });
                defer clay.close();

                clay.text(
                    ui.fmt("{d} tris  {d} draws", .{ sum.total_triangles, sum.total_draw_calls }),
                    theme.mutedText(),
                );
                {
                    clay.openAuto(.{ .layout = .{ .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(1) } } });
                    defer clay.close();
                }
                clay.text(
                    ui.fmt("{d:.2} ms", .{sum.avg_render_passes_ms}),
                    theme.strongText(theme.font.small, colors.perf_render),
                );
            }
        }
    }
}

fn kpiTile(_: *UiShell, label: []const u8, value: []const u8, value_color: clay.Color) void {
    clay.openAuto(.{
        .layout = .{
            .layout_direction = .top_to_bottom,
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
            .padding = clay.Padding.axes(8, 6),
            .child_gap = 2,
            .child_alignment = .{ .x = .center, .y = .center },
        },
        .background_color = colors.surface,
        .corner_radius = clay.CornerRadius.all(radius.sm),
        .border = .{ .color = colors.border_subtle, .width = clay.BorderWidth.outside(1) },
    });
    defer clay.close();

    clay.text(label, theme.mutedText());
    clay.text(value, theme.strongText(theme.font.body, value_color));
}

fn phaseRow(ui: *UiShell, label: []const u8, ms: f32, share: f32, accent: clay.Color) void {
    const clamped = std.math.clamp(share, 0.0, 1.0);
    const pct: u32 = @intFromFloat(@round(clamped * 100.0));
    const track_w: f32 = 96.0;
    const fill_w: f32 = if (ms > 0.0005) @max(@as(f32, 2.0), track_w * clamped) else 0.0;

    clay.openAuto(.{
        .layout = .{
            .layout_direction = .left_to_right,
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
            .child_gap = 6,
            .child_alignment = .{ .x = .left, .y = .center },
        },
    });
    defer clay.close();

    // Swatch dot
    {
        clay.openAuto(.{
            .layout = .{ .sizing = clay.Sizing.fixed(8, 8) },
            .background_color = accent,
            .corner_radius = clay.CornerRadius.all(radius.sm),
        });
        defer clay.close();
    }

    // Fixed-width label column
    {
        clay.openAuto(.{
            .layout = .{
                .sizing = .{ .width = clay.SizingAxis.fixed(54), .height = clay.SizingAxis.fit(.{}) },
                .child_alignment = .{ .x = .left, .y = .center },
            },
        });
        defer clay.close();
        clay.text(label, theme.coloredText(theme.font.small, colors.text_primary));
    }

    // Mini progress bar
    {
        clay.openAuto(.{
            .layout = .{
                .sizing = clay.Sizing.fixed(track_w, 6),
                .child_alignment = .{ .x = .left, .y = .center },
            },
            .background_color = colors.perf_graph_bg,
            .corner_radius = clay.CornerRadius.all(radius.sm),
            .border = .{ .color = colors.border_subtle, .width = clay.BorderWidth.outside(1) },
        });
        defer clay.close();

        if (fill_w > 0.0) {
            clay.openAuto(.{
                .layout = .{ .sizing = clay.Sizing.fixed(fill_w, 6) },
                .background_color = accent,
                .corner_radius = clay.CornerRadius.all(radius.sm),
            });
            defer clay.close();
        }
    }

    // Spacer
    {
        clay.openAuto(.{ .layout = .{ .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(1) } } });
        defer clay.close();
    }

    clay.text(ui.fmt("{d:.2} ms", .{ms}), theme.strongText(theme.font.small, accent));

    {
        clay.openAuto(.{
            .layout = .{
                .sizing = .{ .width = clay.SizingAxis.fixed(34), .height = clay.SizingAxis.fit(.{}) },
                .child_alignment = .{ .x = .right, .y = .center },
            },
        });
        defer clay.close();
        clay.text(ui.fmt("{d}%", .{pct}), theme.mutedText());
    }
}

fn passRow(ui: *UiShell, p: perf.RenderPassSample, share: f32) void {
    const clamped = std.math.clamp(share, 0.0, 1.0);
    const track_w: f32 = 46.0;
    const fill_w: f32 = if (p.total_ms > 0.0005) @max(@as(f32, 2.0), track_w * clamped) else 0.0;

    clay.openAuto(.{
        .layout = .{
            .layout_direction = .left_to_right,
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
            .child_gap = 6,
            .child_alignment = .{ .x = .left, .y = .center },
        },
    });
    defer clay.close();

    // Pass name
    {
        clay.openAuto(.{
            .layout = .{
                .sizing = .{ .width = clay.SizingAxis.fixed(86), .height = clay.SizingAxis.fit(.{}) },
                .child_alignment = .{ .x = .left, .y = .center },
            },
        });
        defer clay.close();
        clay.text(p.name, theme.coloredText(theme.font.small, colors.text_primary));
    }

    // Mini share bar
    {
        clay.openAuto(.{
            .layout = .{
                .sizing = clay.Sizing.fixed(track_w, 5),
                .child_alignment = .{ .x = .left, .y = .center },
            },
            .background_color = colors.perf_graph_bg,
            .corner_radius = clay.CornerRadius.all(radius.sm),
            .border = .{ .color = colors.border_subtle, .width = clay.BorderWidth.outside(1) },
        });
        defer clay.close();

        if (fill_w > 0.0) {
            clay.openAuto(.{
                .layout = .{ .sizing = clay.Sizing.fixed(fill_w, 5) },
                .background_color = colors.perf_render,
                .corner_radius = clay.CornerRadius.all(radius.sm),
            });
            defer clay.close();
        }
    }

    // Spacer
    {
        clay.openAuto(.{ .layout = .{ .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(1) } } });
        defer clay.close();
    }

    // Triangle count
    {
        clay.openAuto(.{
            .layout = .{
                .sizing = .{ .width = clay.SizingAxis.fixed(50), .height = clay.SizingAxis.fit(.{}) },
                .child_alignment = .{ .x = .right, .y = .center },
            },
        });
        defer clay.close();
        clay.text(ui.fmt("{d}t", .{p.triangles}), theme.mutedText());
    }

    // Pass total ms
    {
        clay.openAuto(.{
            .layout = .{
                .sizing = .{ .width = clay.SizingAxis.fixed(54), .height = clay.SizingAxis.fit(.{}) },
                .child_alignment = .{ .x = .right, .y = .center },
            },
        });
        defer clay.close();
        clay.text(ui.fmt("{d:.2} ms", .{p.total_ms}), theme.strongText(theme.font.small, colors.perf_render));
    }
}
