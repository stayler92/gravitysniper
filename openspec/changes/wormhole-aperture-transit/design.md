# Design

## Context

See `proposal.md` for motivation and `specs/sim-architecture/spec.md` + `specs/game-render-pipeline/spec.md` for required behavior.

Currently:
- `src/sim/physics.zig` (`stepProjectileTick`) teleports a projectile instantaneously when a substep segment intersects a wormhole circle, moving `state.pos` directly to `exit_center + dir * (radius + 2.0)`, setting `ignore_wormhole_pair` / `ignore_wormhole_endpoint`, and continuing the remaining substep `rem_dt`.
- `src/sim/systems.zig` (`ProjectilePhysicsSystem`) pushes `w.from_pos` and `active_trail.pushBreak(w.to_pos)`, snaps `p_comp.prev` to `w.to_pos`, and emits a single `.warped` `RenderEvent`.
- `src/game_render/world_pass.zig` (`drawWormholes`) renders each mouth as a flat filled circle (`st.gate_core`), a 1.55px outline (`st.gate`), and 1..N right-pointing `)` quadratic curves (`st.gate_mark`), while `src/game_render/vfx.zig` spawns one shrinking ring and one expanding ring on `.warped`.
- Recent launcher and ball upgrades established an idiomatic pattern: bounded simulation phases on `Projectile` (`Windup` with `progress(alpha)` projected onto `RenderSnapshot.projectile`), continuous `MotionSystem` advancement during phases, single-path preview parity via `simulateFromTee` / `simulateShot`, and dedicated stateless analytical renderers (`src/game_render/launcher.zig`, `src/game_render/ball.zig`) built on `ShotFrame` (`src/game_render/shot_frame.zig`) and `zrend.SortedBatch`.

Constraints:
- `src/sim/` must remain strictly headless, deterministic, and allocation-free on per-tick and snapshot hot paths.
- `WorldPass` renders untextured geometry through `zrend.SortedBatch` (circles, rings, lines, gradient lines) without introducing unnecessary shader binds or per-primitive draw calls.
- All wormhole levels (`levels/04_wormhole/`, `levels/13_mirror_gate/`, `levels/15_escape_velocity/`) share the existing `.level.json` format (`pair_id`, `pos_a`, `pos_b`, `radius`, `motion_a`, `motion_b`) with no level-format changes.

## Goals / Non-Goals

**Goals:**
- Model the `130 ms` wormhole passage as a first-class deterministic state inside `physics.ProjectileState` so live stepping, `simulateShot`, `simulateFromTee`, level-editor trajectory previews, and campaign tests share a single source of truth.
- Keep wormhole visuals and synchronized spiral transitions stateless and analytical in a new `src/game_render/wormhole.zig` module reading only `RenderSnapshot`, `display_time`, and `RenderStyle`, ensuring sub-tick smoothness and exact pause freezing.
- Evolve `RenderEventPayload` directly into honest entry/exit warp events so `VfxState`, `SimSfx`, and `--debug-io` react at the true entry and release ticks.
- Preserve collision-edge honesty (strictly anchored on physical radius `r`), velocity preservation, and grayscale / paused readability across 1–4 wormhole pairs.

**Non-Goals:**
- No custom wormhole fragment shader; layered concentric disks, rings, arcs, and gradient segments in `SortedBatch` achieve the *Tidal Arcs* folded-space look with zero extra pipeline state switches.
- No cross-arena tether lines connecting paired wormholes; phase-locked rotation, omnidirectional orbital pair marks, and sympathetic proximity wake carry pairing clarity without playfield clutter.
- No changes to wormhole physics speed/direction preservation, collision radius, or `.level.json` schema.

## Decisions

### 1. First-class `WormholeTransit` inside `physics.ProjectileState`
Introduce `WORMHOLE_TRANSIT_SECONDS: f32 = 0.130` and `wormholeTransitTicks(dt: f32) u32` (`@max(1, @round(WORMHOLE_TRANSIT_SECONDS / dt))`, giving `8` ticks at 60 Hz) in `src/sim/types.zig`, and embed `wormhole_transit: ?WormholeTransit` directly on `physics.ProjectileState` and `components.Projectile`:

```zig
pub const WormholeTransit = struct {
    pair_id: u8,
    entry_endpoint: types.WormholeEndpoint,
    exit_endpoint: types.WormholeEndpoint,
    entry_pos: types.Vec2,
    ticks: u32,
    elapsed: u32 = 0,

    pub fn progress(self: WormholeTransit, alpha: f32) f32 {
        if (self.ticks == 0) return 1.0;
        return std.math.clamp(
            (@as(f32, @floatFromInt(self.elapsed)) + std.math.clamp(alpha, 0.0, 1.0)) /
                @as(f32, @floatFromInt(self.ticks)),
            0.0,
            1.0,
        );
    }
};
```

