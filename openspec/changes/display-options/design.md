# Design

## Context

See `proposal.md` for motivation and scope. Currently:
- `src/main.zig` initializes a fixed `1280x800` resizable window (`F11`/`Alt+Enter` toggles borderless fullscreen only) with no settings persistence.
- `GamePipeline` runs 3 passes (`WorldPass`, `VfxPass`, `ClayUiPass`) directly on `.swapchain`.
- `zrend.TargetSizing` supports `.viewport` (locked to swapchain) and `.custom` (comptime-fixed), and `zrend.ReadTarget` does not encode OpenGL's bottom-left FBO texture origin.
- `UiShell` lays out Clay 1:1 in raw window pixels using fixed design tokens; `loadFontSet` rasterizes Open Sans at fixed sizes `{13, 16, 22, 30}` once at startup.
- `src/sim/` must remain strictly headless and platform-agnostic; `src/zrend/` must remain game-agnostic; `src/ui/` must remain Raylib-free.

## Goals / Non-Goals

**Goals:**
- Cleanly separate 4 coordinate spaces: canonical world (`1200x720`), offscreen `.scene` render target, physical swapchain surface, and logical UI space (`surface / S`).
- Support `Windowed`, `Borderless Fullscreen`, and `Exclusive Fullscreen` modes with monitor-aware resolution presets and safe 10-second Keep/Revert confirmation.
- Support decoupled internal playfield render resolution (`Native` or explicit presets) via a dynamic offscreen `.scene` target and `PresentPass`—immediately providing the post-processing hook for the upcoming Visuals pass.
- Support crisp UI scaling (`Auto`, `100%`, `125%`, `150%`, `175%`, `200%`, `250%`) with native-pixel TTF re-rasterization and a `960x540` logical safety floor.
- Evolve standalone `Controls` into a tabbed `Settings` screen (`Display | Controls`) and persist display settings + keybindings atomically to `gravity_sniper_settings.txt`.
- Keep all pure logic (`zrend`, `ui/display.zig`, `ui/fonts.zig`, `UiShell`, 4-pass `GamePipeline`, settings serialization, `--debug-io`) 100% testable headlessly via `zig build test`.

**Non-Goals:**
- Full visual/art overhaul or post-processing shaders (bloom, gravitational lensing, vignette) — those slot into `PresentPass` on the next pass.
- Audio volume/device settings or VSync/FPS-cap controls (can slot into the tabbed `Settings` screen in a later pass).
- Multi-monitor selection picker beyond operating cleanly on the window's active monitor (`GetCurrentMonitor`).

## Decisions

### 1. Four-Space Coordinate Architecture & Logical UI Space (`src/ui/display.zig`)
- **Decision**: Run Clay in logical UI space `(surface_w / S, surface_h / S)` with logical pointer `(mouse_x / S, mouse_y / S)`, compute physical `playfield_slot_px = playfield_box * S` for `PresentPass`, and scale every `clay.RenderCommand` uniformly by `S` inside `ClayUiPass`.
- **Alternatives considered**: Multiplying every layout token/card width/padding by `S` across all 12 screen/widget files. Rejected because it scatters scale math across every screen, breaks easily on hardcoded widths/heights (`520`, `620`, `36`), and complicates future screens.
- **Safety Floor**: Separate `requested_scale: UiScalePreset` from `effective_ui_scale: f32`:
  ```text
  MIN_LOGICAL_UI_W = 960.0
  MIN_LOGICAL_UI_H = 540.0
  max_safe_scale   = max(1.0, min(surface_w / MIN_LOGICAL_UI_W, surface_h / MIN_LOGICAL_UI_H))
  effective_scale  = clamp(resolved_scale, 1.0, max_safe_scale)
  ```
  `Auto` snaps `max(dpi_scale, surface_h / 900.0)` to the nearest preset in `{1.0, 1.25, 1.5, 1.75, 2.0, 2.5}` before applying the safety clamp, so `1280x800 -> 100%`, `1920x1080 -> 125%`, `2560x1440 -> 150%`, `3840x2160 -> 250%`.

