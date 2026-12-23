//! zlevel_editor: Game-agnostic 2D level format and headless editor core.
//!
//! Pure-Zig (`std`-only) module split into:
//!   - `format`: Always-on `.level.json` and `.pack.json` schema, document model, JSON I/O, and validator.
//!   - `core`: Headless, renderer- and UI-agnostic 2D editor state machine, history, handles, and gizmo list.

pub const format = @import("format/root.zig");
pub const core = @import("core/root.zig");

test {
    _ = format;
    _ = core;
}
