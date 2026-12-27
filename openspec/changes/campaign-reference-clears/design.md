# Design

## Context

See [proposal.md](proposal.md) for motivation. Today:
- `src/platform/campaign_test.zig` hardcodes 24 chapters (74 holes) of raw fixed-tick hold sequences (`aim`, `fine`, `power`, `tick`), tightly coupling the test table to `AimParams`, `POWER_ADJUST_RATE`, and `windupDuration`.
- `levels/<pack>/pack.json` and `levels/<pack>/*.level.json` are owned by the game-agnostic `src/zlevel_editor/` package (`PropValue` only supports scalar/vec2 metadata).
- `src/editor/host.zig` already owns `active_file_path`, `active_pack_path`, `content_storage.Store` (backed by `zstorage.Backend`), an isolated `preview_game`, and `SubMode.playtest`.

## Goals / Non-Goals

**Goals:**
- Make campaign verification invariant to future aim/power/windup control tuning while continuing to exercise real fixed-tick `SimInput` controls end-to-end.
- Turn updating campaign tests after a level edit into a one-click action at the end of normal Level Editor Playtest (covering single-shot, multi-shot, and moving-obstacle holes).
- Preserve strict layer boundaries: `src/zlevel_editor/` stays game-agnostic, `src/sim/` stays headless and I/O-free, `src/ui/` stays read-only/intent-emitting, and `-Denable_editor=false` omits editor code.

**Non-Goals:**
- Automated multi-shot search/solving or CLI batch repair (parked in `IDEAS.md`).
- Persisting clears for unsaved or standalone loose levels outside chapter packs.
- Supporting arbitrary non-default `GravityParams` per hole in `reference_clears.json` (ranked campaign courses always use `GravityParams.defaults`).

## Decisions

### 1. Per-pack sidecar `levels/<pack>/reference_clears.json` keyed by `level.id`
- **Choice:** Store clears in a game-owned `reference_clears.json` next to each chapter's `pack.json`, keyed by `level.id`:
  ```json
  {
    "schema_version": 1,
    "holes": {
      "bh_01_first_pull": {
        "shots": [
          { "angle_deg": -15.76, "power": 0.643 }
        ]
      }
    }
  }
  ```
  Holes with any moving entity (`patrol`/`orbit`) include `"release_tick": 144` on each shot; static holes omit `release_tick`.
- **Why:**
  - Keeps `src/zlevel_editor/` 100% game-agnostic (no Gravity Sniper shot schema inside `.level.json`).
  - Only 24 readable files instead of 74 tiny per-level sidecars cluttering chapter directories.
  - Keying by `level.id` survives level reordering in `pack.json` without touching `reference_clears.json`.
  - Uses the existing `content_storage.Store` (`zstorage.Backend`) for atomic writes and `MemoryBackend`-based unit tests.
- **Alternatives considered:**
  - *Embedding in `.level.json` `meta`*: Would either require encoding structured arrays as opaque JSON strings or leaking game-specific types into `zlevel_editor`.
  - *Per-level `.clear.json`*: Doubles file count in every chapter folder with no benefit for campaign packs.
  - *Single monolithic `levels/reference_clears.json`*: Creates merge noise across unrelated chapters and separates a chapter's clears from its folder.

### 2. Headless `src/sim/reference_clear.zig` shared by tests and `EditorHost`
- **Choice:** Place `ReferenceShot`, `ReferenceClear` (fixed-capacity array of up to `MAX_REFERENCE_SHOTS = 16` shots), `holeHasMotion`, and `playReferenceClear(game, clear)` in `src/sim/reference_clear.zig`.
- **Why:** Single source of truth (per `AGENTS.md §4`) so `campaign_test.zig`, `mod_tests`, and `EditorHost`'s pre-save verification execute the exact same virtual-player controller.
- **Virtual-player steering algorithm (`playReferenceClear`):**
  - Strictly uses public `game.setInput(...)`, `game.stepTick()`, `game.refreshSnapshot(1.0)`, and `game.aimParams()`—never calls `setSniperPose` or mutates ECS stores directly.
  - Tracks its own virtual hold state (`held_dir`, `hold_time`) mirroring `AxisRamp` so it knows the exact next-tick ramped step `step_hold = aim.stepDistance(hold_time, dt)` vs fresh fine step `step_fine = aim.stepDistance(0.0, dt)`.
  - On each tick until both `|angle_err| <= step_fine * 0.5` and `|power_err| <= power_step * 0.5` (bounded by `MAX_STEER_TICKS = 240`):
    - **Aim:** If `|angle_err| <= step_fine * 0.5`, release aim. Else if `held_dir == desired_dir` and `hold_time > 0` and `step_hold > |angle_err| + step_fine * 0.5`, release aim for 1 tick to reset the ramp so the subsequent tick(s) settle cleanly with fine steps. Otherwise hold `aim_cw`/`aim_ccw` toward target.
    - **Power:** Hold `power_up`/`power_down` while `|power_err| > power_step * 0.5`.
  - **Firing & multi-shot synchronization:**
    - While a prior projectile is in flight (post-windup), steering for the next shot can proceed immediately, matching real player capability.
    - Before firing, wait until `!snap.projectile.active` (bounded by `MAX_FLIGHT_SECONDS`).
    - Compute `windup = types.windupTicks(current_power, dt)` and `earliest_release = (clock.tick - start_tick) + windup`.
    - If `shot.release_tick` is present: return `error.MissedReleaseWindow` if `earliest_release > target_release_tick`, otherwise step neutral ticks until `clock.tick - start_tick == target_release_tick - windup`.
    - Commit `{ .fire = true }` for 1 tick, then step `windup` neutral ticks until release.
  - After the final shot, step up to `MAX_FLIGHT_SECONDS` ticks until `phase != .playing`.

