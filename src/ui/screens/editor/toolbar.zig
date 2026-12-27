//! Top toolbar for Level Editor Edit and Playtest modes.
const std = @import("std");
const clay = @import("clay");
const theme = @import("../../theme.zig");
const widgets = @import("../../widgets.zig");
const shell = @import("../../shell.zig");
const contract = @import("../../editor_contract.zig");
const commands = @import("commands.zig");
const menu_bar = @import("menu_bar.zig");
const ew = @import("widgets.zig");

const UiShell = shell.UiShell;
const EditorView = contract.EditorView;
const Command = commands.Command;
const colors = theme.colors;

// Below this width the full solver group would crowd out the scrubber.
const TWO_ROW_WIDTH: f32 = 800;

pub fn height(width: f32) f32 {
    return if (width < TWO_ROW_WIDTH) 72 else 44;
}

/// Range of the motion scrubber. Playback runs past it on the editor's own longer cycle.
pub const SCRUB_MAX: f32 = 10.0;

const PAD: u16 = 8;
const GAP: u16 = 6;
const TIGHT_GAP: u16 = 4;
const READOUT_WIDTH: f32 = 54.0;
const SOLVE_WIDTH: f32 = 70.0;
const PIN_WIN_WIDTH: f32 = 74.0;
const PLAYTEST_WIDTH: f32 = 40.0;
const QUICK_LABEL_WIDTH: f32 = 62.0;

/// Widths of the flexible toolbar parts. Everything else is fixed, so solver, Playtest and
/// preview controls always fit and nothing moves when a label or a control's state changes.
const Fit = struct {
    file: f32,
    track: f32,
    quick_labels: bool,

    const FILE_MIN: f32 = 72.0;
    const FILE_MAX: f32 = 260.0;
    const TRACK_MIN: f32 = widgets.SLIDER_MIN_WIDTH + 4.0;
    const TRACK_MAX: f32 = 180.0;
    const LABELS_EXTRA: f32 = 3.0 * (QUICK_LABEL_WIDTH - ew.ICON_BUTTON_SIZE);

    /// Shortens the filename first, then drops quick-action labels, then narrows the track.
    fn init(width: f32, view: EditorView, right_hidden: bool) Fit {
        if (width < TWO_ROW_WIDTH) {
            // A separate preview row leaves the full track and all solver actions accessible
            // even at 640px. Keep the menu and file on the first row with the quick actions.
            const file = width - 2 * @as(f32, PAD) - menu_bar.WIDTH - 1 -
                3 * QUICK_LABEL_WIDTH - 2 * @as(f32, TIGHT_GAP) - 3 * @as(f32, GAP);
            return .{ .file = @min(file, FILE_MAX), .track = TRACK_MAX, .quick_labels = true };
        }
        const icon = ew.ICON_BUTTON_SIZE;
        const separators = 2.0;
        var fixed: f32 = 2.0 * @as(f32, PAD) + menu_bar.WIDTH + separators + SOLVE_WIDTH + PLAYTEST_WIDTH;
        fixed += 3.0 * icon + 2.0 * @as(f32, TIGHT_GAP);
        fixed += 2.0 * icon + READOUT_WIDTH + 3.0 * @as(f32, TIGHT_GAP);
        // Menu, file, separator, quick, separator, preview, spacer, solve, playtest.
        var children: f32 = 9.0;
        if (right_hidden) {
            fixed += icon;
            children += 1.0;
        }
        if (hasWinningShot(view)) {
            fixed += PIN_WIN_WIDTH;
            children += 1.0;
        }
        fixed += (children - 1.0) * @as(f32, GAP);

        var spare = width - fixed - FILE_MIN - TRACK_MIN;
        const track = std.math.clamp(TRACK_MIN + spare, TRACK_MIN, TRACK_MAX);
        spare -= track - TRACK_MIN;
        const quick_labels = spare >= LABELS_EXTRA;
        if (quick_labels) spare -= LABELS_EXTRA;
        return .{
            .file = std.math.clamp(FILE_MIN + spare, FILE_MIN, FILE_MAX),
            .track = track,
            .quick_labels = quick_labels,
        };
    }
};

fn hasWinningShot(view: EditorView) bool {
    return view.solver_summary == .solvable_fresh or view.solver_summary == .solvable_stale;
}

pub fn build(ui: *UiShell, view: EditorView, menu_suppressed: bool) void {
    const narrow = ui.screen_dims.width < TWO_ROW_WIDTH;
    clay.open(clay.ElementId.initStatic("ed_top_bar"), .{
        .layout = .{
            .layout_direction = if (narrow) .top_to_bottom else .left_to_right,
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(height(ui.screen_dims.width)) },
            .padding = clay.Padding.axes(PAD, 5),
            .child_gap = GAP,
            .child_alignment = .{ .x = .left, .y = .center },
        },
        .background_color = colors.bar_bg,
        .border = .{ .color = colors.border_accent, .width = .{ .bottom = 1 } },
    });
    defer clay.close();

    if (narrow) openRow();
    defer if (narrow) clay.close();
    switch (view.submode) {
        .playtest => buildPlaytest(ui, view),
        .edit => buildEdit(ui, view, menu_suppressed),
    }
}

