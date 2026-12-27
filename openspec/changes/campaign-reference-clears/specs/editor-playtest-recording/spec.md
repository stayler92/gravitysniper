# Spec Delta

## Purpose

Defines Level Editor playtest shot recording, pre-save control-replay verification, and one-click persistence of verified reference clears into the active chapter pack's `reference_clears.json`.

## ADDED Requirements

### Requirement: Playtest committed-shot recording
While the Level Editor is in Playtest submode, `EditorHost` SHALL record each committed shot's physical launch angle (degrees), launch power, and release tick relative to the playtest hole start tick, and SHALL reset the recorded session whenever Playtest is entered, replayed, or exited.

#### Scenario: Clean single-shot and multi-shot clears capture exact committed poses
- **WHEN** the author commits one or more shots during Playtest and clears the hole (`.hole_clear`)
- **THEN** the recorded clear SHALL contain one entry per committed shot in chronological order, matching each shot's actual release angle, release power, and release tick relative to the start of the playtest attempt

#### Scenario: Replay or exit resets recorded session
- **WHEN** the author triggers Replay (`R` or `REPLAY`) or returns to Edit mode (`TAB` or `BACK TO EDIT`)
- **THEN** any recorded shots and abort flags from the prior playtest attempt SHALL be cleared immediately

#### Scenario: Aborted shots mark the playtest attempt unclean
- **WHEN** the author aborts an active or winding-up shot during Playtest before clearing the hole
- **THEN** the playtest recorder SHALL mark the attempt as containing an abort so it cannot be saved as a clean reference clear until replayed cleanly

### Requirement: Pre-save verification from the default hole starting pose
Before writing a recorded playtest clear to disk, `EditorHost` SHALL verify the candidate clear on a fresh headless `Game` starting from the hole's default pose (`aim_angle = 0.0`, `power = DEFAULT_POWER`, `stage_time = 0.0`) using the control-invariant `SimInput` replay driver, omitting `release_tick` for static holes and preserving `release_tick` for holes with moving entities.

#### Scenario: Valid under-par clear verifies and saves atomically
- **WHEN** the author saves a clean, under-par (`strokes < par`) playtest clear for a level belonging to a saved chapter pack with no unsaved level edits
- **THEN** `EditorHost` SHALL verify the clear via the `SimInput` replay driver, update only that level's `id` entry in the pack's `reference_clears.json` via atomic write while preserving all other holes' entries, mark the clear as saved for the current attempt, and report success in the editor status bar

#### Scenario: Pinned-pose timing mismatch is caught before saving
- **WHEN** the author clears a moving hole in Playtest after starting from a pinned test-shot pose such that real controls from `(0.0, DEFAULT_POWER)` cannot reach Shot 1 before its recorded `release_tick`
- **THEN** pre-save verification SHALL fail without modifying `reference_clears.json` and SHALL report an actionable error in the editor status bar

#### Scenario: Unsaved edits, loose levels, over-par clears, or aborted runs are rejected cleanly
- **WHEN** the author attempts to save a reference clear while the level has unsaved edits, does not belong to a saved chapter pack, cleared at or above par (`strokes >= par`), or included an aborted shot
- **THEN** `EditorHost` SHALL refuse the write without modifying disk and SHALL surface the specific reason in the editor status bar

### Requirement: Playtest toolbar UI integration
The Playtest toolbar SHALL present a `SAVE CLEAR` action once a playtest hole is cleared, communicating save eligibility and saved state strictly through read-only `EditorView` fields and emitting a typed `EditorEvent.save_reference_clear` intent without mutating simulation or storage state from UI code.

#### Scenario: Save action appears on hole clear and reflects saved state
- **WHEN** a playtest attempt reaches `.hole_clear` for a saved chapter pack level
- **THEN** the Playtest toolbar SHALL display a `SAVE CLEAR` button (or `SAVED` indicator once persisted for that attempt) and clicking it SHALL emit `EditorEvent.save_reference_clear`

#### Scenario: Editor-disabled builds omit all playtest recording code
- **WHEN** the project is compiled with `-Denable_editor=false`
- **THEN** playtest recording state, UI controls, and editor save handlers SHALL remain compiled out alongside `EditorHost`
