# Tasks

## 1. Contracts and rendering

- [ ] 1.1 Verify editor-canvas-tools and campaign-manifest-decoupling have landed. Use their selection, command and flat library contracts in editor fixtures and host views.
- [ ] 1.2 Add editor-gated session state to UiShell, reset it on editor exit and expose motion availability through EditorView.
- [ ] 1.3 Add UiCustomPayload.icon with tint and UiIconId values play, pause, reset_time, chevron_right, chevron_down, explorer, build, sidebar_left, sidebar_right, grid, snap, fit, file, folder, folder_open, plus, refresh and collapse_all.
- [ ] 1.4 Implement OrderedBatch icon geometry in clay_pass.zig and icon buttons in editor widgets. Test every icon headlessly for scaled bounds, scissor order and payload capacity.

## 2. Workspace layout

- [ ] 2.1 Compose Activity Bar, switchable left view, independent inspector toggle and shared playfield slot. Restore Edit state after Playtest and test slot dimensions and picking.
- [ ] 2.2 Implement the flat Explorer body with windowed level rows, typed open and refresh routing. Test duplicate names, invalid files and list shrinkage.
- [ ] 2.3 Replace the twelve-row cap with scrollable ENTITIES (N) and collapsible PALETTE. Test first and last row identity and selection highlights.
- [ ] 2.4 Group inspector controls by applicability and selection count, including pinned header toggle, group operations and six alignments. Test scrolling, clipping, independent collapse and drag finalization at short heights.

## 3. Commands and toolbar

- [ ] 3.1 Wire File, Edit and View commands through input.zig, controls.zig, UI intents and host actions. Test shortcut parity, disabled actions, Ctrl+Alt+B versus Ctrl+B and canvas-tool modifiers.
- [ ] 3.2 Add floating menus, aligned hints, hover switching and input consumption across desktop and debug frames. Test outside press/release, Escape, modal priority, wheel, Tab and exclusive drag ownership.
- [ ] 3.3 Replace redundant toolbar buttons with file and dirty status, compact Grid/Snap/Fit, solver controls and accented Playtest with tooltip. Verify clear eligibility, replay and return shortcuts.
- [ ] 3.4 Move time seeking out of Level Settings. Implement compact preview playback, live seek, readout and reset. Test static and moving documents, undo, playback past ten seconds, selection changes and unchanged history.

## 4. Verification and closeout

- [ ] 4.1 Run zig build test and zig build test -Denable_editor=false. Resolve regressions in screen, host and rendering tests.
- [ ] 4.2 Smoke-test narrow and short windows, fractional UI scales, long paths, many entities and Edit/Playtest transitions. Check icon sharpness and no layout shift on static levels.
- [ ] 4.3 After verifying the static motion controls, check off item 2d in TODOS.md.
