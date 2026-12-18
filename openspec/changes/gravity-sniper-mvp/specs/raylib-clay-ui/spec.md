# Spec Delta

## Purpose

Defines the graphical playfield presentation, responsive HUD, menu and overlay screens, interactive keybinding editor, and window/viewport behavior for the desktop Gravity Sniper application.

## ADDED Requirements

### Requirement: Graphical playfield renders world entities scaled inside a responsive viewport slot
The application MUST render the gravity field—including sniper rail and cannon, gravity wells with size/strength indicators, moving targets, active projectile, difficulty-appropriate trajectory preview, and ghost trails—preserving world aspect ratio inside the layout's playfield viewport slot across window resizes.

#### Scenario: Window resize preserves world aspect ratio and HUD readability
- **WHEN** the user resizes the application window
- **THEN** the UI layout reflows cleanly around the playfield viewport slot
- **AND** the playfield world scales proportionally without distorting circular gravity wells or clipping the sniper rail or target lane

### Requirement: Title screen allows selecting mode, difficulty, and controls before play
When launching the application, the system MUST present a Title screen allowing the user to choose between Solo Infinite and 2-Player Local Golf, pick a difficulty level (Cadet, Sniper, Master, Blind), open the Controls screen, start play, or quit.

#### Scenario: Starting a match from the Title screen
- **WHEN** the user selects a mode and difficulty on the Title screen and clicks Start (or presses Confirm)
- **THEN** gameplay begins on Stage 1 / Hole 1 with the chosen mode and difficulty active

### Requirement: Gameplay HUD surfaces essential telemetry without obscuring the playfield
During active play, a dedicated HUD region MUST display current stage/hole number, active difficulty, ammo remaining (Solo Infinite) or active player and stroke count (2-Player Local Golf), current aim angle and charge power meter, and quick Pause and Controls buttons without overlapping the playable gravity field.

#### Scenario: Charge meter updates live while charging a shot
- **WHEN** the player holds the Charge/Fire key during gameplay
- **THEN** the HUD charge bar and on-sniper charge indicator smoothly reflect the current launch power ratio in real time

### Requirement: Controls screen allows viewing and rebinding keyboard actions interactively
The application MUST provide a Controls overlay accessible from both the Title and Pause screens that lists each gameplay action alongside its bound key, lets the user click an action to capture a new key press, cancels capture on Escape, and offers a Reset Defaults button.

#### Scenario: Interactive key capture updates displayed binding
- **WHEN** the user clicks a keybinding row in the Controls screen and presses a new key
- **THEN** the screen exits capture mode and displays the updated key label immediately

### Requirement: Pause, stage clear, turn handoff, and end-of-run overlays provide clear navigation
The UI MUST display dedicated, readable overlay cards for Pause (Resume, Controls, Restart, Title), Stage Clear / 2P Turn Handoff (next stage/player prompt), and Run Over / Match Complete (final stats or 2P golf scorecard, Play Again, Title).

#### Scenario: Turn handoff overlay pauses action between local golf players
- **WHEN** Player 1 finishes a hole in 2-Player Local Golf mode
- **THEN** a turn handoff overlay prompts Player 2 to take control before simulation resumes for Player 2's turn

#### Scenario: Mouse clicks on UI buttons trigger actions reliably
- **WHEN** the user hovers and clicks any interactive button in the HUD, menus, or overlays
- **THEN** the button provides visual hover feedback and dispatches its corresponding action on release without firing an unintended gameplay shot
