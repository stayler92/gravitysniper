# Tasks

## 1. Core Rendering Extensions (`src/zrend/` & `src/platform/render_raylib.zig`)

- [x] 1.1 Add `TargetSizing.dynamic`, runtime `resizeTarget` on `Schema.Resources` and `Pipeline`, and `BackendCapabilities.target_origin_bottom_left` exposing normalized `ReadTarget.uv` in `src/zrend/{backend,schema,pipeline,null_backend}.zig`; verify with `zrend` unit tests covering `.dynamic` target resizes (no-op on unchanged size, resize on change, zero leaks) and `ReadTarget.uv` for both `target_origin_bottom_left == true` and `false`.
- [x] 1.2 Declare `target_origin_bottom_left = true` on `RaylibBackend` and update `loadFontSet(allocator, backend, raster_scale)` in `src/platform/render_raylib.zig` to rasterize Open Sans Regular & Semibold at `round(base_size * raster_scale)` pixels and record `raster_scale`; verify with `render_raylib.zig` unit tests confirming backend capabilities and scale-adjusted font size calculations.

## 2. Pure Display Policy & Scale-Aware UI Foundations (`src/ui/`)

- [x] 2.1 Create `src/ui/display.zig` (zero Raylib imports) with `WindowMode`, `Resolution`, resolution presets (with monitor filtering), `RenderResolution` (`native` + presets), `UiScalePreset` (`auto`, `100%`, `125%`, `150%`, `175%`, `200%`, `250%`), `DisplayConfig`, `resolveDisplayMetrics(...)` enforcing the `960x540` logical UI safety floor, and pure text serialize/deserialize helpers; verify with unit tests covering `1280x720`, `1280x800`, `1920x1080`, `2560x1440`, and `3840x2160` across `Auto` and `100%–250%` plus serialization round-trips and corrupt-input fallbacks.
- [x] 2.2 Update `src/ui/fonts.zig` (`FontSet.raster_scale`, scaled `measureText` returning logical Clay units) and `src/ui/shell.zig` (`ui_scale` support, logical layout dims, `(mouse / scale)` pointer mapping, logical floating-window clamping, and `playfieldBoxPhysical()`); verify with headless `UiShell` unit tests confirming click hit-testing, slider dragging, floating-window bounds, and `playfieldBoxPhysical()` parity at `1.0`, `1.5`, and `2.5` scales.

## 3. Four-Pass Scene + Present + Scaled Clay Pipeline (`src/game_render/`)

- [x] 3.1 Upgrade `GameRenderSchema` and `GamePipeline` in `src/game_render/{root,world_pass,vfx}.zig` to declare a `.dynamic` offscreen `.scene` target, route `WorldPass` and `VfxPass` into `.scene` (with resolution-independent VFX shake scaling), and add `PresentPass` reading `ReadTarget(.scene)` and blitting into `ctx.playfield_slot` using `scene_in.uv`; verify with `WorldPass` / `GamePipeline(NullBackend)` tests checking 4 passes, `.scene` resizing, and batch collapse.
- [x] 3.2 Update `src/game_render/clay_pass.zig` to scale every Clay render command (rects, rounded rects, borders, scissors, text positions/sizes/letter-spacing, sprites, perf graphs, phase bars, and sliders using shared `SLIDER_PAD_X`/`SLIDER_MIN_WIDTH`) uniformly by `ctx.ui_scale`; verify with `ClayUiPass` and `GamePipeline(NullBackend)` unit tests across varied swapchain dimensions, decoupled `.scene` resolutions, and UI scales (`1.0`, `1.5`, `2.5`) confirming balanced scissors and zero leaks.

## 4. Tabbed Settings Screen & Simulation Phase Evolution (`src/sim/`, `src/ui/`, `src/app_shell.zig`)

- [x] 4.1 Evolve `RunPhase.controls` / `openControls` / `closeControls` to `RunPhase.settings` / `openSettings` / `closeSettings` across `src/sim/{types,game,snapshot}.zig` (keeping `src/sim/` free of any display/UI types); verify with `src/sim/` unit tests confirming `.title <-> .settings` and `.playing -> .settings -> .paused` transitions.
- [x] 4.2 Replace `src/ui/screens/controls.zig` with tabbed `src/ui/screens/settings.zig` (`Display` | `Controls`), update Title/Pause/HUD triggers to open `Settings`, wire `SettingsTab`, `DisplayConfig`, `display_draft`, `DisplayConfirmState` (10-second Keep/Revert countdown), and new `UiEvent`s in `src/ui/shell.zig` and `src/app_shell.zig`; verify with `UiShell` layout/navigation tests and `app_shell` unit tests covering immediate `ui_scale`/`render_resolution` apply, `Apply -> Keep`, `Apply -> Revert`, and `Apply -> 10s timeout auto-revert`.

## 5. Platform Display Manager, Persistence, Desktop Shell & Debug-IO (`src/platform/`, `src/`)

- [x] 5.1 Create `src/platform/display_raylib.zig` for monitor native resolution/DPI queries, safe `Windowed <-> Borderless <-> Exclusive Fullscreen` transitions, manual resize and `F11` / `Alt+Enter` sync, and extend `src/platform/storage.zig` with atomic `gravity_sniper_settings.txt` load/save (display config + keybindings); verify with `storage.zig` round-trip and missing/corrupt fallback tests.
- [x] 5.2 Integrate `display_raylib`, startup settings restore, live `FontSet` re-rasterization on effective scale changes, dynamic `.scene` resizing, 10-second revert countdown ticking, and atomic settings save in `src/main.zig`, and add display/scale controls & inspection fields to `src/debug_io.zig`; verify with `debug_io.zig` headless tests covering resolution/render-resolution/UI-scale changes and inspection output.

## 6. Full Verification

- [x] 6.1 Run `zig build test && zig build` and verify every test suite passes cleanly across default and varied display/scale/scene-resolution configurations with zero warnings, zero Clay errors, and zero memory leaks.
