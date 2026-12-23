# Tasks

## 1. Generic Level Format (`zlevel-editor/src/format/`)

- [x] 1.1 Define core 2D level document types (`Level`, `Entity`, `Shape`, `PropValue`, `LinkEntry`, `MotionSpec`, `Bounds`) and analytical `MotionSpec.evalPos(anchor, t)` in `src/format/document.zig`, and verify anchor-relative `static`, `patrol`, and `orbit` evaluation with `zig build test`.
- [x] 1.2 Define the host-supplied declarative `Schema` model (`EntityKindDef`, `PropDef`, `AxisLock`, `LinkRule`, `PackManifest`) in `src/format/schema.zig` and `src/format/pack.zig`, and verify schema lookup helpers with unit tests via `zig build test`.
- [x] 1.3 Implement JSON serialization and deserialization for `.level.json` and `.pack.json` in `src/format/json.zig` (enforcing `schema_version` checks), and verify full round-trip fidelity across all shapes, prop types, links, motion paths, and pack manifests with `zig build test`.
- [x] 1.4 Implement structural and schema-driven validation in `src/format/validate.zig` (geometry dimensions, dangling links, unknown kinds, property ranges, count and axis constraints), and verify positive and negative diagnostic cases via `zig build test`.

## 2. Headless Editor Core (`zlevel-editor/src/core/`)

- [x] 2.1 Implement viewport `Camera` (`worldToScreen`, `screenToWorld`, cursor-centered zoom, pan, fit-to-bounds reset, grid snap + bypass) in `src/core/camera.zig`, and verify coordinate round-trips and zoom-anchor invariance with `zig build test`.
- [x] 2.2 Implement snapshot-based coalesced Undo/Redo history (`beginTransaction`, `commitTransaction`, `undo`, `redo`, dirty tracking) in `src/core/history.zig`, and verify drag coalescing and redo truncation via `zig build test`.
- [x] 2.3 Implement Smart Select, hit-testing, direct geometry handles (`circle` radius, `rect` extents, `segment` endpoints), analytical motion handles (`patrol` delta, `orbit` radius), palette placement, auto-paired link creation, and time scrubbing (`t`, edit-at-any-`t` anchor shifting) in `src/core/editor.zig` and `src/core/handles.zig`, and verify interactive gesture sequences via headless unit tests (`zig build test`).
- [x] 2.4 Implement backend-agnostic gizmo primitive emission (`GizmoList` covering grid, selection outlines, handles, link curves, motion paths, `t = 0` anchor ghost, placement ghost) and `PreviewOverlay` hook in `src/core/gizmos.zig`, export `format` and `core` from `src/root.zig`, and verify `zig build test` passes cleanly in `zlevel-editor`.

## 3. Gravity Sniper Format Adapter & Compile-Time Wiring (`gravitysniper`)

- [x] 3.1 Add `.zlevel_editor = .{ .path = "../zlevel-editor" }` to `gravitysniper/build.zig.zon`, expose `-Denable_editor` (default `true` in Debug, `false` in Release) via `app_build_options.enable_editor` in `gravitysniper/build.zig`, and verify both `zig build -Denable_editor=true` and `zig build -Denable_editor=false` succeed.
- [x] 3.2 Implement Gravity Sniper's declarative `Schema` and bidirectional `Level <-> HoleSpec` conversion (`holeSpecToLevel` and `levelToHoleSpec` with capacity and structural diagnostics) in `gravitysniper/src/sim/level_adapter.zig`, and verify all 10 shipped `COURSE_HOLES` round-trip through JSON and back to matching `HoleSpec` values in `zig build test`.
- [x] 3.3 Add atomic `.level.json` read/write helpers in `gravitysniper/src/platform/storage.zig` (reusing `saveBytesAtomic` / `readBytes`) and verify save, reload, and malformed-file fallback behavior with unit tests in `zig build test`.

## 4. Gravity Sniper Editor Host, Gizmo Rendering & Playtest Loop (`gravitysniper`)

- [x] 4.1 Extend `gravitysniper/src/ui/input.zig` and `src/platform/controls.zig` with editor canvas gestures (right/middle mouse, scroll wheel, modifier keys, shortcut triggers) while keeping `src/ui/` Raylib-free, and verify input unit tests pass via `zig build test`.
- [x] 4.2 Implement `EditorHost` in `gravitysniper/src/editor/host.zig` (compiled out when `enable_editor == false`), wrapping `zlevel_editor.core.Editor`, syncing document revisions to a preview `Game`, managing Edit <-> Playtest state restoration (Tier 1), computing live pinned-shot trajectories via `physics.simulateShot` (Tier 2), and running on-demand solvability checks via `findWinningShot` (Tier 3), and verify host state transitions and trajectory/solver results in `zig build test`.
- [x] 4.3 Implement `gravitysniper/src/game_render/editor_overlay.zig` and wire optional editor camera/overlay context into `FrameCtx` and `WorldPass` so `GizmoList` and the live pinned trajectory curve render crisply on top of the live warped grid, shaders, and bloom inside `playfield_slot`, and verify headless `NullBackend` render pass tests pass via `zig build test`.
- [x] 4.4 Implement the Clay editor workspace screen in `gravitysniper/src/ui/screens/editor.zig` (top toolbar with template hole loader, New/Load/Save, Undo/Redo, Grid/Snap, Time `t` scrubber, Playtest, Check Solvable; left palette & outliner; right schema-driven inspector with sliders/steppers/pickers; bottom status bar) and wire Title screen + `--editor` entry into `src/app_shell.zig`, `src/ui/shell.zig`, and `src/main.zig`, verifying UI layout builds cleanly with zero Clay errors in `zig build test`.

## 5. End-to-End Integration & Verification

- [x] 5.1 Run full test suites across both repositories (`zig build test` in `zlevel-editor`, and `zig build test -Denable_editor=true` plus `zig build test -Denable_editor=false` in `gravitysniper`) and verify all tests pass with zero warnings/errors.
- [x] 5.2 Smoke-test the interactive editor in `gravitysniper` (`zig build run -- --editor`): load a shipped hole, drag a Black Hole while watching the pinned trajectory bend live, edit a Reflector endpoint and moving Target at `t > 0`, toggle Playtest and fire a shot, run Check Solvable, save to `.level.json`, reload it, and verify clean round-trip behavior.
