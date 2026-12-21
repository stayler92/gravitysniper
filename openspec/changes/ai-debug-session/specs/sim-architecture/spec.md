# Spec Delta

## ADDED Requirements

### Requirement: Deterministic stage jump, sniper posing, and single-tick stepping
The headless `Game` harness SHALL expose `startAtStage` (initializing a run directly at any stage index >= 1 with explicit difficulty, seed, and active `GravityParams`), `setSniperPose` (clamping and applying rail Y position, aim angle, and launch power with immediate trajectory preview and snapshot refresh), and `stepTick` (executing exactly one fixed simulation tick and refreshing `RenderSnapshot`).

#### Scenario: Jumping directly to an arbitrary stage matches sequential progression
- **WHEN** `startAtStage(difficulty, seed, stage_index)` is called with `stage_index = 4`
- **THEN** `Game` enters `.playing` with `run_seed = seed`, `stage_index = 4`, and spawns the exact `StageSpec` generated for `(seed, 4, gravity_params)` with `stage_time = 0.0` and a refreshed `RenderSnapshot`

#### Scenario: Explicit sniper posing clamps values and updates preview immediately
- **WHEN** `setSniperPose` is called with target rail Y, aim angle, and power (including out-of-range values)
- **THEN** the sniper entity's position, previous position, aim angle, and power are clamped to legal simulation bounds, trajectory preview is recomputed through the single preview path, and `RenderSnapshot` reflects the updated pose immediately

#### Scenario: Single-tick stepping advances deterministic simulation cleanly
- **WHEN** `stepTick()` is called once during `.playing` after latching `SimInput`
- **THEN** `SimSchedule` executes exactly once with `fixed_dt`, `StageClock.tick` increments by 1, and `RenderSnapshot` is updated with `alpha = 0.0`

### Requirement: Zero-allocation simulation snapshot capture and restore
The headless `Game` harness SHALL provide a `Game.Snapshot` container backed by `zecs`'s `GameWorld.Snapshot` covering all entity stores, POD simulation singletons (`input`, `sim_config`, `clock`, `run`, `active_trail`, `ghost_trails`, `preview`, `render_events`), fixed clock state, and non-ECS shell phase state, clearing transient `hits` events and refreshing `RenderSnapshot` on restore.

#### Scenario: Restoring a captured snapshot reproduces subsequent trajectories bit-for-bit
- **WHEN** a caller captures a `Game.Snapshot` before firing a shot, steps forward through flight and impact, restores the snapshot, and replays the exact same input sequence
- **THEN** entity positions, health, `StageClock`, `RunState`, `PreviewCache`, and terminal shot outcome match the original run bit-for-bit with zero heap allocations on warmed snapshot reuse
