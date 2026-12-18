# Design

## Context

See `proposal.md` for motivation and scope. Gravity Sniper currently runs a headless `zecs 1.2.0` simulation (`src/sim/`) decoupled from `zrend` rendering (`src/game_render/`) and `clay.zig` UI (`src/ui/`). Today, `MotionPath` is embedded separately inside `GravityWell` and `Target`, `ProjectileSystem` and `PreviewSystem` read directly from the static `RunState.stage_spec` instead of live ECS entities, `Sniper` uses hold-to-charge oscillation gated by an ammo bank, and `RunState` multiplexes solo ammo survival with 2-player Local Golf. Meanwhile, `zecs` itself ships a comptime-strippable, lock-free runtime-filtered logging module (`src/log.zig`) that is not yet mirrored in Gravity Sniper's game systems or wired to stdout.

## Goals / Non-Goals

**Goals:**
- Represent gravity wells, destructible blocks, targets, projectiles, and the sniper via orthogonal ECS components and interacting single-responsibility systems with zero entity-kind branching.
- Preserve bit-for-bit determinism between live projectile flight and trajectory previews even as destructible blocks are damaged and removed mid-stage.
- Stamp hand-crafted target/block templates (including `patrol` and `orbit` moving blocks and multi-target clusters) into the ECS world and pair them with clearance- and reachability-verified procedural gravity wells.
- Replace hold-to-charge with persistent pre-set power (`Q`/`E` + `Space` instant fire), unlimited attempts, and a single previous ghost trail while removing 2-player Golf and scoring.
- Provide zecs-style comptime-strippable, category-filtered structured logging across all simulation systems routed to stdout for AI and developer debugging.

**Non-Goals:**
- Velocity-scaled damage, piercing rounds, ricochets, or chain explosions (all hits deal 1 HP damage and stop the projectile for now).
- Scoring formulas, par thresholds, star ratings, or persistent campaign/level-select storage (deferred until gameplay templates are playtested).
- Two-player Local Golf or online multiplayer modes.
- Custom runtime level editor or external JSON/file template loading (templates live as pure Zig comptime data).

## Decisions

### 1. Orthogonal Component Model and Event-Driven System Schedule

**Decision:** Decompose playfield entities into minimal orthogonal components in `src/sim/components.zig` and `src/sim/world.zig`, communicating collisions through a `zecs` `EventQueue(HitEvent)` across ordered schedule stages.

```text
  COMPONENT STORES (SparseSet)
  ----------------------------
  pos:        Position        (x, y, prev_x, prev_y)
  vel:        Velocity        (dx, dy)
  motion:     Motion          (path: MotionPath)
  collider:   Collider        (shape: union(enum) { circle: f32, rect: Vec2 })
  gravity:    GravitySource   (mass: f32)
  health:     Health          (current: u8, max: u8)
  objective:  Objective       (zero-size tag: struct {})
  projectile: Projectile      (flight_time: f32, sample_tick: u32)
  sniper:     Sniper          (aim_angle, prev_aim_angle, power: f32)

  ARCHETYPES (pure data combinations)
  -----------------------------------
  Gravity Well  = Position + GravitySource + Collider(.circle) + [Motion]
  Static Block  = Position + Collider(.rect) + Health
  Moving Block  = Position + Collider(.rect) + Health + Motion
  Target        = Position + Collider(.circle) + Health + Objective + [Motion]
  Projectile    = Position + Velocity + Projectile
  Sniper        = Position + Sniper
```

