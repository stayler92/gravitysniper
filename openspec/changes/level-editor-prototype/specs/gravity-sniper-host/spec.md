# Spec Delta

## Purpose

Integrates the generic level format and editor core into Gravity Sniper behind a compile-time switch, providing bidirectional level conversion, Clay workspace UI, live rendered playfield with gizmos, playtesting, live trajectory preview, and solvability verification.

## ADDED Requirements

### Requirement: Compile-time editor switch
Gravity Sniper SHALL expose a compile-time `-Denable_editor` build option that compiles in the in-game level editor when enabled and compiles out editor UI and editor-core code when disabled while retaining JSON level loading capability in all builds.

#### Scenario: Build with editor enabled
- **WHEN** Gravity Sniper is built with `-Denable_editor=true`
- **THEN** the application exposes an entry point into Level Editor mode from the Title screen and CLI flag

#### Scenario: Build with editor disabled
- **WHEN** Gravity Sniper is built with `-Denable_editor=false`
- **THEN** editor UI routes and editor state are omitted from the binary while JSON level loading remains available

### Requirement: Gravity Sniper schema and bidirectional HoleSpec conversion
Gravity Sniper SHALL register a declarative game schema covering its Tee, Black Hole, White Hole, Reflector, Accelerator, Decelerator, Wormhole, Block, and Target entities, and SHALL losslessly convert between a generic level document and a playable `HoleSpec`.

#### Scenario: Round-trip all 10 shipped holes through the generic level format
- **WHEN** each of the 10 shipped Gravity Sniper holes is converted into a generic level document, serialized to `.level.json`, parsed back, and converted back to a `HoleSpec`
- **THEN** all tee positions, par values, obstacle parameters, wormhole pairs, and motion paths match the original hole specifications

#### Scenario: Enforce Gravity Sniper structural limits during conversion
- **WHEN** a generic level document exceeds Gravity Sniper's per-hole entity capacities or lacks a tee or target
- **THEN** validation and conversion report actionable diagnostics rather than silently dropping entities or crashing

### Requirement: Interactive Clay editor workspace over live playfield
When in Level Editor mode, Gravity Sniper SHALL render the live playfield (warped spacetime grid, shaders, bloom, and entities) inside the Clay-reserved canvas slot with editor gizmos overlaid, surrounded by a top toolbar, left entity palette and outliner, right property inspector, and bottom status bar.

#### Scenario: Edit entity properties from the inspector
- **WHEN** an entity is selected on the canvas or in the outliner and the user adjusts its properties via sliders, steppers, or pickers in the inspector
- **THEN** the underlying generic level document updates immediately, the live rendered playfield reflects the change on the next frame, and the edit integrates with Undo/Redo

#### Scenario: Load an existing shipped hole as a starting template
- **WHEN** the user chooses a shipped hole from the editor toolbar to inspect or remix
- **THEN** the editor populates the document with that hole's converted entities and renders it live on the canvas

### Requirement: One-click Edit and Playtest toggle
The Gravity Sniper editor host SHALL allow toggling between Edit mode and live Playtest mode on the current unsaved document, firing real projectiles with standard gameplay controls and cleanly restoring Edit mode when exited.

#### Scenario: Playtest unsaved edits without losing editor state
- **WHEN** the user modifies a level in Edit mode, activates Playtest, fires one or more shots, and exits Playtest back to Edit mode
- **THEN** Playtest simulates the exact unsaved level layout and exiting Playtest restores the pre-playtest document, selection, and undo history intact

### Requirement: Live pinned test-shot trajectory preview
The Gravity Sniper editor host SHALL allow pinning a test-shot aim angle and launch power on the canvas and SHALL recompute and render the exact simulated gravity/reflector/wormhole trajectory in real time as entities are dragged or modified.

#### Scenario: Trajectory updates live while dragging a gravity well
- **WHEN** a test shot is pinned and the user drags a Black Hole or rotates a Reflector in Edit mode
- **THEN** the rendered trajectory curve updates smoothly each frame using the shared deterministic physics kernel and visually distinguishes hit outcomes

### Requirement: On-demand solvability verification
The Gravity Sniper editor host SHALL provide an on-demand solvability check action that searches for a deterministic winning shot on the current level and reports the result (including an option to pin the found winning shot) without blocking regular editing frames.

#### Scenario: Verify a solvable level and pin its winning shot
- **WHEN** the user triggers Check Solvable on a valid solvable hole
- **THEN** the editor reports that a deterministic winning shot was found (with bounce/warp summary) and offers to pin that shot's angle and power on the live preview overlay

#### Scenario: Report unsolvable layout clearly
- **WHEN** the user triggers Check Solvable on a hole blocked off with no reachable path to the target
- **THEN** the status bar reports that no winning shot was found without mutating the level document

### Requirement: Atomic local JSON level save and load
The Gravity Sniper editor host SHALL persist levels atomically to local `.level.json` files and reload saved `.level.json` files back into the editor with graceful error reporting when a file is missing or malformed.

#### Scenario: Save and reload a custom level
- **WHEN** the user saves an edited level to disk and later loads that `.level.json` file back into the editor
- **THEN** the file is written atomically, the dirty indicator clears on save, and reloading restores the exact entities, properties, links, and motion paths
