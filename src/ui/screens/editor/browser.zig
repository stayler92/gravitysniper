//! Level & Pack File Browser overlay for the Level Editor.
//!
//! Browse discovered chapter packs under `levels/`, open levels for in-place editing,
//! create new holes inside packs or loose in `levels/`, and reorder pack manifests.
const std = @import("std");
const clay = @import("clay");
const theme = @import("../../theme.zig");
const widgets = @import("../../widgets.zig");
const shell = @import("../../shell.zig");
const contract = @import("../../editor_contract.zig");
const ew = @import("widgets.zig");

const UiShell = shell.UiShell;
const EditorView = contract.EditorView;
const colors = theme.colors;
const space = theme.space;
const radius = theme.radius;

pub fn build(ui: *UiShell, view: EditorView) void {
    widgets.openModalBackdrop("ed_browser_backdrop");
    defer clay.close();

    widgets.openCard("ed_browser_card", 760);
    defer clay.close();

    // Header
    {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .left_to_right,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .child_gap = 8,
                .child_alignment = .{ .x = .left, .y = .center },
            },
        });
        defer clay.close();

        clay.textStatic("LEVEL & PACK BROWSER", theme.strongText(theme.font.heading, colors.accent_cyan));
        ew.spacer();
        if (ew.toolBtn(ui, "ed_br_refresh", "REFRESH", false, .secondary)) {
            ui.emitEditor(.refresh_library);
        }
        if (ew.toolBtn(ui, "ed_br_close", "CLOSE (ESC)", false, .secondary)) {
            ui.emitEditor(.close_browser);
        }
    }

    if (view.active_file_path) |path| {
        clay.text(ui.fmt("Open: {s}", .{path}), theme.coloredText(theme.font.small, colors.accent_gold));
    } else {
        clay.textStatic("Open: Unsaved Level", theme.mutedText());
    }

    widgets.divider();

    const loose_tab_idx = view.browser_packs.len;
    const sel_idx = @min(view.selected_browser_pack, loose_tab_idx);

    // Body: Left (Pack & Folder List) | Right (Levels in Selection)
    {
        clay.openAuto(.{
            .layout = .{
                .layout_direction = .left_to_right,
                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                .child_gap = space.md,
            },
        });
        defer clay.close();

        // Left column: Chapter Packs + Loose Levels group
        {
            clay.openAuto(.{
                .layout = .{
                    .layout_direction = .top_to_bottom,
                    .sizing = .{ .width = clay.SizingAxis.fixed(240), .height = clay.SizingAxis.fit(.{}) },
                    .child_gap = 5,
                },
            });
            defer clay.close();

            clay.textStatic("PACKS & FOLDERS", theme.strongText(theme.font.small, colors.text_muted));

            for (view.browser_packs, 0..) |pack, idx| {
                const selected = (sel_idx == idx);
                const row_id = clay.ElementId.initIndex("ed_br_pack", @intCast(idx));
                const it = ui.interact(row_id, .{ .focusable = false });

                clay.open(row_id, .{
                    .layout = .{
                        .layout_direction = .top_to_bottom,
                        .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                        .padding = clay.Padding.axes(8, 6),
                        .child_gap = 2,
                    },
                    .background_color = if (selected) colors.primary else if (it.hovered) colors.surface_hover else colors.surface,
                    .corner_radius = clay.CornerRadius.all(radius.sm),
                    .border = .{
                        .color = if (selected) colors.border_accent else colors.border_subtle,
                        .width = clay.BorderWidth.outside(1),
                    },
                });
                defer clay.close();

                clay.text(
                    ui.fmt("{s}", .{pack.name}),
                    theme.strongText(theme.font.small, if (selected) colors.text_primary else colors.accent_cyan),
                );
                clay.text(
                    ui.fmt("{s}  ({d} holes)", .{ pack.pack_id, pack.levels.len }),
                    theme.coloredText(theme.font.small, if (selected) colors.text_primary else colors.text_muted),
                );

                if (it.activated) {
                    ui.emitEditor(.{ .select_browser_pack = idx });
                }
            }

            // Loose Levels folder tab
            {
                const selected = (sel_idx == loose_tab_idx);
                const loose_id = clay.ElementId.initStatic("ed_br_loose_tab");
                const it = ui.interact(loose_id, .{ .focusable = false });

                clay.open(loose_id, .{
                    .layout = .{
                        .layout_direction = .top_to_bottom,
                        .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                        .padding = clay.Padding.axes(8, 6),
                        .child_gap = 2,
                    },
                    .background_color = if (selected) colors.primary else if (it.hovered) colors.surface_hover else colors.surface,
                    .corner_radius = clay.CornerRadius.all(radius.sm),
                    .border = .{
                        .color = if (selected) colors.border_accent else colors.border_subtle,
                        .width = clay.BorderWidth.outside(1),
                    },
                });
                defer clay.close();

                clay.textStatic("Loose Levels (levels/)", theme.strongText(theme.font.small, if (selected) colors.text_primary else colors.accent_gold));
                clay.text(
                    ui.fmt("{d} standalone file(s)", .{view.browser_loose.len}),
                    theme.coloredText(theme.font.small, if (selected) colors.text_primary else colors.text_muted),
                );

                if (it.activated) {
                    ui.emitEditor(.{ .select_browser_pack = loose_tab_idx });
                }
            }
        }

        // Right column: Levels in selected pack or loose folder
        {
            clay.openAuto(.{
                .layout = .{
                    .layout_direction = .top_to_bottom,
                    .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                    .child_gap = 6,
                },
            });
            defer clay.close();

            if (sel_idx < view.browser_packs.len) {
                const pack = view.browser_packs[sel_idx];

                {
                    clay.openAuto(.{
                        .layout = .{
                            .layout_direction = .left_to_right,
                            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                            .child_gap = 8,
                            .child_alignment = .{ .x = .left, .y = .center },
                        },
                    });
                    defer clay.close();

                    clay.text(ui.fmt("{s}", .{pack.pack_path}), theme.mutedText());
                    ew.spacer();
                    if (ew.toolBtn(ui, "ed_br_new_in_pack", "+ NEW HOLE IN PACK", true, .primary)) {
                        ui.emitEditor(.{ .create_level_in_pack = sel_idx });
                    }
                }

                if (pack.levels.len == 0) {
                    clay.textStatic("No levels in this pack yet. Click '+ NEW HOLE IN PACK' to create one.", theme.mutedText());
                } else {
                    const max_rows: usize = 12;
                    const show_count = @min(pack.levels.len, max_rows);
                    for (pack.levels[0..show_count], 0..) |lvl, lidx| {
                        const is_open = if (view.active_file_path) |ap| std.mem.eql(u8, ap, lvl.path) else false;

                        clay.openAuto(.{
                            .layout = .{
                                .layout_direction = .left_to_right,
                                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                                .child_gap = 4,
                                .child_alignment = .{ .x = .left, .y = .center },
                            },
                        });
                        defer clay.close();

                        // Clickable level row
                        const open_id = clay.ElementId.initIndex("ed_br_open_pl", @intCast(lidx));
                        const it = ui.interact(open_id, .{ .focusable = false });
                        {
                            clay.open(open_id, .{
                                .layout = .{
                                    .layout_direction = .left_to_right,
                                    .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(28) },
                                    .padding = clay.Padding.axes(8, 4),
                                    .child_gap = 8,
                                    .child_alignment = .{ .x = .left, .y = .center },
                                },
                                .background_color = if (is_open) colors.primary else if (it.hovered) colors.surface_hover else colors.surface,
                                .corner_radius = clay.CornerRadius.all(radius.sm),
                                .border = .{
                                    .color = if (is_open) colors.border_accent else colors.border_subtle,
                                    .width = clay.BorderWidth.outside(1),
                                },
                            });
                            defer clay.close();

                            clay.text(
                                ui.fmt("{d}. {s}", .{ lidx + 1, lvl.name }),
                                theme.strongText(theme.font.small, if (is_open) colors.text_primary else colors.text_primary),
                            );
                            ew.spacer();
                            if (!lvl.valid) {
                                clay.textStatic("ERR", theme.strongText(theme.font.small, colors.accent_coral));
                            } else {
                                clay.text(ui.fmt("Par {d}", .{lvl.par}), theme.coloredText(theme.font.small, colors.accent_green));
                            }
                        }
                        if (it.activated) {
                            ui.emitEditor(.{ .open_pack_level = .{ .pack_idx = sel_idx, .level_idx = lidx } });
                        }

                        // Up / Down pack order controls
                        if (lidx > 0) {
                            const up_id = clay.ElementId.initIndex("ed_br_up", @intCast(lidx));
                            if (compactOrderBtn(ui, up_id, "^")) {
                                ui.emitEditor(.{ .move_pack_level = .{ .pack_idx = sel_idx, .level_idx = lidx, .delta = -1 } });
                            }
                        }
                        if (lidx + 1 < pack.levels.len) {
                            const dn_id = clay.ElementId.initIndex("ed_br_dn", @intCast(lidx));
                            if (compactOrderBtn(ui, dn_id, "v")) {
                                ui.emitEditor(.{ .move_pack_level = .{ .pack_idx = sel_idx, .level_idx = lidx, .delta = 1 } });
                            }
                        }
                    }
                    if (pack.levels.len > max_rows) {
                        clay.text(ui.fmt("+{d} more levels...", .{pack.levels.len - max_rows}), theme.mutedText());
                    }
                }
            } else {
                // Loose standalone levels view
                {
                    clay.openAuto(.{
                        .layout = .{
                            .layout_direction = .left_to_right,
                            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
                            .child_gap = 8,
                            .child_alignment = .{ .x = .left, .y = .center },
                        },
                    });
                    defer clay.close();

                    clay.textStatic("Standalone .level.json files under levels/", theme.mutedText());
                    ew.spacer();
                    if (ew.toolBtn(ui, "ed_br_new_loose", "+ NEW LOOSE LEVEL", true, .primary)) {
                        ui.emitEditor(.create_loose_level);
                    }
                }

                if (view.browser_loose.len == 0) {
                    clay.textStatic("No loose .level.json files found.", theme.mutedText());
                } else {
                    const max_rows: usize = 12;
                    const show_count = @min(view.browser_loose.len, max_rows);
                    for (view.browser_loose[0..show_count], 0..) |lvl, lidx| {
                        const is_open = if (view.active_file_path) |ap| std.mem.eql(u8, ap, lvl.path) else false;
                        const open_id = clay.ElementId.initIndex("ed_br_open_ls", @intCast(lidx));
                        const it = ui.interact(open_id, .{ .focusable = false });

                        clay.open(open_id, .{
                            .layout = .{
                                .layout_direction = .left_to_right,
                                .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(28) },
                                .padding = clay.Padding.axes(8, 4),
                                .child_gap = 8,
                                .child_alignment = .{ .x = .left, .y = .center },
                            },
                            .background_color = if (is_open) colors.primary else if (it.hovered) colors.surface_hover else colors.surface,
                            .corner_radius = clay.CornerRadius.all(radius.sm),
                            .border = .{
                                .color = if (is_open) colors.border_accent else colors.border_subtle,
                                .width = clay.BorderWidth.outside(1),
                            },
                        });
                        defer clay.close();

                        clay.text(ui.fmt("{s}", .{std.fs.path.basename(lvl.path)}), theme.strongText(theme.font.small, colors.text_primary));
                        clay.text(ui.fmt("({s})", .{lvl.name}), theme.mutedText());
                        ew.spacer();
                        if (!lvl.valid) {
                            clay.textStatic("ERR", theme.strongText(theme.font.small, colors.accent_coral));
                        } else {
                            clay.text(ui.fmt("Par {d}", .{lvl.par}), theme.coloredText(theme.font.small, colors.accent_green));
                        }

                        if (it.activated) {
                            ui.emitEditor(.{ .open_loose_level = lidx });
                        }
                    }
                }
            }
        }
    }
}

fn compactOrderBtn(ui: *UiShell, id: clay.ElementId, label: []const u8) bool {
    const it = ui.interact(id, .{ .focusable = false });
    clay.open(id, .{
        .layout = .{
            .sizing = clay.Sizing.fixed(24, 28),
            .child_alignment = .{ .x = .center, .y = .center },
        },
        .background_color = if (it.hovered) colors.surface_hover else colors.surface,
        .corner_radius = clay.CornerRadius.all(radius.sm),
        .border = .{ .color = colors.border_subtle, .width = clay.BorderWidth.outside(1) },
    });
    defer clay.close();
    clay.text(label, theme.strongText(theme.font.small, colors.accent_cyan));
    return it.activated;
}