Schedule execution order in `src/sim/schedules.zig`:
1. `.input`: `SniperControlSystem` — moves sniper, aims, adjusts persistent `power`, fires immediately on `fire` edge, handles `abort_shot` (emits `HitEvent` with `.aborted`), and clears one-shot input edges (`fire`, `abort_shot`).
2. `.projectile`: `ProjectilePhysicsSystem` — snapshots active `GravitySource` and `Collider` (+ optional `Motion`) entities onto stack buffers, steps active projectiles with substeps, and pushes `HitEvent` on earliest collider hit, OOB, or flight expiry.
3. `.motion`: `MotionSystem` — advances `stage_time` and `tick`, updates `Position` for **every** entity with `Position + Motion` in one loop.
4. `.resolve`: `DamageSystem` and `ProjectileImpactSystem` — both read `HitEvent`s from the stage's event queue:
   - `DamageSystem` checks whether `ev.hit_entity` has `Health`; if so, decrements `current`, destroys the entity via `Commands` when `current == 0`, and pushes block/target damage or destruction render events.
   - `ProjectileImpactSystem` destroys the projectile via `Commands`, archives the active trail into the single-slot `GhostTrails` ring (when difficulty allows), and emits non-health impact render events (well absorption, OOB, expiry, abort).
5. `.objective`: `ObjectiveSystem` — runs *after* `.resolve` flushes deferred `Commands.destroy`, counts remaining entities in `objective`, and transitions `RunState.phase` to `.stage_clear` when count reaches 0.
6. `.preview`: `PreviewSystem` — runs *after* `.objective` so any block or target destroyed on this tick is already absent from the live `Collider` store; simulates the trajectory arc against live ECS entities.

**Rationale:** Relying on `zecs`'s inter-stage command flush guarantees `ObjectiveSystem` and `PreviewSystem` always observe post-destruction world state with no boolean flags or stale-entity checks. New gameplay variants (multi-hit targets, moving shields, indestructible walls without `Health`) emerge automatically from component combinations.

**Alternatives considered:**
- *Keeping `stage_spec` as the physics source of truth with an `alive: bool` bitset*: Rejected because it duplicates ECS state, breaks orthogonal composition, and forces entity-type branching in both physics and preview code.
- *Merging damage, projectile cleanup, and stage clear into one `ResolutionSystem`*: Rejected because it violates the interacting-systems goal and mixes unrelated responsibilities.

### 2. Swept Segment Collision Against Circles and Axis-Aligned Boxes

**Decision:** Extend `src/sim/physics.zig` with parametric swept intersection routines returning `HitFraction { t: f32, point: Vec2 }`:
- `segmentCircleHitT(a, b, center, radius) -> ?HitFraction` (exact quadratic entry root clamped to `[0, 1]`, handling starting inside the circle at `t = 0`).
- `segmentAabbHitT(a, b, center, half_extents) -> ?HitFraction` (Kay-Kajiya slab intersection on `[0, 1]`).

During each substep `s` at analytical time `t_eval`, `stepProjectileTick` evaluates every active collider body (using `motion.positionAt(t_eval)` if moving, else static `pos`), tests all colliders, and selects the intersection with the **minimum `t`**.

Live ECS systems (`ProjectilePhysicsSystem`, `PreviewSystem`) pack active `GravitySource` and `Collider` entities into small fixed stack arrays (`MAX_WELLS = 8`, `MAX_COLLIDERS = 48`) and pass slices to the exact same pure `physics` integrator used by `procgen`.

**Rationale:** Selecting minimum `t` across all colliders guarantees a projectile never tunnels through a thin front armor block to hit an objective target behind it during the same substep. Passing stack-packed slices keeps `physics.zig` pure, zero-allocation, and shared bit-for-bit across live flight, preview, and procedural verification.

**Alternatives considered:**
- *Checking targets before blocks as in the old code*: Rejected because a fast projectile spanning both a shield block and a target in one substep would unfairly bypass the shield.
- *Oriented bounding boxes (OBB)*: Unnecessary complexity for the chosen block templates; axis-aligned rectangles (`half_extents`) match all 6 template styles cleanly and keep slab math fast and exact.

### 3. Hand-Crafted Target Formation Templates and Procgen Integration

