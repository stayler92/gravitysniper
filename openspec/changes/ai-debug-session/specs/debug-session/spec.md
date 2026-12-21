# Spec Delta

## Purpose

Provides a deterministic, compile-time-strippable JSONL debug command session (`--debug-io`) built into the application binary so AI agents and developer scripts can drive, rewind, inspect, visually capture, and iterate on simulation, UI, and shader behavior headlessly or graphically.

## ADDED Requirements

### Requirement: Compile-time strippable debug session activation
The application SHALL provide a `-Denable_debug_io` build option (enabled by default in Debug builds and disabled by default in Release builds) that compiles in `--debug-io` mode when enabled and strips all debug-session code when disabled.

#### Scenario: Release build disables debug session by default
- **WHEN** the project is built in a Release optimize mode without explicitly passing `-Denable_debug_io=true`
- **THEN** debug-session command handling is compiled out and normal interactive gameplay behaves identically to standard builds

#### Scenario: Debug build activates JSONL debug session via CLI
- **WHEN** the application is launched with `--debug-io` in a build where `-Denable_debug_io` is enabled
- **THEN** the application enters the JSONL debug session loop instead of starting the normal interactive window loop

### Requirement: Headless, hidden-window, and visible execution backends
The debug session SHALL support running headlessly via `--headless` (using `zrend.NullBackend` with zero GPU or display requirements), graphically with a hidden window by default (using `RaylibBackend` without showing a desktop window), and graphically with a visible window when `--visible` is passed.

#### Scenario: Headless debug session runs without a display server
- **WHEN** the application is started with `--debug-io --headless` in an environment without X11, Wayland, or GPU drivers
- **THEN** the session initializes simulation, UI layout, and the `NullBackend` render pipeline and processes commands without opening a window

#### Scenario: Graphical debug session defaults to a hidden window
- **WHEN** the application is started with `--debug-io` without `--headless` or `--visible`
- **THEN** the session initializes `RaylibBackend` with a hidden window and executes real GPU rendering for frame capture and shader reload commands

#### Scenario: Graphical debug session fails cleanly when display initialization fails
- **WHEN** the application is started with `--debug-io` without `--headless` in an environment without an available display or GPU context
- **THEN** the session does not crash or write unstructured output to `stdout`, writes a clear diagnostic suggesting `DISPLAY` or `--headless` to `stderr`, and exits with a non-zero status code

### Requirement: Strict JSONL request-response framing and per-command log capture
In `--debug-io` mode, the application SHALL read one JSON command object per line from `stdin`, write exactly one JSON response object per line to `stdout` (containing `ok` and command results or an `error` message), capture `.sim` and `.zecs` logs emitted during each command into a `logs` array on that command's response, and route out-of-band logs to `stderr`.

#### Scenario: Per-command logs attach to command response without corrupting stdout
- **WHEN** logging is enabled and a command triggers `.sim`, `.zecs`, or Raylib `TraceLog` messages
- **THEN** `stdout` emits exactly one valid JSON object for that command containing those messages in its `logs` array, with no raw unstructured log lines written to `stdout`

#### Scenario: Malformed JSON, unknown command, or invalid field returns structured error
- **WHEN** a caller sends invalid JSON, an unrecognized command name, an unrecognized field key (top-level or nested), or a field with the wrong JSON type on `stdin`
- **THEN** the session writes a single JSON response with `"ok": false` and a descriptive `"error"` field without silently ignoring the input, and continues processing subsequent lines until `quit`, EOF, or `BrokenPipe`

### Requirement: Self-describing command schema discovery
The debug session SHALL support a `schema` command that returns the active backend mode, supported command names, parameter descriptions, allowed field names, and reflected nested object field/enum catalogs so callers can discover available capabilities at runtime.

#### Scenario: Caller queries session capabilities
- **WHEN** a caller sends `{"cmd":"schema"}`
- **THEN** the session responds with `"ok": true`, the active backend mode (`headless` or `graphical`), the catalog of supported commands with their allowed fields, and a `types` catalog enumerating valid nested fields and enum values

### Requirement: Deterministic simulation setup and stepping commands
The debug session SHALL support `load_stage`, `set_sniper`, `set_gravity`, `step`, and `step_until` commands to deterministically configure a stage, pose the sniper, adjust runtime gravity parameters, advance fixed simulation ticks with optional `SimInput`, or step until a target phase or shot outcome is reached within a bounded `max_ticks` limit.

#### Scenario: Deterministic stage setup and shot simulation
- **WHEN** a caller sends `load_stage`, `set_sniper`, and `step_until` with `input.fire = true` and a bounded `max_ticks`
- **THEN** the session executes fixed-timestep simulation deterministically, stops as soon as the stop condition or `max_ticks` is reached, and reports ticks elapsed, current tick, phase, and terminal shot outcome

