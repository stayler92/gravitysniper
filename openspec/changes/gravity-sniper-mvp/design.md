# Design

## Context

`gravity_sniper` currently has a minimal Zig 0.17.0 + `zecs` 1.2.0 skeleton ([src/game.zig](../../../src/game.zig), [src/schedules.zig](../../../src/schedules.zig), [src/world.zig](../../../src/world.zig), [src/render.zig](../../../src/render.zig)) featuring a fixed-timestep `FixedClock`, a multi-stage `SimSchedule`, and a comptime-verified read-only `RenderSchedule`. See [proposal.md](proposal.md) for motivation and capability scope.

Reference wiring exists in `~/git/pacman` (`raylib` 6.2 + local `../clay.zig` + `zecs` 1.2.0 on Zig 0.17.0). However, `pacman` placed its entire Clay UI lifecycle, element IDs, pointer polling, HUD, overlays, and debug panel inside a single 1,074-line `platform/ui.zig`. A core architectural priority for Gravity Sniper is a **clean, modular, human-maintainable UI layer** where screens and widgets can be read, styled, and updated directly without deciphering monolithic layout code.

## Goals / Non-Goals

**Goals:**
- Keep the `gravity_sniper` Zig library module (`src/sim/`) 100% headless (`std` + `zecs` only, zero `raylib` or `clay` imports) so physics, procedural verification, and unit tests run fast with no display server.
- Share a single deterministic physics integrator across live simulation, real-time trajectory previews, and procedural solvability verification so previews match flight identically.
- Structure the `clay.zig` + `raylib` UI (`src/ui/`) into small, composable, human-readable modules (theme tokens, reusable widgets, thin Clay-to-Raylib renderer, and one concise file per screen).
- Model player state and match modes cleanly from day one so both **Solo Infinite** (shared ammo bank) and **2-Player Local Golf** (hot-seat seeded holes) share the exact same core loop and UI shell.

**Non-Goals:**
- Mutually gravitating N-body well physics or bouncing arena walls (explicitly excluded by design).
- Post-MVP well variants, special ammo types, and daily seed sharing (tracked in [IDEAS.md](../../../IDEAS.md)).
- Sound effects / audio synthesis, network multiplayer, or disk persistence for high scores/keybindings (the `KeyBindings` struct stays serializable if persistence is added later).

## Decisions

### 1. Module & Dependency Boundary (`build.zig` / `build.zig.zon`)

Attach `raylib` (6.2) and local `clay_zig` (`../clay.zig`) **only** to the `gravity_sniper` executable target, while keeping the `gravity_sniper` library module dependent solely on `zecs` (matching the proven pattern in `~/git/pacman/build.zig`).

```text
  src/
  +-- root.zig                  # Headless library root (zecs only)
  +-- sim/                      # Zero raylib/clay imports
  |   +-- types.zig             # Vec2, Difficulty, MatchMode, arena constants
  |   +-- physics.zig           # Pure gravity math, MotionPath eval, substep integrator
  |   +-- procgen.zig           # Rule-based seeded stage generator + solvability verifier
  |   +-- components.zig        # ECS components & singletons (RunState, GhostTrails, etc.)
  |   +-- world.zig             # GameWorld schema & Sim/Render contexts
  |   +-- systems.zig           # Input, Motion, Projectile, Preview, Resolution systems
  |   +-- schedules.zig         # SimSchedule & comptime read-only RenderSchedule
  |   +-- snapshot.zig          # Flat RenderSnapshot emitted for any frontend
  |   +-- game.zig              # Game harness (FixedClock, stage loading, mode transitions)
  +-- platform/                 # Raylib window, world renderer, keybinding mapper
  |   +-- c.zig                 # Centralized `@import("raylib")`
  |   +-- controls.zig          # KeyBindings table, default keys, conflict-swap rebinding
  |   +-- world_renderer.zig    # Aspect-preserving world-to-viewport Raylib drawing
  +-- ui/                       # Modular, human-maintainable Clay UI layer
  |   +-- theme.zig             # Colors, spacing, radii, typography tokens
  |   +-- widgets.zig           # Composable widgets (button, card, pill, bar, keybindRow)
  |   +-- clay_raylib.zig       # Clay v0.14 -> Raylib 6.2 command renderer + measureText
  |   +-- shell.zig             # Clay arena, scratch buffer, UiEvent queue, screen router
  |   +-- screens/
  |       +-- title.zig         # Mode & difficulty selection, Start / Controls / Quit
  |       +-- hud.zig           # Top telemetry bar + open Playfield viewport slot
  |       +-- pause.zig         # Pause overlay card
  |       +-- controls.zig      # Interactive keybinding editor + Reset Defaults
  |       +-- summary.zig       # Stage Clear, 2P Turn Handoff, Run Over, Golf Scorecard
  +-- main.zig                  # Desktop app loop wiring Game, Controls, UiShell, WorldRenderer
```

*Alternative considered:* Putting `raylib`/`clay` directly in the core module or rendering directly inside ECS systems. Rejected because it breaks headless unit testing and couples game rules to windowing.