### 3. Recording playtest clears via `RenderEvents` + `StageClock`
- **Choice:** `EditorHost` holds a lightweight `PlaytestRecorder` struct tracking:
  - `hole_start_tick: u64` (captured on `enterPlaytest` / `replayPlaytest`),
  - `last_event_seq: u64` (cursor into `preview_game.renderSnapshot().eventSlice()`),
  - `shots: sim.reference_clear.ReferenceClear`,
  - `had_abort: bool`,
  - `saved_for_attempt: bool`.
- **Why:**
  - Observing `.shot_fired` events from `RenderEvents` (alongside checking `.impact` with `.outcome == .aborted` or `sim_input.abort_shot` when a projectile is active/winding up) captures the **exact** released `(aim_angle, power)` and `release_tick = clock.tick - hole_start_tick` without adding editor-only hooks to `src/sim/`!
  - One nuance: `EditorHost.updatePlaytest` calls `stepFrame(dt)`, which may execute 0..5 fixed ticks per frame. When `.shot_fired` is emitted on tick `T`, `RenderEvents` currently carries `{ pos, aim_angle, power }` without `tick`. To capture the exact release tick even under multi-step frames, either:
    1. Add `tick: u64` to `RenderEventPayload.shot_fired` (a 1-field POD addition in `src/sim/components.zig`, populated from `clock.tick` in `ProjectilePhysicsSystem`), OR
    2. Step `preview_game` one fixed tick at a time in `updatePlaytest` / inspect `clock.tick`.
  - **Decision:** Add `tick: u64` to `RenderEventPayload.shot_fired` (option 1) — trivial, deterministic, zero-cost, and guarantees exact `release_tick` regardless of frame rate or catch-up steps!

### 4. Pre-save verification gate in `EditorHost`
- **Choice:** When `EditorEvent.save_reference_clear` is dispatched:
  1. Check preconditions: `submode == .playtest`, `phase == .hole_clear`, `!had_abort`, `shots.count > 0`, `shots.count < current_hole_spec.par`, `active_pack_path != null`, `active_file_path != null`, `!editor.isDirty()`.
  2. Normalize recorded shots: if `!holeHasMotion(&current_hole_spec)`, strip `release_tick` to `null`; round `angle_deg` to `0.01°` and `power` to `0.001` (matching serialized JSON precision so verification tests the exact persisted values!).
  3. Spin up a temporary headless `gravity_sniper.Game`, call `startPracticeSpec(current_hole_spec)`, run `playReferenceClear(&verify_game, &candidate)`, and confirm `verify_game.runState().phase == .hole_clear` and `strokes_this_hole == candidate.count`.
  4. Load existing `reference_clears.json` (or start empty if missing), upsert `editor.level.id -> candidate`, and write atomically via `store`.
- **Why:** Guarantees that every saved clear is already verified at serialized precision from the true default pose `(0.0, DEFAULT_POWER)`, catching pinned-pose timing traps and rounding edge cases *before* touching disk.

### 5. Clean separation of `reference_clear_storage.zig`
- **Choice:** Add `src/platform/reference_clear_storage.zig` operating on `content_storage.Store` (and `zstorage.Backend`), keeping `content_storage.zig` focused on level/pack discovery while sharing the same VFS store abstraction.

## Risks / Trade-offs

- **[Risk] Tight-margin shots could miss after 0.01°/0.001 rounding or slight fine-step quantization** → **Mitigation:** Pre-save verification tests the *already-rounded* shot values through `playReferenceClear` before writing to disk; and during initial migration of the 74 existing shots, verify every single chapter passes `zig build test` under both default `AimParams` and a varied `AimParams` configuration.
- **[Risk] Author edits a level, forgets to press `SAVE` before entering Playtest, clears it, and clicks `SAVE CLEAR`** → **Mitigation:** Reject with a clear status message ("Save level edits before saving reference clear")—or consider auto-blocking the button with a tooltip/status hint so `reference_clears.json` can never be out of sync with the saved `.level.json`.
- **[Risk] Author renames a level's `id` or deletes a level from `pack.json`, leaving an orphan entry in `reference_clears.json`** → **Mitigation:** `campaign_test.zig` can warn/fail on orphan entries not present in `pack.json` (or `save_reference_clear` / `content_authoring` can prune orphans when saving pack manifests). Checking for orphan keys in `campaign_test.zig` keeps sidecar files tidy with zero extra runtime cost.
- **[Risk] Steering loop stalls if a future `AimParams` sets `min_speed` too coarse to hit a narrow angle** → **Mitigation:** `MAX_STEER_TICKS` bounds the loop and fails loudly with `error.SteerTimeout`, immediately surfacing that the control tuning itself has lost required precision.

## Migration Plan

1. Implement `src/sim/reference_clear.zig` (and `tick` on `shot_fired`) plus headless `mod_tests` covering default and varied `AimParams`, multi-shot, moving holes, and error cases.
2. Implement `src/platform/reference_clear_storage.zig` with `MemoryBackend` round-trip and error tests.
3. Generate the initial 24 `levels/<pack>/reference_clears.json` files from the currently passing 74 clears in `campaign_test.zig` (capturing each shot's exact angle_deg, power, and—for moving holes—release_tick), then refactor `src/platform/campaign_test.zig` to load and replay from disk and assert full coverage + zero orphan keys.
4. Implement `PlaytestRecorder`, pre-save verification, and `EditorEvent.save_reference_clear` in `src/editor/host.zig`, `src/ui/editor_contract.zig`, and `src/ui/screens/editor/toolbar.zig`, plus `EditorHost` unit tests over `MemoryBackend`.
5. Run `zig build`, `zig build -Denable_editor=false`, and `zig build test` to confirm full parity.
