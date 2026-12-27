# Tasks

## 1. Selection and evaluated geometry

- [ ] 1.1 Replace selected_id in src/zlevel_editor/core/editor.zig with ordered selection and primary access. Migrate host, EditorView, palette, inspector, gizmos and test fixtures together. Verify singleton edits, primary removal, load/new reset and undo/redo reconciliation.
- [ ] 1.2 Share evaluated bounds for all Shape variants. Test rotated segments, circles, points and moving rectangles at zero and nonzero preview time.
- [ ] 1.3 Implement Select click, Shift toggle, additive and replacement marquee, member drag disambiguation and cancellation. Test reverse drags, exact enclosure, partial overlap and unchanged dirty state.
- [ ] 1.4 Update gizmos.zig and GizmoCacheKey for group outlines, marquee and singleton-only handles. Test membership changes with unchanged primary and cursor movement in Select mode.

## 2. Drawing and resizing

- [ ] 2.1 Expand HandleSet and migrate signed HandleKind sides, picking and drawing in handles.zig and gizmos.zig. Test all eight pins and both segment endpoints at varied preview times.
- [ ] 2.2 Implement shared constrained geometry from press data. Test Ctrl, Shift, Alt, combined modifiers, minimum and maximum sizes, anchor bounds, segment direction and thickness.
- [ ] 2.3 Add pending placement, live ghost and release commit to ActiveDrag and Editor.update. Test threshold at two zooms, all quadrants, circle-default zone clicks versus rectangular drags, release outside, Escape and one-step undo.
- [ ] 2.4 Verify legacy JSON and newly drawn shapes through existing format and adapter APIs. Confirm blocks and rectangular zones stay axis-aligned with no src/sim/ diff. Update TODOS.md items 2b/2c and record “Rotated Wall Blocks & Rectangular Speed Zones in `src/sim/`” as deferred work during implementation.

## 3. Motion starts

- [ ] 3.1 Add Orbit phase stem, hit target and angular drag independent of radius. Verify ten handles on an orbiting rectangle, nonzero preview, small radius, 15° snapping, free Alt and grid-off angles, and radius-only grid edits.
- [ ] 3.2 Add Start Phase sliders via src/ui/screens/editor/inspector.zig, src/ui/editor_contract.zig and src/editor/inspector_events.zig. Test both motion variants at 0°, 90° and 360°, uninterrupted slider capture, one undo and radians after JSON round-trip.
- [ ] 3.3 Compare evaluated starts with MotionPath.positionAt through existing adapter conversions for both motions. Close TODOS.md item 2e once parity passes.

## 4. Group operations and clipboard

- [ ] 4.1 Implement shared constrained translation and six alignments using original evaluated bounds. Test mixed Tee locks, boundary-limited movement, off-grid spacing, discrete nudges, drag rollback and one undo per alignment or move.
- [ ] 4.2 Plan structural batches using schema counts and reciprocal pair roles. Test minimum survivors, malformed and repeated pairs, partial capacity and host checks for shared well and zone limits.
- [ ] 4.3 Implement group delete and duplicate with fresh IDs and rewritten internal links. Test one undo/redo, selection of inserted entities, no-op history and allocation failure rollback.
- [ ] 4.4 Add deep Editor clipboard ownership and copy, cut and stepped paste. Test cross-load and new-level reuse, source destruction, ID collisions, cut undo, duplicate independence, offset reset, constraints and allocator cleanup.
- [ ] 4.5 Build Selection Summary with kind counts, Copy, Duplicate, Delete and six alignment buttons. Route EditorEvent through EditorHost. Test zero, one and many selections and verify UI only reads EditorView.

## 5. Input and integration

- [ ] 5.1 Map Ctrl+A/C/X/V, arrows with Alt, V and 1–9 through src/platform/controls.zig, src/ui/input.zig, src/editor/host.zig and src/zlevel_editor/core/input.zig. Verify schema order, missing slots, plain X, Ctrl+D, Delete, modal capture, playtest isolation and existing pan gestures.
- [ ] 5.2 Run zig build test and verify all suites pass. Smoke-test drawing, scrubbing, grouping, copying across holes, saving, reopening and undoing edits. Check the final diff excludes src/sim/, workspace chrome and file operations.
