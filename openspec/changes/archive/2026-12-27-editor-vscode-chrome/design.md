# Design

## Context

The Edit root surrounds a shared PLAYFIELD_SLOT_ID with fixed panels. Its menu and browser are host overlays. The outliner slices twelve entities, while browser.zig already windows rows using logical height and original discovery indices. Inspector sliders share a DragTracker for coalesced undo. Desktop input reaches EditorScene.update and EditorHost.updateEdit separately from Clay event dispatch. The host handles Save and Tab before testing viewport containment.

## Goals / Non-Goals

**Goals**

Keep all authoring controls reachable, preserve exclusive input ownership and give the next Explorer change a replaceable sidebar body.

**Non-Goals**

No generic docking or shortcut engine, new scene, file tree, filesystem mutations beyond existing level commands, TextField, settings migration or changes to canvas editing algorithms.

## Decisions

### Keep layout local to the session

Add editor-gated EditorChromeState to UiShell alongside BrowserState. Start with Build and both sides visible, sections expanded. Store active view separately from visibility, collapse bits keyed by semantic section, independent scroll positions and transient menu ownership. Reset on editor session exit. The root clears transient popups on modal entry and Playtest, retaining Edit preferences. Keep the right reopen button in the toolbar when its header disappears. Let Clay grow the shared slot and use measured physical bounds for rendering and picking. Avoid a second width calculation.

Use browser-style visible row ranges for Explorer and Entities with stable IDs, clamped offsets and original indices. Consume the independent borrowed level list planned in campaign-manifest-decoupling. Show distinguishing paths, disable invalid entries and send typed open/refresh requests to the host. Keep existing modal routes available until editor-file-explorer replaces them. Avoid retaining borrowed paths across refresh. New Level uses the existing starter lifecycle without creating a file.

Give variable-height inspector content a clipped vertical viewport with measured content extent and clamped logical offset. Clip hit tests too. Route the wheel once to the hovered region, including at limits. Allow scrolling the Build contents if the palette alone exceeds available height. Keep header and inline toggle hit targets disjoint. Preserve the existing inspector drag finalizer when a section disappears. Consume editor-canvas-tools selection membership, counts and alignment commands directly.

### Resolve commands before canvas input

Use editor-local command IDs with menu label, hint and availability shared by toolbar and menus. Map physical chords in controls.zig to platform-neutral input. Resolve local visibility and focus in the UI session and route document commands through existing EditorEvent and host operations. Reuse canvas-tools command handling for both paths. Preserve Ctrl+Shift+Z as a redo alias and test exact modifiers before bare keys.

At desktop input collection, use retained popup ownership and last completed layout bounds to consume input before scene update. While open, block canvas presses, wheel, shortcuts and Tab. Consume Escape before existing overlay or gesture handling. Keep dismissal captured through release even if the popup closes on press. During layout draw a floating panel above suppressed underlying widgets, allowing only menu headings and rows. Dispatch enabled choices once, then close. External modals take priority. Respect existing drag ownership and never steal a live canvas release. Mirror this policy in debug input replay. Pointer blocking alone misses host shortcuts.

### Separate preview from edits

Reuse the slider track and exclusive UiShell drag owner with a compact layout, outside DragTracker. Publish the presence of any non-static motion via EditorView from the active document, including after undo or load. Disable all muted controls and stop playback when the last motion disappears. Scrub via set_preview_time, pausing on drag start for stable placement. Reset uses reset_preview_time. Preserve the core 60-second playback cycle. Above ten seconds pin the thumb at the end and display actual time until the next seek. This keeps the requested seek range without changing analytical preview timing.

### Draw semantic icons

Extend UiCustomPayload with icon ID and tint. Use UiShell.allocCustom and normalized paths mapped to scaled Clay bounds in drawClayCommands. Batch aligned strokes, filled triangles and rectangles through OrderedBatch under the current scissor. Scale once and snap thin edges to physical pixels. Reuse button hit regions and hover styling. Reserve room for solver actions, Playtest and preview first, ellipsize the filename and compact quick actions to icons before reducing the track to its shared minimum.

## Risks / Trade-offs

- The current checkout still exposes selected_id and pack-specific events. Integrate the two preceding changes first. Avoid temporary parallel selection or library contracts.
- UiShell has 96 custom payload slots. Bound list emission to visible rows and measure the busiest layout with other overlays. Adjust capacity only if required.
- Previous-frame geometry can become stale on resize. Clamp offsets after layout, invalidate stale hit bounds and verify dismissal and viewport changes across consecutive frames.
