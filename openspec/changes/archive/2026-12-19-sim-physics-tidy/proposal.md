# Proposal

## Why

Adding runtime-tunable `GravityParams` for live physics experimentation introduced five suffixed `*WithParams` twin functions with 8–9 positional arguments in `src/sim/physics.zig`, left `procgen.zig`, `grid.zig`, and `world_pass.zig` drifting from the active gravity parameters, and exposed a duplicated preview path in `Game.recomputePreviewNow`, a catch-all `RunState` singleton mixing four lifecycles, and a collider-classification bug that treats indestructible solids as gravity wells. Tidying these simulation contracts now makes the next gameplay iterations (new well variants, indestructible obstacles, ammo types, and scoring telemetry) slot in cleanly without parallel code paths or parameter bloat.

## What Changes

- **BREAKING (internal `gravity_sniper` module API) — Reshape `src/sim/physics.zig` primary APIs**: Introduce cohesive value structs (`FieldView`, `ProjectileState`, `ShotConfig`), evolve `computeWellAccel`, `computeTotalAccelAtTime`, `stepProjectileTick`, `simulateShot`, and `buildPreview` directly, and delete all five `*WithParams` suffixed twins plus the single-caller `segmentCircleHit` wrapper.
- **Unify `GravityParams` across tuning, procgen, and field visualization**: Pass `GravityParams` into `procgen.generateStage` so stage solvability and anti-triviality verification match candidate tuning parameters during Gravity Lab experimentation (with `GravityParams.defaults` preserving deterministic seeded runs for standard play); move `GravityParams.classic` and `GravityParams.hyper` tuning presets from `src/ui/` onto `GravityParams` in `src/sim/types.zig`; emit truthful base `WellView.mass` from `RenderSystem` and feed `snap.gravity` (`gravity_g`, `softening_radius`, `mass_scale`) directly into `grid.zig` and `world_pass.zig` (preserving bit-for-bit default visuals).
- **Single source of truth for trajectory preview & stage lifecycle**: Route `Game.recomputePreviewNow()` directly through `PreviewSystem.run(...)` using `zecs` store views (deleting the duplicated loop in `game.zig`), replace `anytype`/`void` sentinel parameters in `packLiveWorldBodies` with typed store pointers, remove four redundant post-`loadStageSpec` `refreshSnapshot(0.0)` calls, harden `Game.clearStageEntities`, and move `MotionPath.axisExtent` onto `MotionPath` in `src/sim/types.zig`.
- **BREAKING (internal `gravity_sniper` ECS stores) — Split `RunState` singleton by lifecycle**: Separate tunable configuration (`SimConfig`: `difficulty`, `gravity`), simulation timing (`StageClock`: `tick`, `stage_time`), and run progression (`RunState`: `phase`, `run_seed`, `stage_index`, shot/clear counters, `last_outcome`, `stage_spec`) in `src/sim/world.zig`, and move non-ECS application shell state (`quit_requested`, `phase_before_controls`) onto `Game`.
- **Explicit collider classification & indestructible solid support**: Check `gravities.contains(eid)` explicitly before reporting `.hit_well`, add `ShotOutcome.hit_solid` for non-health, non-well colliders (with neutral steel impact VFX), represent indestructible solids on `BlockView` with `hp = 0, max_hp = 0` so `WorldPass` omits HP pips and renders armored styling, and pre-allocate `uniforms` in `zrend`'s `SortedBatch`/`OrderedBatch` init options.

## Capabilities

### New Capabilities
- `sim-architecture`: Cohesive headless physics value contexts, lifecycle-separated ECS singletons, single-path trajectory previewing, `GravityParams`-aware procedural stage verification, and explicit collider classification with indestructible solid support.

### Modified Capabilities
- `game-render-pipeline`: Update playfield rendering and VFX requirements so `WorldPass` and `grid.zig` reflect full runtime `GravityParams` (`gravity_g`, `softening_radius`, `mass_scale`) from truthful base `WellView.mass`, render indestructible solids (`max_hp == 0`) without HP pips, and emit distinct `.hit_solid` impact VFX.

## Impact

- **Simulation (`src/sim/`)**: `types.zig`, `physics.zig`, `components.zig`, `world.zig`, `systems.zig`, `game.zig`, `procgen.zig`, `templates.zig`, `snapshot.zig`.
- **Rendering (`src/game_render/`, `src/zrend/`)**: `grid.zig`, `world_pass.zig`, `vfx.zig`, `zrend/batch.zig`.
- **Callers (`src/ui/`, `src/main.zig`)**: `src/ui/screens/gravity_window.zig` (reads `GravityParams.classic` / `GravityParams.hyper` from `gravity_sniper.types`), `src/main.zig` (reads `game.simConfig().difficulty` where needed).
- **Explicitly Deferred (separate future work)**: Signed anti-gravity/repulsor well math, pulsing well mass curves, and per-projectile trails / multi-projectile `RenderSnapshot.projectiles[]`.
