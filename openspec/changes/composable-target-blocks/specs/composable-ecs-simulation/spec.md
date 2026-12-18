# Spec Delta

## Purpose

Defines the orthogonal ECS component model and interacting single-responsibility simulation systems that drive motion, gravity physics, swept collisions, damage, projectile resolution, objective completion, and live-world trajectory previews without entity-type branching.

## ADDED Requirements

### Requirement: Orthogonal ECS entity composition
The simulation SHALL represent playfield entities through composable data components—including spatial position, velocity, scripted motion, collider shape (circle or axis-aligned rectangle), gravity source, health, objective marker, projectile state, and sniper state—so entity behaviors emerge from component presence rather than entity-kind switches.

#### Scenario: Destructible block composed from generic components
- **WHEN** a stage spawns a destructible cover block with health and an optional patrol path
- **THEN** the entity holds position, rectangle collider, health, and (when moving) scripted motion components, and receives motion, collision, and damage behavior automatically from the corresponding systems

#### Scenario: Multi-hit or moving objective emerges from component composition
- **WHEN** an objective target entity has health greater than 1 or carries a scripted motion component
- **THEN** the motion, collision, damage, and objective systems handle it uniformly without target-specific branching

### Requirement: Uniform scripted motion system
A single motion system SHALL advance stage time during active play and evaluate scripted motion paths (`static`, `patrol`, `orbit`) for every entity possessing both a position and a motion component, including gravity wells, targets, and moving blocks.

#### Scenario: Wells, targets, and moving blocks advance in lockstep
- **WHEN** the simulation steps forward during active play on a stage containing a moving gravity well, a moving block, and a moving target
- **THEN** every entity with a motion component updates its position analytically from `stage_time` in one uniform pass

#### Scenario: Motion freezes when paused
- **WHEN** the simulation phase is paused or stage clear
- **THEN** stage time does not advance and no moving well, block, or target changes position

### Requirement: Live-world swept physics and collision events
The projectile physics system SHALL integrate active projectiles across fixed-timestep substeps under all active gravity source entities and perform swept segment collisions against all active circle and rectangle colliders (evaluated analytically at substep time for moving entities), emitting structured hit events for downstream systems.

#### Scenario: Swept segment detects rectangle block impact accurately
- **WHEN** a high-speed projectile travels across a thin static or moving rectangle block within a single fixed tick
- **THEN** substepped swept segment-vs-box intersection detects the earliest hit point along the segment and emits a collision event referencing the projectile and the hit block entity

#### Scenario: Earliest collision wins along a substep segment
- **WHEN** a projectile's swept segment intersects a block positioned in front of an objective target during the same substep
- **THEN** the physics system resolves the collision against the closer front block rather than tunneling through to the target behind it

### Requirement: Generic health and damage resolution
A dedicated damage system SHALL process collision hit events and decrement the remaining health of any hit entity carrying a health component by 1, destroying the entity when its health reaches 0 and emitting destruction feedback.

#### Scenario: Block damaged without destruction
- **WHEN** a projectile hits a block with 3 remaining health
- **THEN** the block survives with 2 remaining health and remains collidable for subsequent shots

#### Scenario: Block or target destroyed at zero health
- **WHEN** a projectile hits a block or target with 1 remaining health
- **THEN** the entity's health reaches 0 and the entity is removed from the simulation world on the stage boundary

### Requirement: Projectile impact termination and single ghost trail
A dedicated projectile impact system SHALL destroy a projectile upon any solid collision, out-of-bounds exit, flight-time expiration, or manual abort, record the projectile's trajectory as the single active ghost trail when difficulty permits, and emit a render impact event at the termination coordinates.

#### Scenario: Bullet stops on block impact and records ghost trail
- **WHEN** a projectile collides with a destructible block
- **THEN** the projectile is destroyed at the impact point, its trail replaces the previous ghost trail, and an impact event is recorded for rendering and VFX

### Requirement: Objective-driven stage completion
A dedicated objective system SHALL evaluate remaining entities carrying the objective component after damage resolution and transition the stage to `.stage_clear` as soon as zero objective entities remain.

#### Scenario: Multi-target stage remains active until final objective is destroyed
- **WHEN** a stage starts with 2 objective targets and the player destroys only the first target
- **THEN** the stage remains in `.playing` with 1 objective remaining until the second target is also destroyed, at which point the phase transitions to `.stage_clear`

### Requirement: Live-world trajectory preview parity
The trajectory preview system SHALL simulate the sniper's current aim and pre-set power using the exact same gravity integrator and live ECS collider/motion entities as live projectile flight, updating immediately as blocks or targets are destroyed.

#### Scenario: Burrowing through a block opens the preview arc
- **WHEN** a destructible block blocking the trajectory preview is destroyed by a shot
- **THEN** the trajectory preview on the next aiming frame extends through the newly opened space and matches the subsequent live shot bit-for-bit
