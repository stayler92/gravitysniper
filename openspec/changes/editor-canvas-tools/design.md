# Design

## Context

The headless Editor owns a Level, Camera and snapshot History. ActiveDrag currently mutates one entity, placement occurs on press and HandleSet silently stops at eight entries. EditorHost caches gizmos by selected_id and tracks cursor movement only in placement mode. MotionSpec.evalPos uses an anchor plus a time-dependent offset. The JSON codec, level adapter and MotionPath already preserve phase in radians.

## Goals / Non-Goals

**Goals**

Make press, preview, release and undo agree across zoom, snap settings, nonzero preview times and mixed selections. Keep authoring state in pure Zig and reuse the existing editor input and history boundaries.

**Non-Goals**

No src/sim/ edits, rotated wall or zone physics, file migration, OS clipboard, new input subsystem, workspace redesign, scrubber changes or file explorer.

## Decisions

### Gesture ownership and geometry

Extend ActiveDrag with pending draw, marquee and group move states. Prioritize existing pan gestures, then single-selection handles, topmost body and empty space in Select. Capture screen press and world geometry, freeze preview evaluation during manipulation and resume afterwards. Use a proposed four-screen-pixel threshold independent of zoom. Latch crossing, sample modifiers live and process the release position even outside the viewport. Escape discards transient previews or rolls back a live History transaction. Prevent competing commands during capture.

Derive the drawing shape from EntityKindDef. For a circle default allowing rect (both speed zones), propose click for the existing circle and drag for a rectangle. This preserves schema defaults and avoids another palette mode. Other non-drawable kinds keep immediate placement. Share one geometry calculation between the ghost and commit, with a single insertion on release via existing spawn logic.

Replace rect_edge_x/y with signed sides. Use original local axes and a fixed opposite point. Snap the moving world point via Camera, project onto active axes, clamp half sizes via clampShape, then reconstruct the midpoint from the fixed point and constrained dimensions. Prevent resize inversion at minimum size. New draws support every quadrant. Shift uses the larger corner extent or the active edge dimension, expanding the perpendicular dimension equally about its center. Ctrl keeps the original center (press for draw). For segments preserve start-to-end ordering and thickness, derive rot with atan2 and half_length from distance, quantizing direction with Shift. Keep the previous direction at zero distance. Apply Alt to grid only. Convert evaluated center back to pos by subtracting the captured motion offset. Limit the gesture to feasible anchor positions under clampPosForKind, retaining the last valid geometry if constraints conflict. Avoid independent center clamping that would move the pin.

### Motion controls

Reserve at least ten handles for eight sides/corners plus radius and phase. Keep orbit_radius opposite the evaluated body, snapping scalar distance. Compute the phase stem along (cos phase, sin phase) from the t=0 body boundary with a short screen-space extension. Use shared handle coordinates for drawing and picking, separating overlapping targets at small radii or zoom. Drag from the orbit anchor using raw atan2, then snap angle only. Ignore a zero vector. Keep radius, angular velocity and anchor fixed.

Add a typed Start Phase event for both motion variants. Display normalized degrees, allow 360 as equivalent to zero and convert once to radians in inspector_events.zig. Preserve other fields through setSelectedMotion and reuse DragTracker.noteSlider and inspector_drag_state. Patrol remains sinusoidal. A 90° start is the positive turnaround.

### Selection and transforms

Use an Editor-owned ordered set of unique EntityIds with last-added primary and deterministic fallback. An ordered list suffices at level sizes here. Expose a borrowed const ID slice in EditorView. Derive singleton access only at length one. Reconcile IDs after undo/redo and clear on level replacement. Keep selection outside Level history and dirty state. Capture the initial set for additive marquee and cancellation. Defer plain click collapse on an already selected member until release so dragging preserves the group.

Share evaluated axis-aligned bounds across marquee, alignment and group outline. Use point position, circle radius, transformed rect corners or segment endpoints expanded by physical half-thickness, excluding pick padding and motion paths. Align against the original union edges or midlines. Translate anchors by evaluated displacement. For moves snap only the grabbed anchor and intersect permissible delta intervals across free axes. Locked coordinates stay fixed and restricted ranges still constrain shared movement. Alignment clamps individual targets. Recompute from press data to avoid incremental drift.

Replace single-ID GizmoCacheKey tracking with selection and gesture revisions including marquee coordinates, draw modifiers and placement kind. Do not bump document revision for transient visuals. Route physical keys through pollEditorInput, EditorInput, EditorHost.updateEdit and CanvasInput. Keep UI read-only through EditorView and EditorEvent. Gate shortcuts in edit mode outside modal, text and widget capture. Distinguish Ctrl+X from X and Ctrl+V from V.

### Atomic edits and clipboard lifetime

Plan batches in document order. Expand pair_link_role once per reciprocal pair for structural commands only. Reject malformed pairs as units. Reserve min_count survivors for deletion and max_count capacity for insertion. Stage only removable units for cut so protected entities stay in place. Copy may include protected entities. Use Entity.clone for owned strings, properties, motion and links. Keep clipboard and successful paste count on Editor outside replaceLevelClean and History. Release on replacement or deinit. Duplicate uses temporary input and one offset without changing clipboard state.

Allocate fresh destination IDs for all accepted units before rewriting links. Drop external optional links and skip units with unresolved required targets. Never bind by coincidental numeric ID across documents. Apply offsets from originals and clamp each via destination constraints. Select inserted IDs. Advance paste count only after success and reset on new clipboard content. Use a single History transaction per mutation with rollback and staged cleanup on allocation failure. Publish a cut snapshot only after commit. Empty operations preserve undo, redo and dirty state.

## Risks / Trade-offs

- Schema counts are per kind. Gravity Sniper also shares well and speed-zone capacities across kinds. Keep game-specific aggregate checks at the host/adapter boundary, preflight insertions against remaining shared capacity and retain existing validation.
- Snapshot history and deep copies cost memory. Clone only on command or transaction start and test allocator failures and repeated load cycles.
- Migrate all single-ID consumers including palette, browser fixtures and host tests together. Existing files need no migration. Reverting editor changes leaves authored geometry and phases readable.
