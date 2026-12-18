# Spec Delta

## Purpose

Defines the streamlined solo sandbox firing loop with unlimited attempts, explicit pre-set shot power, single previous ghost trail, stage progression with replay, and simplified UI after removing ammo limits, 2-player Golf mode, and scoring.

## ADDED Requirements

### Requirement: Unlimited attempts without ammo or run-over failure
Solo play SHALL allow unlimited projectile attempts on every stage with no ammo pool, no ammo refills, and no run-over failure transition.

#### Scenario: Repeated misses never end the run
- **WHEN** the player fires and misses or aborts 20 consecutive shots on a stage
- **THEN** the stage remains in `.playing` and the sniper can continue firing without restriction

### Requirement: Pre-set persistent shot power with instant firing
The sniper SHALL maintain an explicit normalized shot power level (clamped between minimum and maximum launch speeds) adjusted continuously via dedicated decrease/increase controls (`power_down` and `power_up`, defaulting to `Q` and `E`) and fired immediately on pressing the `fire` control (defaulting to `Space`), persisting the chosen power across consecutive shots on the stage.

#### Scenario: Adjusting power updates preview and fires immediately on press
- **WHEN** the player holds `power_up` to raise power and then taps `fire`
- **THEN** the trajectory preview reflects the updated power while aiming, tapping `fire` spawns a projectile immediately at that launch speed without holding to charge, and the power setting remains unchanged for the next shot

#### Scenario: Power and fire bindings are rebindable
- **WHEN** the player opens the Controls screen
- **THEN** `power_down`, `power_up`, and `fire` appear as rebindable actions with conflict-swapping and reset-to-defaults support

### Requirement: Single previous ghost trail retention
The simulation SHALL retain at most 1 previous completed shot trail on the current stage (0 on `Blind` difficulty, 1 on `Cadet`, `Sniper`, and `Master`) so players can compare their latest adjustment against their previous arc without visual clutter.

#### Scenario: Latest shot replaces earlier ghost trail
- **WHEN** the player fires two consecutive shots on `Cadet` or `Sniper` difficulty that do not clear the stage
- **THEN** only the second shot's trajectory is stored as the active ghost trail

#### Scenario: Blind difficulty hides ghost trails
- **WHEN** the player plays on `Blind` difficulty and completes a shot
- **THEN** zero ghost trails are retained or rendered

### Requirement: Streamlined solo-only progression without 2-player mode or scoring
The game SHALL operate strictly as a single-player stage progression loop without 2-player Local Golf mode, turn handoffs, match scorecards, numeric scores, or star ratings, and SHALL offer both advancing to the next stage and replaying the current stage upon stage clear.

#### Scenario: Title and HUD omit mode picker, ammo, and score
- **WHEN** the UI renders the Title screen, active HUD, Pause overlay, and Stage Clear overlay
- **THEN** no 2-player Golf selector, ammo counter, or score display is shown, while HUD displays stage index, remaining objectives, shots taken, difficulty, aim angle, and pre-set power

#### Scenario: Stage Clear allows advancing or replaying the same stage
- **WHEN** all objectives on a stage are destroyed and the `.stage_clear` overlay appears
- **THEN** the player can either advance to `stage_index + 1` or replay the exact same seeded stage from its initial state
