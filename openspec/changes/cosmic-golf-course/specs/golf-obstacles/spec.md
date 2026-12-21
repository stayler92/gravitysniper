# Spec Delta

## Purpose

Defines deterministic physics, collision resolution, and scripted motion behavior for Cosmic Golf's six obstacle types (black holes, reflectors, white holes, accelerators, decelerators, and wormholes) and moving or static goals.

## ADDED Requirements

### Requirement: Black hole attractive gravity well with lethal core
A Black Hole SHALL exert softened inverse-square attractive gravitational acceleration toward its center (clamped by configured min/max acceleration bounds) and SHALL terminate any projectile whose swept path intersects its circular core.

#### Scenario: Projectile curves toward a black hole and terminates on core hit
- **WHEN** a projectile passes outside a black hole's core radius
- **THEN** its velocity accelerates toward the black hole center on every physics substep
- **AND** when a projectile's swept segment intersects the black hole's core radius, the shot terminates with outcome `.hit_well`

### Requirement: White hole repulsive field with lethal core
A White Hole SHALL exert softened inverse-square repulsive acceleration directly away from its center (using the same min/max magnitude clamping as black holes) and SHALL terminate any projectile whose swept path intersects its circular core.

#### Scenario: Projectile bends away from a white hole and terminates on direct core impact
- **WHEN** a projectile passes near a white hole outside its core radius
- **THEN** its velocity accelerates directly away from the white hole center on every physics substep
- **AND** when a high-speed projectile's swept segment intersects the white hole's core radius, the shot terminates with outcome `.hit_well`

### Requirement: Flat angled reflectors with elastic reflection
A Reflector SHALL be modeled as a flat angled mirror surface that elastically reflects an incoming projectile's velocity across the surface normal (`v' = v - 2(v·n)n`) without destroying the projectile, continuing flight for the remainder of the simulation substep.

#### Scenario: Projectile bounces elastically off an angled reflector
- **WHEN** a projectile's swept segment intersects an angled reflector panel
- **THEN** the projectile reflects across the reflector's surface normal preserving speed magnitude, emits a `.reflected` render event at the contact point, and continues flying in the same tick without losing its active shot

#### Scenario: Earliest-t resolution across reflectors and lethal colliders
- **WHEN** a fast projectile's substep segment crosses both a reflector and a lethal obstacle behind it
- **THEN** the reflector hit at the smaller swept `t` resolves first and bounces the projectile away so it does not tunnel into or falsely hit the occluded obstacle

### Requirement: Accelerator scalar boost zones
An Accelerator SHALL define a spatial zone that continuously increases a projectile's speed while the projectile travels inside the zone, strictly maintaining the projectile's current travel direction and clamping speed to a safe upper bound.

#### Scenario: Projectile speeds up along its heading inside an accelerator zone
- **WHEN** a projectile travels through an accelerator zone with nonzero velocity
- **THEN** its speed magnitude increases continuously over the substeps spent inside the zone while its velocity unit direction is preserved (modulo any simultaneous gravity field), clamped at or below the maximum projectile speed

### Requirement: Decelerator scalar drag zones
A Decelerator SHALL define a spatial zone that continuously reduces a projectile's speed while the projectile travels inside the zone, strictly maintaining the projectile's current travel direction and clamping speed above a safe non-zero floor so projectiles never reverse direction from drag.

#### Scenario: Projectile slows down inside a decelerator zone and curves more sharply downstream
- **WHEN** a projectile travels through a decelerator zone
- **THEN** its speed magnitude decreases continuously while maintaining its forward travel direction above the minimum drag floor, causing subsequent gravity wells to bend its trajectory more sharply than an un-slowed shot

### Requirement: Bidirectional wormhole pairs preserving velocity
A Wormhole Pair SHALL consist of two linked circular portals (`A` and `B`) that bidirectionally teleport an entering projectile from the entry portal to the paired exit portal while preserving its velocity vector, emitting a `.warped` render event, and preventing immediate re-entry ping-pong into the exit portal.

#### Scenario: Projectile enters portal A and exits portal B with preserved velocity
- **WHEN** a projectile's swept segment enters wormhole portal `A`
- **THEN** the projectile relocates to the exit rim of linked portal `B` with the exact same velocity vector `(vx, vy)`, records a clean break or continuity marker in its trail, emits a `.warped` render event, and does not immediately re-trigger portal `B` on the next substep

#### Scenario: Projectile can traverse the same wormhole pair in reverse after clearing the exit
- **WHEN** a projectile enters portal `B` (or clears portal `B`'s exit clearance margin and curves back into it)
- **THEN** it teleports cleanly to portal `A` preserving its velocity vector

### Requirement: Static and moving goals and obstacles
Each level's Goal and any obstacle entity SHALL support deterministic analytical scripted motion (`static`, `patrol`, `orbit`) evaluated from `stage_time`, continuing smoothly during aiming and projectile flight.

#### Scenario: Moving goal requires timing and resolves swept collision accurately
- **WHEN** a level configures a goal with a `patrol` or `orbit` motion path
- **THEN** the goal advances smoothly each tick while aiming and during projectile flight, and sinking the goal resolves accurately at the substep's analytical position
