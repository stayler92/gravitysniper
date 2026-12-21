# Tasks

## 1. Core Obstacle Physics & ECS Components

- [x] 1.1 Extend `src/sim/types.zig`, `src/sim/components.zig`, and `src/sim/world.zig` with Cosmic Golf domain types and ECS components (`Reflector`, `SpeedZone`, `Wormhole`, `PlayMode`, `HoleSpec`, signed `GravitySource.mass`, `RenderEventPayload.reflected` / `.warped`, `TrailBuffer` warp-break markers) while removing `Difficulty`; verify `zig build test` compiles cleanly for core types.
- [x] 1.2 Evolve `src/sim/physics.zig` (`computeWellAccel`, `FieldView`, `ProjectileState`, `stepProjectileTick`, `simulateShot`) to support signed repulsive White Holes, swept flat angled Reflectors with elastic bounce continuation (bounded per substep), scalar Accelerator/Decelerator `SpeedZone` exponential velocity scaling preserving direction, and bidirectional Wormhole pairs with rim exit and clearance; verify with unit tests covering every obstacle type, earliest-`t` occlusion against reflectors, and bit-for-bit determinism under default and varied `GravityParams`.
- [x] 1.3 Replace difficulty-tiered trajectory previewing in `src/sim/physics.zig` and `src/sim/systems.zig` (`PreviewSystem`, `SniperControlSystem`) with the power-scaled straight gravity-free aim ray (`buildAimRay`), locked left-boundary tee (`tee_y`), persistent angle/power, universal single previous-shot ghost trail, and `.reflected`/`.warped` event emission; verify with unit tests confirming locked tee immunity to movement input, zero outcome prediction, and single-path `PreviewSystem` parity.

## 2. Ten-Level Course Catalog & Play Modes

- [x] 2.1 Create `src/sim/course.zig` defining all 10 predetermined shipped levels (Holes 1–10 with Par values, valid left-boundary `tee_y`, static/moving goals, and progressive coverage of all 6 obstacle types) and add automated unit tests verifying arena bounds, non-overlapping static geometry, and at least one deterministic winning shot per hole via `simulateShot`.
- [x] 2.2 Evolve `src/sim/game.zig` (and remove procedural stage progression / difficulty switching from the main game loop) to implement `startCourse()`, `startPractice(hole_index)`, `continueFromHoleSummary()`, `restartCourse()`, and mode-gated `replayHole()` (allowed in Practice, rejected in Course Mode), tracking per-hole strokes, cumulative Par delta, unlimited attempts until sink, and `.hole_clear` / `.course_complete` transitions; verify with headless gameplay state-machine unit tests.
- [x] 2.3 Update `src/sim/snapshot.zig`, `src/sim/systems.zig` (`RenderSystem`), `src/debug_io.zig`, and `src/app_shell.zig` to expose the new obstacle views (signed wells, reflectors, speed zones, wormholes), fixed tee, straight aim ray, course scorecard fields, and hole-based debug session loading; verify all simulation and shell unit tests pass (`zig build test`).

## 3. Course & Per-Stage Leaderboards

- [x] 3.1 Create `src/sim/leaderboard.zig` implementing fixed-capacity `LeaderboardStore` (Top 10 Course leaderboard + Top 10 Per-Stage leaderboards for Holes 1–10), lowest-stroke/Par-delta sorting with oldest-first tie-breaking, Course-only recording (excluding Practice Mode), and pure headless serialize/deserialize routines; verify with unit tests covering ranking, overflow eviction, tie-breaking, Practice exclusion, and round-trip/corrupt-input parsing.
- [x] 3.2 Add local persistent leaderboard file I/O in `src/platform/storage.zig` (load on startup with safe fallback on missing/corrupt files, atomic save on Course Mode submission) and wire submission from `CourseComplete` in `src/main.zig` / `src/app_shell.zig`; verify with round-trip persistence tests in a temporary directory.

## 4. Baseline Rendering & Golf UI Screens

- [x] 4.1 Update `src/game_render/grid.zig`, `src/game_render/world_pass.zig`, and `src/game_render/vfx.zig` to render outward-domed white hole grid warping alongside inward black hole funnels, fixed tee marker, power-scaled straight aim ray, warp-broken trails, angled reflectors, accelerator/decelerator zones, paired wormholes, and `.reflected`/`.warped` VFX bursts; verify with `grid.zig` unit tests and headless `NullBackend` render tests.
- [x] 4.2 Update `src/ui/` (`input.zig`, `shell.zig`, and screens under `src/ui/screens/`) and `src/platform/controls.zig` to remove difficulty pickers, vertical sniper move bindings, and gameplay gravity-cheat popouts; implement Golf Title (Course, Practice, Leaderboard, Controls, Quit), Practice 10-Hole Picker, Golf HUD (Hole, Name, Par, Strokes, Course +/-), Hole Scorecard, Course Complete (10-hole scorecard + name/initials entry), Leaderboard view (Course + Per-Stage tabs), and mode-aware Pause menu (no Replay Hole in Course Mode); verify with headless Clay UI layout and interaction tests.

## 5. End-to-End Integration Verification

- [x] 5.1 Run full `zig build test` and headless `GamePipeline(NullBackend)` integration tests exercising a full 10-hole Course Mode run (with leaderboard submission), a Practice Mode hole replay (verifying zero leaderboard mutation), and frame rendering across all Golf phases with zero allocator leaks.

## Workflow follow-up

- Run a dedicated visuals polish change next to upgrade shaders, obstacle art, and visual flair on top of the playable Cosmic Golf foundation.
- Archive `cosmic-golf-course` once implementation and review are complete.
