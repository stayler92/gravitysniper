# Design

## Context

See [proposal.md](proposal.md) for motivation and scope. Gravity Sniper currently has a clean layered Zig + `zecs` + `zrend` + Clay architecture (`src/sim/`, `src/zrend/`, `src/game_render/`, `src/ui/`, `src/platform/`). Its physics engine (`src/sim/physics.zig`) already implements deterministic 60 Hz / 4-substep symplectic Euler integration, analytical `MotionPath` evaluation (`static`, `patrol`, `orbit`), and swept earliest-`t` collision detection against circles and AABBs. Its render pipeline (`src/game_render/`) renders the warped gravity grid, black hole shader quads, trails, and Clay UI through `zrend` with headless `NullBackend` test coverage.

This design evolves the primary simulation, course loop, leaderboard, baseline rendering, and UI directly into single-player **Cosmic Golf** while preserving strict headless `src/sim/` boundaries and zero-allocation fixed-capacity hot paths.

## Goals / Non-Goals

**Goals:**
- Model all 6 obstacle types cleanly as orthogonal ECS components and stack-packed `FieldView` physics slices so live flight and headless level-solvability verification share one exact deterministic integrator.
- Support both ranked sequential **Course Mode** (Holes 1–10, no mid-hole free resets) and unranked **Practice Mode** (pick and replay any hole freely) under one universal handicap-free ruleset.
- Ship 10 hand-crafted, test-verified predetermined levels in `src/sim/course.zig` that progressively introduce all 6 obstacle types and moving goals.
- Keep leaderboard data modeling, sorting, and serialization 100% pure and headless in `src/sim/leaderboard.zig`, delegating only file I/O to `src/platform/`.
- Provide clean, readable baseline visuals in `WorldPass`/`VfxState` and full Golf UI screens so the entire game loop is immediately playable and testable.

**Non-Goals:**
- High-polish shaders, bespoke art sprites, audio effects, or final visual styling for the new obstacles ("Visuals are next" — handled in a dedicated follow-up change).
- Two-player hot-seat or online multiplayer leaderboards (single-player local persistence only).
- In-game level editor or external custom course pack loader (levels are compiled/shipped with the game, though the `HoleSpec` data model is structured cleanly so adding Hole 11+ or external courses later slots in naturally).
- Destructible terrain/block burrowing mechanics in Cosmic Golf (holes follow pure Model A dial-in golf from the fixed tee).

## Decisions

### 1. Signed `GravitySource.mass` unifies Black Holes and White Holes
- **Choice**: Keep a single `GravitySource { mass: f32 }` component and `GravityBody` physics struct where `mass > 0` is a **Black Hole** (attractive) and `mass < 0` is a **White Hole** (repulsive). Both carry a lethal `Collider(.circle)` core.
- **Math adjustment in `computeWellAccel`**: Compute signed `raw_signed = (params.gravity_g * params.effectiveMass(mass)) / (r2 + params.softeningSq())`, test `@abs(raw_signed) < params.min_accel` for cutoff, and clamp magnitude via `std.math.clamp(raw_signed, -params.max_accel, params.max_accel)` along the unit vector `delta / r`. Negative signed acceleration naturally points away from the well center!
- **Grid visualization**: In `src/game_render/grid.zig`, signed `contrib` causes positive mass to pinch inward and sink (`depth > 0`), while negative mass pushes vertices gently outward and elevates (`depth < 0`) into a bright cyan/gold peak.
- **Alternative considered**: Separate `WhiteHole` component and separate force loop. Rejected because signed mass models the axis of variation natively with zero duplication in physics, ECS storage, and grid projection.

### 2. Flat Angled Reflectors via Swept Segment-vs-Segment Reflection Inside Substeps
- **Choice**: Add a dedicated `Reflector` component (`half_length: f32`, `angle: f32`, `thickness: f32`) and stack-packed `ReflectorBody` on `FieldView` (supporting optional `MotionPath`).
- **Collision math**: Represent the mirror as an oriented capsule/thick segment (endpoints `p0, p1` at `center +/- tangent * half_length`, collision half-thickness `thickness`). During each substep in `stepProjectileTick`, compute earliest-`t` across **all** solid colliders, reflectors, and wormholes simultaneously:
  - If the earliest hit is a **Reflector**, advance `state.pos` to the contact point nudged outward by `normal * 0.05` (preventing immediate self-re-collision), reflect velocity `v' = v - 2 * dot(v, n) * n` (100% elastic, preserving speed), record a non-terminal bounce event in `StepResult` (up to `MAX_SUBSTEP_BOUNCES = 4` per tick), and integrate the remaining `(1 - t) * remaining_dt` within the same substep!
  - Keeping a small bounce iteration cap per substep prevents infinite loops if two mirrors form a tight corner.
