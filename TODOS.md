# Gravity Sniper — TODOs

Tracked backlog of bugs and UX improvements split out for focused sessions.

## 1. Settings: Display Resolution & Cursor Alignment *(Complete)*

- [x] **1a. Windowed mode resolution resize:** Restore maximized windows, center before resizing, and reconcile the size accepted by the window manager.
- [x] **1b. Cursor alignment after resolution changes:** Use the actual framebuffer and current client pointer for UI and editor input, including Keep and Revert.

## 2. Level Editor Ergonomics

- [ ] **2a. Wormhole pair radius sync:** Editing the second wormhole's radius changes its gizmo/inspector without affecting the first wormhole or the simulated/rendered pair (`populateHoleSpec` reads only hole A's radius while `WormholePairSpec` has one shared `radius`). Decide between syncing paired shapes via schema (`pair_sync_shape`) vs. supporting independent `radius_a` / `radius_b`.
- [ ] **2b & 2c. Draw.io-style line/box manipulation for Reflectors & Walls:** Replace center-anchored half-length/half-extent resizing with opposite-endpoint / opposite-edge pinning and click-and-drag placement (keeping backward-compatible `.level.json` geometry). Decide whether Wall Blocks stay axis-aligned (box tool) or gain angle/line-tool support in `src/sim/`.
- [ ] **2d. Clarify `PLAY t` toolbar button:** The motion-preview toggle (`PLAY t` / `t=0.0s` / `0`) sits near `PLAYTEST` and looks cryptic—especially on static levels where it visibly does nothing. Rename/restyle or dim/hide when no moving entities exist.
- [ ] **2e. Orbit start position (phase) editing:** `MotionSpec.orbit` already has a `phase` field, but neither the inspector (`Orbit Radius` / `Angular Vel` only) nor the canvas handle (`orbit_radius`) lets you change where an orbiting object starts along its orbit. Add direct start-angle/position dragging on the orbit ring and/or a start-angle (`phase`) control in the inspector (and consider patrol `phase` too).

## 3. Engine Subsystems

Candidate reusable `z*` engine subsystems surfaced while evolving Gravity Sniper.

- [x] **3a. Scene Stack & Overlay Flow (`zscene`):** Implemented standalone pure-Zig `src/zscene/` (`Stack`, `Policy`, `CommandQueue`) and migrated Gravity Sniper (`src/scenes/`, `AppHost`/`AppServices`, pure `src/sim/` `RunPhase`, layered `UiShell`, opaque `FocusNavigator` scopes, `AudioSceneDirective`, `DesktopApp`, and `--debug-io`) onto the unified scene stack.
