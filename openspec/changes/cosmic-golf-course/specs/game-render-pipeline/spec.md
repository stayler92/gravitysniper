# Spec Delta

## MODIFIED Requirements

### Requirement: Headless simulation RenderEvent ring buffer
The simulation SHALL record transient gameplay events (`shot_fired`, `reflected`, `warped`, `impact`, `stage_loaded`) with monotonically increasing sequence numbers into a fixed-capacity ring buffer exposed read-only on `RenderSnapshot`, without importing `zrend`, `raylib`, or `clay` into `src/sim/`.

#### Scenario: Shot fire and impact events delivered with exact coordinates
- **WHEN** the sniper fires a shot and the projectile collides with a goal or gravity well on a subsequent tick (destroying the projectile entity in that tick)
- **THEN** `RenderSnapshot` exposes both the `shot_fired` event and the `impact` event carrying the exact world-space impact position, `ShotOutcome`, and strictly increasing `seq` values

#### Scenario: Reflector bounce and wormhole warp events delivered with exact coordinates
- **WHEN** an active projectile reflects off a reflector and teleports through a wormhole before terminating
- **THEN** `RenderSnapshot` exposes `reflected` and `warped` events carrying exact world-space positions and strictly increasing `seq` values alongside `shot_fired` and `impact`

#### Scenario: Sequence-based idempotent consumption across variable frame rates
- **WHEN** the renderer processes multiple frames during which zero, one, or multiple fixed simulation ticks occur
- **THEN** tracking `last_seen_seq` consumes every simulation event exactly once without missing events during catch-up steps or duplicating events between ticks

### Requirement: Gravity Sniper render schema and pass pipeline parity
The application SHALL render the entire frame through a `zrend.Pipeline` (`WorldPass`, `VfxPass`, `ClayUiPass`) rendering the Cosmic Golf playfield (warped grid, fixed tee, ghost trail, all six obstacle types, static/moving goals, straight power-scaled aim ray, sniper turret, active projectile) and all Golf Clay UI screens.

#### Scenario: Warped grid and world primitives batch collapse
- **WHEN** `WorldPass` renders a hole containing black holes, white holes, reflectors, accelerator/decelerator zones, wormhole pairs, moving goals, ghost trail, and straight aim ray
- **THEN** the entire warped gravity grid and untextured world geometry collapse into minimal sorted mesh batches rather than thousands of per-primitive backend draw calls

#### Scenario: Playfield fits Clay playfield slot with uniform aspect ratio
- **WHEN** Clay lays out the window at any supported aspect ratio (standard, ultrawide, or compact)
- **THEN** `WorldPass` renders the `1200 x 720` playfield uniformly fitted and centered inside Clay's `playfield_slot` without stretching circles or overlapping HUD bars

### Requirement: Renderer-owned cosmetic VFX and sprite animation
The game rendering layer SHALL own a `VfxState` stepped by real display `frame_dt` that consumes `RenderSnapshot` events and plays cosmetic effects continuously across simulation phase transitions, including distinct feedback for `.shot_fired`, `.reflected`, `.warped`, and terminal `.impact` outcomes (`.hit_target`, `.hit_well`, `.hit_solid`).

#### Scenario: Impact VFX continues during stage clear overlay
- **WHEN** a projectile sinks the goal and simulation phase transitions immediately from `.playing` to `.hole_clear` or `.course_complete`
- **THEN** `VfxState` spawns the impact effect from the `.impact` event and advances it smoothly across subsequent frames while the scorecard overlay is displayed

#### Scenario: Indestructible solid hit emits neutral steel sparks rather than well absorption VFX
- **WHEN** `VfxState` consumes an `.impact` event with `outcome == .hit_solid`
- **THEN** it emits distinct neutral metallic impact sparks and ring feedback rather than purple well-absorption effects

#### Scenario: Reflector bounce and wormhole warp emit non-terminal feedback
- **WHEN** `VfxState` consumes a `.reflected` or `.warped` event during active projectile flight
- **THEN** it spawns distinct bounce-spark or portal-ripple effects at the event coordinates while the projectile remains in flight

### Requirement: Runtime GravityParams visual parity and indestructible solid rendering
`RenderSystem` SHALL populate `WellView.mass` with each well's truthful signed base mass (positive for black holes, negative for white holes), `WorldPass` and the warped grid SHALL derive funnel/dome deformation and softening from `RenderSnapshot.gravity`, and `BlockView` SHALL represent any indestructible solids with `hp = 0, max_hp = 0` so `WorldPass` renders armored styling without HP pips.

#### Scenario: Warped grid and well visuals respond live to full GravityParams
- **WHEN** `RenderSnapshot.gravity` changes `gravity_g`, `softening_radius`, or `mass_scale` away from defaults
- **THEN** warped grid vertex deformation depth and softening respond monotonically while default `GravityParams.defaults` produces the baseline funnel geometry

#### Scenario: Warped grid responds oppositely to black holes and white holes
- **WHEN** `RenderSnapshot` contains a positive-mass black hole and a negative-mass white hole
- **THEN** warped grid vertices pinch inward and sink toward the black hole while pushing outward and elevating away from the white hole

#### Scenario: Indestructible solid block renders without HP pips
- **WHEN** `RenderSnapshot` contains a `BlockView` with `max_hp == 0`
- **THEN** `WorldPass` draws the block with solid armored styling and emits zero HP pip circles
