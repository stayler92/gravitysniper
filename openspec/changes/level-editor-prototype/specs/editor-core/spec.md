# Spec Delta

## Purpose

Provides a headless, renderer-agnostic 2D level editor engine managing document state, coalesced undo/redo, direct canvas manipulation, camera viewport controls, motion time scrubbing, generic gizmo emission, and host overlay hooks.

## ADDED Requirements

### Requirement: Document lifecycle and dirty tracking
The editor core SHALL maintain an active level document with monotonic entity ID allocation, dirty state tracking relative to the last saved checkpoint, and explicit operations to create a new level, load a parsed document, and mark the document clean after saving.

#### Scenario: Track unsaved edits accurately
- **WHEN** an entity is added, moved, modified, or deleted after loading or saving a document
- **THEN** the editor marks the document as dirty and allocates strictly increasing unique entity IDs for new entities

#### Scenario: Clear dirty flag on save confirmation
- **WHEN** the host marks the active document as saved
- **THEN** the dirty indicator clears until the next mutating action occurs

### Requirement: Coalesced undo and redo history
The editor core SHALL support multi-step undo and redo for all document mutations, coalescing continuous pointer drag or slider gestures into a single history entry and discarding any redo branch when a new edit is committed after an undo.

#### Scenario: Continuous drag coalesces into one undo step
- **WHEN** a user drags an entity across multiple frames and then triggers Undo once
- **THEN** the entity returns to its pre-drag position in a single undo operation

#### Scenario: Redo replays undone mutation until superseded
- **WHEN** a user performs Undo followed by Redo
- **THEN** the undone state is restored, whereas performing a new mutation after Undo clears the redo stack

### Requirement: Smart Select and direct geometry handles
The editor core SHALL operate in a default Smart Select mode where clicking selects an entity, dragging the body moves its anchor, and dragging shape-specific handles directly edits geometry (`circle` radius, `rect` half-extents, and `segment` endpoints adjusting both length and rotation).

#### Scenario: Resize a circle via its rim handle
- **WHEN** a `circle` entity is selected and the user drags its radius handle
- **THEN** the circle's radius updates smoothly while clamping to the schema's minimum radius

#### Scenario: Rotate and resize a segment via an endpoint handle
- **WHEN** a `segment` entity is selected and the user drags either endpoint handle
- **THEN** both `half_length` and `rot` update to place that endpoint at the cursor position

#### Scenario: Respect schema axis locks during movement
- **WHEN** the user drags an entity whose schema locks an axis (such as a fixed-`x` tee)
- **THEN** movement applies only along the unlocked axis and clamps to schema bounds

### Requirement: Entity placement and paired link creation
The editor core SHALL support picking an entity kind from the schema palette to place new instances on click (with cursor ghost preview and cancel back to Smart Select), and SHALL automatically link paired entities when a schema kind declares a bidirectional pair rule.

#### Scenario: Place a single entity from palette and cancel
- **WHEN** the user selects an entity kind from the palette, left-clicks the canvas, and then right-clicks or presses Escape
- **THEN** a new entity with schema defaults is created at the snapped click position and the tool returns to Smart Select

#### Scenario: Place a paired entity kind
- **WHEN** the user places an entity kind declared as a bidirectional pair (such as a wormhole)
- **THEN** both endpoints are created with valid mutual `links` so no dangling unpaired portal is produced

### Requirement: Analytical motion handles and time scrubbing
The editor core SHALL maintain a preview time `t` with Play/Pause, scrub, and Reset-to-zero controls, display motion path handles for `patrol` and `orbit` entities, and allow editing an entity's anchor at any `t` by applying pointer deltas to its anchor while displaying a `t = 0` anchor ghost.

#### Scenario: Scrub motion preview time without mutating document
- **WHEN** the user plays or scrubs preview time `t`
- **THEN** moving entities evaluate at time `t` for hit-testing and gizmo display while the document remains clean (not dirty)

#### Scenario: Drag entity while paused at non-zero time
- **WHEN** preview time `t > 0` and the user drags a moving entity by `(dx, dy)`
- **THEN** the entity's underlying `pos` anchor shifts by `(dx, dy)` so its position at time `t` follows the cursor exactly

### Requirement: Viewport camera and grid snapping
The editor core SHALL convert between canvas screen coordinates and 2D world coordinates with zoom, pan, fit-to-bounds reset, and configurable grid snapping (with a temporary modifier bypass).

#### Scenario: Cursor-centered zoom and reset to bounds
- **WHEN** the user scrolls the mouse wheel over a world point and later triggers Reset View
- **THEN** zooming keeps the world point under the cursor stationary and Reset View restores the full level bounds fitted inside the canvas slot

#### Scenario: Grid snap and bypass modifier
- **WHEN** grid snap is enabled with spacing `S` and an entity is moved without the bypass modifier
- **THEN** the entity's anchor snaps to multiples of `S`, and holding the bypass modifier allows unsnapped placement

### Requirement: Renderer-agnostic gizmo output and host preview hook
The editor core SHALL emit a backend-agnostic list of 2D gizmo draw primitives (selection outlines, handles, link curves, motion paths, grid lines, placement ghosts) and SHALL expose a host preview-overlay callback point so games can inject domain-specific visuals into the canvas.

#### Scenario: Emit generic gizmo primitives for selected entity
- **WHEN** an entity with a `motion` path or `links` is selected and the editor produces its frame overlay
- **THEN** the emitted primitive list includes the entity's selection ring, active transform handles, motion trajectory ghost, and link connector without referencing any rendering backend
