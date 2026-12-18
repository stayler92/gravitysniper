# Spec Delta

## Purpose

Defines deterministic 2D projectile flight through independent gravity wells, including clamped gravitational acceleration, lethal well cores, non-bouncing arena bounds, target impact detection, and continuous scripted motion for wells and targets.

## ADDED Requirements

### Requirement: Independent gravity wells bend projectile trajectories
Each gravity well MUST exert an attractive gravitational acceleration on active projectiles proportional to its strength and inverse-square distance, and gravity wells MUST NOT exert gravitational forces on one another.

#### Scenario: Projectile curves toward a gravity well
- **WHEN** a projectile passes near an active gravity well
- **THEN** the projectile velocity accelerates toward the well center on each fixed simulation step
- **AND** the gravity well's own position and velocity are unaffected by other gravity wells

#### Scenario: Multiple wells combine additively
- **WHEN** a projectile is in flight with multiple gravity wells present
- **THEN** the net gravitational acceleration on the projectile equals the vector sum of each well's individual contribution

### Requirement: Gravitational acceleration is clamped between minimum and maximum bounds
The magnitude of gravitational acceleration contributed by a well MUST respect configured minimum and maximum bounds so distant wells drop cleanly to zero and close grazes never produce infinite acceleration spikes.

#### Scenario: Acceleration below minimum threshold is ignored
- **WHEN** the computed gravitational acceleration magnitude from a well falls below the configured minimum cutoff
- **THEN** that well contributes zero acceleration to the projectile on that step

#### Scenario: Acceleration above maximum cap is clamped
- **WHEN** a projectile grazes closely enough that raw inverse-square acceleration exceeds the configured maximum cap
- **THEN** the acceleration vector preserves its direction toward the well center with its magnitude clamped to the configured maximum cap

### Requirement: Gravity well cores absorb colliding projectiles
Each gravity well MUST have a solid core radius matching its visual size, and a projectile intersecting any well core MUST be destroyed and counted as a missed shot.

#### Scenario: Projectile hits a well core
- **WHEN** a projectile's path intersects or enters a gravity well's core radius
- **THEN** the projectile is destroyed immediately
- **AND** the shot resolves as a miss

### Requirement: Arena boundaries do not bounce projectiles
The playfield MUST NOT reflect or bounce projectiles off its edges; any projectile that exits the playfield bounds MUST be destroyed and resolved as a miss.

#### Scenario: Projectile exits playfield boundary
- **WHEN** an active projectile moves outside the configured playfield bounds
- **THEN** the projectile does not bounce or wrap
- **AND** the projectile is destroyed and the shot resolves as a miss

### Requirement: Projectile flight has a maximum lifetime safety cap
An active projectile MUST be terminated as a miss if it remains trapped in a closed orbit past a configured maximum flight duration.

#### Scenario: Orbit-trapped projectile expires
- **WHEN** a projectile stays inside the playfield without hitting the target or a well core for longer than the maximum flight duration
- **THEN** the projectile is destroyed and the shot resolves as a miss

### Requirement: Target collision resolves a stage hit
A projectile intersecting the target's hit radius MUST register a hit and destroy the projectile.

#### Scenario: Projectile hits a stationary or moving target
- **WHEN** a projectile's path intersects the target's collision radius
- **THEN** the projectile is destroyed
- **AND** the simulation emits a target-hit outcome for the current shot

### Requirement: Wells and targets follow continuous deterministic scripted motion
Moving gravity wells and moving targets MUST update along deterministic scripted motion paths (stationary, linear patrol, or circular orbit) evaluated from simulation time, and MUST continue moving while the player is aiming.

#### Scenario: Moving bodies keep moving while aiming
- **WHEN** the player is adjusting position, angle, or shot charge on a stage with moving wells or a moving target
- **THEN** those wells and the target continue advancing along their motion paths every simulation step

#### Scenario: Identical initial state produces identical trajectories
- **WHEN** the same stage configuration, initial simulation phase, sniper position, aim angle, and launch power are simulated twice
- **THEN** the projectile positions and final outcome match identically across both runs
