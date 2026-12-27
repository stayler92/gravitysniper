# editor-workspace Specification

## Purpose

Give level authors a session-scoped workspace with accessible editing commands, selection details and independent motion preview.

## Requirements

### Requirement: Edit workspace layout
Edit mode SHALL show a far-left 36–40 logical pixel Activity Bar with Explorer and Build icons. Both sidebars SHALL collapse independently, releasing their space to the playfield. Visibility, active view and accordion choices SHALL persist for the editor session without writing settings or document history.

#### Scenario: Switch or restore the left view
- **WHEN** the author clicks the visible active icon, then either icon
- **THEN** the left sidebar hides and reopens on the chosen view, and Ctrl+B toggles visibility without changing the chosen view

#### Scenario: Restore the inspector
- **WHEN** the author hides the inspector with its header icon or Ctrl+Alt+B
- **THEN** the left side stays unchanged and a visible reopen icon or Ctrl+Alt+B restores the inspector

### Requirement: Browsable authoring lists
Explorer SHALL offer a scrollable pack-free level list with path identification and valid level opening. Build SHALL provide independently collapsible PALETTE and ENTITIES (N) sections with the full entity count and scrollable access to every entity.

#### Scenario: Open by path
- **WHEN** the author scrolls to the second of two identically named levels and opens it
- **THEN** the level at that row's path opens and invalid rows cannot be opened

#### Scenario: Select beyond twelve rows
- **WHEN** the author wheels to the last of 50 entities and selects it
- **THEN** the matching entity is selected without camera zoom and shrinking the list clamps the scroll position

### Requirement: Selection-aware inspector
The right sidebar SHALL support vertical wheel scrolling and independent accordion headers. PINNED SHOT SHALL provide an inline ON/OFF control independent of expansion.

#### Scenario: Change selection
- **WHEN** selection changes from empty to one entity to several
- **THEN** LEVEL SETTINGS gives way to applicable TRANSFORM, SHAPE, PROPERTIES and MOTION sections, then SELECTION with total and per-kind counts, Copy, Duplicate, Delete and ALIGN with all six alignment actions

#### Scenario: Reach the final field
- **WHEN** the author scrolls an expanded inspector in a short window and toggles the pinned shot with its section closed
- **THEN** the last field is reachable, clipped fields cannot receive clicks, the camera stays fixed and the pinned section remains closed

### Requirement: Menu and shortcut parity
The Edit toolbar SHALL display File, Edit and View at the left, an active file or untitled label with dirty indication, and compact Grid, Snap and Fit controls. Floating menus SHALL show right-aligned hints for mapped commands. Keys and menu choices SHALL execute the same eligible action once. Undo and Redo SHALL live in Edit without separate toolbar buttons.

#### Scenario: File commands
- **WHEN** File opens
- **THEN** it offers New Level (Ctrl+N), Open / Focus Explorer (Ctrl+O), Save (Ctrl+S), Refresh Library and Exit to Title, and Open always reveals Explorer even when already active

#### Scenario: Edit commands
- **WHEN** Edit opens
- **THEN** it offers Undo (Ctrl+Z), Redo (Ctrl+Y), Cut (Ctrl+X), Copy (Ctrl+C), Paste (Ctrl+V), Duplicate (Ctrl+D), Select All (Ctrl+A) and Delete (Del), with unavailable commands disabled

#### Scenario: View commands
- **WHEN** View opens
- **THEN** it offers Toggle Left Sidebar (Ctrl+B), Toggle Right Sidebar (Ctrl+Alt+B), Toggle Grid (G), Toggle Snap (X) and Fit View (F)

#### Scenario: Modifier precedence
- **WHEN** Ctrl+X or Ctrl+V is pressed with the canvas available
- **THEN** Cut or Paste runs without toggling snap or switching to Select

### Requirement: Popup input ownership
An open menu SHALL occlude underlying controls and canvas input until selection or dismissal, respecting higher-priority modal and drag ownership.

#### Scenario: Switch and choose
- **WHEN** the author opens File, hovers Edit and clicks an enabled row over the canvas
- **THEN** Edit replaces File, the command executes once and the menu closes without starting a canvas gesture

#### Scenario: Dismiss safely
- **WHEN** the author presses Escape or clicks outside an open menu
- **THEN** the menu closes and the dismissal cannot trigger another action, including on release

### Requirement: Persistent motion controls
The Edit toolbar SHALL always reserve space for Play/Pause, a live 0–10 second scrubber, a one-decimal t=0.0s style readout and a reset-to-zero icon. LEVEL SETTINGS SHALL omit the former time slider. Preview operations SHALL leave dirty state and undo history unchanged.

#### Scenario: Scrub during selection
- **WHEN** a moving level is playing and the author drags the slider with an entity selected
- **THEN** playback pauses, the viewport and readout follow the drag live through both endpoints and Reset returns time to zero

#### Scenario: Static level
- **WHEN** the last moving entity is removed and then restored by undo
- **THEN** the controls dim and become inactive in place, then regain their active styling and function without shifting neighbors

### Requirement: Playtest workspace
The far-right Edit action SHALL be an accented play triangle with the hover hint "Playtest (Tab)" beside SOLVE? or CANCEL and PIN WIN when applicable.

#### Scenario: Round trip
- **WHEN** the author enters Playtest by icon or Tab
- **THEN** the Activity Bar and both sidebars disappear, the playfield expands, SAVE CLEAR retains its eligibility rules, REPLAY (R) and BACK TO EDIT (TAB) remain available and returning restores the prior Edit layout

### Requirement: Scalable workspace icons
Workspace icons SHALL use semantic vector geometry without new texture or font assets and remain sharp, tinted and clipped at supported UI scales.

#### Scenario: Scaled chrome
- **WHEN** the same workspace is rendered at default and fractional UI scales
- **THEN** icons remain aligned with their hit areas and respect clipping and overlay order
