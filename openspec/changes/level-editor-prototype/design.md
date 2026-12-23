# Design

## Context

See `proposal.md` for motivation and scope.

We are building across two sibling Zig `0.17.0` repositories:
- `/home/stayler/git/zlevel-editor` — a fresh `zig init` package with zero external dependencies.
- `/home/stayler/git/gravitysniper` — a cleanly layered Cosmic Golf game using `zecs` (`src/sim/`), pure-Zig 2D renderer (`src/zrend/`), declarative Clay UI (`../clay.zig`, `src/ui/`), and a thin Raylib 6.2 platform layer (`src/platform/`).

Key constraints from `gravitysniper`'s architecture:
- `src/sim/` MUST remain strictly headless and platform-agnostic (only `std`, `ecs`, `sim_build_options`, and pure-Zig data modules — never Raylib, Clay, `zrend`, or disk I/O).
- `src/zrend/` MUST remain game-agnostic.
- `src/ui/` MUST remain Raylib-free, reading immutable views and emitting typed intents (`UiEvent`).
- `gravitysniper/src/game_render/world_pass.zig` renders the `1200 x 720` playfield into the Clay-reserved `playfield_slot` using `zrend.ViewportTransform.fitBox` and `zrend.SortedBatch` (`Layer` `0..90`).
- `gravitysniper/src/sim/physics.zig` already exposes deterministic, allocation-free `packHoleBodies` and `simulateShot`, and `src/sim/game.zig` exposes `Game.loadHoleSpec` and `Game.Snapshot`.

## Goals / Non-Goals

**Goals:**
- Keep `zlevel-editor` 100% pure Zig (`std`-only) with zero dependencies on `gravitysniper`, `zrend`, Raylib, or Clay so any 2D Zig game can adopt both the format and the editor core.
- Provide a clean compile-time split (`-Denable_editor`) inside `gravitysniper` so release/player builds carry only the lightweight `zlevel_editor.format` parser/adapter while debug/editor builds include the full interactive workspace.
- Reuse `gravitysniper`'s existing `GamePipeline`, `WorldPass`, `ClayUiPass`, `storage.zig` atomic I/O, and deterministic `physics.simulateShot` kernel so the editor is 100% WYSIWYG.
- Keep `zlevel-editor`'s core editor engine completely headless and unit-testable with synthetic pointer/keyboard events.

**Non-Goals:**
- Building a standalone executable GUI inside `zlevel-editor` for Prototype v1 (the package exposes a library; `gravitysniper` is the first host).
- Replacing `gravitysniper`'s `COURSE_HOLES` with mandatory external disk files in v1 (shipped holes stay intact and can be loaded into the editor as templates; JSON export/import works alongside them).
- Implementing full custom text-entry widgets, multi-select marquee boxes, or a full course-pack manager UI in v1 — get the prototype playable first and iterate from feel.

## Decisions

### 1. Package Split & Dependency Direction

```text
  /home/stayler/git/zlevel-editor  (std-only Zig package)
  +---------------------------------------------------------------+
  | src/root.zig                                                  |
  |   |-- format/   document.zig, schema.zig, json.zig,           |
  |   |             validate.zig, pack.zig                        |
  |   +-- core/     editor.zig, history.zig, camera.zig,          |
  |                 handles.zig, gizmos.zig, input.zig            |
  +-------------------------------+-------------------------------+
                                  ^
                                  |  .path = "../zlevel-editor"
                                  |  (imports zlevel_editor)
  /home/stayler/git/gravitysniper (Host)
  +-------------------------------+-------------------------------+
  | Always compiled (all builds):                                 |
  |   src/sim/level_adapter.zig   Gravity Sniper Schema +         |
  |                               Level <-> HoleSpec conversion   |
  |                                                               |
  | Gated by -Denable_editor (comptime app_build_options):        |
  |   src/editor/host.zig         EditorHost (wraps EditorCore,   |
  |                               pinned shot, solver, playtest)  |
  |   src/ui/screens/editor.zig   Clay panels around playfield    |
  |   src/game_render/editor_overlay.zig  zrend gizmos + arc      |
  +---------------------------------------------------------------+
```

- **Rationale**: Mirroring how `gravitysniper` already consumes `../clay.zig` via `.path`, `zlevel-editor` stays completely independent and testable with `zig build test` in isolation, while `gravitysniper` gets zero-overhead native Zig integration.
- **Alternative considered**: Standalone executable editor communicating over `--debug-io` JSONL. Rejected for v1 because hosting inside `gravitysniper` gives instant 60fps WYSIWYG rendering (warped grid + shaders + bloom), direct `physics.simulateShot` live arcs, and zero IPC latency.

