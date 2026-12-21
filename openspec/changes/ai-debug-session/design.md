# Design

## Context

See `proposal.md` for motivation and scope, and the four delta specs under `specs/` for behavioral requirements.

Gravity Sniper enforces strict five-layer separation (`src/sim/`, `src/zrend/`, `src/game_render/`, `src/ui/`, `src/platform/`). Currently:
- `src/sim/game.zig` owns `GameWorld` (`zecs 1.2.0`), `SimSchedule`, `RenderSchedule`, `FixedClock`, and `RenderSnapshot`. Eight of the nine ECS singletons in `src/sim/world.zig` are POD; only `hits` (`ecs.EventQueue(HitEvent)`) owns heap memory (`deinit`).
- `src/game_render/root.zig` defines `GamePipeline(Backend)` generically over `RaylibBackend` and `zrend.NullBackend`.
- `src/main.zig` routes `.sim` and `.zecs` logs via `std_options.logFn = stdoutLogFn` directly to `stdout` and drives an interactive `while (!rl.WindowShouldClose())` loop.
- `assets/assets.zig` embeds `assets/shaders/black_hole.fs` at comptime via `@embedFile`, and `zrend.Schema.Resources` only creates shaders during `init`.

## Goals / Non-Goals

**Goals:**
- Provide a single, transport-agnostic JSONL debug command core (`src/debug_io.zig`) compiled into `gravity_sniper` (strippable via `-Denable_debug_io`), running identically over `zrend.NullBackend` (`--headless`) and `RaylibBackend` (default hidden window or `--visible`).
- Preserve strict layer boundaries: `src/sim/` remains headless and I/O-free; `src/zrend/` remains `std`-only; `src/ui/` remains Raylib-free.
- Keep `stdout` strictly valid JSONL in `--debug-io` mode while capturing per-command `.sim`/`.zecs` log lines inside each command response.
- Make `zrend` shader reload atomic and safe (compiling before swapping) so both `--debug-io` (`reload_shader`) and interactive dev play (`F5`) share one code path.
- Make PNG screenshots deterministic at requested dimensions even under `FLAG_WINDOW_HIDDEN` by rendering to a backend capture `RenderTexture2D`.

**Non-Goals:**
- Embedded scripting languages (Lua/Wren) or dynamic `.so`/DLL hot-reloading.
- Remote networking, authentication, or multi-client concurrency (future MCP/socket wrappers can spawn `--debug-io` over pipes).
- Raw cross-version disk persistence of `zecs.World` memory; `snapshot_save`/`snapshot_restore` are in-session memory checkpoints, while JSONL command scripts serve as cross-restart replay files.

## Decisions

### 1. Single binary with `-Denable_debug_io` build option and `--debug-io` / `--headless` / `--visible` flags
- **Choice:** Add an `enable_debug_io: bool` build option in `build.zig` (default `optimize == .debug`, exposed via an app build-options module). In `src/main.zig`, parse `--debug-io`, `--headless`, and `--visible` before initializing Raylib. When `--debug-io` is passed, dispatch directly to `debug_io.run(...)`; when `-Denable_debug_io=false`, the debug module is not compiled in and `--debug-io` prints an error to `stderr` and exits non-zero.
- **Rationale:** Matches the existing `-Denable_logging` pattern, avoids duplicating the executable target or losing Raylib screenshot/shader capabilities in a separate headless binary, and ensures zero release-binary overhead.
- **Alternative considered:** Separate `gravity_sniper_debug` binary. Rejected because visual screenshot verification and live GLSL shader reload require `RaylibBackend` and the exact same `GamePipeline` + `UiShell` wiring.

### 2. Generic `DebugSession(Backend)` over `NullBackend` and `RaylibBackend`
- **Choice:** Parameterize `DebugSession(comptime Backend: type)` in `src/debug_io.zig` over `zrend.NullBackend` (`--headless`) or `render_raylib.RaylibBackend` (graphical). Both instantiations own `Game`, `UiShell`, `VfxState`, `ProceduralAtlas`, `FontSet`, `GamePipeline(Backend)`, `AppState`, and a named snapshot bank (`std.StringHashMapUnmanaged(Game.Snapshot)`).
  - In headless mode: initializes `NullBackend`, builds deterministic monospace `FontSet.initMonospace` (same pattern as `src/game_render/root.zig` headless tests), and runs `GamePipeline(zrend.NullBackend)` with zero Raylib/GPU calls.
  - In graphical mode: sets `rl.FLAG_WINDOW_HIDDEN` unless `--visible` is passed, calls `rl.InitWindow`, loads real Open Sans TTF `FontSet`, and runs `GamePipeline(RaylibBackend)`.
