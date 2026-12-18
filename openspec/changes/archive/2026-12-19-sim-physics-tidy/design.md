# Design

## Context

See `proposal.md` for motivation and scope. `src/sim/` runs a strictly headless `zecs 1.2.0` simulation whose physics integrator is shared by live flight, real-time trajectory previews, and procedural stage verification, while `src/game_render/` consumes `RenderSnapshot` through `zrend`. Gravity Lab (F4) is a developer/balance-tuning tool used to experiment with candidate `GravityParams` values before locking final defaults; normal gameplay runs on `GravityParams.defaults`.

## Goals / Non-Goals

**Goals:**
- Collapse parallel `*WithParams` physics twins and 8–9 argument signatures into cohesive Zig value contexts (`FieldView`, `ProjectileState`, `ShotConfig`).
- Ensure one source of truth for `GravityParams` across live flight, preview, procgen verification, and warped-grid / black-hole rendering.
- Eliminate the duplicated preview computation loop in `Game.recomputePreviewNow`, redundant double `refreshSnapshot` calls, and fragile manual store clearing in `clearStageEntities`.
- Separate ECS singleton ownership by responsibility and lifecycle (`SimConfig`, `StageClock`, `RunState`) and remove non-ECS UI/app flags from ECS stores.
- Fix non-health collider misclassification (`ShotOutcome.hit_solid` + `BlockView.max_hp = 0`) and remove `anytype`/`void` sentinel parameters in `packLiveWorldBodies`.

**Non-Goals:**
- Signed anti-gravity / repulsor well physics or pulsing well mass curves (parked for the future well-variants change).
- Per-projectile trail buffers or multi-projectile `RenderSnapshot.projectiles[]` arrays (parked for the future ammo / split-shot change).
- UI / platform boundary restructuring or floating tool window refactoring (handled in the sibling `ui-platform-boundaries` change).

## Decisions

### 1. Value Contexts in `src/sim/physics.zig`
**Decision:** Replace `PackedBodies` and the five `*WithParams` twins (`computeWellAccelWithParams`, `computeTotalAccelAtTimeWithParams`, `stepProjectileTickWithParams`, `simulateShotWithParams`, `buildPreviewWithParams`) plus `segmentCircleHit` with:
- `FieldView { gravity: []const GravityBody = &.{}, colliders: []const ColliderBody = &.{}, params: types.GravityParams = .{} }`
- `ProjectileState { pos: Vec2, vel: Vec2, flight_time: f32 = 0.0 }`
- `ShotConfig { max_duration: f32 = types.MAX_FLIGHT_SECONDS, record_points: bool = false }`
- Primary functions:
  - `packStageBodies(stage, params, &g_buf, &c_buf) FieldView`
  - `computeWellAccel(pos, well_pos, mass, params) Vec2`
  - `computeTotalAccelAtTime(pos, field, stage_time) Vec2`
  - `stepProjectileTick(state: *ProjectileState, stage_time_start: f32, dt: f32, field: FieldView, max_flight_seconds: f32) StepResult`
  - `simulateShot(start_pos, start_vel, start_stage_time, field: FieldView, cfg: ShotConfig) ShotSimResult`
  - `buildPreview(difficulty, sniper_pos, aim_angle, power, stage_time, field: FieldView) ShotSimResult`

**Rationale:** Eliminates duplicate wrappers and shrinks 8–9 positional argument lists to 4–5 expressive parameters while leaving clear extension points (`ShotConfig`, `ProjectileState`, `FieldView`) for upcoming ammo/field iterations.
**Alternatives considered:** Adding default-valued optional trailing arguments in Zig (not supported natively) or keeping `*WithParams` wrappers (explicitly violates `AGENTS.md §2`).

### 2. `GravityParams` Single Source of Truth Across Tuning, Procgen, and Field Visuals
**Decision:**
- Move `GravityParams.classic` and `GravityParams.hyper` onto `GravityParams` in `src/sim/types.zig` and add a helper `GravityParams.fieldScale(self) f32` (`self.mass_scale * (self.gravity_g / GravityParams.defaults.gravity_g)`).
- Update `procgen.generateStage(run_seed, stage_index, params)` (and `passesAntiTriviality` / `countVerifiedHits`) to take `params: types.GravityParams` and pass it into `physics.packStageBodies`. `Game` passes `self.simConfig().gravity`.
- Have `RenderSystem` write raw `g.mass` onto `WellView.mass` (truthful component snapshot). Update `grid.projectGridVertex(p, wells, params)` to scale well contribution by `params.fieldScale()` and use `grid_soft = params.softening_radius * 3.0` (`60.0` at defaults -> `3600.0` softening squared, matching existing defaults bit-for-bit). Update `world_pass.drawGravityWells` to normalize `u_strength` using `w.mass * snap.gravity.fieldScale()`.

