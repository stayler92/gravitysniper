# Tasks

## 1. Headless Reference Clear Types & SimInput Replay Driver

- [x] 1.1 Add `tick: u64 = 0` to `RenderEventPayload.shot_fired` in `src/sim/components.zig`, populate it from `clock.tick` in `ProjectilePhysicsSystem` (`src/sim/systems.zig`), and verify existing `zig build mod_tests` pass with exact release tick values recorded on `.shot_fired` events.
- [x] 1.2 Create `src/sim/reference_clear.zig` (re-exported from `src/root.zig`) defining `ReferenceShot` (`angle_deg`, `power`, `release_tick: ?u32`), `ReferenceClear` (bounded fixed-capacity shot list with `validate`, `quantize`, and `holeHasMotion`), and `playReferenceClear(game, clear)` steering exclusively via `SimInput` (`aim_ccw`, `aim_cw`, `power_down`, `power_up`, `fire`) with coarse-to-fine release-reset logic and windup/timing checks; verify with headless unit tests in `zig build mod_tests` covering default `AimParams`, varied `AimParams` (slower/faster ramp and linear `ramp_duration = 0.0`), multi-shot clears, moving holes, invalid bounds, and `error.MissedReleaseWindow`.

## 2. Per-Pack Sidecar JSON Persistence

- [x] 2.1 Create `src/platform/reference_clear_storage.zig` implementing `PackReferenceClears` (`schema_version`, `holes` map keyed by `level.id`), deterministic JSON parsing/serialization (`0.01°` angle, `0.001` power, optional `release_tick`), sidecar path resolution next to `pack.json`, and atomic load/save/upsert helpers over `content_storage.Store`; verify with `MemoryBackend` unit tests covering round-trips, level-reordering independence, missing/malformed files, invalid shot bounds, and zero warnings from `content_storage.discoverContent`.

## 3. Campaign Sidecar Migration & Data-Driven Replay Tests

- [x] 3.1 Generate all 24 `levels/<pack>/reference_clears.json` files from the 74 currently passing clears (recording physical `angle_deg`, `power`, and—for holes with moving entities—`release_tick`) and verify every pack's file parses cleanly and covers every level `id` in its `pack.json`.
- [x] 3.2 Refactor `src/platform/campaign_test.zig` to load each shipped chapter's `reference_clears.json` via `reference_clear_storage`, fail on missing or orphaned level entries, and replay all 74 holes through `sim.reference_clear.playReferenceClear`; verify `zig build test` passes for all 24 chapters under both default `AimParams` and a varied `AimParams` test case.

## 4. Level Editor Playtest Recording & Pre-Save Verification

- [x] 4.1 Add `PlaytestRecorder` to `src/editor/host.zig` observing `.shot_fired` events and abort actions during `SubMode.playtest`, resetting cleanly on `enterPlaytest`, `replayPlaytest`, and `exitPlaytest`, and implementing `savePlaytestReferenceClear` (enforcing saved pack level, clean `!editor.isDirty()`, `!had_abort`, `strokes < par`, quantization + `holeHasMotion` normalization, headless `playReferenceClear` verification from default pose, and atomic upsert to `reference_clears.json`); verify with `EditorHost` unit tests over `MemoryBackend` covering valid single/multi-shot saves, moving-hole pinned-pose rejection, dirty/loose/over-par/aborted rejection, and preservation of sibling hole entries.
- [x] 4.2 Extend `EditorView` and `EditorEvent` (`save_reference_clear`) in `src/ui/editor_contract.zig` and add the `SAVE CLEAR` / `SAVED` control to `src/ui/screens/editor/toolbar.zig` for `.playtest` cleared holes; verify layout/intent tests pass and `EditorHost.handleEvents` dispatches `save_reference_clear`.

## 5. End-to-End Build & Verification

- [x] 5.1 Run `zig build`, `zig build -Denable_editor=false`, and `zig build test` and verify all targets compile cleanly and all test suites pass with zero regressions.