fn openRow() void {
    clay.openAuto(.{ .layout = .{
        .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(28) },
        .child_gap = GAP,
        .child_alignment = .{ .x = .left, .y = .center },
    } });
}

fn nextRow() void {
    clay.close();
    openRow();
}

fn buildPlaytest(ui: *UiShell, view: EditorView) void {
    clay.textStatic("PLAYTEST MODE", theme.strongText(theme.font.body, colors.accent_green));
    clay.text(
        ui.fmt("Strokes: {d}  |  Par {d}", .{ view.playtest_strokes, view.playtest_par }),
        theme.coloredText(theme.font.small, colors.accent_gold),
    );
    if (view.playtest_cleared) {
        clay.textStatic("HOLE CLEARED!", theme.strongText(theme.font.body, colors.accent_green));
    }

    if (ui.screen_dims.width < TWO_ROW_WIDTH) nextRow();
    ew.spacer();

    if (view.playtest_clear_saved) {
        clay.textStatic("SAVED", theme.strongText(theme.font.small, colors.accent_green));
    } else if (view.playtest_can_save_clear) {
        if (ew.toolBtn(ui, "ed_pt_save_clear", "SAVE CLEAR", true, .primary)) {
            ui.emitEditor(.save_reference_clear);
        }
    }
    if (ew.toolBtn(ui, "ed_pt_replay", "REPLAY (R)", false, .secondary)) {
        ui.emitEditor(.replay_playtest);
    }
    if (ew.toolBtn(ui, "ed_pt_back", "BACK TO EDIT (TAB)", true, .primary)) {
        ui.emitEditor(.exit_playtest);
    }
}

fn buildEdit(ui: *UiShell, view: EditorView, menu_suppressed: bool) void {
    const fit = Fit.init(ui.screen_dims.width, view, !ui.chrome.right_visible);

    // The menu keeps working while it suppresses everything around it.
    const suppressed = ui.pointer_suppressed;
    ui.setPointerSuppressed(menu_suppressed);
    menu_bar.build(ui, view);
    ui.setPointerSuppressed(suppressed);

    buildFileLabel(ui, view, fit.file);
    ew.barSep();
    buildQuickActions(ui, view, fit.quick_labels);
    if (ui.screen_dims.width < TWO_ROW_WIDTH) nextRow() else ew.barSep();
    buildPreview(ui, view, fit.track);
    ew.spacer();

    if (!ui.chrome.right_visible) {
        if (ew.iconButton(ui, clay.ElementId.initStatic("ed_right_reopen"), .{
            .icon = .sidebar_right,
            .hint = "Show Inspector (Ctrl+Alt+B)",
        })) Command.toggle_right_sidebar.run(ui);
    }

    // Tier 3 Solvability + Tier 1 Playtest
    const solving = view.solver_summary == .solving;
    if (ew.toolBtnSized(
        ui,
        "ed_solve",
        if (solving) "CANCEL" else "SOLVE?",
        solving,
        if (solving) .danger else .secondary,
        clay.SizingAxis.fixed(SOLVE_WIDTH),
    )) ui.emitEditor(if (solving) .cancel_solvable else .check_solvable);
    if (hasWinningShot(view)) {
        if (ew.toolBtnSized(ui, "ed_pin_win", "PIN WIN", false, .secondary, clay.SizingAxis.fixed(PIN_WIN_WIDTH))) {
            ui.emitEditor(.pin_solver_winning_shot);
        }
    }
    if (ew.iconButton(ui, clay.ElementId.initStatic("ed_playtest"), .{
        .icon = .play,
        .hint = "Playtest (Tab)",
        .hint_side = .below_left,
        .width = PLAYTEST_WIDTH,
        .accent = true,
    })) ui.emitEditor(.enter_playtest);
}

fn buildFileLabel(ui: *UiShell, view: EditorView, width: f32) void {
    const icon_size: f32 = 14.0;
    const marker_width: f32 = 10.0;
    clay.open(clay.ElementId.initStatic("ed_file_label"), .{ .layout = .{
        .sizing = clay.Sizing.fixed(width, 28),
        .child_gap = TIGHT_GAP,
        .child_alignment = .{ .x = .left, .y = .center },
    } });
    defer clay.close();

    const color = if (view.is_dirty)
        colors.accent_gold
    else if (view.active_file_path != null) colors.accent_cyan else colors.text_muted;
    ew.icon(ui, .file, icon_size, color);
    const name: []const u8 = if (view.active_file_path) |p| std.fs.path.basename(p) else "Untitled";
    ew.fitText(
        ui,
        name,
        width - icon_size - marker_width - 2.0 * @as(f32, TIGHT_GAP),
        theme.coloredText(theme.font.small, color),
        .middle,
    );
    if (view.is_dirty) clay.textStatic("*", theme.strongText(theme.font.small, colors.accent_gold));
}

