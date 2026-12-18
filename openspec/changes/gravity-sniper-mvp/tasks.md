# Tasks

## 1. Build & Project Scaffolding

- [x] 1.1 Add `raylib` (6.2, matching `~/git/pacman`) and local `clay_zig` (`../clay.zig`) dependencies to `build.zig.zon`, and wire `raylib` and `clay` imports exclusively into the executable target in `build.zig` while keeping the `gravity_sniper` library module strictly `zecs`-only; verify with `zig build test`
- [x] 1.2 Create the `src/sim/`, `src/platform/`, and `src/ui/screens/` module layout (`src/sim/types.zig`, `src/platform/c.zig`, updated `src/root.zig`) and remove obsolete placeholder starter files once replaced; verify `zig build` compiles cleanly with zero raylib/clay imports inside `src/sim/`

## 2. Deterministic Gravity Physics & Scripted Motion

- [x] 2.1 Implement `src/sim/types.zig` and `src/sim/physics.zig` with `Vec2`, `MotionPath` (`.static`, `.patrol`, `.orbit`) pure-time evaluation, softened/clamped min-max gravity acceleration (independent wells only), 4-substep symplectic Euler integration, swept segment-vs-circle collision for well cores and targets, non-bouncing arena bounds, and max flight lifetime cap; verify with unit tests covering acceleration clamping, cutoff threshold, core absorption, out-of-bounds miss, target hit, and moving-body determinism
- [x] 2.2 Implement `physics.simulateShot` for both trajectory previews and headless probing (supporting full-flight, partial-flight, and straight muzzle-vector assistance modes) and add unit tests verifying bit-for-bit parity between predicted Cadet trajectory points and actual stepped projectile positions against moving wells

## 3. Procedural Stage Generation & Solvability Verifier

- [x] 3.1 Implement `src/sim/procgen.zig` with deterministic `u64`-seeded `StageRules`, arena zoning (left rail, interior gravity field, right target lane), progressive `StageBudget` scaling (static intro stages unlocking moving wells and moving targets), and swept-envelope clearance checks between wells, borders, and target paths; verify with unit tests across stages 1–20 confirming determinism, zone bounds, and zero overlapping clearance violations
- [x] 3.2 Add the anti-triviality straight-ray check (stage >= 2), headless forward-search solvability verifier (`valid_hits >= 3` with bounded 24-attempt deterministic reroll and guaranteed fallback template), and unit tests confirming generated stages across multiple seeds and tiers are verified solvable within reasonable time

## 4. ECS Simulation, Aiming, Assistance & Game Modes

- [x] 4.1 Replace placeholder ECS schema with Gravity Sniper components, singletons, `GameWorld`, `SimSchedule`, and comptime read-only `RenderSchedule` in `src/sim/components.zig`, `src/sim/world.zig`, `src/sim/systems.zig`, `src/sim/schedules.zig`, and `src/sim/snapshot.zig` (sniper rail clamping, angle rotation, charge-and-release ping-pong power, single active projectile + abort shot, live-moving wells/targets while aiming, difficulty-scaled preview & ghost trail ring buffer); verify `RenderSchedule.is_read_only` comptime assertion and unit tests for movement, aiming, charging, aborting, and ghost trails
- [x] 4.2 Implement `src/sim/game.zig` lifecycle and mode state machine supporting Solo Infinite (shared ammo bank: start 5, max 8, +2 clear / +3 one-shot refill, Run Over at 0 ammo) and 2-Player Local Golf (hot-seat seeded holes with identical reset `stage_time`, Turn Handoff phase, 6-stroke cap, hole/match scorecards, winner/tie detection), plus Pause/Restart transitions; verify with headless unit tests covering full Solo Infinite and 2P Golf run flows

## 5. Rebindable Controls & Raylib World Renderer

- [x] 5.1 Implement `src/platform/controls.zig` with `GameAction`, `KeyBindings` defaulting to `W`/`S` (vertical), `A`/`D` (angle), `Space` (charge/fire), `R` (abort), `Escape` (pause), `Enter` (confirm), conflict-swapping `rebind()`, `resetDefaults()`, key label formatting, and interactive key-capture polling; verify with unit tests for defaults, conflict-swap rebinding, and reset
- [x] 5.2 Implement `src/platform/world_renderer.zig` to map the `1200x720` world into Clay's `playfield_slot` bounding box with aspect-preserving letterboxing and render the sniper rail/cannon, charge indicator, gravity wells with difficulty-scaled influence rings, moving target, active projectile + live trail, trajectory preview arc, and ghost trails; verify build compilation and aspect-preserving transform unit tests

## 6. Modular Human-Maintainable Clay UI & Desktop App Loop

- [x] 6.1 Implement `src/ui/theme.zig`, `src/ui/clay_raylib.zig`, `src/ui/widgets.zig`, and `src/ui/shell.zig` with centralized design tokens, action-returning declarative widgets (`button`, `segmentedOption`, `card`, `statBadge`, `chargeMeter`, `keybindRow`), per-frame dynamic string scratch buffer, `UiEvent` queue, and screen router; verify with headless Clay layout unit tests using a mock text-measure callback confirming zero Clay errors and valid `playfield_slot` geometry
- [x] 6.2 Implement the focused screen modules under `src/ui/screens/` (`title.zig`, `hud.zig`, `pause.zig`, `controls.zig`, `summary.zig`) covering mode/difficulty selection, live HUD telemetry and charge bar, pause menu, interactive keybinding editor with Reset Defaults, stage clear banner, 2P turn handoff, run over stats, and 2P golf scorecard; verify with headless Clay layout tests covering every `RunPhase` screen without duplicate-ID or overflow errors
- [x] 6.3 Wire `src/main.zig` desktop loop combining Raylib window lifecycle, `KeyBindings`, `Game.stepFrame`, `UiShell`, and `WorldRenderer`, handling `UiEvent` dispatches, resize reflow, pause/controls overlays, and clean exit; verify full build and all library + executable tests pass via `zig build && zig build test`

## 7. Integration Verification

- [ ] 7.1 Run `zig build test` and launch the built executable (`zig build run`) to verify Title screen mode/difficulty selection, vertical sniper movement (`W`/`S`), aiming (`A`/`D`), charge-to-fire (`Space`), live moving wells/targets, difficulty-scaled trajectory preview, interactive control rebinding, Solo Infinite shared-ammo progression, 2-Player Local Golf turn handoff/scorecard, and window resize responsiveness