#### Scenario: Step limit prevents infinite execution
- **WHEN** `step_until` does not observe its requested outcome or phase within `max_ticks`
- **THEN** execution halts at `max_ticks` and returns `"ok": true` with `"reached": false` and the current tick and outcome

### Requirement: Synthetic UI event and pointer input driving
The debug session SHALL support `ui_event` to dispatch typed `UiEvent` actions and `ui_input` to inject synthetic pointer and navigation input into `UiShell` layout frames for deterministic UI testing.

#### Scenario: Driving floating debug windows and screens via commands
- **WHEN** a caller sends `ui_event` commands such as toggling pause, controls, performance metrics, or the gravity tuning window and then renders a frame
- **THEN** the session dispatches those events through the same application handler path as interactive play and updates simulation and UI state consistently

### Requirement: In-session named snapshot save and rewind
The debug session SHALL support `snapshot_save` and `snapshot_restore` commands backed by `Game.Snapshot` (`zecs` `World.Snapshot`) so callers can capture named simulation checkpoints in memory and deterministically rewind to test counterfactuals without restarting.

#### Scenario: Rewind and re-simulate under modified gravity parameters
- **WHEN** a caller saves snapshot `"pre_shot"`, steps forward after firing, restores `"pre_shot"`, updates `set_gravity`, and steps forward again
- **THEN** the restored state matches the pre-shot tick, entities, and sniper pose bit-for-bit before the second trajectory diverges under the new gravity parameters

#### Scenario: Restoring an unknown snapshot name fails cleanly
- **WHEN** a caller invokes `snapshot_restore` with a name that has not been saved
- **THEN** the session returns `"ok": false` with a clear error message and leaves active simulation state unchanged

### Requirement: Structured state, UI, render, and ECS inspection
The debug session SHALL support an `inspect` command accepting `target` values `snapshot` (full `RenderSnapshot` state), `ui` (Clay playfield box, error stats, focus, floating window state, command count), `render` (pipeline pass/batch/triangle/scissor/uniform telemetry), and `world` (ECS entity/store summary and singleton values).

#### Scenario: Inspecting simulation snapshot and raw ECS stores
- **WHEN** a caller sends `inspect` with `target: "snapshot"` and `target: "world"` after loading a stage
- **THEN** the responses include structured JSON for run state, sniper, projectile, wells, blocks, targets, preview outcome, and per-store ECS entity counts and component summaries

#### Scenario: Inspecting UI layout health and render telemetry headlessly
- **WHEN** a caller renders a frame in `--headless` mode and sends `inspect` with `target: "ui"` and `target: "render"`
- **THEN** the responses report zero Clay layout errors, valid playfield bounds, and exact `NullBackend` pass, batch, triangle, uniform, and scissor-balance counts

### Requirement: Deterministic screenshot capture and live shader reload commands
In graphical mode, the debug session SHALL support `screenshot` (writing a rendered PNG at the current or requested dimensions) and `reload_shader` (compiling and atomically swapping a schema shader from disk or provided source), while returning explicit structured errors when GPU-only commands are invoked in `--headless` mode.

#### Scenario: Capturing a PNG screenshot in graphical mode
- **WHEN** a caller in graphical `--debug-io` mode sends `screenshot` with a destination `.png` path
- **THEN** the session renders the current frame through the pipeline, writes a valid PNG image to that path, and responds with `"ok": true` and image dimensions

#### Scenario: Reloading a shader with valid and invalid GLSL
- **WHEN** a caller sends `reload_shader` for `.black_hole` with valid fragment source and later with invalid GLSL source
- **THEN** the valid reload succeeds and updates active rendering, while the invalid reload returns `"ok": false` and preserves the previously active compiled shader

#### Scenario: Headless mode rejects graphical screenshot command cleanly
- **WHEN** a caller in `--debug-io --headless` mode sends `screenshot`
- **THEN** the session returns `"ok": false` with an error stating that screenshot capture requires graphical mode

### Requirement: Runtime log filtering and clean shutdown commands
The debug session SHALL support `set_log` to adjust `.sim` log level, `.sim` categories, and `.zecs` log level dynamically mid-session, and `quit` (as well as `stdin` EOF) to shut down cleanly with exit code `0`.

#### Scenario: Mid-session log filter adjustment and clean exit
- **WHEN** a caller sends `set_log` to enable `physics` debug logs, executes `step`, and then sends `quit`
- **THEN** subsequent commands capture `physics` debug logs and the process releases all resources and exits with status `0`