- **Alternative considered**: Axis-aligned `Collider(.rect)` only. Rejected because golf bank shots shine at arbitrary angles (30°, 45°, 60°), and oriented mirrors are small, exact, and reusable.

### 3. Unified `SpeedZone` Primitive for Accelerators and Decelerators
- **Choice**: Model both **Accelerators** (boost zones) and **Decelerators** (drag nebulae) with a single `SpeedZone` component & `SpeedZoneBody`:
  - `kind: enum(u8) { accelerator, decelerator }`
  - `shape: ColliderShape` (`.circle` or `.rect`, supporting optional `MotionPath`)
  - `rate: f32` (exponential/multiplicative rate per second: `speed *= exp(+rate * sub_dt)` for accelerators, `speed *= exp(-rate * sub_dt)` for decelerators)
- **Why exponential rate (`exp(±rate * sub_dt)`)?**
  - Substep-invariant and frame-rate-independent!
  - Preserves exact current travel direction (`v_hat`) while smoothly scaling speed magnitude.
  - Naturally approaches zero without ever inverting velocity on decelerators; clamped cleanly to `[MIN_ZONE_SPEED, MAX_ZONE_SPEED]` (e.g. `[90.0, 1400.0]`) so shots never stall permanently or blow up numerically.
- **Alternative considered**: One-shot gate impulse triggers. Rejected per user preference for area boost/drag zones that reward skimming edges vs. cutting through centers.

### 4. Bidirectional Wormhole Pairs with Rim Exit & Pair Clearance
- **Choice**: Model wormholes as `Wormhole` entities carrying `pair_id: u8`, `endpoint: enum(u8) { a, b }`, `radius: f32`, and optional `MotionPath`, packed into `WormholePairBody` entries on `FieldView`.
- **Teleport mechanics**:
  - When a projectile's swept segment intersects portal `A` (and `state.ignore_wormhole_pair != pair_id`), relocate `state.pos` to portal `B`'s center offset along the preserved velocity direction `v_hat` just outside portal `B`'s radius (`b_pos + v_hat * (b_radius + 2.0)`).
  - Keep `state.vel` completely unchanged.
  - Set `state.ignore_wormhole_pair = pair_id` (and `ignore_wormhole_endpoint = .b`) until the projectile's distance from the exit portal exceeds `exit_radius + 12.0`, at which point the lock clears so curving back into portal `B` later works cleanly!
  - Record a trail break sentinel (or split trail segments in `TrailBuffer`) so the renderer does not draw a straight line connecting portal `A` directly across the map to portal `B`.
- **Alternative considered**: Fixed time-only cooldown. Combining rim placement + distance clearance guarantees zero ping-pong even for very slow shots exiting a decelerator!

### 5. Locked Tee, Straight Power-Scaled Aim Ray, and Removal of Difficulty Tiers
- **Choice**:
  - Delete `Difficulty` enum from `src/sim/types.zig` and `SimConfig`. `SimConfig` retains only universal `GravityParams` (fixed at `GravityParams.defaults` during gameplay).
  - `SniperControlSystem` locks `pos = (SNIPER_RAIL_X, hole.tee_y)` and ignores vertical movement inputs (`move_up`/`move_down` removed from gameplay controls & Controls screen).
  - Replace `physics.buildPreview` with `physics.buildAimRay(sniper_pos, aim_angle, power)` producing a 2-point straight segment of length `AIM_RAY_MIN_LEN + power * (AIM_RAY_MAX_LEN - AIM_RAY_MIN_LEN)` (e.g., `60..320` world units) starting at `muzzlePosition`. `PreviewCache.outcome` is always `.in_flight` (never leaking impact outcomes).
  - Keep `GhostTrails` (`MAX_GHOST_TRAILS = 1`) universally active and cleared on hole load.