### 2. Crisp Native-Pixel Font Rasterization (`FontSet` + `loadFontSet`)
- **Decision**: Add `raster_scale: f32 = 1.0` to `ui_fonts.FontSet`. `render_raylib.loadFontSet(gpa, &backend, raster_scale)` rasterizes the 8 small Open Sans atlases (`2 weights x 4 sizes`) at `round(base_size * raster_scale)` pixels whenever `effective_ui_scale` changes (never per-frame). `FontSet.measureText` measures in native atlas pixels at `config.font_size * raster_scale` and divides the returned `(width, height)` by `raster_scale` back to logical Clay units. `ClayUiPass` draws text at `rect * S` with `font_size * S`.
- **Alternatives considered**: Pre-baking a single large 64px atlas and bilinearly downscaling, or SDF fonts. Re-rasterizing 8 small TTF atlases on discrete scale changes takes a few milliseconds, produces razor-sharp hinted glyphs at every scale up to `250%`, and requires zero new shader/SDF infrastructure.

### 3. Dynamic Offscreen `.scene` Target & Backend Origin Normalization (`zrend` + `game_render`)
- **Decision**:
  1. Add `TargetSizing.dynamic` to `src/zrend/backend.zig` and `resizeTarget(backend, comptime id, w, h)` to `Schema.Resources` and `Pipeline` (skipping GPU reallocation when dimensions match).
  2. Add `target_origin_bottom_left: bool = false` to `zrend.BackendCapabilities` (`true` on `RaylibBackend`, `false` on `NullBackend`). `Pipeline.executePass` populates `ReadTarget.uv: UvRect` as `{ 0, 1, 1, 0 }` when `target_origin_bottom_left` is true, else `.full`.
  3. Upgrade `GameRenderSchema` with `.targets = .{ .scene = .{ .sizing = .dynamic, .filter = .linear } }` and upgrade `GamePipeline` to 4 passes:
     - `WorldPass`: writes `.scene` (`.clear`), fitting `1200x720` uniformly into `(0, 0, scene.width, scene.height)`.
     - `VfxPass`: writes `.scene` (`.load`), using the identical scene viewport transform and scaling `shakeOffset()` proportionally to scene scale so camera shake feels identical at 720p and 4K.
     - `PresentPass`: reads `.scene`, writes `.swapchain` (`.clear`), blits `scene_in.texture` with `scene_in.uv` uniformly fitted into `ctx.playfield_slot`.
     - `ClayUiPass`: writes `.swapchain` (`.load`), scaling all Clay commands (including `drawSlider` track/thumb/padding and `drawPerfGraph` strokes) by `ctx.ui_scale`.
  4. `RenderScale` (`50%`, `75%`, `100% (Native)`, `125%`, `150%`, `200%`) scales `.scene` proportionally to `playfield_slot_px` (matching any aspect ratio without double letterboxing and providing 1:1 native sharpness at `100%` or crisp supersampling up to `200%`).
- **Alternatives considered**: Rendering directly to `.swapchain` (Path B1). Rejected because it cannot decouple internal render resolution and would force a pipeline rewrite during the upcoming Visuals post-processing pass.

### 4. Raylib Display Mode State Machine (`src/platform/display_raylib.zig`)
- **Decision**: Isolate all Raylib window/monitor API calls in `src/platform/display_raylib.zig`:
  - Tracks last applied `WindowMode` and windowed `Resolution` (`last_windowed_res` so leaving fullscreen restores the prior windowed size cleanly).
  - Transitions cleanly between `Windowed`, `Borderless Fullscreen`, and `Exclusive Fullscreen` by exiting the old fullscreen state before applying the new state (`rl.IsWindowFullscreen()` / `rl.IsWindowState(rl.FLAG_BORDERLESS_WINDOWED_MODE)`), clamping requested windowed sizes to the active monitor, and recentering windowed frames on the active monitor.
  - Detects external changes (`F11`, `Alt+Enter`, user dragging window borders) each frame and syncs `AppState.display` without triggering spurious revert prompts.
  - Queries `rl.GetWindowScaleDPI()` so `Auto` UI scale respects HiDPI desktop scaling while keeping Raylib's logical window/mouse coordinate contract consistent.

