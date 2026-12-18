# Spec Delta

## Purpose

Defines how gravitational wells and their combined force fields are rendered on the playfield using an overhead pseudo-3D warped background grid, depth-level shading, anchored lethal cores, and difficulty-independent visibility.

## ADDED Requirements

### Requirement: Background grid warps into overhead pseudo-3D gravity funnels
The playfield MUST replace static flat grid lines and concentric well influence rings with a subdivided background grid that sinks below the `z = 0` playfield plane according to additive gravitational potential from all active wells and projects onto the 2D arena from an overhead perspective camera centered above the playfield.

#### Scenario: Heavier well creates a deeper funnel than a lighter well
- **WHEN** a stage contains wells of different masses
- **THEN** grid vertices near a higher-mass well sink further below the playfield plane and exhibit greater perspective deflection than vertices at the same distance from a lower-mass well
- **AND** no concentric outer influence circles or soft circular field auras are drawn around the wells

#### Scenario: Overlapping wells form combined valleys and saddle points
- **WHEN** two or more gravity wells are near each other
- **THEN** the grid depth combines their gravitational potentials additively so the grid bends smoothly into a shared valley with a readable saddle region between the wells

#### Scenario: Moving wells deform the grid continuously in real time
- **WHEN** a gravity well moves along a patrol or orbit path during aiming or projectile flight
- **THEN** the background grid smoothly updates its funnel position and perspective deformation every frame to track the well's live position

#### Scenario: Grid remains pinned cleanly inside the playfield border
- **WHEN** any gravity wells are active anywhere in the gravity field zone
- **THEN** grid displacement smoothly tapers to zero at the arena boundaries so grid lines stay anchored flush against the outer playfield border without leaking outside the viewport

### Requirement: Warped grid shades depth levels for quick mass readability
The warped grid MUST shade line segments progressively according to local gravitational sink depth so flat space remains calm and unobtrusive while deeper funnel slopes stand out clearly at multiple visual intensity levels.

#### Scenario: Flat regions stay low-contrast while funnel walls brighten with depth
- **WHEN** rendering a playfield containing one or more gravity wells
- **THEN** flat grid regions far from wells render in dim low-contrast tones so active projectiles, trajectory previews, ghost trails, and targets remain prominent
- **AND** grid segments descending into gravity funnels progressively shift in brightness and hue with depth so players can judge relative well strength at a glance

### Requirement: Gravity well lethal cores remain anchored to exact 2D hitboxes
Each gravity well MUST continue to render its solid lethal core, accretion rim, and moving-well marker above the warped background grid at the well's exact 2D `z = 0` collision position and radius.

#### Scenario: Lethal core aligns with physics hitbox above the funnel mouth
- **WHEN** a gravity well is positioned anywhere in the arena (including off-center locations with visible 3D funnel parallax)
- **THEN** its solid lethal core circle and rim render on top of the warped grid at the exact 2D collision center and core radius
- **AND** moving wells retain their inner motion indicator marker

### Requirement: Warped gravity grid renders consistently across all difficulty levels
The system MUST render the full warped gravity grid identically on Cadet, Sniper, Master, and Blind difficulties rather than hiding or scaling field visualization by difficulty tier.

#### Scenario: High-difficulty modes preserve full spacetime grid readability
- **WHEN** the player selects Master or Blind difficulty
- **THEN** the playfield displays the exact same warped pseudo-3D gravity grid and depth shading as Cadet and Sniper difficulties
- **AND** difficulty descriptions in the UI describe trajectory preview, ghost trail, and HUD differences without referencing gravity field rings