**Rationale:** Because Gravity Lab is a balance-tuning tool, procgen and field visuals must reflect candidate `GravityParams` accurately while staying bit-for-bit unchanged at `GravityParams.defaults`.
**Alternatives considered:** Keeping procgen fixed to `GravityParams.defaults` (rejected because tuning experiments on extreme gravity curves would generate unverified or trivial stages) or baking `fieldScale` into `WellView.mass` (rejected because `grid.zig` also needs `softening_radius` and `WellView` should reflect component state truthfully).

### 3. Lifecycle-Separated Singletons (`SimConfig`, `StageClock`, `RunState`) + Non-ECS `Game` Shell
**Decision:** Split `RunState` in `src/sim/components.zig` and `src/sim/world.zig`:
- `SimConfig`: `difficulty: Difficulty = .cadet`, `gravity: types.GravityParams = .{}`
- `StageClock`: `tick: u64 = 0`, `stage_time: f32 = 0.0`
- `RunState`: `phase: RunPhase = .title`, `run_seed: u64 = 1`, `stage_index: u32 = 1`, `shots_this_stage: u32 = 0`, `total_shots: u32 = 0`, `stages_cleared: u32 = 0`, `last_outcome: ShotOutcome = .in_flight`, `stage_spec: StageSpec = ...`
- Non-ECS fields on `Game`: `quit_requested: bool = false`, `phase_before_controls: types.RunPhase = .title`
- Add `Game.simConfig()` and `Game.stageClock()` accessors alongside `Game.runState()`.

**Rationale:** `MotionSystem` writes only `StageClock` + `Position`, `ProjectilePhysicsSystem` and `PreviewSystem` read `SimConfig` + `StageClock` + `RunState.phase` without depending on progression fields, and zero ECS systems need `quit_requested` or `phase_before_controls`.
**Alternatives considered:** Moving `phase` out of ECS too (rejected for now because `ObjectiveSystem` transitions `.playing -> .stage_clear` and `RenderSystem` reads `phase` directly).

### 4. Single Preview Path, Typed `packLiveWorldBodies`, and Explicit Collider Classification
**Decision:**
- Replace `Game.recomputePreviewNow()`'s duplicated loop by calling `systems.PreviewSystem.run(...)` directly with `zecs` `.init(&self.world.stores.*)` read/write views.
- Replace `packLiveWorldBodies`'s `anytype` + `{}` `void` sentinel arguments with concrete `*const ecs.SparseSet(...)` store pointers plus `preview_stores: ?PreviewStores` (`healths`, `objectives`).
- Check `gravities.contains(eid)` explicitly in both `packLiveWorldBodies` and `ProjectileImpactSystem`:
  - `Objective` -> `.hit_target`
  - `Health` -> `.block_destroyed` / `.hit_block`
  - `GravitySource` -> `.hit_well`
  - Otherwise (indestructible solid collider) -> `ShotOutcome.hit_solid`
- In `RenderSystem`, when a non-well, non-objective rect collider lacks `Health`, emit `BlockView { hp = 0, max_hp = 0 }`; in `WorldPass.drawBlocks`, render `max_hp == 0` with cool steel armored fill/border and zero HP pips; in `VfxState`, render `.hit_solid` with bright steel-white sparks and ring.
- Remove the 4 redundant `refreshSnapshot(0.0)` calls in `Game.init`, `startRun`, `replayStage`, and `continueFromSummary` (since `loadStageSpec` already refreshes the snapshot once), iterate all non-singleton stores comptime in `clearStageEntities`, move `motionAxisExtent` onto `MotionPath.axisExtent` in `types.zig`, and add `initial_uniforms: usize = 64` to `zrend`'s `SortedBatch.InitOptions` and `OrderedBatch.InitOptions`.

**Rationale:** Guarantees preview parity, closes the indestructible-solid bug, removes comptime `void`-sentinel cleverness, and prevents stage-entity leaks when new component stores are added.
**Alternatives considered:** Reusing `.hit_block` for indestructible solids (rejected because preview and VFX would falsely imply damage dealt).

## Risks / Trade-offs

- **[Risk] Updating `WellView.mass` to raw base mass changes the existing assertion in `game.zig` (`setGravityParams` test)** → **Mitigation:** Update the test to assert `snap1.gravity.effectiveMass(snap1.wellSlice()[0].mass)` equals `base_mass * 2.0` and add direct `grid.zig` tests verifying `gravity_g`, `softening_radius`, and `mass_scale` all affect grid warp monotonically.
- **[Risk] `Game.recomputePreviewNow()` calling `PreviewSystem.run` clears preview when `phase != .playing` (e.g., on `.title` during `Game.init`)** → **Mitigation:** Matches exact runtime behavior on tick 1 anyway (when `PreviewSystem` clears preview on non-`.playing` phases); verify all `game.zig` and `game_render` tests pass.
- **[Risk] Passing `GravityParams` to `procgen.generateStage` could allow extreme slider combinations to exhaust `MAX_GEN_ATTEMPTS` and fall back** → **Mitigation:** `buildFallbackStage` already guarantees valid clearance, and `GravityParams` is clamped to bounded ranges (`MIN_*..MAX_*`); add tests covering `classic`, `defaults`, and `hyper` presets.
