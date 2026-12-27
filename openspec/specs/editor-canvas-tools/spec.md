# editor-canvas-tools Specification

## Purpose

Define how level authors draw, select, arrange and reuse obstacles while preserving valid level geometry and motion.

## Requirements

### Requirement: Direct drawing and pinned resizing
The editor SHALL expose NW, NE, SW, SE, N, S, E and W rectangle handles and both segment endpoints. Resizing SHALL pin the opposite corner, edge or endpoint by default, respect schema limits and preserve axis-aligned blocks and rectangular speed zones. Drawing SHALL preview constrained geometry and commit once on release using the existing level format.

#### Scenario: Resize at a scrubbed time
- **WHEN** the east edge moves 20 world units right within limits at a nonzero preview time
- **THEN** pos.x and half_w each increase by 10, the west edge stays fixed and motion is unchanged

#### Scenario: Move either reflector endpoint
- **WHEN** the author drags segment_start or segment_end
- **THEN** the other endpoint remains fixed as pos, rot and half_length change, preserving thickness and endpoint ordering

#### Scenario: Stamp or draw
- **WHEN** a placement gesture stays below four screen pixels
- **THEN** release stamps the schema default at the constrained press point, including a circle for a speed zone

#### Scenario: Draw backwards
- **WHEN** the author drags past threshold towards the upper left
- **THEN** a block or speed zone spans opposite corners and a reflector runs from press to release, subject to snapping and limits

#### Scenario: Combine modifiers
- **WHEN** Ctrl, Shift and Alt are held during drawing or resizing
- **THEN** Ctrl fixes the center, Shift constrains a square or a multiple of 45°, and Alt bypasses grid snapping independently

#### Scenario: Cancel a gesture
- **WHEN** Escape interrupts a draw or resize
- **THEN** the preview disappears and the prior document, dirty state and undo history are preserved

### Requirement: Independent motion start controls
The editor SHALL offer distinct Orbit radius and Start Phase handles and a 0°–360° Start Phase slider for Orbit and Patrol. Persisted phases SHALL remain radians.

#### Scenario: Adjust starting angle
- **WHEN** preview time is nonzero and the author drags the short outward stem beyond the entity rim at its time-zero position
- **THEN** only phase changes, in 15° increments with Grid Snap enabled and continuously with Alt or Grid Snap disabled

#### Scenario: Adjust radius
- **WHEN** the author drags Radius with Grid Snap enabled
- **THEN** only radius changes in grid steps unless Alt bypasses snapping, with both motion handles available alongside all eight rectangle handles

#### Scenario: Scrub phase in the inspector
- **WHEN** the author drags either motion's slider to 90° and releases
- **THEN** the preview reflects π/2 radians, save and reload preserve the start and one Undo restores the previous phase

### Requirement: Selection and canvas feedback
The editor SHALL maintain unique selected IDs and a primary member, highlight every member, and show subtle group bounds and a live marquee. Only a singleton SHALL expose resize and motion handles. Selection changes SHALL leave document history clean.

#### Scenario: Enclose moving entities
- **WHEN** the author drags from empty Select canvas in either direction
- **THEN** selection becomes exactly the entities whose full evaluated bounds lie inside or touch the marquee boundary, excluding partial intersections

#### Scenario: Extend or toggle
- **WHEN** Shift is held during a marquee or a body click
- **THEN** the marquee adds enclosed IDs and the click toggles just the hit ID, restoring singleton controls when one remains

#### Scenario: Change selection scope
- **WHEN** Ctrl+A selects the entire level and the author then clicks empty canvas without dragging
- **THEN** all entities are initially selected and the click clears selection

### Requirement: Group transforms and inspector
For multiple selected entities the inspector SHALL show N selected, per-kind counts, Copy, Duplicate, Delete and six alignment commands. Each move or alignment SHALL commit one undoable edit when changed, respecting anchor bounds and axis locks.

#### Scenario: Drag a selected member
- **WHEN** the author drags any member of a group containing a Tee
- **THEN** free coordinates translate by a common constrained delta, Tee X remains locked, and Undo restores all anchors together

#### Scenario: Align unequal shapes
- **WHEN** the author chooses Left, Center-X, Right, Top, Center-Y or Bottom
- **THEN** each evaluated bounding box aligns to the corresponding original group edge or midline as far as constraints allow, preserving the other axis

### Requirement: Safe structural commands
Delete, Duplicate, Cut and Paste SHALL process eligible selected or copied entities as one undo step per command, honoring minimum and maximum counts and treating linked pairs as indivisible. Copies SHALL preserve authored data and remap internal links to fresh IDs.

#### Scenario: Delete a mixed selection
- **WHEN** the selection contains the sole Tee, last target and one wormhole endpoint
- **THEN** Delete preserves both required entities and removes both wormhole endpoints, and Undo restores the reciprocal links

#### Scenario: Duplicate a pair
- **WHEN** both endpoints are selected and capacity permits duplication
- **THEN** exactly one new reciprocal pair is selected at a constrained (+32,+32) offset without replacing the clipboard

#### Scenario: Insufficient capacity
- **WHEN** a paste includes a Tee at its maximum, a pair with only one available slot and an eligible block
- **THEN** only the block is inserted and no half-pair or dangling link is created

### Requirement: Session clipboard
The headless Editor SHALL own deep clipboard snapshots across loadLevel and newLevel. Ctrl+C SHALL copy without changing history, Ctrl+X SHALL copy and remove eligible units, and Ctrl+V SHALL paste from the original snapshot with successive (+32,+32) steps constrained by destination bounds and locks.

#### Scenario: Reuse across holes
- **WHEN** one wormhole endpoint is copied, another hole is opened and the author pastes twice with room
- **THEN** each paste selects a distinct complete pair offset by (+32,+32) then (+64,+64) from the source, with no links to preexisting IDs

#### Scenario: Cut and undo
- **WHEN** the author cuts a removable group and undoes the cut
- **THEN** the group returns and the clipboard remains usable, with a new copy or cut restarting the offset sequence

#### Scenario: No eligible insertion
- **WHEN** the clipboard is empty or every unit exceeds capacity
- **THEN** paste leaves selection, history and the offset sequence unchanged

### Requirement: Editor keyboard routing
The editor SHALL support arrow nudging, V for Select and digits 1–9 for one-based schema palette order. Canvas shortcuts SHALL respect modal, playtest and widget ownership.

#### Scenario: Nudge a group
- **WHEN** an arrow is pressed with snap disabled
- **THEN** selected anchors move one configured grid step or one pixel with Alt, subject to group constraints and undoable per press

#### Scenario: Choose tools without shortcut collisions
- **WHEN** an author presses a palette digit, V, Ctrl+V or Ctrl+X
- **THEN** an available digit chooses its kind, a missing slot does nothing, V selects, Ctrl+V pastes without switching tools and Ctrl+X cuts without toggling snap
