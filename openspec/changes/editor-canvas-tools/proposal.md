# Proposal

## Why

Sizing a wall or reflector currently moves both ends, and arranging several obstacles requires repeated single-entity edits. Designers also cannot set where moving obstacles start or reuse an arrangement across holes in the editor.

## What Changes

- Draw rectangles and segments by dragging, stamp defaults by clicking, and resize from a fixed opposite side or endpoint. Support center, square, angle and grid modifiers.
- Separate Orbit radius and starting angle on canvas. Expose Orbit and Patrol start phase in degrees.
- Add full-containment marquee selection, group transforms and commands, selection feedback and a summary inspector with alignment.
- Add a session clipboard, pair-safe cross-level paste, nudging and keyboard tool selection.

## Capabilities

### New Capabilities

- `editor-canvas-tools` covers authoring geometry, motion starts and selected groups in the level editor.

### Modified Capabilities

None. Existing UI input and drag ownership requirements remain in force.

## Impact

**BREAKING** for internal callers using the single selected ID or unsigned edge handles. Migrate core, host, UI contracts, screens and tests together. Extend platform editor key polling. Preserve level JSON, axis-aligned collision geometry and simulation behavior. No new dependencies, workspace chrome, file operations or pack changes.
