//! Headless, backend-agnostic 2D level editor core.
pub const camera = @import("camera.zig");
pub const history = @import("history.zig");
pub const input = @import("input.zig");
pub const geometry = @import("geometry.zig");
pub const selection = @import("selection.zig");
pub const batch = @import("batch.zig");
pub const handles = @import("handles.zig");
pub const editor = @import("editor.zig");
pub const gizmos = @import("gizmos.zig");

pub const ViewportRect = camera.ViewportRect;
pub const Camera = camera.Camera;
pub const History = history.History;
pub const CanvasInput = input.CanvasInput;
pub const HandleKind = handles.HandleKind;
pub const HandlePoint = handles.HandlePoint;
pub const Selection = selection.Selection;
pub const SharedCapacity = batch.SharedCapacity;
pub const Alignment = editor.Alignment;
pub const ToolMode = editor.ToolMode;
pub const UpdateResult = editor.UpdateResult;
pub const ActiveDrag = editor.ActiveDrag;
pub const Editor = editor.Editor;
pub const GizmoLayer = gizmos.GizmoLayer;
pub const GizmoPrimitive = gizmos.GizmoPrimitive;
pub const GizmoItem = gizmos.GizmoItem;
pub const GizmoList = gizmos.GizmoList;
pub const buildGizmos = gizmos.buildGizmos;

test {
    _ = camera;
    _ = history;
    _ = input;
    _ = geometry;
    _ = selection;
    _ = batch;
    _ = handles;
    _ = editor;
    _ = @import("editor_tests.zig");
    _ = gizmos;
}