### 2. Deterministic Physics & Pure-Time Motion (`src/sim/physics.zig`)

- **Canonical world space**: `1200.0 x 720.0` logical units (16:9). All physics, procedural zones, and sizes live in world units and scale uniformly into Clay's `playfield` viewport slot.
- **Clamped gravity law**: For each well `(pos, mass, core_radius)` and projectile at `p`:
  - `delta = well.pos - p`, `r2 = dot(delta, delta)`
  - `a_raw = (G * well.mass) / (r2 + SOFTENING_SQ)`
  - If `a_raw < MIN_ACCEL` -> contribute `0` (clean cutoff)
  - Else `a_mag = @min(a_raw, MAX_ACCEL)` along `normalize(delta)`
  - Wells never accumulate forces from other wells.
- **Substepped integration + swept collision**: Each fixed `1/60s` tick runs `SUBSTEPS = 4` (`sub_dt = 1/240s`) of symplectic Euler (`v += a * sub_dt; p += v * sub_dt`) with segment-vs-circle intersection tests from `prev_p` to `p` against the target and every well core. Out-of-bounds checks test `[0, 1200] x [0, 720]` without reflection. A `MAX_FLIGHT_SECONDS = 8.0` cap terminates stuck orbits.
- **Pure-time scripted motion**: Every well and target carries a `MotionPath` tagged union:
  - `.static: Vec2`
  - `.patrol: { origin: Vec2, delta: Vec2, freq_hz: f32, phase: f32 }` -> `origin + delta * sin(2*pi*freq*t + phase)`
  - `.orbit: { center: Vec2, radius: f32, angular_vel: f32, phase: f32 }` -> `center + radius * (cos, sin)(angular_vel*t + phase)`
  Evaluating `positionAt(path, stage_time)` as a pure function of time lets the trajectory predictor and procedural solvability verifier step moving wells forward at `t + k*sub_dt` with zero ECS cloning and exact parity with live flight.

*Alternative considered:* Velocity-based wall-bouncing patrol bodies updated imperatively per frame. Rejected because trajectory previews with live moving wells would need to duplicate and mutate full well state on every aiming frame.

### 3. Trajectory Assistance & Preview Parity (`src/sim/systems.zig`)

When no projectile is in flight, `PreviewSystem` calls the exact same `physics.stepProjectile` function starting from `(sniper.pos, launch_vel, stage_time)` and populates `PreviewCache`:
- **Cadet**: Full preview up to `MAX_FLIGHT_SECONDS` (stopping on target hit, well core hit, or bounds exit); up to 3 ghost trails; full field influence rings.
- **Sniper**: Partial preview capped at `0.35 * MAX_FLIGHT_SECONDS` (or `~1.8s` of flight); 1 ghost trail; subtle field rings.
- **Master**: Straight muzzle vector proportional to current charge (no gravity integration); 1 faint ghost trail; minimal well halo.
- **Blind**: No preview arc and no ghost trails; minimal charge readout and core-only wells.

When the player is not actively holding Charge, the preview evaluates at a sensible nominal reference charge (or last-used power) on Cadet/Sniper so the player can read the live moving gravity field before committing to a charge, then dynamically tracks live charge power while `Space` is held.

### 4. Procedural Stage Grammar & Solvability Verifier (`src/sim/procgen.zig`)

Stages are generated deterministically from `(run_seed: u64, stage_index: u32)` via `StageRules`:
1. **Arena Zones**:
   - Sniper rail: `x = 72`, `y in [80, 640]`.
   - Gravity field: `x in [240, 940]`, `y in [90, 630]`.
   - Target lane: `x in [1060, 1120]`, `y in [110, 610]`.
2. **Progressive Budget (`StageBudget.forStage(stage)`)**:
   - Stage 1: `1..2` static wells, target `r = 26` static.
   - Stages 2–3: `2..3` static wells with wider size/mass spread, target `r = 24` static.
   - Stages 4–6: `3..4` wells (`1..2` moving via patrol/orbit), target `r = 22` (starts slow vertical patrol at stage 5+).
   - Stages 7+: `4..6` wells (capped at 6 for visual clarity), `2..4` moving wells with gently capped speed scaling, moving target tapering down to `r = 16`.
3. **Clearance Validation**:
   - Each well's swept envelope radius (`core_r + motion_extent`) must stay inside the gravity field bounds, keep `>= 48` units corridor gap from other wells' swept envelopes, and stay `>= 80` units clear of the target's swept path.
4. **Anti-Triviality Rule (stage >= 2)**:
   - Simulate a straight-line (zero-gravity) ray from default sniper spawn toward the target center; reject candidates where that straight ray hits the target without intersecting a well's strong-influence zone.
5. **Headless Solvability Prover**:
   - Sample a deterministic grid of candidate shots (`3` rail heights × `13` angles × `5` powers, and `3` initial release phases on moving stages) using `physics.simulateShot()`.
   - Accept as soon as `valid_hits >= 3` within flight time `[0.35s, 6.0s]` (guarantees a non-fluke hit window).
   - Retry up to `24` deterministic attempt indices before falling back to a parameterized guaranteed-solvable template scaled to `stage`.