**Tick lifecycle inside `stepProjectileTick`:**
1. **Entry tick `k`**: When swept substep collision selects a `.wormhole` hit at `w.point`:
   - Snap `state.pos = w.point`; leave `state.vel` untouched.
   - Set `state.wormhole_transit = .{ .pair_id = wh.pair_id, .entry_endpoint = w.endpoint, .exit_endpoint = w.endpoint.opposite(), .entry_pos = w.point, .ticks = types.wormholeTransitTicks(dt), .elapsed = 0 }`.
   - Record a `WarpEnteredEvent { pos = w.point, dir = state.vel.normalize(), pair_id = wh.pair_id, endpoint = w.endpoint }` on `StepResult`.
   - Advance `state.flight_time += sub_dt` (or tick remainder) and return `.in_flight` immediately (ending open-flight substeps for tick `k`).
2. **Transit ticks `k + 1 .. k + ticks - 1`**: At the top of `stepProjectileTick`, when `state.wormhole_transit` is active and `transit.elapsed + 1 < transit.ticks`:
   - Increment `transit.elapsed += 1` and advance `state.flight_time += dt`.
   - If `state.flight_time >= max_flight_seconds`, return `.expired`.
   - Otherwise return `.in_flight` without applying gravity, speed zones, or open-flight collisions. `MotionSystem` continues advancing `stage_time` and moving bodies on every tick.
3. **Release tick `k + ticks`**: When `transit.elapsed + 1 >= transit.ticks`:
   - Look up the pair by `transit.pair_id` in `field.wormholes` and evaluate `exit_center` at the current `stage_time` (`wh.motion_a`/`motion_b.positionAt(stage_time)`).
   - Compute `dir = state.vel.normalize()` and `exit_pos = exit_center.add(dir.scale(wh.radius + 2.0))`.
   - Clear `state.wormhole_transit = null`, set `state.pos = exit_pos`, set `state.ignore_wormhole_pair = wh.pair_id` and `state.ignore_wormhole_endpoint = transit.exit_endpoint`.
   - Record a `WarpExitedEvent { from_pos = transit.entry_pos, to_pos = exit_pos, dir = dir, pair_id = wh.pair_id, endpoint = transit.exit_endpoint }` on `StepResult`.
   - Immediately continue the standard sub-stepped flight integration for tick `k + ticks` starting from `exit_pos` so `progress` sweeps seamlessly across `[0.0, 1.0)` over exactly `ticks` frames and hands off at `1.0` with zero stalled frame.

**Alternatives considered:**
- *Renderer-only visual delay while simulation teleports instantly*: Rejected because the projectile would collide with post-exit targets or moving obstacles while visually still spiraling into Mouth A, breaking visual honesty and player readability.
- *ECS-only countdown in `ProjectilePhysicsSystem` (like `Windup`)*: Rejected because wormhole entry happens mid-flight inside `stepProjectileTick`, so keeping transit inside `stepProjectileTick` avoids duplicating transit timing in `simulateShot` / `simulateFromTee` and guarantees bit-for-bit parity with the editor preview.

### 2. Stateless Snapshot Projection for Transit & Post-Exit Unfurling
Extend `Projectile` (in `src/sim/components.zig`) with `last_warp_exit: ?LastWarpExit` (`pair_id`, `exit_endpoint`, `dir`, `exit_flight_time`) populated on release, and project both optional views onto `snapshot.ProjectileView`:
- `wormhole_transit: ?WormholeTransitView` (`pair_id`, `entry_endpoint`, `entry_pos`, `dir`, `progress`)
- `last_warp_exit: ?LastWarpExitView` (`pair_id`, `exit_endpoint`, `dir`, `since_exit`)

Update `ProjectileView.inFlight()` to:
```zig
pub fn inFlight(self: ProjectileView) bool {
    return self.active and self.windup_progress == null and self.wormhole_transit == null;
}
```

