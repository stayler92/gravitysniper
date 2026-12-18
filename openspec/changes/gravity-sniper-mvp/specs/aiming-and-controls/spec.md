# Spec Delta

## Purpose

Defines player sniper movement along the left vertical rail, angle adjustment, charge-and-release firing, difficulty-tiered trajectory assistance with ghost shot trails, and user-rebindable keyboard controls.

## ADDED Requirements

### Requirement: Sniper moves vertically along the left launch rail
The player MUST be able to move the sniper up and down along a fixed vertical rail on the left side of the playfield, clamped within configured top and bottom margins.

#### Scenario: Vertical rail movement stays in bounds
- **WHEN** the player holds the Move Up or Move Down control
- **THEN** the sniper moves smoothly along the left launch rail at the configured vertical speed
- **AND** its vertical position is clamped within the playable top and bottom margins

### Requirement: Player adjusts aim angle within firing limits
The player MUST be able to rotate the sniper's aim angle smoothly counter-clockwise and clockwise within forward-facing angular limits.

#### Scenario: Aim angle rotates and clamps
- **WHEN** the player holds the Aim Up/CCW or Aim Down/CW control
- **THEN** the aim angle rotates continuously in the corresponding direction
- **AND** the angle clamps to the configured minimum and maximum launch angles

### Requirement: Charge-and-release firing controls launch power
Holding the Fire/Charge control MUST charge launch power continuously between configured minimum and maximum speeds, and releasing it MUST launch a single projectile at the current sniper position, aim angle, and charged speed.

#### Scenario: Hold to charge and release to fire
- **WHEN** no projectile is in flight and the player holds the Fire/Charge control
- **THEN** the charge meter increases from minimum power toward maximum power (and smoothly oscillates back if held past maximum)
- **AND** releasing the Fire/Charge control spawns a projectile with velocity determined by the aim angle and charged speed

#### Scenario: Only one projectile may be in flight at a time
- **WHEN** a projectile is already active in flight and the player presses the Fire/Charge control
- **THEN** no second projectile is spawned until the active projectile resolves or is canceled

#### Scenario: Active shot can be aborted early
- **WHEN** a projectile is in flight and the player triggers the Abort Shot control
- **THEN** the active projectile is destroyed immediately and resolves as a miss so the player does not have to wait out a long orbit

### Requirement: Trajectory assistance scales by difficulty level
The system MUST provide selectable difficulty levels that control how much trajectory preview, ghost trail history, and gravity-field visual guidance are shown to the player.

#### Scenario: Cadet difficulty shows full live trajectory preview
- **WHEN** the active difficulty is Cadet
- **THEN** the aiming preview simulates the full trajectory forward using the exact same fixed-timestep physics and future moving-well positions up to impact, core hit, or arena exit
- **AND** up to 3 recent ghost shot trails and full gravity influence rings are displayed

#### Scenario: Sniper difficulty shows partial trajectory preview
- **WHEN** the active difficulty is Sniper
- **THEN** the aiming preview displays only the initial portion of the simulated trajectory (partial flight time)
- **AND** only the most recent ghost shot trail and subtle gravity rings are displayed

#### Scenario: Master difficulty shows muzzle vector only
- **WHEN** the active difficulty is Master
- **THEN** the aiming preview displays only a straight muzzle direction/power indicator with no gravitational curve prediction
- **AND** at most one faint ghost shot trail is displayed

#### Scenario: Blind difficulty removes curve and trail aids
- **WHEN** the active difficulty is Blind
- **THEN** no trajectory curve preview and no ghost shot trails are displayed
- **AND** only the sniper's aim indicator and minimal numeric/bar charge readout are shown

### Requirement: Ghost trails record resolved shots
When a projectile resolves as a miss on a difficulty that supports ghost trails, the system MUST preserve a sampled path of that shot on the current stage until overwritten by newer shots or cleared on stage change.

#### Scenario: Missed shot leaves a ghost trail
- **WHEN** a projectile misses the target on Cadet, Sniper, or Master difficulty
- **THEN** its flight path is stored in the stage's ghost trail ring buffer up to that difficulty's retention limit

### Requirement: Controls are rebindable with intuitive keyboard defaults
The system MUST map gameplay actions through a configurable keybinding table defaulting to `W` (Move Up), `S` (Move Down), `A` (Aim Up/CCW), `D` (Aim Down/CW), and `Space` (Charge/Fire), plus Pause (`Escape`), Abort Shot (`R`), and Confirm/Continue (`Enter`), and MUST allow players to rebind any action key or reset to defaults.

#### Scenario: Default keyboard controls work out of the box
- **WHEN** the game starts with default bindings
- **THEN** `W`/`S` moves the sniper vertically, `A`/`D` rotates the aim angle, and holding/releasing `Space` charges and fires a projectile

#### Scenario: Rebinding an action swaps conflicts cleanly
- **WHEN** the player selects an action in the Controls screen and presses a new valid key
- **THEN** that action uses the new key immediately for gameplay input
- **AND** if another gameplay action already held that key, the two bindings swap rather than leaving an action unbound

#### Scenario: Reset restores default bindings
- **WHEN** the player selects Reset Defaults in the Controls screen
- **THEN** all gameplay actions return to their default key assignments
