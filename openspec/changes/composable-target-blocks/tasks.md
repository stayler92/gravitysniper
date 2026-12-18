# Tasks

## 1. Zecs-Style Simulation Logging & Build Options

- [x] 1.1 Add `-Denable_logging`, `-Dlog_level`, and `-Decs_log_level` build options in `build.zig`, passing `enable_logging` and `log_level` to `gravity_sniper` via `b.addOptions()` and forwarding `enable_logging` / `ecs_log_level` to `b.dependency("zecs", ...)`; verify `zig build test` builds with default options and with `-Denable_logging=false`.
- [x] 1.2 Create `src/sim/log.zig` mirroring `zecs`'s `src/log.zig` (`Level`, `Category`, `CategorySet`, atomic runtime filters, `setSink`, `@branchHint(.cold)` `emitCold`, zero-byte compile-out when `!compiled_in`) and expose it from `src/root.zig`; add unit tests verifying level filtering, category bitmask filtering, truncation, and compile-time stripping, and run `zig build test`.

## 2. Core Types, Orthogonal Components & Swept Physics

- [x] 2.1 Refactor `src/sim/types.zig` to remove ammo, 2-player Golf, and score constants/types (`MatchMode`, `RunPhase.{turn_handoff, run_over, match_complete}`), set `MAX_GHOST_TRAILS = 1` (0 on `Blind`, 1 on other difficulties), add pre-set power constants (`DEFAULT_POWER`, `POWER_ADJUST_RATE`), add `TemplateKind`, `BlockSpec`, multi-target/block capacities (`MAX_BLOCKS`, `MAX_TARGETS`, `MAX_COLLIDERS`), and expand `ShotOutcome` with `.hit_block` and `.block_destroyed`; verify `zig build test` passes on `types.zig` unit tests.
- [x] 2.2 Refactor `src/sim/components.zig` and `src/sim/world.zig` into orthogonal component stores (`Position`, `Velocity`, `Motion`, `Collider`, `GravitySource`, `Health`, `Objective`, `Projectile`, `Sniper`), update `SimInput` (`power_down`, `power_up`, `fire`, `abort_shot`), replace `PendingOutcome` with `ecs.Singleton(ecs.EventQueue(HitEvent))`, and simplify `RunState` (removing ammo, score, and Golf state); verify module compilation via `zig build test`.
- [x] 2.3 Extend `src/sim/physics.zig` with parametric `segmentCircleHitT` and Kay-Kajiya `segmentAabbHitT` swept intersection routines, stack-packed `GravityBody` / `ColliderBody` slices, earliest-`t` collision resolution across circles and axis-aligned boxes (with analytical `Motion.positionAt(t_eval)`), and updated `buildPreviewWithParams`; add unit tests covering swept AABB hits, moving block hits, front-block occlusion ahead of targets, and preview-vs-live parity, and run `zig build test`.

## 3. Target Formation Templates & Procedural Generation

- [x] 3.1 Create `src/sim/templates.zig` implementing the 6 pure-data target/block formation archetypes (`front_wall`, `layered_bunker`, `open_vault`, `shutter_gate`, `orbital_guard`, `twin_pods`) with anchor-relative block/target specs, swept formation bounds calculation, and stage-scaled deterministic template selection; add unit tests verifying bounds containment, moving block motion paths (`patrol` / `orbit`), and deterministic selection, and run `zig build test`.
- [x] 3.2 Update `src/sim/procgen.zig` to instantiate template formations into `StageSpec`, validate gravity-well clearance against each formation's full swept bounding envelope, verify headless reachability against formation targets or outer destructible blocks, and update the deterministic fallback stage; update and expand `procgen.zig` unit tests across stages 1–20 and multiple seeds and verify with `zig build test`.

## 4. Interacting ECS Systems, Game Harness & System Logging

- [x] 4.1 Refactor `src/sim/systems.zig` and `src/sim/schedules.zig` into the 6-stage interacting pipeline (`.input` `SniperControlSystem` -> `.projectile` `ProjectilePhysicsSystem` -> `.motion` `MotionSystem` -> `.resolve` `DamageSystem` + `ProjectileImpactSystem` -> `.objective` `ObjectiveSystem` -> `.preview` `PreviewSystem`), with `RenderSystem` extracting wells, blocks, targets, power, and interpolated `Motion` positions into `RenderSnapshot`; instrument every system with `sim.log` structured `key=value` entries across `.info`/`.debug`/`.trace`.
- [x] 4.2 Update `src/sim/snapshot.zig` and `src/sim/game.zig` to spawn orthogonal component bundles from `StageSpec` (wells, blocks, targets, sniper), support `replayStage()` and unlimited attempts, remove 2P Golf/ammo/score APIs, latch `fire` and `abort_shot` edges in `setInput`, and log stage loads/phase transitions via `sim.log`; update and add unit tests in `game.zig` covering pre-set power + instant fire, unlimited attempts, block burrowing + live preview extension, multi-target objective clearing, moving-block alpha interpolation, stage replay, and cross-system log sink assertions, then verify with `zig build test`.

## 5. Playfield Rendering, VFX, Controls, UI & Stdout Logging

- [x] 5.1 Update `src/game_render/world_pass.zig` and `src/game_render/vfx.zig` to render multiple targets, destructible blocks (`Layer.blocks`) with HP-ratio color/pips and moving-block highlights, sniper pre-set power gauge, and distinct VFX for `.hit_block` vs `.block_destroyed`; update and expand headless `WorldPass` and `VfxState` unit tests and verify with `zig build test`.
- [x] 5.2 Update `src/platform/controls.zig` to replace `charge_fire` with `power_down` (`Q`), `power_up` (`E`), and `fire` (`SPACE`) with full rebind/conflict-swap support, and update `controls.zig` unit tests; verify with `zig build test`.
- [x] 5.3 Streamline `src/ui/shell.zig`, `src/ui/widgets.zig`, and screens (`title.zig`, `hud.zig`, `pause.zig`, `summary.zig`, `controls.zig`) to remove 2P Golf mode selection, ammo counter, score display, and removed phases (`turn_handoff`, `run_over`, `match_complete`), display pre-set power and remaining objectives on HUD, and add `Replay Stage` alongside `Next Stage` on Stage Clear; update `UiShell` layout and keyboard-navigation tests and verify with `zig build test`.
- [x] 5.4 Update `src/main.zig` to install `pub const std_options` routing `.sim` and `.zecs` logs to stdout, parse runtime CLI flags (`--log-level`, `--log-categories`, `--ecs-log-level`) from `init.minimal.args`, and wire simplified UI events (including `.replay_stage`); verify `zig build` succeeds and running with `--log-level=debug` emits structured `[sim][...]` lines to stdout.

## 6. Integration Verification

- [x] 6.1 Run `zig fmt --check .`, `zig build test`, `zig build test -Denable_logging=false`, and `zig build -Doptimize=ReleaseFast` to confirm formatting, full headless ECS/render/UI test pass, zero-overhead release log stripping, and clean executable build.