In `RenderSystem`:
- Compute `transit.progress(if (interpolate) alpha else 0.0)` so sub-tick animation glides smoothly at high refresh rates and freezes cleanly when `phase == .paused`.
- Compute `since_exit = @max(0.0, interp_flight_time - last_exit.exit_flight_time)` so Mouth B's post-exit damped dilation (`0.30 s`), rim sheen (`0.11 s`), and uncoiling spiral ribbon (`0.16 s`) remain purely analytical, pause-safe, and replay-safe without mutable state in `WorldPass`.
- Because `inFlight()` is `false` during transit, `drawActiveProjectile` automatically yields to `wormhole.drawTransit` (no double-drawn ball) and `FlightHum` automatically drops out for the 130 ms fold hush before resuming at Mouth B.

**Alternatives considered:**
- *Storing portal reaction timers inside `VfxState` and threading them back into `WorldPass`*: Rejected because it couples `WorldPass` to mutable renderer state, breaks pause-freezing (since `VfxState` advances on real `frame_dt`), and fails in single-frame headless renders.

### 3. Direct Evolution of `RenderEventPayload` into `.warp_entered` and `.warp_exited`
Replace the legacy instantaneous `.warped` payload directly (migrating all 6 internal call sites in the same change) with:
- `.warp_entered = struct { pos: Vec2, dir: Vec2, pair_id: u8, endpoint: WormholeEndpoint }`
- `.warp_exited = struct { from_pos: Vec2, to_pos: Vec2, dir: Vec2, pair_id: u8, endpoint: WormholeEndpoint }`

Consumer behavior:
- `VfxState`: On `.warp_entered`, spawn Mouth A's collapsing intake ring (`r * 0.85 → 2`, `0.20 s`) and inward intake flecks. On `.warp_exited`, spawn Mouth B's expanding exit ring (`r * 0.2 → r * 1.15`, `0.24 s`) and directional emergence sparks along `dir`. These additive effects run on real `frame_dt`, so Mouth B's exit burst completes smoothly even if the ball hits a target on the very next tick.
- `SimSfx`: Trigger spatialized `.wormhole_warp` on `.warp_entered` (pitch offset by `pair_id % 4`, matching existing pitch table) so the warp sound spans the 130 ms transit cleanly and never double-fires; if aborted mid-transit, `.shot_abort` still fires cleanly.
- `debug_io/inspect.zig`: Serialize both `.warp_entered` and `.warp_exited` events and the new `ProjectileView` transit fields.

### 4. Dedicated `src/game_render/wormhole.zig` Visual Architecture
Extract wormhole rendering out of `world_pass.zig` into `src/game_render/wormhole.zig` (matching `launcher.zig` and `ball.zig` using `ShotFrame` and `SortedBatch`):