**Decision:** Introduce `src/sim/templates.zig` defining 6 pure-data formation archetypes (`TemplateKind`), each instantiated relative to a target-zone anchor `(ax, ay)`:
1. `front_wall`: Vertical column of 3–4 static blocks (`1–2 HP`) shielding 1 target behind them (introduces burrowing vs. arcing over/under).
2. `layered_bunker`: Two columns—an outer soft shell (`1 HP`) and inner heavy armor (`2–3 HP`)—protecting 2 stacked targets.
3. `open_vault`: Top, front, and bottom block enclosure (`2 HP`) around 1–2 core targets with an open rear entrance rewarding deep gravity hooks.
4. `shutter_gate`: Top/bottom static frame blocks flanking a central `patrol`-moving shield block (`2–3 HP`) guarding 1–2 targets.
5. `orbital_guard`: 2–3 blocks on synchronized `orbit` motion paths circling a central target.
6. `twin_pods`: Two vertically separated mini-bunkers, each pairing a small block shield with its own target, requiring distinct trajectory arcs.

Stage progression selects deterministically from a stage-appropriate subset of `TemplateKind` using `(run_seed, stage_index)`:
- Stage 1: `front_wall` (static, 1–2 HP).
- Stages 2–3: `front_wall`, `layered_bunker`, `open_vault`, `twin_pods`.
- Stage 4+: All 6 templates (unlocking `shutter_gate` and `orbital_guard`), paired with moving gravity wells.

`procgen.zig` computes each template's swept bounding envelope (accounting for moving blocks and targets) so gravity wells maintain `MIN_TARGET_CLEARANCE` from the entire formation. Reachability verification probes the deterministic shot grid against the instantiated formation and requires at least `MIN_REQUIRED_HITS` trajectories hitting either a target or an outer destructible block within `[MIN_FUN_FLIGHT_TIME, MAX_FUN_FLIGHT_TIME]`.

**Rationale:** Hand-crafted templates guarantee readable, purposeful silhouettes and tactical contrast (burrow vs. flank vs. timing gate), while keeping gravity-well placement procedural preserves replay variety. Checking reachability against blocks or targets ensures every stage is solvable under unlimited shots without false rejections on heavily armored vaults.

### 4. Pre-Set Power, Instant Fire, Single Ghost Trail, and Streamlined Loop

**Decision:**
- `Sniper` stores `power: f32 = types.DEFAULT_POWER` (`0.55`, range `[0.0, 1.0]`). Holding `power_down` / `power_up` (`Q` / `E`) adjusts `power` at `POWER_ADJUST_RATE = 0.70` units/sec; pressing `fire` (`SPACE`) launches immediately when no projectile is in flight. `power` persists across shots within a stage.
- `SimInput` uses `{ move_up, move_down, aim_ccw, aim_cw, power_down, power_up, fire, abort_shot }`. `Game.setInput` OR-latches edge flags (`fire`, `abort_shot`) until consumed by `SniperControlSystem` so no single-frame tap is dropped between fixed ticks.
- `MAX_GHOST_TRAILS = 1`; `Difficulty.maxGhostTrails()` returns `0` for `.blind` and `1` for `.cadet`, `.sniper`, and `.master`.
- Remove `MatchMode`, `GolfPlayerState`, `RunPhase.{turn_handoff, run_over, match_complete}`, ammo constants/fields, and `score`.
- Add `Game.replayStage()` (reloads current `stage_spec` from `stage_time = 0.0`, resetting `shots_this_stage = 0` and returning to `.playing`) and expose `Replay Stage` alongside `Next Stage` on the Stage Clear card.

**Rationale:** Persistent pre-set power plus instant firing pairs naturally with the 1 previous ghost trail—players make micro-adjustments to angle or power and fire immediately without fighting an oscillating charge bar.

### 5. Zecs-Style Simulation Logging (`src/sim/log.zig`) and Stdout Routing