- **Rationale:** Guarantees parity between headless and graphical debug sessions using the exact comptime-generic pipeline architecture already in place, and lets unit tests exercise the entire JSONL command dispatcher in `zig build test` via `DebugSession(zrend.NullBackend)` without a display server.
- **Alternative considered:** Separate headless and graphical command loops. Rejected because command semantics would drift.

### 3. Shared `AppState` + `UiEvent` dispatch extraction
- **Choice:** Extract `AppState` and `handleUiEvents` (currently private in `src/main.zig`) into a small shared app-shell helper (or expose them from a dedicated module imported by both `main.zig` and `debug_io.zig`) so `ui_event` in `--debug-io` executes the exact same dispatch logic as interactive play.
- **Rationale:** Upholds one source of truth for UI event handling (`start_match`, `replay_stage`, `set_gravity_params`, `toggle_perf`, `toggle_gravity`, `toggle_pause`, `open_controls`, etc.).

### 4. Per-command log capture inside `std_options.logFn`
- **Choice:** Extend the logging sink in `src/main.zig` with a thread-safe mode switch (`stdout` default vs. `debug_io` capture mode):
  - While a debug command executes, formatted log lines (`[scope][level] ...`) append into a bounded per-command ring/buffer (e.g. up to 256 lines / 32 KiB per command, tracking any truncation count) and are serialized into `"logs": [...]` on that command's JSONL response.
  - Outside active command execution in `--debug-io` mode, logs write to `stderr` so `stdout` never receives non-JSON output.
  - Normal interactive play remains completely unchanged (`stdout`).
- **Rationale:** Captures both `.sim` (`src/sim/log.zig`) and `.zecs` (`zecs` internal logger) automatically because both route through `std.log` -> `std_options.logFn`, requiring zero changes to `zecs` or `src/sim/log.zig`.
- **Alternative considered:** Sending logs exclusively to `stderr`. Rejected as primary delivery because an AI reading one stream loses exact command-to-log correlation.

### 5. `Game` deterministic control & `Game.Snapshot` (`zecs` `World.Snapshot`)
- **Choice:** Add four cohesive methods/types to `src/sim/game.zig`:
  - `startAtStage(self, difficulty, seed, stage_index)`: initializes `SimConfig.difficulty`, sets `RunState` (`run_seed`, `stage_index = @max(stage_index, 1)`, `phase = .playing`, reset shot counters), generates `procgen.generateStage(seed, stage_index, self.gravityParams())`, and calls `loadStageSpec`. Refactor `startRun(difficulty, seed)` to delegate directly to `startAtStage(difficulty, seed, 1)`.
  - `setSniperPose(self, pose: SniperPose)`: accepts optional `{ y: ?f32, aim_angle: ?f32, power: ?f32 }`, clamps to legal bounds (`SNIPER_MIN_Y..SNIPER_MAX_Y`, `SNIPER_MIN_ANGLE..SNIPER_MAX_ANGLE`, `MIN_POWER..MAX_POWER`), updates both current and `prev_*` fields on the sniper entity so interpolation has no phantom jump, calls `recomputePreviewNow()`, and refreshes `RenderSnapshot`.
  - `stepTick(self) !FrameReport`: runs `SimSchedule` once with `self.clock.step_dt`, increments tick via `SimSchedule`, and refreshes `RenderSnapshot` with `alpha = 0.0` (without fighting variable-dt accumulator drift).
  - `Game.Snapshot`: wraps `GameWorld.Snapshot(.{ .singletons = .{ .input, .sim_config, .clock, .run, .active_trail, .ghost_trails, .preview, .render_events } })` alongside `clock: ecs.FixedClock` and `phase_before_controls: types.RunPhase`. On `restore(&game)`, restores the `GameWorld.Snapshot`, clears `hits` retaining capacity, restores `clock` and `phase_before_controls`, and refreshes `RenderSnapshot`.
- **Rationale:** Uses `zecs 1.2.0`'s built-in zero-alloc `World.Snapshot` safely (excluding only the heap-backed `hits` `EventQueue`), keeps `src/sim/` strictly headless, and eliminates duplication between `startRun` and `startAtStage`.

