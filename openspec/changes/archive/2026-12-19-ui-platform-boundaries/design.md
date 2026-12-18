# Design

## Context

See `proposal.md` for motivation and scope. `src/ui/` builds immediate-mode Clay layouts and emits typed `UiEvent` intents; `src/game_render/clay_pass.zig` translates Clay render commands into `zrend.OrderedBatch`; `src/platform/` isolates Raylib bindings and keyboard polling; and `src/main.zig` wires the desktop loop. Currently `src/ui/` and `src/platform/controls.zig` form a bidirectional import cycle that drags Raylib transitively into `src/ui/` and headless `src/game_render/` tests, while the two draggable tool windows (`perf_window.zig`, `gravity_window.zig`) duplicate chrome and drag mechanics.

## Goals / Non-Goals

**Goals:**
- Enforce a strict one-way dependency DAG where `src/ui/` imports zero files from `src/platform/`, `src/game_render/`, or `raylib`.
- Unify mouse drag ownership in `UiShell` (`active_drag_id`) and compress shared floating-window chrome, `SliderConfig`, HUD toggle pills, and cross-layer UI constants into deep, reusable helpers.
- Make `GameRenderSchema.clipDesc(.ui_badge)` the single source of truth for UI emblem animation UVs via a semantic `UiSpriteId`.
- Tidy `src/main.zig` desktop shell wiring (`AppState`) and CLI log flag parsing.

**Non-Goals:**
- Changing simulation physics, ECS singletons, `GravityParams` propagation, or `WorldPass` rendering (handled in the sibling `sim-physics-tidy` change).
- Building a dynamic z-order window manager with arbitrary focus stacking or resizable windows (2–3 fixed-width floating tool windows with deterministic z-order and topmost drag capture are sufficient).
- Adding new gameplay screens or a Sandbox Field Editor window yet.

## Decisions

### 1. Platform-Agnostic `src/ui/input.zig` Breaking the `ui` <-> `platform` Cycle
**Decision:** Create `src/ui/input.zig` defining:
- `GameAction` enum (with `pub const all` and `label()`)
- `ActionKeyNames` (`std.EnumArray(GameAction, []const u8)` with `defaults()` and `keyName(action)`)
- `NavInput` and `UiInput` (moved from `src/ui/shell.zig` and re-exported on `shell.zig` if convenient)
- `UiView.bindings` changes from `*const controls.KeyBindings` to `*const input.ActionKeyNames` (or value `ActionKeyNames`).
- `src/platform/controls.zig` imports `ui_input = @import("../ui/input.zig")`, re-exports `pub const GameAction = ui_input.GameAction`, keeps `KeyBindings` + Raylib `KEY_*` polling isolated in `src/platform/`, and provides `pub fn keyNames(self: *const KeyBindings) ui_input.ActionKeyNames`.
- Remove unused re-exports (`FontSet`, `pickSizeIndex`, `ui_codepoints`) from `src/platform/render_raylib.zig`.

**Rationale:** `src/ui/` only ever needs action labels and key-name strings, never Raylib `c_int` keycodes. Moving those pure types into `src/ui/input.zig` breaks the cycle completely and removes `../platform/controls.zig` imports from `src/ui/shell.zig`, `src/ui/screens/controls.zig`, `src/game_render/root.zig`, and `src/game_render/clay_pass.zig`.
**Alternatives considered:** Moving `GameAction` into `src/sim/` (rejected because `pause`/`confirm`/UI labels are frontend concepts, not headless simulation concepts).

### 2. Unified `UiShell.active_drag_id` + Shared `widgets.FloatingWindow` + 3-Arg `widgets.slider`
**Decision:**
- Store current-frame pointer state (`mouse_pos`, `mouse_pressed`, `mouse_down`, `mouse_released`, `screen_dims`) and a single `active_drag_id: u32 = 0` on `UiShell`.
- Clear `active_drag_id = 0` whenever `!input.mouse_down` (or when a window closes and cancels its drag).
- Suppress background `mouse_released` clicks whenever `active_drag_id != 0` (replacing `self.perf_window.dragging or self.gravity_window.isInteracting()`).
- Provide `widgets.FloatingWindowState` (`initialized_pos`, `x`, `y`, `drag_offset_x`, `drag_offset_y`) and `widgets.openFloatingWindow(ui, state, opts: FloatingWindowOpts) bool` (returns `true` if close button clicked; caller pairs with `defer clay.close()`).
- To guarantee overlapping floating windows only drag the topmost window, evaluate floating window drag acquisition in reverse z-order (highest `z_index` first, or check `blocked_by_higher_window` via previous-frame `clay.getElementData(higher_win_id)` bounding box) before building floating windows, so `active_drag_id` is exclusively claimed by the topmost title bar under the cursor.
- Reshape `widgets.slider(ui, comptime id_label, value: f32, cfg: SliderConfig) SliderResult` using `ui.mouse_*` and `ui.active_drag_id`, deleting `GravityWindowState` entirely (both `perf_window` and `gravity_window` store `widgets.FloatingWindowState`).
- Extract `widgets.statusTogglePill(...)` for `hud.zig`'s bottom bar `GRAVITY F4` and `FPS F3` pills.

