# Tasks

## 1. Build Options & Simulation Control Primitives

- [x] 1.1 Add `-Denable_debug_io` build option (defaulting to `optimize == .debug`) in `build.zig`, expose it to the executable via a build-options module, and verify both default Debug and `-Doptimize=ReleaseFast` builds compile cleanly with `zig build`.
- [x] 1.2 Add `Game.startAtStage`, `Game.setSniperPose` (with clamping, `prev_*` sync, single-path preview recomputation, and snapshot refresh), and `Game.stepTick` in `src/sim/game.zig` (refactoring `startRun` to delegate to `startAtStage(..., 1)`), and verify unit tests in `src/sim/game.zig` pass via `zig build test` covering default and non-default `GravityParams`.
- [x] 1.3 Add `Game.Snapshot` in `src/sim/game.zig` backed by `zecs`'s `GameWorld.Snapshot` (opting in all 8 POD singletons, excluding heap-backed `hits`, saving `FixedClock` and `phase_before_controls`, clearing `hits` and refreshing `RenderSnapshot` on restore), and verify a headless unit test confirms bit-for-bit trajectory reproduction and zero-alloc reuse via `zig build test`.

## 2. Atomic Shader Reload & Raylib Offscreen Capture

- [x] 2.1 Add `reloadShader` on `Schema.Resources` (`src/zrend/schema.zig`) and `zrend.Pipeline` (`src/zrend/pipeline.zig`) that compiles the new shader before destroying/swapping the stored handle, add `fail_next_shader_create` to `src/zrend/null_backend.zig`, and verify `zrend` unit tests pass via `zig build test` for both successful swap and failure-preserving rollback.
- [x] 2.2 Harden `RaylibBackend.createShader` in `src/platform/render_raylib.zig` to reject `!rl.IsShaderValid(sh)` or `rlgl.rlGetShaderIdDefault()` fallback shaders (returning `error.ShaderCreationFailed` cleanly without leaking), and verify compilation and existing tests pass with `zig build test`.
- [x] 2.3 Add offscreen capture support (`beginCapture(width, height)` / `endCaptureAndExportPng(path)`) to `RaylibBackend` in `src/platform/render_raylib.zig` redirecting `.swapchain` (`null` target) passes into a `RenderTexture2D` and exporting vertically flipped PNGs, and verify the backend still passes `zrend.verifyBackend(RaylibBackend)` via `zig build test`.

## 3. Shared App Shell & Per-Command Log Routing

- [x] 3.1 Extract `AppState` and `handleUiEvents` from `src/main.zig` into a shared app-shell module (or exported helpers) so interactive play and `--debug-io` share one dispatch path, and verify existing tests pass via `zig build test`.
- [x] 3.2 Extend `std_options.logFn` in `src/main.zig` with a thread-safe debug-IO log routing mode that captures formatted `.sim`/`.zecs` log lines into a bounded per-command buffer (tracking truncation count) during command execution and routes out-of-band logs to `stderr`, and verify unit tests confirm log capture, truncation bounds, and clean restoration of default stdout behavior via `zig build test`.

## 4. JSONL Debug Session Core (`src/debug_io.zig`)

- [x] 4.1 Implement `DebugSession(comptime Backend: type)` in `src/debug_io.zig` with per-command arena JSONL request parsing, single-line JSON response formatting (`ok`, result payload, `logs`, optional `logs_truncated`, or `error`), `schema`, `set_log`, and `quit` commands, and verify headless `DebugSession(zrend.NullBackend)` unit tests cover malformed JSON, unknown commands, `schema`, and clean shutdown via `zig build test`.
- [x] 4.2 Implement simulation control and rewind commands (`load_stage`, `set_sniper`, `set_gravity`, `step`, `step_until` with bounded `max_ticks`, `snapshot_save`, `snapshot_restore`) in `src/debug_io.zig`, and verify headless unit tests exercise stage jump, shot stepping, `step_until` cutoff, snapshot rewind + varied `GravityParams` divergence, and missing-snapshot errors via `zig build test`.
- [x] 4.3 Implement `ui_event`, `ui_input`, and `inspect` (`snapshot`, `ui`, `render`, `world` via comptime traversal of `GameWorld.Stores`) in `src/debug_io.zig`, and verify headless unit tests confirm `RenderSnapshot` fields, `UiShell` error-free layout bounds and floating window toggles, `NullBackend` render telemetry, and raw ECS store counts via `zig build test`.
- [x] 4.4 Implement `screenshot` and `reload_shader` commands in `src/debug_io.zig` (reading `assets/shaders/black_hole.fs` by default or custom path/source; returning explicit structured errors when `screenshot` is invoked in `--headless` mode), and verify headless unit tests cover `reload_shader` success/failure and headless `screenshot` error reporting via `zig build test`.

## 5. Entry-Point Wiring, F5 Dev Reload & Integration Verification

- [x] 5.1 Wire `--debug-io`, `--headless`, and `--visible` CLI parsing and session dispatch in `src/main.zig` (using `rl.FLAG_WINDOW_HIDDEN` by default for graphical `--debug-io`, compiling out `debug_io` cleanly when `-Denable_debug_io=false`), and add dev-mode `F5` live `assets/shaders/black_hole.fs` reload in the interactive loop; verify `zig build`, `zig build -Denable_debug_io=false`, and `zig build test` all succeed.
- [x] 5.2 Run end-to-end verification of `zig build run -- --debug-io --headless` with a piped JSONL script exercising `schema`, `load_stage`, `set_sniper`, `snapshot_save`, `step_until`, `snapshot_restore`, `set_gravity`, `inspect` (`snapshot`, `ui`, `render`, `world`), `set_log`, and `quit`, verifying `stdout` emits strictly valid JSONL with captured per-command logs and exit code `0` (and verify graphical `--debug-io` `screenshot` + `reload_shader` when a display is available).
