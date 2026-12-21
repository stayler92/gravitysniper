# Spec Delta

## Purpose

Defines Cosmic Golf's universal, handicap-free aiming and tee rules: a predetermined locked launch location on the left boundary, trajectory and shot-strength control, a straight gravity-free aim ray that never reveals shot outcomes, and a single previous-shot ghost trail for calibration.

## ADDED Requirements

### Requirement: Predetermined locked tee within the left-side starting boundary
Each level SHALL place the player at a predetermined fixed launch position (`tee`) along the left-side boundary within the valid vertical starting range, and player input SHALL NOT move the player away from that starting location during play.

#### Scenario: Level loads at predetermined left-boundary tee
- **WHEN** any of the 10 shipped levels is loaded in Course Mode or Practice Mode
- **THEN** the player entity spawns at the level's configured `tee_y` along the left boundary (`x = SNIPER_RAIL_X`) within `[SNIPER_MIN_Y, SNIPER_MAX_Y]`

#### Scenario: Vertical movement input does not relocate the player
- **WHEN** movement inputs are active during `.playing`
- **THEN** the player's position remains fixed at the level's predetermined tee coordinates

### Requirement: Trajectory and persistent shot-strength control
The player SHALL be able to continuously adjust launch trajectory angle within the forward-facing aiming arc and continuously adjust shot strength (power) within normalized `[0.0, 1.0]` bounds, and both angle and shot strength SHALL persist across consecutive shots on the same hole to support fine dial-in adjustments.

#### Scenario: Adjusting aim angle and shot strength updates launch velocity
- **WHEN** the player adjusts aim angle and shot strength and fires a shot
- **THEN** the projectile spawns at the muzzle with velocity direction matching the chosen angle and speed mapped monotonically from shot strength

#### Scenario: Aim angle and shot strength persist after a missed shot
- **WHEN** a fired shot terminates without sinking the goal
- **THEN** the player's aim angle and shot strength remain at their previous values so the player can make incremental corrections on the next stroke

### Requirement: Straight gravity-free aim ray without outcome prediction
While aiming with no active projectile in flight, the simulation SHALL provide a straight, gravity-free aim ray originating at the muzzle along the current aim angle whose length scales strictly with shot strength, and SHALL NEVER display gravity deflection, reflector bounces, wormhole exits, or predicted final outcomes prior to firing.

#### Scenario: Aim ray ignores gravity wells and obstacles
- **WHEN** the player aims near black holes, white holes, reflectors, speed zones, wormholes, or the goal
- **THEN** the aim ray consists strictly of a straight 2-point segment from the muzzle along `aim_angle` whose length increases monotonically with `power`
- **AND** no predicted impact point, bounce path, or outcome classification is exposed to the player before firing

#### Scenario: Aim ray hides while a projectile is in flight
- **WHEN** the player fires a shot and the projectile is active
- **THEN** the aim ray is cleared until the projectile resolves

### Requirement: Single previous-shot ghost trail for calibration
After a shot finishes on the active hole, the simulation SHALL retain the trajectory trail of only the single most recent completed shot as a faint ghost trail until another shot finishes or the hole changes.

#### Scenario: Latest shot replaces previous ghost trail and resets on new hole
- **WHEN** the player fires and misses Shot 1 and then fires and misses Shot 2 on the same hole
- **THEN** only Shot 2's recorded flight path is retained as the ghost trail
- **AND** loading a new hole clears the ghost trail

### Requirement: Universal handicap-free ruleset
The game SHALL enforce one identical aiming and physics ruleset for all players with no difficulty tiers, no preview assists, no stroke handicaps, and no mid-run gravity-tuning cheats.

#### Scenario: No difficulty selector or handicap modifier affects gameplay
- **WHEN** a player starts a run in Course Mode or Practice Mode
- **THEN** gameplay uses the single fixed universal gravity physics and straight-ray aiming rules without selectable difficulty tiers or score handicaps
