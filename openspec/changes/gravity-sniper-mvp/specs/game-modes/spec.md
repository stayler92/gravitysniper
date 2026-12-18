# Spec Delta

## Purpose

Defines the playable run and match modes for Gravity Sniper: Solo Infinite progression with a shared ammo bank and 2-Player Local Golf hot-seat competition across identical seeded holes.

## ADDED Requirements

### Requirement: Solo Infinite mode progresses endlessly using a shared ammo bank
In Solo Infinite mode, the player MUST start with a configured shared ammo reserve, consume 1 ammo per fired shot, and advance infinitely through escalating procedural stages on each target hit while receiving ammo refills on stage clear.

#### Scenario: Firing consumes shared ammo
- **WHEN** the player launches a projectile in Solo Infinite mode
- **THEN** the shared ammo count decreases by 1

#### Scenario: Clearing a stage refills ammo and advances stage
- **WHEN** the player hits the target in Solo Infinite mode
- **THEN** the stage clears and awards a score increment plus an ammo refill (with a larger refill bonus for a first-shot clear, clamped to the maximum ammo cap)
- **AND** advancing loads the next procedural stage (`stage + 1`)

#### Scenario: Running out of ammo ends the solo run
- **WHEN** a projectile resolves as a miss and the player has 0 ammo remaining in Solo Infinite mode
- **THEN** the run transitions to the Run Over state displaying final stage reached, total score, shots fired, and the run seed

### Requirement: Two-Player Local Golf mode runs hot-seat stroke competition on shared seeded holes
In 2-Player Local Golf mode, two local players MUST take turns playing the exact same seeded procedural holes over a configured hole count (default 9 holes), counting strokes per hole with lowest total strokes winning.

#### Scenario: Both players face identical stage geometry and initial motion phase
- **WHEN** Player 1 completes a hole in 2-Player Local Golf mode and play hands off to Player 2
- **THEN** the system displays a turn handoff state before Player 2 shoots
- **AND** Player 2 plays the exact same procedural hole seed with well and target motion reset to the same initial simulation time

#### Scenario: Stroke cap prevents infinite stalls on a hole
- **WHEN** a player reaches the configured per-hole maximum stroke limit without hitting the target in 2-Player Local Golf mode
- **THEN** the player's hole score is recorded as the maximum stroke penalty and the turn ends cleanly

#### Scenario: Hole and match scorecards determine the winner
- **WHEN** both players complete a hole in 2-Player Local Golf mode
- **THEN** the hole summary shows each player's strokes for that hole and cumulative match total
- **AND** after the final hole, the match summary declares the player with fewer total strokes as the winner (or declares a tie if equal)

### Requirement: Game phase state machine governs lifecycle transitions cleanly
The simulation MUST manage explicit high-level phases (Title, Playing, Stage Clear / Turn Handoff, Paused, Controls, and Run Over / Match Complete) so pausing halts simulation time and restarting cleanly resets run state.

#### Scenario: Pausing freezes moving wells, targets, and projectiles
- **WHEN** the player toggles Pause during active gameplay
- **THEN** simulation ticks stop advancing well motion, target motion, charge timers, and projectile flight until resumed

#### Scenario: Restarting begins a fresh run or match
- **WHEN** the player selects Restart from Pause or Run Over / Match Complete
- **THEN** ammo or stroke scorecards reset to initial values, a fresh seed is selected, and Stage 1 / Hole 1 begins immediately