### 6. Shipped 10-Level Course Catalog (`src/sim/course.zig`) & Mode Separation
- **Choice**:
  - Replace `StageSpec` + `procgen.zig` in the primary game loop with `HoleSpec` and a `comptime` array `COURSE_HOLES: [10]HoleSpec` in `src/sim/course.zig`.
  - Progression arc across Holes 1–10:
    1. **Hole 1 (Par 2)** — Single Black Hole (learn curve & power ray)
    2. **Hole 2 (Par 2)** — Black Hole + Moving Goal (add release timing)
    3. **Hole 3 (Par 3)** — Reflector Bank Shot (flat mirror bounce + gravity)
    4. **Hole 4 (Par 3)** — White Hole Slalom (repulsive arc around obstacles)
    5. **Hole 5 (Par 3)** — Black & White S-Curve (pull + push tandem)
    6. **Hole 6 (Par 3)** — Accelerator Slingshot (speed boost to flatten curve)
    7. **Hole 7 (Par 3)** — Decelerator Hook (drag nebula for tight turn around well)
    8. **Hole 8 (Par 3)** — Wormhole Shortcut (warp past hazard corridor)
    9. **Hole 9 (Par 4)** — Moving Goal + Reflectors + Wormhole (combo timing puzzle)
    10. **Hole 10 (Par 4)** — Grand Finale (all 6 obstacle types + moving goal)
  - Separate `PlayMode = enum { course, practice }` and `CourseState` (holding `mode`, `hole_index: u8`, `hole_strokes: [10]u32`, `holes_completed: u8`, `course_par: u32`) cleanly inside `RunState` / dedicated singleton.
  - `RunPhase` evolves to: `.title`, `.practice_select`, `.leaderboard`, `.playing`, `.hole_clear`, `.course_complete`, `.paused`, `.controls`.
  - **No freebies enforcement**: `Game.replayHole()` is a no-op / rejected when `mode == .course`. Pause menu in Course Mode offers only Resume, Restart Course (back to Hole 1), Controls, and Quit to Title; Practice Mode additionally offers Replay Hole and Change Hole.

### 7. Headless Leaderboard Model + Platform Persistence
- **Choice**:
  - `src/sim/leaderboard.zig` defines fixed-capacity POD structs (`PlayerName` up to 12 ASCII chars, `ScoreEntry { name, strokes, par, timestamp_sec }`, `LeaderboardBoard` with `[10]ScoreEntry`, and `LeaderboardStore { course: LeaderboardBoard, stages: [10]LeaderboardBoard }`).
  - Insertion checks `mode == .course` strictly at the `Game` / submission boundary: completing Hole 10 records the course total in `course` and each hole `i` in `stages[i]`.
  - Pure `serialize` / `deserialize` functions in `src/sim/leaderboard.zig` use a simple versioned JSON/key-value text format (no OS filesystem calls inside `src/sim/`).
  - `src/platform/storage.zig` resolves the save path (e.g. `$XDG_DATA_HOME/gravitysniper/leaderboard.json` or fallback `./gravitysniper_leaderboard.json`) and performs atomic read/write on startup and score submission.

### 8. Trail Continuity Across Wormholes
- **Choice**: Store a parallel boolean/break bitset or `segment_break: [MAX_TRAIL_POINTS]bool` (or `Vec2` NaN/flag) in `TrailBuffer` so `WorldPass` skips drawing the connecting line segment right across a wormhole teleport while keeping both the active trail and the single ghost trail allocation-free.

## Risks / Trade-offs

- **[Risk] Hand-crafted levels could accidentally be unsolvable or trivial after physics tuning** → **Mitigation**: Add a unit test in `src/sim/course.zig` that verifies every one of the 10 holes has valid bounds, tee inside `[SNIPER_MIN_Y, SNIPER_MAX_Y]`, non-overlapping static elements, and at least one verified deterministic winning shot (`angle`, `power`, `release_time`) using the exact `simulateShot` integrator.
- **[Risk] Infinite reflection or wormhole loops inside a substep** → **Mitigation**: Cap bounces (`MAX_SUBSTEP_BOUNCES = 4`) and warps (`MAX_SUBSTEP_WARPS = 2`) per substep, enforce exit-rim placement + radial clearance on wormholes, and retain the existing `MAX_FLIGHT_SECONDS = 8.0` flight expiration + manual abort.
- **[Risk] Deleting `Difficulty` and procedural progression breaks existing tests and `ai-debug-session` commands** → **Mitigation**: Migrate all internal callers and tests in the same change (`AGENTS.md` Rule 2: evolve primary APIs directly, no compatibility shims); update `src/debug_io.zig` / `src/app_shell.zig` to load holes by index (`1..10`) instead of seed/difficulty.
- **[Risk] Visual clarity without a gravity preview** → **Mitigation**: Even in this baseline visuals pass, ensure unmistakable silhouette and color differentiation (black hole violet funnel, white hole bright cyan dome, glowing angled reflector bars, green/cyan boost zones with chevrons, amber drag nebulae, color-coded paired wormhole rings) so the game is immediately readable ahead of the dedicated visuals polish pass.
