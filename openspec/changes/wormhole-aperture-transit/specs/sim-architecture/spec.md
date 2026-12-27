# Spec Delta

## ADDED Requirements

### Requirement: Deterministic bounded wormhole transit with continuous stage motion and preview parity
The headless physics integrator (`stepProjectileTick`) SHALL model wormhole passage as a bounded deterministic transit phase (default `130 ms`, rounded to at least 1 fixed tick) shared across live gameplay, `simulateShot`, and `simulateFromTee`. While in transit, stage motion SHALL continue advancing without open-flight collisions or gravity, and on release the projectile SHALL emerge from the live paired exit mouth with preserved velocity and re-entry suppression.

#### Scenario: Projectile completes bounded transit and exits with preserved velocity
- **WHEN** an in-flight projectile enters either mouth of a wormhole pair at fixed timestep `dt`
- **THEN** the projectile enters wormhole transit for the deterministic tick count derived from `WORMHOLE_TRANSIT_SECONDS` and `dt`, emits no open-flight collisions while in transit, and on the release tick emerges outside the opposite mouth at `exit_center + dir * (radius + 2)` with the exact velocity vector it had on entry and ping-pong re-entry suppressed until it clears the exit radius

#### Scenario: Stage motion continues during transit and moving exits resolve at release time
- **WHEN** a projectile enters a wormhole in a stage containing moving obstacles or moving wormhole endpoints
- **THEN** `StageClock` and all entities with `Motion` continue advancing on every transit tick, and the projectile's release position is computed from the paired exit mouth's live position at the release tick rather than its position at entry

#### Scenario: Live gameplay and trajectory preview match bit-for-bit across wormhole transit
- **WHEN** a shot passing through one or more wormholes (including stages with moving obstacles or moving wormholes) is simulated via `simulateFromTee` / `simulateShot` and fired in live gameplay
- **THEN** the release tick, exit position, post-exit trajectory, and terminal `ShotOutcome` match identically across preview and live simulation

#### Scenario: Mid-transit abort terminates cleanly without releasing at the exit mouth
- **WHEN** the player triggers shot abort while the projectile is inside wormhole transit
- **THEN** the projectile entity is destroyed immediately, the shot resolves with `ShotOutcome.aborted` without emitting a warp exit event or releasing a projectile at the paired mouth, and the archived ghost trail contains only the pre-entry path

#### Scenario: Transit ticks respect maximum flight time bounds
- **WHEN** a projectile spends ticks in wormhole transit (including repeated chained wormhole transits)
- **THEN** elapsed transit time counts toward `MAX_FLIGHT_SECONDS` so even cyclic wormhole arrangements terminate deterministically with `ShotOutcome.expired`