**Rationale:** One `u32` active drag owner on `UiShell` solves overlapping drags, slider-vs-titlebar drag conflicts, 13-arg `slider(...)` bloat, and `GravityWindowState` boilerplate in a single cohesive pattern.
**Alternatives considered:** Keeping per-window drag booleans and adding cross-window flags (rejected because every future tool window would add quadratic coordination checks).

### 3. Single Source of Truth for Shared UI/Renderer Constants & Semantic `UiSpriteId`
**Decision:**
- Export `widgets.SLIDER_PAD_X: f32 = 7.0` and `widgets.SLIDER_MIN_WIDTH: f32 = 16.0` and consume them in `clay_pass.zig:drawSlider`.
- Add `perf.FrameBudgetTier = enum { good, warn, slow }` + `perf.frameBudgetTier(ms: f32) FrameBudgetTier` (`<= 17.2`, `<= 34.0`, else `.slow`) and consume it in both `perf_window.zig` and `clay_pass.zig`.
- Export `hud.TOP_BAR_HEIGHT: f32 = 54.0` and `hud.BOTTOM_BAR_HEIGHT: f32 = 36.0` and consume them in `main.zig`'s fallback playfield rect.
- Change `UiCustomPayload.sprite` from `{ atlas, uv, tint, rotation_rad }` to `{ id: UiSpriteId, anim_time: f32 = 0.0, tint: zrend.Color = zrend.Color.white, rotation_rad: f32 = 0.0 }` where `UiSpriteId = enum { title_emblem }`. In `ClayUiPass` (`clay_pass.zig`), pass `GameRenderSchema` (or resolve `vfx.ui_badge_clip` via `GameRenderSchema.clipDesc(.ui_badge).sample(sp.anim_time)`), deleting the hardcoded 4×4 `badge_clip` from `title.zig`.

**Rationale:** Eliminates silent visual/interaction drift without reversing the `game_render -> ui` dependency direction.
**Alternatives considered:** Passing `UvRect` from `main.zig` into `UiView` (rejected as unnecessary plumbing for a single emblem).

### 4. `AppState` & Unified CLI Log Parsing in `src/main.zig`
**Decision:**
- Group `seed_counter`, `capturing_action`, `show_perf`, `show_gravity`, `bindings`, and `perf_metrics` into `const AppState = struct { ... }` in `src/main.zig`, simplifying `handleKeyboard(&app, &game)` and `handleUiEvents(&app, &game, events)`.
- Implement `parseEcsLevel(text)` by mapping `sim_log.Level.parse(text)` onto `ecs.LogLevel` via `@field(ecs.LogLevel, @tagName(lvl))` (or explicit switch over the parsed `sim_log.Level`).
- Unify `applyCliLogSlice` and `parseCliLogArgs` through a small helper taking a token iterator (or a stateful 1-flag parser `CliLogParser.feed(arg)`), eliminating the duplicated `--flag=val` / `--flag val` branching.

**Rationale:** Keeps `main.zig` readable and prevents parameter-list creep as additional tool toggles or CLI flags are added.

## Risks / Trade-offs

- **[Risk] Existing `UiShell` tests inspect `ui.perf_window.dragging`, `ui.gravity_window.dragging`, and `ui.gravity_window.active_slider_id`** → **Mitigation:** Expose clean query helpers on `UiShell` (`isDraggingElement(id)` / `isAnyDragging()`) and update those test assertions while adding a new overlapping floating-window drag test.
- **[Risk] Changing `UiView.bindings` from `*const KeyBindings` to `*const ActionKeyNames` requires calling `bindings.keyNames()` once per frame in `main.zig`** → **Mitigation:** `ActionKeyNames` is a 10-element stack `EnumArray` of slice headers (~160 bytes, zero heap allocations); building it once per frame is negligible (nanoseconds).
