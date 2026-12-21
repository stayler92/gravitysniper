# Proposal

## Why

Gravity Sniper currently runs as an endless procedural sandbox with a movable left rail and difficulty-tiered predictive trajectory curves (`Cadet` through `Blind`), which lets players rely on a live solver instead of reading gravity fields by eye. Pivoting to a single-player **Cosmic Golf** course sharpens the game around its core hook—playing with trajectories and gravity wells—using fixed tees, a gravity-free straight aim ray, six distinct obstacle types, ten hand-crafted shipped levels, par scoring, and fair no-handicap leaderboards.

## What Changes

- **BREAKING**: Remove difficulty levels (`Cadet`, `Sniper`, `Master`, `Blind`), handicaps, and outcome-revealing gravity trajectory previews. Every player aims under one universal ruleset using a **straight, gravity-free aim ray** whose length scales with shot strength, while retaining a single faint ghost trail of the previous missed shot per hole for dial-in calibration.
- **BREAKING**: Lock the player to each level's predetermined **fixed tee** along the left-side starting boundary (`x = SNIPER_RAIL_X`, `y` within the legal left-edge start range), removing vertical `W`/`S` rail movement during play.
- **BREAKING**: Replace procedural infinite stage generation as the primary game flow with **10 predetermined, hand-crafted levels shipped with the game**, each defining a fixed tee position, par benchmark, static or moving goal, and curated obstacle layout.
- Add headless deterministic physics and ECS components for all **six obstacle types**:
  - **Black Holes** (existing attractive gravity + lethal core)
  - **Reflectors** (flat angled mirrors with 100% elastic reflection)
  - **White Holes** (repulsive anti-gravity force + lethal core)
  - **Accelerators** (scalar boost zones increasing speed while maintaining current travel direction)
  - **Decelerators** (scalar drag zones decreasing speed while maintaining current travel direction)
  - **Wormholes** (bidirectional `A <-> B` portal pairs teleporting projectiles while preserving velocity vector and preventing immediate re-entry)
- Introduce **two play modes** with no handicaps and no stroke cap (keep shooting until sinking the goal; Par is a benchmark):
  - **Course Mode**: Play Holes 1 through 10 sequentially with cumulative par scoring and no mid-hole free resets; posts scores to both the Course Leaderboard and Per-Stage Leaderboards.
  - **Practice Mode**: Select and freely replay any of the 10 holes; strictly unranked (never writes to leaderboards).
- Add **local persistent leaderboards** tracking best **Course (10-hole)** totals and **Per-Stage (per-hole)** scores ranked by lowest strokes / score relative to par, with player name/initials entry.
- Update `RenderSnapshot`, baseline `WorldPass` / `VfxState` rendering, and Clay UI screens (Title, Practice selector, Golf HUD, Hole Scorecard, Course Summary, and Leaderboard views) to expose all new obstacles and modes cleanly, leaving deeper art/shader polish for a dedicated follow-up visuals pass.

## Capabilities

### New Capabilities
- `golf-aiming-and-tee`: Fixed per-level tee along the left boundary, angle and persistent power controls, power-scaled gravity-free straight aim ray, single previous-shot ghost trail, and universal handicap-free aiming rules.
- `golf-obstacles`: Deterministic physics, ECS representation, and collision/field resolution for Black Holes, Reflectors, White Holes, Accelerators, Decelerators, and Wormholes, plus static or moving goals.
- `golf-course-modes`: Predetermined 10-level shipped course catalog, dial-in unlimited-attempt stroke play with Par benchmarks, ranked sequential Course Mode (no freebies), and unranked Practice Mode.
- `golf-leaderboard`: Headless leaderboard ranking model and local persistent storage for both full-course (10-hole) and per-stage high scores without handicaps.

### Modified Capabilities
- `sim-architecture`: Remove difficulty-tiered trajectory previews and procedural-first stage flow from simulation contracts; extend `FieldView` and `stepProjectileTick` to compose gravity/repulsor wells, elastic reflectors, scalar speed zones, and wormhole pairs deterministically.
- `game-render-pipeline`: Extend `RenderSnapshot`, `RenderSystem`, `WorldPass`, and `VfxState` to emit and render the straight power-scaled aim ray, fixed tee indicator, outward-warped white hole grid, reflectors, boost/drag zones, wormhole pairs, and bounce/warp render events.

## Impact

- **Simulation (`src/sim/`)**: Evolves `types.zig`, `components.zig`, `physics.zig`, `systems.zig`, `snapshot.zig`, `world.zig`, and `game.zig`; introduces a shipped level catalog (e.g., `src/sim/course.zig`) and pure leaderboard model (`src/sim/leaderboard.zig`). Retires `Difficulty` and procedural stage progression from the primary gameplay path.
- **Game Rendering (`src/game_render/`)**: Extends `grid.zig`, `world_pass.zig`, and `vfx.zig` with baseline readable visuals for all six obstacle types, fixed tee, and straight aim ray (intentionally clean/functional ahead of a dedicated visuals polish change).
- **UI & Platform (`src/ui/`, `src/platform/`, `src/app_shell.zig`, `src/main.zig`)**: Replaces title difficulty picker and gravity-cheat popout in play with Course Mode, Practice Mode (10-hole picker), Golf HUD (Hole, Par, Strokes, Course +/-), Hole Scorecard, Course Summary with name entry, Leaderboard viewer (Course + Per-Stage), and local leaderboard file persistence at the platform boundary.
- **Tests (`zig build test`)**: Adds deterministic unit tests for all six obstacle physics behaviors (including swept reflector bounces, white hole repulsion, boost/drag zones, wormhole round-trip & cooldown), fixed-tee and straight-ray invariants, 10-level course solvability/validity checks, Course vs. Practice leaderboard isolation, and headless full-pipeline rendering across all new screens.