### 2. Generic JSON Level Format (`Entity + Geometry + Typed Props`)

Each `.level.json` file follows a flat, human-readable envelope:
- Top-level: `schema_version` (`u32`, v1 = `1`), `game` (`[]const u8`), `id`, `name`, `bounds` (`{ width, height }`), `meta` (ordered key-value `PropValue` map), `entities` (`[]Entity`).
- `Entity`: `id: EntityId` (`u32`, monotonic > 0), `kind: []const u8`, `pos: Vec2`, `rot: f32 = 0.0`, `shape: Shape` (`point` | `circle{radius}` | `rect{half_w, half_h}` | `segment{half_length, thickness}`), `props: []PropEntry`, `links: []LinkEntry`, `motion: MotionSpec` (`static` | `patrol{dx, dy, freq_hz, phase}` | `orbit{radius, angular_vel, phase}`).
- `PropValue`: tagged union `{ bool, int: i64, float: f64, string: []const u8, enum_val: []const u8, vec2: Vec2 }`.
- **Anchor unification**: `pos` is always the motion anchor (`origin` for `patrol`, `center` for `orbit`). Translating `pos` translates the entire path with zero duplicated coordinates.
- **Rationale**: First-class `pos`, `rot`, `shape`, `links`, and `motion` allow `zlevel-editor` to provide drag, resize, rotate, link, and motion-path gizmos for *any* 2D game out of the box without hardcoding game concepts.
- **Alternative considered**: ZON (`.zon`) or pure ECS component bags. JSON was chosen over ZON for cross-tool/language interoperability; Entity+Geometry+Props was chosen over opaque ECS bags so generic canvas manipulation works without per-component gizmo plugins.

### 3. Host-Supplied Declarative `Schema` in Zig

- The host passes a `*const zlevel.format.Schema` describing:
  - `game_id`, default `bounds`, level `meta_fields`
  - `entity_kinds: []const EntityKindDef` — each with `kind`, `label`, `default_shape`, `allowed_shapes`, `color_hint`, `axis_lock` (`.none` | `.lock_x` | `.lock_y`), `min_count`/`max_count`, `supports_motion`, `pair_link_role` (optional, e.g. `"pair"` for wormholes), and `props: []const PropDef` (name, label, type, default, min/max/step, enum options).
- **Rationale**: Zero schema drift between Zig code and editor behavior; the Inspector UI is data-driven directly from `Schema` + selected `Entity`.

### 4. Coalesced Undo/Redo via Document Snapshots

- For 2D puzzle levels (typically < 100 entities), cloning the `Level` struct into a bounded ring/stack of history snapshots (`MAX_HISTORY = 64`) is tiny (< 64 KB per entry) and eliminates an entire class of inverse-command bugs.
- Continuous drags or inspector slider holds call `beginTransaction()` on pointer-down (capturing one pre-edit snapshot) and `commitTransaction()` on pointer-up (pushing it only if the document actually changed).
- **Alternative considered**: Per-operation Command pattern (`MoveCmd`, `ResizeCmd`, `SetPropCmd`). Snapshot transactions are far simpler, bug-proof for compound operations (paired wormhole placement/deletion), and trivial to test.

### 5. Motion Editing at Any Time `t`

- `EditorCore` stores `preview_time: f32` and `preview_playing: bool`.
- At any `t`, an entity's visual/hit-test position is `evalPos(entity, t)`.
- When the user drags a moving entity at `t > 0`, the delta `(world_dx, world_dy)` is added directly to `entity.pos` (its anchor), so `evalPos(entity, t)` tracks the cursor 1:1 while a faint ghost marker shows the `t = 0` anchor and full dashed patrol/orbit path.

### 6. Gravity Sniper Compile-Time Switch (`-Denable_editor`) & Rendering Integration

- `gravitysniper/build.zig` adds `-Denable_editor=<bool>` (default `true` in Debug, `false` in Release, matching `-Denable_debug_io`), exposed via `app_build_options.enable_editor`.
- `gravitysniper/src/sim/types.zig` keeps `RunPhase` clean — or adds `.editor` only at the app/shell level (`AppMode = enum { game, editor }` in `app_shell.zig`)!
  - **Preferred**: Keep `RunPhase` in `src/sim/` untouched by using `AppMode` in `src/app_shell.zig` (`game` vs. `editor` — with `editor_submode = .edit | .playtest`). When `app_build_options.enable_editor == false`, `EditorHost` compiles to a zero-sized stub (`struct {}`) and the Title screen omits the "Level Editor" button!
