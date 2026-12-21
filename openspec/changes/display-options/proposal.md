# Proposal

## Why

Gravity Sniper currently launches in a hardcoded `1280x800` window with 1:1 raw-pixel UI layout, no resolution or exclusive fullscreen selection, and no persistent user settings—making the HUD and menus tiny on 1440p/4K displays and leaving the render pipeline writing directly to the swapchain without an offscreen scene target. Introducing display options, crisp logical UI scaling (`100%–250%` + `Auto`), an offscreen scene render target, and a persistent tabbed Settings screen solves readability across modern displays while establishing the exact render-target and settings foundations needed for the upcoming visuals polish pass.

## What Changes

- **Extend `zrend` offscreen render targets & backend orientation**:
  - Add `TargetSizing.dynamic` and runtime `Pipeline.resizeTarget` / `Resources.resizeTarget` so offscreen targets can track independent render resolutions without reinitializing the pipeline.
  - Add `BackendCapabilities.target_origin_bottom_left` (true for OpenGL/Raylib FBOs, false for top-left backends such as `NullBackend`) so `zrend.ReadTarget` supplies a normalized `uv: UvRect` automatically.
- **Upgrade `GamePipeline` to a 4-pass scene + present architecture (`B2`)**:
  - `WorldPass` and `VfxPass` render into a dynamic offscreen `.scene` target sized to either `Native` (matching the playfield slot) or a user-selected internal render resolution.
  - A new `PresentPass` blits `.scene` into the swapchain's physical `playfield_slot` (establishing the exact hook for future post-processing shaders).
  - `ClayUiPass` renders on top of `.swapchain` at native surface resolution, scaling all Clay geometry, scissors, typography, and custom widgets by `effective_ui_scale`.
- **Add pure-Zig logical UI scaling (`100%`, `125%`, `150%`, `175%`, `200%`, `250%`, `Auto`)**:
  - Introduce `src/ui/display.zig` (zero Raylib imports) owning `WindowMode`, `Resolution`, `RenderResolution`, `UiScalePreset`, `DisplayConfig`, and `resolveDisplayMetrics(...)` with a minimum logical UI canvas safety floor (`960x540`) so high scales (`250%`) never clip smaller windows.
  - Run `UiShell` in logical UI space (`surface / S`, `mouse / S`) and scale `FontSet` atlas rasterization to `round(base_size * S)` on scale changes for razor-sharp native typography with exact Clay measurement parity.
- **Add platform display management & atomic settings persistence**:
  - Introduce `src/platform/display_raylib.zig` for monitor native resolution/DPI queries, clean transitions across `Windowed`, `Borderless Fullscreen`, and `Exclusive Fullscreen`, and synchronization with manual window resizes and `F11` / `Alt+Enter`.
  - Persist display configuration and keybindings atomically in `gravity_sniper_settings.txt` via `src/platform/storage.zig` with safe fallback when missing or corrupt.
- **BREAKING (internal API): Evolve `.controls` into tabbed `Settings` (`Display` | `Controls`)**:
  - Replace `RunPhase.controls` / `openControls` / `closeControls` with `RunPhase.settings` / `openSettings` / `closeSettings` and replace `src/ui/screens/controls.zig` with `src/ui/screens/settings.zig` hosting `Display` and `Controls` tabs (leaving room for future Visuals/Audio tabs).
  - Apply **UI Scale** and **Render Resolution** immediately; apply **Window Mode** and **Display Resolution** via an explicit **Apply** action with a **10-second Keep / Revert confirmation** safety prompt that auto-reverts if unconfirmed.
- **Extend `--debug-io` inspection/controls**:
  - Allow setting and inspecting display resolution, render resolution, and UI scale headlessly and graphically for automated verification.

## Capabilities

### New Capabilities
- `display-configuration`: Display modes (`Windowed`, `Borderless Fullscreen`, `Exclusive Fullscreen`), display and decoupled internal render resolution presets, UI scaling (`Auto`, `100%–250%` with logical safety clamping), tabbed `Settings` (`Display | Controls`) screen with hybrid immediate/revert-guarded apply behavior, and atomic local settings persistence.

### Modified Capabilities
- `zrend-core`: Add `TargetSizing.dynamic` runtime target resizing and backend-agnostic `ReadTarget.uv` orientation driven by `BackendCapabilities.target_origin_bottom_left`.
- `raylib-render-backend`: Declare `target_origin_bottom_left = true` on `RaylibBackend` and support scale-aware TrueType `FontSet` rasterization (`loadFontSet(..., ui_scale)`).
- `game-render-pipeline`: Upgrade `GamePipeline` to the 4-pass offscreen `.scene` + `PresentPass` + scaled `ClayUiPass` pipeline while preserving uniform playfield aspect fit, batching, and headless `NullBackend` verification.
- `ui-architecture`: Add logical UI coordinate scaling in `UiShell` and `FontSet`, keep slider/floating-window interaction and rendering aligned across scales, and evolve the shell screen routing from `.controls` to tabbed `.settings` (`Display | Controls`).

## Impact

- **Core rendering (`src/zrend/`)**: `backend.zig`, `schema.zig`, `pipeline.zig`, `null_backend.zig`.
- **Game render pipeline (`src/game_render/`)**: `root.zig`, `world_pass.zig`, `vfx.zig`, `clay_pass.zig` (plus new `PresentPass`).
- **UI layer (`src/ui/`)**: new `display.zig`, `fonts.zig`, `shell.zig`, `widgets.zig`, `screens/hud.zig`, `screens/title.zig`, `screens/pause.zig`, new `screens/settings.zig` replacing `screens/controls.zig`.
- **Simulation phase enum (`src/sim/`)**: `types.zig`, `game.zig`, `snapshot.zig` (minimal `.controls` -> `.settings` rename; zero display/rendering logic added to `src/sim/`).
- **Platform & desktop shell (`src/platform/`, `src/`)**: new `platform/display_raylib.zig`, `platform/render_raylib.zig`, `platform/storage.zig`, `app_shell.zig`, `main.zig`, `debug_io.zig`.
