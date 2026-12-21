# Proposal

## Why

Debugging and iterating on Gravity Sniper currently requires manually navigating menus, timing shots in an interactive window, and adding throwaway logging before recompiling—which creates high friction for both developers and AI coding agents trying to inspect physics, ECS state, UI layout, or GLSL shaders. Adding a deterministic, transport-agnostic JSONL debug session directly to the Zig binary—paired with `zecs` snapshot rewind, `zrend` atomic shader reload, and offscreen PNG capture—lets AI models and dev scripts run rapid, reproducible headless or graphical debugging sessions without introducing an external scripting language or fragile GUI automation.

## What Changes

- **New `debug-session` capability (`--debug-io`)**: Add a compile-time-strippable (`-Denable_debug_io`, default `true` in Debug and `false` in Release) JSONL command protocol over stdin/stdout built into the `gravity_sniper` executable, supporting both one-shot piped scripts and persistent interactive sessions across `--headless` (`zrend.NullBackend`), default hidden-window (`FLAG_WINDOW_HIDDEN`), and `--visible` (`RaylibBackend`) modes.
- **Orthogonal debug commands & per-command log capture**: Support `schema`, `load_stage`, `set_sniper`, `set_gravity`, `ui_event`, `ui_input`, `step`, `step_until`, `snapshot_save`, `snapshot_restore`, `inspect` (`snapshot`, `ui`, `render`, `world`), `screenshot`, `reload_shader`, `set_log`, and `quit`, with `.sim`/`.zecs` logs captured per command into each JSON response (and out-of-band logs routed to `stderr` so `stdout` remains strictly valid JSONL).
- **Simulation deterministic control & rewind (`sim-architecture`)**: Add `Game.startAtStage`, `Game.setSniperPose`, `Game.stepTick`, and `Game.Snapshot` (wrapping `zecs`'s `GameWorld.Snapshot` for POD singletons plus simulation clock/shell state) to `src/sim/` while preserving strict headless isolation.
- **Atomic shader hot reload (`zrend-core`, `raylib-render-backend`)**: Add `reloadShader` to `zrend.Schema.Resources` and `zrend.Pipeline` that compiles the replacement shader before destroying/swapping the active handle (preserving the previous shader on compile failure), harden `RaylibBackend.createShader` failure detection, expose deterministic offscreen PNG frame capture on `RaylibBackend`, and wire optional `F5` live shader reload for interactive dev builds.

## Capabilities

### New Capabilities
- `debug-session`: Transport-agnostic JSONL debug command session (`--debug-io`) supporting headless and graphical execution, deterministic stepping, `zecs` snapshot rewind, structured state/UI/ECS inspection, per-command log capture, PNG screenshot capture, and live shader reload.

### Modified Capabilities
- `sim-architecture`: Add deterministic stage-jump (`startAtStage`), explicit sniper pose setup (`setSniperPose`), single fixed-tick stepping (`stepTick`), and zero-alloc `Game.Snapshot` capture/restore backed by `zecs` `World.Snapshot`.
- `zrend-core`: Add atomic `reloadShader` lifecycle operations on `Schema.Resources` and `Pipeline` that preserve the previously active shader handle if replacement compilation fails.
- `raylib-render-backend`: Strengthen shader compilation validation (`IsShaderValid` and non-default shader ID rejection) and add deterministic offscreen PNG frame capture for automated visual verification.

## Impact

- **`build.zig`**: New `-Denable_debug_io` build option passed via build options module (compiled out in Release modes by default).
- **`src/sim/game.zig` & `src/root.zig`**: New deterministic control and snapshot APIs on `Game`; remains strictly headless and `zecs`-only.
- **`src/zrend/schema.zig`, `src/zrend/pipeline.zig`, `src/zrend/null_backend.zig`**: New `reloadShader` API and headless failure-injection test support; zero new dependencies.
- **`src/platform/render_raylib.zig`**: Stricter shader validation and offscreen capture target PNG export.
- **`src/debug_io.zig` (new) & `src/main.zig`**: New `--debug-io` / `--headless` / `--visible` mode dispatch, per-command log routing, JSONL command engine, and dev-mode `F5` shader reload.
