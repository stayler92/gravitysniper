//! Centralized C raylib and rlgl bindings.
//! Only files under `src/platform/` (and `src/debug_io.zig` for hidden debug windows)
//! may import this module; `src/sim/`, `src/zrend/`, `src/ui/`, `src/main.zig`, and
//! `src/desktop_app.zig` MUST remain 100% free of raylib imports.
pub const rl = @import("raylib");
pub const rlgl = @import("rlgl");
