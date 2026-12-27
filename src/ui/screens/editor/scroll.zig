//! Scroll regions for editor sidebars. Row lists build only their visible rows; variable
//! height content sits in a clipped viewport measured by the previous layout.
const std = @import("std");
const clay = @import("clay");
const theme = @import("../../theme.zig");
const shell = @import("../../shell.zig");

const UiShell = shell.UiShell;
const colors = theme.colors;

const ROWS_PER_NOTCH: f32 = 3.0;
const PIXELS_PER_NOTCH: f32 = 48.0;
const BAR_WIDTH: f32 = 3.0;

/// Takes this frame's wheel movement if the pointer is over `id`. Later regions then see
/// none, so a list at its limit never scrolls whatever surrounds it.
fn takeWheel(ui: *UiShell, id: clay.ElementId) f32 {
    if (ui.wheel_y == 0.0 or ui.isAnyDragging() or ui.isPointerOccluded() or !clay.pointerOver(id)) return 0.0;
    defer ui.wheel_y = 0.0;
    return ui.wheel_y;
}

/// Fixed-pitch list offset in rows. Fractional so trackpad movement accumulates.
pub const RowList = struct {
    offset: f32 = 0.0,

    /// Visible rows as indices into the full list.
    pub const Window = struct {
        first: usize,
        end: usize,
        count: usize,
        height: f32,
    };

    /// Opens a region of exactly `height`, leaving a row column open for the caller to fill
    /// with rows `first..end`. Pair with `close`.
    pub fn open(self: *RowList, ui: *UiShell, id: clay.ElementId, count: usize, height: f32, row_height: f32, gap: u16) Window {
        const pitch = row_height + @as(f32, @floatFromInt(gap));
        const fitting = @floor((height + @as(f32, @floatFromInt(gap))) / pitch);
        const visible: usize = @intFromFloat(@max(1.0, fitting));
        const max_first: f32 = @floatFromInt(count -| visible);
        // A single wheel notch must never skip unseen rows on short screens.
        const step = @min(ROWS_PER_NOTCH, @as(f32, @floatFromInt(visible)));
        self.offset = std.math.clamp(self.offset - takeWheel(ui, id) * step, 0.0, max_first);
        const first: usize = @intFromFloat(@floor(self.offset));

        clay.open(id, .{ .layout = .{
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fixed(height) },
            .child_gap = 3,
        } });
        clay.openAuto(.{ .layout = .{
            .layout_direction = .top_to_bottom,
            .sizing = clay.Sizing.grow_both,
            .child_gap = gap,
        } });
        return .{ .first = first, .end = @min(first + visible, count), .count = count, .height = height };
    }

    pub fn close(window: Window) void {
        clay.close();
        bar(
            window.height,
            @floatFromInt(window.count),
            @floatFromInt(window.end - window.first),
            @floatFromInt(window.first),
        );
        clay.close();
    }
};

/// Pixel offset into content of any height.
pub const Area = struct {
    offset: f32 = 0.0,
    /// Laid out this frame, so its measured boxes are current.
    live: bool = false,

    /// Opens a clipped viewport filling the rest of its parent. `inner` names a nested region
    /// that takes the wheel first. Pair with `close`.
    pub fn open(self: *Area, ui: *UiShell, comptime id_label: []const u8, inner: ?clay.ElementId, gap: u16) void {
        const id = clay.ElementId.initStatic(id_label);
        const over_inner = if (inner) |nested| clay.pointerOver(nested) else false;
        if (!over_inner) self.offset -= takeWheel(ui, id) * PIXELS_PER_NOTCH;
        self.clamp(id_label);
        self.live = true;

        clay.openAuto(.{ .layout = .{ .sizing = clay.Sizing.grow_both, .child_gap = 3 } });
        clay.open(id, .{
            .layout = .{ .layout_direction = .top_to_bottom, .sizing = clay.Sizing.grow_both },
            .clip = .{ .vertical = true, .child_offset = .{ .x = 0.0, .y = -@round(self.offset) } },
        });
        clay.open(contentId(id_label), .{ .layout = .{
            .layout_direction = .top_to_bottom,
            .sizing = .{ .width = clay.SizingAxis.grow(.{}), .height = clay.SizingAxis.fit(.{}) },
            .child_gap = gap,
        } });
    }

    pub fn close(self: *const Area, comptime id_label: []const u8) void {
        clay.close();
        clay.close();
        const viewport = clay.getElementData(clay.ElementId.initStatic(id_label)).bounding_box.height;
        const content = clay.getElementData(contentId(id_label)).bounding_box.height;
        bar(viewport, content, viewport, self.offset);
        clay.close();
    }

    /// Reclamps against the layout that just completed, since content may have shrunk.
    pub fn finishLayout(self: *Area, comptime id_label: []const u8) void {
        if (self.live) self.clamp(id_label);
        self.live = false;
    }

    fn clamp(self: *Area, comptime id_label: []const u8) void {
        const viewport = clay.getElementData(clay.ElementId.initStatic(id_label)).bounding_box.height;
        const content = clay.getElementData(contentId(id_label)).bounding_box.height;
        self.offset = std.math.clamp(self.offset, 0.0, @max(0.0, @ceil(content - viewport)));
    }

    fn contentId(comptime id_label: []const u8) clay.ElementId {
        return clay.ElementId.initStatic(id_label ++ "_content");
    }
};

/// Position indicator. Its column is always reserved so rows never change width.
fn bar(track: f32, total: f32, visible: f32, first: f32) void {
    const scrollable = total > visible + 0.5 and track > 0.0;
    const thumb = if (scrollable) @max(12.0, track * visible / total) else 0.0;
    const travel = if (scrollable) (track - thumb) * std.math.clamp(first / (total - visible), 0.0, 1.0) else 0.0;
    clay.openAuto(.{ .layout = .{
        .sizing = .{ .width = clay.SizingAxis.fixed(BAR_WIDTH), .height = clay.SizingAxis.grow(.{}) },
        .padding = .{ .top = @intFromFloat(@max(0.0, travel)) },
    } });
    defer clay.close();
    if (!scrollable) return;
    clay.openAuto(.{
        .layout = .{ .sizing = clay.Sizing.fixed(BAR_WIDTH, thumb) },
        .background_color = colors.border_accent,
        .corner_radius = clay.CornerRadius.all(1.5),
    });
    clay.close();
}
