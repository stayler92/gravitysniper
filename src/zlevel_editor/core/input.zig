//! Backend-agnostic input state for the headless 2D editor core.
const format = @import("../format/root.zig");
const camera = @import("camera.zig");

pub const Vec2 = format.Vec2;
pub const ViewportRect = camera.ViewportRect;

pub const CanvasInput = struct {
    viewport: ViewportRect = .{},
    pointer_screen: Vec2 = .{},
    pointer_in_viewport: bool = false,

    left_down: bool = false,
    left_pressed: bool = false,
    left_released: bool = false,

    right_down: bool = false,
    right_pressed: bool = false,
    right_released: bool = false,

    middle_down: bool = false,
    middle_pressed: bool = false,
    middle_released: bool = false,

    wheel_y: f32 = 0.0,

    shift_down: bool = false,
    ctrl_down: bool = false,
    alt_down: bool = false,
    space_down: bool = false,

    key_escape: bool = false,
    key_delete: bool = false,
    key_undo: bool = false,
    key_redo: bool = false,
    key_duplicate: bool = false,
    key_reset_view: bool = false,
    key_toggle_grid: bool = false,
    key_toggle_snap: bool = false,

    dt: f32 = 1.0 / 60.0,
};
