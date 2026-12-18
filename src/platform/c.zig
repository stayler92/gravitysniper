//! Centralized C raylib and rlgl bindings.
//! Only files under `src/platform/` and `src/main.zig` may import this module;
//! `src/sim/`, `src/zrend/`, and `src/ui/` MUST remain 100% free of raylib imports.
pub const rl = @import("raylib");
pub const rlgl = @import("rlgl");
