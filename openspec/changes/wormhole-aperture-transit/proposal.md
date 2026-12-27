# Proposal

## Why

Wormholes currently render as flat translucent purple circles with right-pointing `)` curved marks that visually overlap speed-zone chevrons, imply one-way directionality on bidirectional portals, and snap projectiles instantaneously from entry to exit with a single pair of thin rings. Following the recent rail-launcher and gravitational ball-visual upgrades, wormholes need to be elevated to the same *Tidal Arcs* visual standard with clear omnidirectional pair identification, sympathetic entry-exit anticipation, and a fast, readable synchronized spiral-in/spiral-out transit.

## What Changes

- **Phase-Locked Aperture Wormhole Visuals**: Replace the flat circle + `)` marks in `WorldPass` with a dedicated `src/game_render/wormhole.zig` renderer featuring:
  - Honest violet collision rims (`st.gate`) anchored strictly on physical radius `r` with a compact outer halo that stays visually distinct from gravity-well fields.
  - Deep folded-space concentric interior rings (`0.78r`, `0.56r`) and twin phase-locked rotational inner arcs (`0.89r`) that rotate smoothly in exact angular sync across both mouths of a pair (rotational motion contrasting with gravity wells' radial lensing).
  - Subtle inner collar ticks tucked inside the rim with no external protrusions.
  - **Omnidirectional Pair Marks (1–4 pairs)**: Replace directional `)` curves with a single aperture eye for pair 1 and 2, 3, or 4 evenly spaced luminous orbital nodes on an inner ring for pairs 2–4, phase-locked across both mouths and distinguishable paused and in grayscale, paired with subtle within-violet rim accents.
- **Sympathetic Proximity Wake**: When an in-flight projectile approaches either mouth of a pair, both the approached mouth and its paired exit mouth illuminate together with brightened rims, tightened inner rings, and directional rim crescents marking the entry and predicted exit edges.
- **Deterministic Synchronized Centre-to-Centre Spiral Transit (`130 ms` default)**:
  - Introduce a first-class bounded wormhole transit phase (`WORMHOLE_TRANSIT_SECONDS = 0.130`, `~8` ticks at 60 Hz) inside `src/sim/physics.zig` (`ProjectileState`) and `src/sim/components.zig` (`Projectile`), modeled consistently with launcher `Windup`.
  - Moving obstacles and moving wormholes continue advancing continuously during transit; live stepping, `simulateShot`, `simulateFromTee`, and the level editor's trajectory preview share the single physics code path so timing and moving-exit release positions match bit-for-bit.
  - Expose sub-tick-interpolated transit progress and entry/exit geometry on `RenderSnapshot.projectile` (`WormholeTransitView`) so `wormhole.zig` renders a synchronized fade (`fadeOut + fadeIn == 1`): the ball spirals clockwise from Mouth A's rim into Mouth A's dead centre (`100% → 0%`) while simultaneously materializing from Mouth B's dead centre (`0% → 100%`) and spiraling clockwise outward to unwind tangent to the preserved velocity vector at Mouth B's exit rim (`r + 2`) at the exact instant Mouth A finishes fading.
  - Trigger entry pinch / collapsing ring feedback at Mouth A on warp entry and damped dilation kick / expanding ring / directional emergence feedback at Mouth B on release, with clean post-exit spiral-ribbon unfurling and trail breaks.
- **Audio & Inspection Alignment**: Keep `FlightHum` silent during wormhole transit via `ProjectileView.inFlight()`, retain spatialized `.wormhole_warp` SFX cues, and expose transit fields in `--debug-io` snapshot inspection.

## Capabilities

### New Capabilities

*(None — this change extends the existing simulation and render pipeline specifications.)*

### Modified Capabilities

- `sim-architecture`: Add deterministic bounded-duration wormhole transit phase to the unified physics integrator (`stepProjectileTick`, `simulateShot`, `simulateFromTee`) with continuous stage motion, moving-exit resolution, abort handling, and single-path live-vs-preview parity.
- `game-render-pipeline`: Extend `RenderSnapshot`, `RenderEvent` handling, `WorldPass`, and `VfxState` to support Phase-Locked Aperture wormhole visuals, omnidirectional 1–4 pair marks, sympathetic proximity wake, and synchronized centre-to-centre spiral transit rendering and VFX.

## Impact

- **Headless simulation (`src/sim/`)**: `types.zig`, `components.zig`, `physics.zig`, `systems.zig`, `render_system.zig`, `snapshot.zig`, `game.zig` (unit tests). Strictly headless and allocation-free.
- **Game rendering (`src/game_render/`)**: New `wormhole.zig` module (mirroring `launcher.zig` and `ball.zig` on `ShotFrame` / `SortedBatch`), updates to `world_pass.zig`, `vfx.zig`, `style.zig`, and headless pipeline tests.
- **Audio, editor, debug I/O & campaign verification**: `src/game_audio/sim_sfx.zig`, `src/game_audio/flight_hum.zig`, `src/game_audio/director.zig`, `src/debug_io/inspect.zig`, `src/editor/host.zig`, `src/platform/campaign_test.zig` (verify all shipped wormhole packs `04_wormhole`, `13_mirror_gate`, `15_escape_velocity` remain solvable under par).
- **Approved reference**: Standalone interactive mockup at `wormhole.html` remains the visual and motion reference for implementation.
