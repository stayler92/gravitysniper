# Tasks

## 1. Domain Types & Physics Value Contexts

- [x] 1.1 Update `src/sim/types.zig` to move `MotionPath.axisExtent()` onto `MotionPath`, add `GravityParams.classic` / `GravityParams.hyper` presets and `GravityParams.fieldScale()`, add `ShotOutcome.hit_solid`, and remove `motionAxisExtent` from `src/sim/templates.zig`; verify with `zig build test` including unit tests for `axisExtent` and `fieldScale`.
- [x] 1.2 Reshape `src/sim/physics.zig` around `FieldView`, `ProjectileState`, and `ShotConfig`, migrate primary `packStageBodies`, `computeWellAccel`, `computeTotalAccelAtTime`, `stepProjectileTick`, `simulateShot`, and `buildPreview`, and delete all five `*WithParams` twins plus `segmentCircleHit`; update callers in `src/sim/systems.zig`, `src/sim/game.zig`, and `src/sim/procgen.zig`, and add `physics.zig` tests covering varied `GravityParams` (`gravity_g`, `softening_radius`, `min_accel`, `max_accel`, `mass_scale`) and live-vs-preview bit-for-bit parity under non-default `GravityParams` (`zig build test`).

## 2. GravityParams Parity, Single Preview Path & Indestructible Solids

- [x] 2.1 Update `src/sim/procgen.zig` (`generateStage`, `passesAntiTriviality`, `countVerifiedHits`) to accept `params: types.GravityParams` and pass it through `physics.packStageBodies`; update `Game` call sites to pass active `GravityParams`, update `src/ui/screens/gravity_window.zig` to consume `GravityParams.classic` / `GravityParams.hyper`, and add `procgen.zig` unit tests verifying determinism and reachability under `classic`, `defaults`, and `hyper` presets (`zig build test`).
- [x] 2.2 Unify `Game.recomputePreviewNow()` to delegate directly to `PreviewSystem.run(...)` using `zecs` store views, replace `anytype`/`void` sentinels in `packLiveWorldBodies` with typed store pointers and optional `PreviewStores`, remove the four redundant post-`loadStageSpec` `refreshSnapshot(0.0)` calls, and harden `Game.clearStageEntities` to iterate non-singleton stores comptime; verify preview parity during `.playing`, active-projectile, and non-`.playing` phases in `src/sim/game.zig` tests (`zig build test`).
- [x] 2.3 Fix explicit collider classification across `src/sim/systems.zig` (`packLiveWorldBodies`, `ProjectileImpactSystem`, `RenderSystem`), `src/game_render/world_pass.zig`, and `src/game_render/vfx.zig` so non-health, non-objective, non-gravity colliders classify as `.hit_solid` (emitting steel impact VFX), emit `BlockView { hp = 0, max_hp = 0 }`, and render armored blocks with zero HP pips; add unit tests in `src/sim/game.zig`, `src/game_render/world_pass.zig`, and `src/game_render/vfx.zig` (`zig build test`).
- [x] 2.4 Update `RenderSystem` to emit truthful base `WellView.mass`, update `src/game_render/grid.zig` (`projectGridVertex`) and `src/game_render/world_pass.zig` (`drawGravityWells`) to read `snap.gravity` (`fieldScale()` and `softening_radius * 3.0`), and pre-allocate `uniforms` (`initial_uniforms: usize = 64`) in `src/zrend/batch.zig`; update the `setGravityParams` test in `src/sim/game.zig` and add `grid.zig` unit tests verifying monotonic response to `gravity_g`, `softening_radius`, and `mass_scale` plus default parity (`zig build test`).

## 3. Lifecycle-Separated Simulation Singletons

- [x] 3.1 Split `RunState` in `src/sim/components.zig` and `src/sim/world.zig` into `SimConfig` (`difficulty`, `gravity`), `StageClock` (`tick`, `stage_time`), and `RunState` (`phase`, `run_seed`, `stage_index`, shot/clear counters, `last_outcome`, `stage_spec`), move `quit_requested` and `phase_before_controls` onto `Game`, expose `Game.simConfig()` and `Game.stageClock()`, and update all systems in `src/sim/systems.zig`, `src/sim/game.zig`, and `src/main.zig`; verify comptime `RenderSchedule.is_read_only` and all simulation, interpolation, and `sim_log` tests pass via `zig build test`.

## 4. Integration Verification

- [x] 4.1 Run full `zig build test` (all `zrend`, `gravity_sniper`, and executable headless pipeline suites) and confirm zero `WithParams` symbols remain in `src/sim/`, zero leaks in `NullBackend` tests, and zero regressions across all test suites.
