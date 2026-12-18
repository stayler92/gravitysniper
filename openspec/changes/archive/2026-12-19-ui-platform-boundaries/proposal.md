# Proposal

## Why

`src/ui/shell.zig` and `src/ui/screens/controls.zig` currently import `src/platform/controls.zig` (which imports Raylib and imports `NavInput` right back from `src/ui/shell.zig`), creating a circular module dependency and leaking Raylib transitively into `src/ui/` and headless `src/game_render/` tests. At the same time, the two floating tool windows (`perf_window.zig` and `gravity_window.zig`) duplicate ~120 lines of drag/clamp/titlebar chrome with an overlapping-window drag bug, `widgets.slider` takes 13 positional arguments and duplicates padding constants with `clay_pass.zig`, `title.zig` duplicates atlas coordinates already declared in `GameRenderSchema`, and `src/main.zig` threads 7 loose pointers into `handleUiEvents` alongside duplicated CLI flag parsing.

## What Changes

- **Break the `src/ui/` <-> `src/platform/` cycle and make `src/ui/` strictly Raylib-free**: Introduce a pure-Zig `src/ui/input.zig` owning `GameAction`, `ActionKeyNames`, `NavInput`, and `UiInput`, have `src/platform/controls.zig` depend strictly one-way on `src/ui/input.zig` (exposing `KeyBindings.keyNames()`), migrate `src/ui/` and headless `src/game_render/` tests off `src/platform/controls.zig`, and remove redundant `ui_fonts` re-exports from `src/platform/render_raylib.zig`.
- **Unify pointer drag ownership & shared floating tool window chrome**: Add `UiShell.active_drag_id` (plus current-frame pointer state) so sliders and floating windows share a single exclusive drag owner (preventing overlapping floating windows from dragging together), extract `widgets.FloatingWindowState` and `widgets.openFloatingWindow(...)` (deleting `GravityWindowState` and duplicated drag/titlebar code across `perf_window.zig` and `gravity_window.zig`), and extract `widgets.statusTogglePill(...)` for `hud.zig`.
- **Reshape `widgets.slider` & eliminate cross-layer UI/renderer constant duplication**: Collapse `widgets.slider` from 13 positional parameters to 3 arguments + a cohesive `SliderConfig` struct; share `widgets.SLIDER_PAD_X` / `SLIDER_MIN_WIDTH`, `perf.frameBudgetTier(ms)`, and `hud.TOP_BAR_HEIGHT` / `hud.BOTTOM_BAR_HEIGHT` as single sources of truth across `src/ui/`, `src/game_render/clay_pass.zig`, and `src/main.zig`.
- **Semantic UI sprite payloads**: Replace raw atlas grid coordinates duplicated inside `src/ui/screens/title.zig` with a semantic `UiSpriteId` (`.title_emblem`) + `anim_time` on `UiCustomPayload.sprite` so `ClayUiPass` samples `GameRenderSchema.clipDesc(.ui_badge)` directly while keeping `src/ui/` free of `src/game_render/` imports.
- **Consolidate `src/main.zig` shell state & CLI log parsing**: Group loose desktop-shell locals (`seed_counter`, `capturing_action`, `show_perf`, `show_gravity`, `bindings`, `perf_metrics`) into an `AppState` struct so `handleKeyboard` and `handleUiEvents` take cohesive state references, deduplicate `applyCliLogSlice` / `parseCliLogArgs`, and implement `parseEcsLevel` via `sim_log.Level.parse`.

## Capabilities

### New Capabilities
- `ui-architecture`: Platform-agnostic UI input contracts (`GameAction`, `ActionKeyNames`, `NavInput`, `UiInput`), unified exclusive pointer drag ownership for sliders and floating tool windows, shared floating window chrome without overlap bleed-through, and single-source UI geometry/threshold constants.

### Modified Capabilities
- `game-render-pipeline`: Strengthen the Raylib-free Clay UI compositing requirement so neither `src/ui/` nor headless `src/game_render/` tests transitively import `src/platform/` or Raylib, and route custom UI emblem sprites through semantic `UiSpriteId` resolved against `GameRenderSchema.clipDesc`.

## Impact

- **UI (`src/ui/`)**: New `src/ui/input.zig`; updates to `shell.zig`, `widgets.zig`, `perf.zig`, `screens/hud.zig`, `screens/title.zig`, `screens/controls.zig`, `screens/perf_window.zig`, `screens/gravity_window.zig`.
- **Platform (`src/platform/`)**: `controls.zig` (one-way import of `src/ui/input.zig`, adds `keyNames()`), `render_raylib.zig` (remove redundant `ui_fonts` re-exports).
- **Render & Entrypoint (`src/game_render/`, `src/main.zig`)**: `clay_pass.zig` (resolve `UiSpriteId` via `GameRenderSchema`, read `widgets.SLIDER_PAD_X` & `perf.frameBudgetTier`, remove `platform/controls.zig` test imports), `game_render/root.zig` (remove `platform/controls.zig` test import), `main.zig` (`AppState`, unified CLI log flag parsing, `hud.TOP_BAR_HEIGHT` / `BOTTOM_BAR_HEIGHT`).
