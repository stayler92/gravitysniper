# Proposal

## Why

`gravity_sniper` currently contains only a minimal headless `zecs` skeleton with placeholder entities and a CLI runner. We want to build the playable **Gravity Sniper** game on top of that deterministic ECS core—combining real-time moving gravity wells, rule-based procedural stages, difficulty-scaled aiming assistance, rebindable controls, solo infinite progression with a shared ammo bank, a 2-player local golf competition mode, and a clean, human-maintainable `raylib` + `clay.zig` graphical UI.

## What Changes

- Replace the placeholder `player`/`probe` starter scene with the Gravity Sniper ECS domain (sniper rail, gravity wells with scripted motion paths, static/moving targets, projectiles, ghost shot trails, and run/match state) while keeping the `gravity_sniper` Zig module 100% headless and independent of `raylib`/`clay`.
- Implement deterministic fixed-timestep gravity physics where wells have varying sizes and masses, do not pull on each other, clamp acceleration between configured min/max bounds, destroy projectiles on core collision, and treat out-of-bounds flights as non-bouncing misses.
- Add real-time movement for both gravity wells and targets that continues running while the player aims, alongside difficulty-tiered aiming assistance (full trajectory preview, partial preview, muzzle vector, or blind) using the exact same deterministic integrator.
- Add vertical sniper movement along the left edge, keyboard angle adjustment, press-and-hold charge-to-fire mechanics, and a rebindable keybinding system defaulting to `W`/`S` (vertical), `A`/`D` (angle), and `Space` (charge/fire).
- Build a deterministic `u64`-seeded procedural stage generator governed by explicit spatial, clearance, anti-triviality, and difficulty-budget rules, backed by a fast headless solvability verifier.
- Support **Solo Infinite** progression using a shared ammo bank (refilled on stage clears with one-shot bonuses) and **2-Player Local Golf** hot-seat competition where both players shoot the same seeded holes for lowest total strokes.
- Wire `raylib` (6.2) and local `clay.zig` (`../clay.zig`) into the executable target in `build.zig` / `build.zig.zon`, replacing the headless CLI `src/main.zig` with a window/render shell and a modular, human-readable `src/ui/` architecture (theme tokens, composable widgets, and small per-screen files). **BREAKING**: Replaces the current placeholder headless CLI entrypoint in `src/main.zig` with the graphical Raylib + Clay application (while keeping a headless simulation library API for tests and tooling).

## Capabilities

### New Capabilities

- `gravity-physics`: Deterministic fixed-timestep projectile flight through independent gravity wells with clamped acceleration, solid cores, non-bouncing arena bounds, and continuous scripted motion for wells and targets.
- `aiming-and-controls`: Sniper vertical rail movement, angle control, charge-to-fire launch power, difficulty-scaled trajectory assistance with ghost trails, and rebindable keyboard controls.
- `procedural-stages`: Seeded, rule-based procedural stage generation with spatial zone grammar, clearance constraints, progressive difficulty budgets, anti-triviality checks, and deterministic solvability verification.
- `game-modes`: Solo Infinite progression with a shared ammo bank and 2-Player Local Golf hot-seat competition sharing identical seeded holes and stroke-based scorecards.
- `raylib-clay-ui`: Raylib 6.2 world renderer and modular, human-maintainable `clay.zig` UI shell covering title/mode select, HUD, pause menu, keybinding editor, and stage/match summaries.

### Modified Capabilities

<!-- None: no existing specs exist in openspec/specs/. -->

## Impact

- **Build & Dependencies**: [build.zig.zon](../../../build.zig.zon) and [build.zig](../../../build.zig) gain `raylib` (6.2) and local `clay_zig` (`../clay.zig`) dependencies attached only to the executable target; the `gravity_sniper` library module remains strictly `zecs`-only and headless.
- **Core Simulation (`src/sim/` or `src/`)**: Existing placeholder components/systems/render types ([src/components.zig](../../../src/components.zig), [src/systems.zig](../../../src/systems.zig), [src/world.zig](../../../src/world.zig), [src/schedules.zig](../../../src/schedules.zig), [src/game.zig](../../../src/game.zig), [src/render.zig](../../../src/render.zig)) evolve into the full Gravity Sniper ECS simulation and read-only render snapshot layer.
- **Platform & UI (`src/platform/`, `src/ui/`, `src/main.zig`)**: New Raylib + Clay frontend with clean separation between theme tokens, reusable widgets, Clay-to-Raylib rendering, and individual screen files so humans can inspect and update layouts easily.
- **Tests**: Unit tests cover gravity math/clamping, deterministic preview parity, procedural rule compliance and solvability verification, shared-ammo/2P-golf state transitions, keybinding rebinds, and headless Clay UI layout smoke tests.