### 5. Controls, Rebinding & Dual Game Modes

- **Keyboard-first controls (`src/platform/controls.zig`)**:
  - `GameAction` enum: `move_up`, `move_down`, `aim_ccw`, `aim_cw`, `charge_fire`, `abort_shot`, `pause`, `confirm`.
  - Defaults: `W`, `S`, `A`, `D`, `Space`, `R`, `Escape`, `Enter`.
  - `KeyBindings.rebind(action, new_key)` rejects invalid/unmapped keys and swaps keys cleanly if `new_key` is already assigned to another action, preventing broken unbound states.
  - Charge feel: holding `charge_fire` ramps `charge` linearly from `0.0 -> 1.0` in `1.1s` then smoothly ping-pongs (`1.0 -> 0.0 -> 1.0`) until released, launching at `lerp(MIN_LAUNCH_SPEED, MAX_LAUNCH_SPEED, charge)`.
- **Mode state machine (`src/sim/components.zig`, `src/sim/game.zig`)**:
  - `MatchMode`: `.solo_infinite` | `.local_golf` (default 9 holes, `max_strokes = 6` per hole).
  - `RunPhase`: `.title`, `.playing`, `.stage_clear`, `.turn_handoff`, `.paused`, `.controls`, `.run_over`, `.match_complete`.
  - Solo Infinite ammo bank: `start = 5`, `max = 8`, clear refill `+2` (`+3` on 1-shot clear).
  - 2-Player Local Golf: `players: [2]GolfPlayerState` (strokes per hole, total strokes). Both players load the exact same `(run_seed, hole_index)` with `stage_time` reset to `0.0`, separated by `.turn_handoff` so neither player gets ambushed by live-moving wells before taking the keyboard.

### 6. Human-Maintainable Clay UI Architecture (`src/ui/`)

To avoid the monolithic coupling seen in `pacman/src/platform/ui.zig`:
- **Design tokens in one place (`src/ui/theme.zig`)**: Named semantic colors (`bg_deep`, `surface`, `border`, `accent`, `danger`, `text_primary`, `text_muted`), spacing scale (`xs`, `sm`, `md`, `lg`), font sizes, and radii.
- **Declarative, action-returning widgets (`src/ui/widgets.zig`)**:
  - Helpers like `widgets.button(ui, id, label, variant) bool`, `widgets.segmentedOption(...) bool`, `widgets.card(...)`, `widgets.statBadge(...)`, `widgets.chargeMeter(...)`, and `widgets.keybindRow(...)`.
  - `widgets.button` internally computes `clay.ElementId.initStatic(id)` (or indexed ID), styles hover state via `clay.hovered()`, and returns `ui.wasClicked(elem_id)` right at the declaration site!
  - Screen files simply write:
    ```zig
    if (widgets.button(ui, "pause_resume", "Resume", .primary)) {
        ui.emit(.resume_game);
    }
    ```
  - This eliminates separate manual `UiIds` tables, separate `pollPointerActions()` switchboards, and 5-file synchronization when adding or editing UI controls.
- **One small file per screen (`src/ui/screens/*.zig`)**: Each screen takes `ui: *UiShell` and a read-only `view: UiView` snapshot (extracted from `RenderSnapshot` + controls state) and is ~60–140 lines of straightforward top-to-bottom layout code.
- **Playfield viewport coordination**: `screens/hud.zig` declares an empty grow-both element `"playfield_slot"` inside the main area. After `clay.endLayout()`, `UiShell` reads `clay.getElementData(playfield_id).bounding_box` so `world_renderer.zig` fits the `1200x720` world cleanly inside that slot with aspect-preserving letterboxing before Clay draws the HUD and any modal overlays on top.

## Risks / Trade-offs

- **Clay dynamic string lifetimes** → Clay stores non-owning string slices until `endLayout()` and `clay_raylib.renderCommands()` finish. Mitigation: `UiShell` owns a fixed `8192`-byte `text_scratch` buffer reset only at the beginning of `buildFrame()`, accessed exclusively via `ui.fmt(...)`.
- **Fast projectile tunneling vs. small moving targets** → Single-step Euler at 60Hz can skip small circles. Mitigation: 4 substeps per 60Hz tick (`240Hz` effective) plus swept segment-vs-circle intersection checks.
- **Procedural verification latency on complex moving stages** → Exhaustive search could stall stage transitions. Mitigation: coarse grid with early exit as soon as `K >= 3` hits are found, bounded at 24 retries with a guaranteed fallback template; verify performance in unit tests (<5ms per stage).
- **Local `../clay.zig` path dependency** → Relies on sibling checkout `~/git/clay.zig`. Mitigation: matches user's existing repo layout (`~/git/pacman`), and keeping `gravity_sniper` headless ensures core tests have zero Clay dependency.
- **Click-through between UI buttons and gameplay** → Clicking HUD buttons shouldn't disturb aiming or trigger stray input. Mitigation: gameplay controls are keyboard-driven (`W/S/A/D/Space`) while UI buttons respond to mouse release (plus keyboard `Enter`/`Escape` navigation on modals), cleanly avoiding pointer conflicts.