- **Rendering**:
  - In Edit mode, `EditorHost` converts the current `Level` to a `HoleSpec` whenever the document generation changes, loads it into a dedicated preview `Game` (at `stage_time = editor.preview_time`), and runs `GamePipeline` as normal inside `playfield_slot`.
  - `WorldPass` (or an optional `EditorOverlay` hook in `FrameCtx`) renders `zlevel-editor`'s `GizmoList` (layers `92..98`, above `arena_border` = `90`) and the Gravity Sniper **Pinned Test Shot** trajectory (`physics.simulateShot` with polyline + break gaps across wormholes + impact marker).
- **Platform Input Extension**:
  - Extend `ui/input.zig`'s `UiInput` (or add a companion `EditorCanvasInput` struct) with right/middle mouse buttons, scroll wheel delta, modifier flags (`shift`, `ctrl`, `alt`), and shortcut edge triggers (`undo`, `redo`, `delete`, `duplicate`, `toggle_grid`, `toggle_snap`, `reset_view`, `toggle_playtest`, `save`) so `src/ui/` stays Raylib-free.

### 7. Gravity Sniper Entity Mapping (`Level <-> HoleSpec`)

| Generic `kind` | Shape | Props / Links | `HoleSpec` Target |
| :--- | :--- | :--- | :--- |
| `"tee"` | `point` (locked `x = 72`) | — | `tee_y` (`pos.y`) |
| `"black_hole"` | `circle` (`radius`) | `mass > 0` | `WellSpec` (`+mass`) |
| `"white_hole"` | `circle` (`radius`) | `mass > 0` (negated on convert) | `WellSpec` (`-mass`) |
| `"reflector"` | `segment` (`half_length`, `thickness`) + `rot` | — | `ReflectorSpec` |
| `"accelerator"` | `circle` or `rect` | `rate` | `SpeedZoneSpec` (`.accelerator`) |
| `"decelerator"` | `circle` or `rect` | `rate` | `SpeedZoneSpec` (`.decelerator`) |
| `"wormhole"` | `circle` (`radius`) | `links.pair` -> partner `EntityId` | `WormholePairSpec` (paired once per pair) |
| `"block"` | `rect` (`half_w`, `half_h`) | `max_hp` (`0` = indestructible) | `BlockSpec` |
| `"target"` | `circle` (`radius`) | `max_hp` | `TargetSpec` |

*(Splitting `"black_hole"` and `"white_hole"` as distinct schema kinds with positive mass magnitudes avoids accidentally dragging a slider across zero into a zero-mass well, while still converting cleanly to `WellSpec.mass` sign!)*

## Risks / Trade-offs

- **Cross-repository coordination (`zlevel-editor` + `gravitysniper`)** -> Keep `zlevel-editor`'s public API small, stable, and thoroughly unit-tested with `zig build test` inside `zlevel-editor` before wiring the host in `gravitysniper`.
- **Clay lacks built-in text input widgets in `gravitysniper`** -> Prototype v1 uses sliders, `-`/`+` steppers, enum segmented pickers, and deterministic slot/template file naming (e.g. `levels/custom_01.level.json` + loading shipped holes 1–10) rather than blocking the prototype on a full Clay text-box widget.
- **Live preview `Game` reload cost during rapid drags** -> Only sync `Level -> HoleSpec` into the preview `Game` when the document revision counter changes, and run `physics.simulateShot` (already stack-allocated and <0.1ms) directly against the packed `HoleSpec` field for Tier 2 live trajectories.
- **Solvability search (Tier 3) frame spike** -> Keep `findWinningShot` strictly on-demand behind a toolbar button ("Check Solvable"), never per-frame during dragging; cache the result keyed by document revision so the status bar shows fresh/stale state cleanly.
- **Camera pan/zoom alignment with `WorldPass`** -> In Prototype v1, pass the editor `Camera` zoom/pan offset cleanly into `WorldPass`'s `ViewportTransform` (defaulting to identity fit when zoomed out to 100%) so world visuals and gizmo hit-testing always share the exact same screen<->world transform.

## Migration Plan

- Phase 1 builds and verifies `zlevel-editor` (`format/` + `core/`) completely standalone via `zig build test`.
- Phase 2 wires `zlevel-editor` into `gravitysniper` behind `-Denable_editor` (leaving `COURSE_HOLES` intact and verifying both `-Denable_editor=true` and `-Denable_editor=false` builds and full `zig build test`).
- Rollback is trivial: disabling `-Denable_editor=false` removes all editor UI/state from the binary with zero gameplay regression.