**Decision:** Create `src/sim/log.zig` mirroring `zig-pkg/zecs-.../src/log.zig`:
- Build options via `b.addOptions()` in `build.zig`:
  - `-Denable_logging` (`bool`, default `optimize == .debug`)
  - `-Dlog_level` (`off|err|warn|info|debug|trace`, default `.off`)
  - `-Decs_log_level` (`off|err|warn|info|debug|trace`, default `.off`), forwarded to `b.dependency("zecs", .{ .enable_logging = enable_logging, .log_level = ecs_log_level })`.
- `Level` (`off`, `err`, `warn`, `info`, `debug`, `trace`) and `Category` (`stage`, `sniper`, `motion`, `physics`, `damage`, `impact`, `objective`, `preview`, `render`) with `CategorySet` bitmask (`u16`), atomic `runtime_level` / `enabled_categories` / `custom_sink` (all `void` when `!compiled_in`), `@branchHint(.cold)` in `emitCold`, and `std.log.scoped(.sim)`.
- `src/main.zig` installs `pub const std_options: std.Options = .{ .log_level = .debug, .logFn = stdoutLogFn };` which formats `[<scope>][<level>] <msg>\n` directly to stdout (file descriptor 1 / `std.Io.File.stdout()`) and flushes each line. Startup parses `--log-level=<lvl>`, `--log-categories=<csv>`, and `--ecs-log-level=<lvl>` from `init.minimal.args`.

**Rationale:** Mirroring `zecs`'s proven zero-overhead pattern keeps logging familiar across the codebase, guarantees zero release cost, allows unit tests to verify structured log emission via `setSink`, and routes output to stdout so AI tools and shell pipelines capture full cross-system traces effortlessly.

### 6. Rendering & VFX Extensions (`src/game_render/`)

**Decision:**
- Extend `RenderSnapshot` with `blocks: [MAX_BLOCKS]BlockView`, `block_count`, `targets: [MAX_TARGETS]TargetView`, `target_count`, `sniper.power`, `remaining_objectives`, and `template_kind`.
- `RenderSystem` extracts wells from `gravity` + `collider`, targets from `objective` + `collider` + `health`, and blocks from `collider(.rect)` + `health` (excluding `objective` if needed), applying `Motion.positionAt(interp_stage_time)` when `.playing` and `Motion` is present.
- `WorldPass` adds `Layer.blocks = 45` drawing each block's rectangle with HP-scaled fill color, crisp border, moving-block accent, and HP pips (`1..max_hp`); draws all live targets; updates the sniper bar to render `sniper.power`.
- `ShotOutcome` expands with `.hit_block` and `.block_destroyed` (or `RenderEventPayload.impact` carries `outcome`), allowing `VfxState` to emit crisp amber sparks on block damage and a larger shatter burst + shake on block destruction.

## Risks / Trade-offs

- **[Risk] High-speed projectiles tunneling through thin moving blocks** → **Mitigation:** Continuous analytical `Motion.positionAt(t_eval)` inside `PHYSICS_SUBSTEPS = 4` substeps paired with swept segment-vs-AABB slab intersection and minimum-`t` selection across all colliders.
- **[Risk] Moving blocks colliding with or clipping into gravity wells on later stages** → **Mitigation:** `procgen.zig` computes the full swept bounding circle/box for every template block and target (including `patrol`/`orbit` excursion) and rejects any well whose swept envelope violates clearance.
- **[Risk] Verbose `.trace` logging hurting frame rate when enabled** → **Mitigation:** Keep `.trace` opt-in behind atomic early-outs + `@branchHint(.cold)` and encourage `.debug` (or `--log-categories=physics,damage`) for interactive runs; compile out completely in Release builds.
- **[Risk] Breaking existing tests that reference `ammo`, `score`, `local_golf`, or `charge_held`** → **Mitigation:** Update unit tests across `src/sim/`, `src/platform/controls.zig`, `src/game_render/`, and `src/ui/shell.zig` as part of the change and add new tests for ECS composition, templates, swept AABB collision, replay, and logging.
