# Spec Delta

## MODIFIED Requirements

### Requirement: Fixed-timestep alpha interpolation in RenderSystem
`RenderSystem` SHALL use `RenderCtx.alpha` during `.playing` to populate `RenderSnapshot` with sub-tick interpolated world positions for moving gravity wells, targets, moving blocks, sniper, and active projectile (and interpolated sniper aim angle), while preserving exact uninterpolated state when paused or on non-playing screens.

#### Scenario: Sub-tick interpolation during active play
- **WHEN** `RenderSchedule` runs with `alpha = 0.5` while `phase == .playing` and a moving well, moving block, or projectile is advancing
- **THEN** the emitted `RenderSnapshot` positions lie between the previous tick state and the next tick state rather than snapping only to whole ticks

#### Scenario: No interpolation drift while paused
- **WHEN** `phase == .paused` and `RenderSchedule` runs with any `alpha`
- **THEN** `RenderSnapshot` positions remain frozen at the paused tick state

### Requirement: Gravity Sniper render schema and pass pipeline parity
The application SHALL render the entire frame through a `zrend.Pipeline` (`WorldPass`, `VfxPass`, `ClayUiPass`) rendering the full playfield (arena backdrop/border, warped gravity grid, sniper rail, ghost trail, gravity wells, multiple pulsing targets, static and moving destructible blocks with visual health indicators, difficulty-scaled preview arc, sniper turret with pre-set power gauge, active projectile and trail) and all Clay UI screens.

#### Scenario: Warped grid and world primitives batch collapse
- **WHEN** `WorldPass` renders a stage containing gravity wells, destructible blocks, multiple targets, ghost trail, sniper, and preview arc
- **THEN** the entire warped gravity grid and untextured world geometry collapse into minimal sorted mesh batches rather than thousands of per-primitive backend draw calls

#### Scenario: Destructible blocks convey remaining health visually
- **WHEN** `WorldPass` renders destructible blocks with differing current and maximum health values
- **THEN** each block draws its bounding rectangle with visual fill, border, or health pips reflecting its remaining health ratio

#### Scenario: Playfield fits Clay playfield slot with uniform aspect ratio
- **WHEN** Clay lays out the window at any supported aspect ratio (standard, ultrawide, or compact)
- **THEN** `WorldPass` renders the `1200 x 720` playfield uniformly fitted and centered inside Clay's `playfield_slot` without stretching circles or overlapping HUD bars

### Requirement: Renderer-owned cosmetic VFX and sprite animation
The game rendering layer SHALL own a `VfxState` stepped by real display `frame_dt` that consumes `RenderSnapshot` events and plays cosmetic effects (such as muzzle flash, target/well/block impact bursts and rings, block shatter particles, sprite-sheet clips, and subtle screen shake) continuously across simulation phase transitions.

#### Scenario: Impact VFX continues during stage clear overlay
- **WHEN** a projectile hits the final objective target and simulation phase transitions immediately from `.playing` to `.stage_clear`
- **THEN** `VfxState` spawns the impact effect from the `.impact` event and advances it smoothly across subsequent frames while the `.stage_clear` overlay is displayed

#### Scenario: Block damage and block destruction emit distinct impact VFX
- **WHEN** a projectile damages a block versus destroys a block at 0 HP
- **THEN** `VfxState` consumes the corresponding impact event and spawns distinct visual feedback (sparks/ring on damage, larger shatter burst and stronger shake on destruction)