- **Phase-Locked Aperture (`drawPortals`, `Layer.wormholes`)**:
  - Compact outer violet halo (2–3 translucent circles up to `1.38r`, staying far tighter than gravity-well lensing so portals never read as force fields).
  - Layered folded-space interior disks (`1.0r`, `0.86r`, `0.62r`, `0.36r` stepping from deep violet `#4a2c82` down to abyssal `#090514`), plus subtle breathing depth rings at `0.78r` and `0.56r`.
  - Twin phase-locked rotational inner arcs at `0.89r` (`phase = display_time * 0.42 + pair_idx * 0.71`), rotating identically on both mouths of the pair.
  - 12 quiet inner collar ticks tucked inside the rim (`0.93r` to `1.0r`) — zero geometry protruding beyond `r` for honest collision reading.
  - Crisp collision rim at exact `r * rim_scale` in `st.gate` blended with subtle within-violet pair accent (`pair_idx % 4`).
  - **Omnidirectional pair marks** (centered, rotating in phase lock):
    - Pair 1: circular aperture eye (`0.21r` ring + `0.068r` center dot), visually distinct from target/block diamonds.
    - Pairs 2, 3, 4: 2, 3, or 4 evenly spaced luminous orbital nodes (`st.gate_mark` + soft halo) on a faint `~0.30r` inner ring.
  - **Sympathetic proximity wake**: When `shot.inFlight()` and the projectile is within `r + 4 * r` of either mouth (with the approached mouth's distance determining `wake ∈ [0, 1]`), brighten rims, tighten inner depth rings slightly, and draw directional rim crescents on the approached mouth's incoming edge (`ang + pi`) and the paired exit mouth's predicted outgoing edge (`ang`).
  - **Portal pinch / dilation**: During `wormhole_transit`, apply Mouth A's inward pinch (`rim_scale = 1 - 0.08 * pinch`) and inner ring compression; during `last_warp_exit` (`since_exit < 0.30`), apply Mouth B's damped outward dilation kick (`rim_scale = 1 + 0.11 * kick`).

- **Synchronized Spiral Transit (`drawTransit`, `Layer.projectile`)**:
  - Constants matching approved `wormhole.html`: `SPIRAL_TURN = 0.78 * tau`, `r_pow = 1.35`, `theta_pow = 1.65`.
  - Synchronized fades: `fade_out = 1 - smooth(0, 1, u)` and `fade_in = smooth(0, 1, u)` (`fade_out + fade_in == 1`).
  - **Entry spiral (Mouth A, `u ∈ [0, 1)`)**: Anchor start angle at the actual rim contact angle `entry_angle = atan2(entry_pos.y - center_a.y, entry_pos.x - center_a.x)` so curved or glancing gravity shots enter smoothly with zero rim snap:
    - `rad_in(u) = r * pow(1 - u, 1.35)`
    - `theta_in(u) = entry_angle + SPIRAL_TURN * pow(u, 1.65)`
    - Draw 24–30 segment curved gradient ribbon tapering from gold (`st.kinetic_primary`) to pale lavender (`st.gate_mark`), plus contracting ball core (`scale = lerp(0.95, 0.34, pow(u, 0.9))`, `alpha = fade_out`) and fading bow wave.
  - **Exit spiral (Mouth B, `u ∈ [0, 1]` and post-exit tail `since_exit < 0.16`)**:
    - `rad_out(u) = (r + 2) * pow(u, 1.35)`
    - `theta_out(u) = dir_angle - SPIRAL_TURN * pow(1 - u, 1.65)` — derivative `d(theta)/du = 0` at `u = 1`, guaranteeing the ball unwinds strictly tangent to `dir_angle` at Mouth B's exit rim.
    - Draw soft centre emergence glow inside Mouth B peaking into a rim threshold sheen at `u = 1` (`since_exit == 0`), uncoiling lavender-to-gold spiral ribbon (`~28` segments), and growing ball core (`scale = lerp(0.34, 1.0, pow(u, 0.85))`, `alpha = fade_in`).
    - Immediately after release (`since_exit ∈ [0, 0.16)`), draw the remaining uncoiling spiral ribbon tail inside Mouth B transitioning smoothly into the straight/curved open-flight trail while `drawTrail` renders samples after `active_trail.pushBreak(exit_pos)`.

### 5. Editor & Preview Trail Cleanliness
- In `simulateShot`, when a tick emits `.warp_entered`, record `entry_pos`; skip redundant point recording during intermediate transit ticks; when a tick emits `.warp_exited`, record `exit_pos`. Because `entry_pos` and `exit_pos` are consecutive recorded points separated by the portal jump, `editor_overlay.zig`'s existing warp-break check (`wa.distSq(wb) > 95 * 95`) automatically draws clean break rings at both ends without crowding the 256-point preview buffer.
- In `ProjectilePhysicsSystem`, push `entry_pos` to `active_trail` on `.warp_entered`, push no trail points during transit ticks, and call `active_trail.pushBreak(exit_pos)` + snap `p_comp.prev = exit_pos` on `.warp_exited`.

## Risks / Trade-offs

- **Campaign timing with 130 ms transit hold** → All shipped wormhole packs (`04_wormhole`, `13_mirror_gate`, `15_escape_velocity`) currently have static obstacles, so existing solutions remain valid; `campaign_test.zig` will verify all packs clear under par, and any future moving-obstacle wormhole holes inherit exact live-vs-preview parity automatically.
- **Glancing off-center wormhole hits under strong gravity** → Anchoring Mouth A's spiral start angle to `atan2(entry_pos - center_a)` instead of assuming `dir_angle + pi` prevents any rim discontinuity when a curved trajectory clips a portal off-center.
- **Layered circle/ribbon vertex volume in `SortedBatch`** → Wormhole count is capped at `MAX_WORMHOLE_PAIRS = 4` (8 mouths max), transit ribbons render for at most 1 active projectile, and every primitive uses the untextured white texture so `SortedBatch` merges them into existing world/projectile batches with zero extra draw calls or heap allocations.
- **Immediate post-exit collision or chained wormholes** → `ignore_wormhole_pair` / `ignore_wormhole_endpoint` prevents self-re-entry; entering a second wormhole within `0.16 s` cleanly replaces `wormhole_transit` and starts the new pair's spiral; immediate target impact after Mouth B still plays `VfxState`'s `.warp_exited` ring and emergence burst smoothly across `.hole_clear`.
- **Brief `FlightHum` silence during 130 ms transit** → Gating `FlightHum` on `ProjectileView.inFlight()` creates a clean 130 ms acoustic fold hush while `.wormhole_warp` plays, matching launcher windup silence rather than clashing with a constant drone.