fn buildQuickActions(ui: *UiShell, view: EditorView, labels: bool) void {
    openGroup("ed_quick");
    defer clay.close();
    const actions = [_]struct { id: []const u8, command: Command, icon: ew.UiIconId, label: []const u8, hint: []const u8, active: bool }{
        .{ .id = "ed_grid", .command = .toggle_grid, .icon = .grid, .label = "Grid", .hint = "Toggle Grid (G)", .active = view.camera.grid_visible },
        .{ .id = "ed_snap", .command = .toggle_snap, .icon = .snap, .label = "Snap", .hint = "Toggle Snap (X)", .active = view.camera.grid_snap },
        .{ .id = "ed_fit", .command = .fit_view, .icon = .fit, .label = "Fit", .hint = "Fit View (F)", .active = false },
    };
    for (actions) |action| {
        if (ew.iconButton(ui, clay.ElementId.initStatic(action.id), .{
            .icon = action.icon,
            .hint = action.hint,
            .label = if (labels) action.label else null,
            .width = if (labels) QUICK_LABEL_WIDTH else ew.ICON_BUTTON_SIZE,
            .active = action.active,
        })) action.command.run(ui);
    }
}

/// Motion playback, kept apart from Playtest: it moves entities without running the hole.
/// Static levels dim the group in place instead of removing it.
fn buildPreview(ui: *UiShell, view: EditorView, track_width: f32) void {
    openGroup("ed_preview");
    defer clay.close();
    const enabled = view.has_motion;
    const playing = enabled and view.preview_playing;

    if (ew.iconButton(ui, clay.ElementId.initStatic("ed_t_play"), .{
        .icon = if (playing) .pause else .play,
        .hint = if (!enabled) "No moving entities" else if (playing) "Pause Motion" else "Play Motion",
        .active = playing,
        .enabled = enabled,
    })) ui.emitEditor(.toggle_preview_playing);

    const already_dragging = ui.isDraggingElement(clay.ElementId.initStatic("ed_t_scrub"));
    const res = widgets.sliderTrack(ui, "ed_t_scrub", view.preview_time, clay.SizingAxis.fixed(track_width), .{
        .min = 0.0,
        .max = SCRUB_MAX,
        .default = 0.0,
        .step = 0.05,
        .accent = colors.accent_gold,
        .enabled = enabled,
    });
    // Grabbing the thumb seeks even without movement, which pauses playback right away.
    const seeking = res.changed or (res.dragging and !already_dragging);
    if (seeking) ui.emitEditor(.{ .set_preview_time = res.value });

    {
        clay.openAuto(.{ .layout = .{
            .sizing = clay.Sizing.fixed(READOUT_WIDTH, 28),
            .child_alignment = .{ .x = .center, .y = .center },
        } });
        defer clay.close();
        clay.text(
            ui.fmt("t={d:.1}s", .{if (seeking) res.value else view.preview_time}),
            theme.strongText(theme.font.small, if (enabled) colors.accent_gold else colors.text_disabled),
        );
    }

    if (ew.iconButton(ui, clay.ElementId.initStatic("ed_t_rst"), .{
        .icon = .reset_time,
        .hint = "Reset Motion to 0s",
        .enabled = enabled,
    })) ui.emitEditor(.reset_preview_time);
}

fn openGroup(comptime id_label: []const u8) void {
    clay.open(clay.ElementId.initStatic(id_label), .{ .layout = .{
        .child_gap = TIGHT_GAP,
        .child_alignment = .{ .x = .left, .y = .center },
    } });
}

test "toolbar gives up the filename, then labels, then track width" {
    if (comptime !contract.ENABLED) return;
    var view: EditorView = undefined;
    view.solver_summary = .solvable_fresh;
    const wide = Fit.init(1600, view, true);
    try std.testing.expectEqual(Fit.FILE_MAX, wide.file);
    try std.testing.expect(wide.quick_labels and wide.track == Fit.TRACK_MAX);

    var previous = wide;
    var width: f32 = 1600;
    while (width >= TWO_ROW_WIDTH) : (width -= 10) {
        const fit = Fit.init(width, view, true);
        // Labels only go once the filename is short, and the track only once both have given way.
        if (!fit.quick_labels and previous.quick_labels) try std.testing.expect(previous.file < Fit.FILE_MAX);
        if (fit.track < Fit.TRACK_MAX) try std.testing.expect(!fit.quick_labels and fit.file == Fit.FILE_MIN);
        try std.testing.expect(fit.track <= previous.track);
        previous = fit;
    }
    try std.testing.expectEqual(Fit.TRACK_MAX, Fit.init(640, view, true).track);
    try std.testing.expect(Fit.init(960, view, true).track > 100.0);
}