### 6. Atomic `zrend` shader reload & Raylib strict validation + F5 dev shortcut
- **Choice:**
  - Add `reloadShader(self, backend, comptime id: ShaderId, src: ShaderSource) !void` on `Schema.Resources` ([schema.zig](file:///home/stayler/git/gravitysniper/src/zrend/schema.zig)) and forward it on `zrend.Pipeline` ([pipeline.zig](file:///home/stayler/git/gravitysniper/src/zrend/pipeline.zig)). It calls `const new_handle = try backend.createShader(src);`, destroys the old handle if valid, and stores `new_handle`.
  - Add `fail_next_shader_create: bool = false` on `zrend.NullBackend` for deterministic unit testing of failure recovery.
  - In `RaylibBackend.createShader` ([render_raylib.zig](file:///home/stayler/git/gravitysniper/src/platform/render_raylib.zig)), validate `rl.IsShaderValid(sh) and sh.id != rlgl.rlGetShaderIdDefault()`; if invalid, unload if non-zero and non-default, then return `error.ShaderCreationFailed`.
  - In `debug_io`'s `reload_shader` command, default to reading `assets/shaders/black_hole.fs` from disk when `id == "black_hole"` and neither `source` nor `path` is provided (or read from explicit `path` or inline `source` string).
  - In interactive play (`main.zig`), when `enable_debug_io` is compiled in, pressing `F5` reloads `assets/shaders/black_hole.fs` from disk via `pipeline.reloadShader` and logs success/failure.
- **Rationale:** Zero changes to `zrend`'s backend contract (`createShader` + `destroyShader` already exist); compiling before swapping prevents black screens or invalid handles on GLSL typos.

### 7. Deterministic offscreen PNG capture on `RaylibBackend`
- **Choice:** Add an optional offscreen capture target (`capture_rt: ?rl.RenderTexture2D`) and helper methods (`beginCapture(width, height)`, `endCaptureAndExportPng(path)`) on `RaylibBackend`:
  - While `capture_rt` is active, `beginFrame` skips `rl.BeginDrawing()` / `rl.EndDrawing()` (or binds `capture_rt` cleanly) and `beginPass(null, clear_color)` targets `capture_rt` instead of the default swapchain framebuffer.
  - After `pipeline.renderFrame(...)`, `endCaptureAndExportPng` reads pixels via `rl.LoadImageFromTexture(rt.texture)`, calls `rl.ImageFlipVertical(&img)` (OpenGL FBO origin is bottom-left), writes via `rl.ExportImage(img, path_z)`, and unloads the temporary `rl.Image`.
- **Rationale:** Hidden windows (`FLAG_WINDOW_HIDDEN`) on Linux X11/Wayland/Xvfb often have unreliable or mismatched default swapchain readback dimensions; an explicit `RenderTexture2D` guarantees exact `(width, height)` pixel output every time regardless of desktop compositor or window manager.

### 8. Compact raw ECS `world` inspection
- **Choice:** Implement `inspect { target: "world" }` in `src/debug_io.zig` using comptime reflection over `GameWorld.Stores` (`@typeInfo(world_mod.Stores).@"struct"`), emitting each `.entity_store`'s live entity count and `(entity_id, component)` entries (bounded/compact) alongside key `.singleton` summaries.
- **Rationale:** Keeps `zecs` untouched for v1 while giving AI agents full visibility into raw ECS entities/components; once the JSON shape proves itself in real debugging sessions, it can optionally be promoted upstream to `zecs`.

## Risks / Trade-offs

- **Raylib OpenGL context in headless Linux environments** -> `--debug-io --headless` uses `zrend.NullBackend` and requires no display server at all; graphical `--debug-io` (hidden or visible) still requires an OpenGL display (native X11/Wayland or `xvfb-run`). Document this clearly in `schema` and error messages if window initialization fails.
- **Raylib `BeginDrawing`/`EndDrawing` vs. FBO-only capture** -> Some Raylib backends expect `rlgl` state initialization via `BeginDrawing`/`EndDrawing` or `rlDrawRenderBatchActive`. Test offscreen capture under both hidden and visible windows; if `rl.BeginTextureMode` inside a frame requires a clean matrix/viewport setup, verify `rl.BeginTextureMode(capture_rt)` matches normal swapchain projection and orientation.
- **Log buffer overflow on verbose trace runs** -> If an AI enables `trace` logging and runs `step { ticks: 1000 }`, unbounded log buffering could inflate memory or JSON line size. Cap per-command captured logs (e.g., 256 lines / 32 KiB) and include `"logs_truncated": N` in the response when exceeded.
- **JSON parsing overhead or large payloads** -> `src/debug_io.zig` uses Zig `std.json` with a per-command arena allocator freed after each response line so persistent interactive sessions never leak memory across thousands of commands.
