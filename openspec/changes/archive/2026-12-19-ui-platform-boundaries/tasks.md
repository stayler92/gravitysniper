# Tasks

## 1. Platform-Agnostic UI Input Layer

- [x] 1.1 Create `src/ui/input.zig` defining `GameAction` (with `all` and `label()`), `ActionKeyNames` (with `defaults()` and `keyName()`), `NavInput`, and `UiInput`, and add unit tests verifying `ActionKeyNames.defaults()` matches default action labels (`zig build test`).
- [x] 1.2 Migrate `src/platform/controls.zig` to import `src/ui/input.zig` one-way (re-exporting `GameAction` and exposing `KeyBindings.keyNames()`), remove redundant `FontSet`/`pickSizeIndex`/`ui_codepoints` re-exports from `src/platform/render_raylib.zig`, and migrate `src/ui/shell.zig`, `src/ui/screens/controls.zig`, `src/ui/screens/hud.zig`, `src/game_render/root.zig`, `src/game_render/clay_pass.zig`, and `src/main.zig` onto `ActionKeyNames`; verify zero files under `src/ui/` or `src/game_render/` import `src/platform/` or `raylib` and `zig build test` passes.

## 2. Unified Drag Ownership, Floating Windows & Shared UI/Render Constants

- [x] 2.1 Add `active_drag_id` and current-frame pointer/screen state plus `isDraggingElement` / `isAnyDragging` helpers to `src/ui/shell.zig`, and implement `widgets.FloatingWindowState` and `widgets.openFloatingWindow(...)` (with topmost overlap drag gating) and `widgets.statusTogglePill(...)` in `src/ui/widgets.zig`; migrate `src/ui/screens/perf_window.zig`, `src/ui/screens/gravity_window.zig` (deleting `GravityWindowState`), and `src/ui/screens/hud.zig`, and add a headless `UiShell` test verifying overlapping floating windows only drag the topmost window (`zig build test`).
- [x] 2.2 Reshape `widgets.slider` in `src/ui/widgets.zig` to `slider(ui, id_label, value, SliderConfig)`, export `SLIDER_PAD_X` and `SLIDER_MIN_WIDTH`, add `perf.FrameBudgetTier` and `perf.frameBudgetTier(ms)` in `src/ui/perf.zig`, export `hud.TOP_BAR_HEIGHT` and `hud.BOTTOM_BAR_HEIGHT` in `src/ui/screens/hud.zig`, and update `src/ui/screens/gravity_window.zig`, `src/ui/screens/perf_window.zig`, and `src/game_render/clay_pass.zig` to share these single-source constants; verify slider dragging and perf graph tests pass via `zig build test`.
- [x] 2.3 Replace raw UV/atlas fields on `UiCustomPayload.sprite` with semantic `UiSpriteId` (`.title_emblem`) + `anim_time`, delete the duplicated `badge_clip` in `src/ui/screens/title.zig`, and resolve `.title_emblem` in `src/game_render/clay_pass.zig` via `GameRenderSchema.clipDesc(.ui_badge)`; verify `ClayUiPass` and `GamePipeline` headless tests pass via `zig build test`.

## 3. Desktop Shell Consolidation

- [x] 3.1 Consolidate loose desktop-shell locals in `src/main.zig` into `AppState` (shrinking `handleKeyboard` and `handleUiEvents` signatures), reference `hud.TOP_BAR_HEIGHT` and `hud.BOTTOM_BAR_HEIGHT` for the fallback playfield rect, implement `parseEcsLevel` via `sim_log.Level.parse`, and unify `applyCliLogSlice` and `parseCliLogArgs` through a shared token-feeding parser; verify CLI log flag tests and all `zig build test` suites pass.

## 4. Integration Verification

- [x] 4.1 Run full `zig build test` and verify `grep -rn "platform/" src/ui/ src/game_render/` returns zero imports, `NullBackend` tests report zero leaks and balanced scissors, and all `UiShell`, `PerfWindow`, `GravityWindow`, `ClayUiPass`, and `GamePipeline` tests pass.
