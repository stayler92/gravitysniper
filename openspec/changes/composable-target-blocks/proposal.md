# Proposal

## Why

Gravity Sniper's current shared ammo bank, run-over failure state, and hold-to-charge oscillation discourage experimenting with gravity arcs—the most enjoyable part of the game—while single isolated targets limit tactical depth. Refactoring the simulation into composable ECS rules with unlimited attempts, pre-set shot power, template-based destructible block formations (including moving blocks), and zecs-style stdout logging creates an open, emergent sandbox that is also deeply observable for debugging.

## What Changes

- **Composable ECS Simulation**: Decompose gameplay entities into orthogonal components (`Position`, `Velocity`, `Motion`, `Collider`, `GravitySource`, `Health`, `Objective`, `Projectile`, `Sniper`) operated on by single-responsibility interacting systems (`SniperControlSystem`, `MotionSystem`, `ProjectilePhysicsSystem`, `DamageSystem`, `ProjectileImpactSystem`, `ObjectiveSystem`, `PreviewSystem`) rather than branching monoliths. Live physics and trajectory previews query active ECS entities directly so burrowing through blocks immediately updates the preview arc.
- **Target & Block Formation Templates**: Replace single-target placement with hand-crafted, data-driven formation templates (`front_wall`, `layered_bunker`, `open_vault`, `shutter_gate`, `orbital_guard`, `twin_pods`) combining multi-target clusters with destructible blocks (1 HP damage per hit, projectile stops on hit) that support scripted `Motion` paths (`static`, `patrol`, `orbit`).
- **BREAKING — Unlimited Attempts & Pre-Set Power**: Remove ammo limits and the `run_over` phase; replace hold-to-charge oscillation with persistent pre-set power controls (`Q`/`E` to decrease/increase power, `Space` for instant fire); retain the single most recent shot as a ghost trail (0 on `Blind`, 1 on all other difficulties).
- **BREAKING — Remove 2-Player Golf & Scoring**: Remove `MatchMode.local_golf`, turn handoff, match scorecard, stroke limits, and numeric scoring (`score` / stars deferred until core mechanics are tuned), simplifying HUD, Title, Pause, and Stage Clear screens (adding a Replay Stage option on Stage Clear).
- **Zecs-Style Simulation Logging**: Add a comptime-strippable, lock-free runtime-filtered logging module (`src/sim/log.zig`) modeled on `zecs`'s `src/log.zig`, instrumenting all simulation systems with structured `key=value` logs across per-system categories and routing `.sim` and `.zecs` logs to stdout with build-time options (`-Denable_logging`, `-Dlog_level`, `-Decs_log_level`) and runtime CLI flags (`--log-level`, `--log-categories`, `--ecs-log-level`).
- **Playfield & VFX Updates**: Extend `RenderSnapshot`, `RenderSystem` alpha interpolation, `WorldPass`, and `VfxState` to render multiple targets, destructible blocks with health indicators, power gauges, and block damage/destruction impacts.

## Capabilities

### New Capabilities
- `composable-ecs-simulation`: Orthogonal ECS components and interacting single-responsibility simulation systems for motion, gravity physics, swept collisions, health/damage, projectile lifecycle, objective clearing, and live-world trajectory previewing.
- `target-formation-templates`: Hand-crafted target and destructible block formation templates (with static and moving blocks and multi-target clusters) stamped into ECS entities and paired with seeded procedural gravity wells.
- `sandbox-firing-loop`: Solo unlimited-attempt stage flow, pre-set power adjustment with instant firing, single previous ghost trail, stage clear/replay flow, and streamlined single-mode UI without ammo limits, 2-player Golf, or scoring.
- `sim-debug-logging`: Comptime-strippable, runtime-level and category-filtered structured logging across all simulation systems routed to stdout for AI and developer debugging.

### Modified Capabilities
- `game-render-pipeline`: Update `RenderSnapshot`, `RenderSystem` alpha interpolation, `WorldPass`, and `VfxState` requirements to support multiple targets, moving/static destructible blocks with health visualization, pre-set power gauge rendering, and block hit/destruction VFX.

## Impact

- **Simulation (`src/sim/`)**: `types.zig`, `components.zig`, `world.zig`, `schedules.zig`, `systems.zig`, `physics.zig`, `procgen.zig`, `snapshot.zig`, `game.zig`, plus new `templates.zig` and `log.zig`.
- **Rendering & VFX (`src/game_render/`)**: `world_pass.zig` (block and multi-target rendering, power gauge) and `vfx.zig` (block hit / shatter impact effects).
- **Platform & UI (`src/platform/`, `src/ui/`, `src/main.zig`)**: `controls.zig` (`power_down`, `power_up`, `fire` replacing `charge_fire`), `main.zig` (stdout `std.options.logFn`, CLI log flag parsing, simplified event dispatch), and UI screens (`title.zig`, `hud.zig`, `summary.zig`, `pause.zig`, `shell.zig`, `widgets.zig`).
- **Build (`build.zig`)**: Add `-Denable_logging`, `-Dlog_level`, and `-Decs_log_level` build options wired into `gravity_sniper` and the `zecs` dependency.