### 5. Tabbed Settings & Hybrid Apply / 10-Second Revert Safety (`src/ui/screens/settings.zig`)
- **Decision**:
  - Evolve `RunPhase.controls` -> `RunPhase.settings` (`openSettings` / `closeSettings`) in `src/sim/` so simulation pausing, `ESC` back-navigation, and `UiShell.focus_memory` work identically without adding display logic to `src/sim/`.
  - `AppState` owns `settings_tab: SettingsTab` (`.display` | `.controls`), `display: DisplayConfig` (committed), `display_draft: DisplayConfig` (unapplied mode/resolution edits), and `display_confirm: ?DisplayConfirmState` (`previous_mode`, `previous_resolution`, `remaining_sec: f32 = 10.0`).
  - Changing `ui_scale` or `render_scale` commits immediately, updates fonts/scene target live, and marks `settings_dirty = true`.
  - Changing `window_mode` or `window_resolution` edits `display_draft`; clicking the pinned footer `Apply Changes` button applies the window transition and opens a centered `Keep Display Settings?` confirmation card counting down `10..0s` with `Keep Changes` and `Revert Now` buttons (`ESC` also reverts). Expiry or `Revert` restores `previous_mode`/`previous_resolution`. `Keep` commits and marks `settings_dirty = true`.

### 6. Atomic Local Settings Persistence (`src/platform/storage.zig` + pure serializer)
- **Decision**: Keep pure text serialization/deserialization in `src/ui/display.zig` (and keybind action-name/keycode mapping at the platform boundary) and write atomically via `.tmp` + rename to `gravity_sniper_settings.txt` in `src/platform/storage.zig` (matching `gravity_sniper_leaderboard.txt`).
- Format is simple key=value lines (`window_mode=windowed`, `window_width=1280`, `window_height=800`, `render_scale=100`, `ui_scale=auto`, `bind.fire=SPACE`, etc.), ignoring unknown keys for forward compatibility when Visuals/Audio tabs arrive.

## Risks / Trade-offs

- **[Risk] OpenGL FBO Y-inversion causing upside-down playfield on Raylib while `NullBackend` passes** -> **Mitigation**: Encode `target_origin_bottom_left` in `zrend.BackendCapabilities`, compute `ReadTarget.uv` inside `zrend.Pipeline`, and add explicit unit tests for both `target_origin_bottom_left == true` and `false` plus a graphical `--debug-io` screenshot check.
- **[Risk] Raylib fullscreen/borderless state glitches across Linux X11/Wayland/Windows when switching directly from Borderless to Exclusive Fullscreen** -> **Mitigation**: Normalize transitions through a clean exit-previous-mode step in `display_raylib.zig`, clamp resolutions against `GetMonitorWidth/Height`, and guard every mode/resolution change with the 10-second auto-revert confirmation.
- **[Risk] `250%` UI scale clipping modals on small windows or drifting slider/floating-window hitboxes** -> **Mitigation**: Enforce the `960x540` logical safety floor in `resolveDisplayMetrics`, test every `RunPhase` at `1280x720`, `1920x1080`, `2560x1440`, and `3840x2160` across `100%..250%` + `Auto` with zero Clay errors, and test scaled slider dragging pixel-alignment in unit tests.
- **[Risk] Font re-rasterization hitch if triggered every frame during continuous window drag-resize** -> **Mitigation**: Only rebuild `FontSet` when `effective_ui_scale` actually changes by `> 1e-3`, and snap `Auto` to discrete presets (`100/125/150/175/200/250%`) so drag-resizing rarely crosses a threshold.
- **[Risk] `--debug-io` tests or existing tests referencing `RunPhase.controls` / `open_controls`** -> **Mitigation**: Migrate all call sites (`main.zig`, `app_shell.zig`, `debug_io.zig`, `ui/`, `game_render/`) in the same change per project rules, deleting `src/ui/screens/controls.zig`.
