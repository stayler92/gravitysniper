# Spec Delta

## Purpose

Integrates Gravity Sniper's headless simulation, playfield visuals, cosmetic VFX, and Clay UI onto `zrend`, replacing immediate-mode Raylib rendering while preserving strict headless boundaries and enabling full-pipeline headless tests.

## ADDED Requirements

### Requirement: Headless simulation RenderEvent ring buffer
The simulation SHALL record transient gameplay events (`shot_fired`, `impact`, `stage_loaded`) with monotonically increasing sequence numbers into a fixed-capacity ring buffer exposed read-only on `RenderSnapshot`, without importing `zrend`, `raylib`, or `clay` into `src/sim/`.

#### Scenario: Shot fire and impact events delivered with exact coordinates
- **WHEN** the sniper fires a shot and the projectile collides with a target or gravity well on a subsequent tick (destroying the projectile entity in that tick)
- **THEN** `RenderSnapshot` exposes both the `shot_fired` event and the `impact` event carrying the exact world-space impact position, `ShotOutcome`, and strictly increasing `seq` values

#### Scenario: Sequence-based idempotent consumption across variable frame rates
- **WHEN** the renderer processes multiple frames during which zero, one, or multiple fixed simulation ticks occur
- **THEN** tracking `last_seen_seq` consumes every simulation event exactly once without missing events during catch-up steps or duplicating events between ticks

### Requirement: Fixed-timestep alpha interpolation in RenderSystem
`RenderSystem` SHALL use `RenderCtx.alpha` during `.playing` to populate `RenderSnapshot` with sub-tick interpolated world positions for moving gravity wells, targets, sniper, and active projectile (and interpolated sniper aim angle), while preserving exact uninterpolated state when paused or on non-playing screens.

#### Scenario: Sub-tick interpolation during active play
- **WHEN** `RenderSchedule` runs with `alpha = 0.5` while `phase == .playing` and a moving well or projectile is advancing
- **THEN** the emitted `RenderSnapshot` positions lie between the previous tick state and the next tick state rather than snapping only to whole ticks

#### Scenario: No interpolation drift while paused
- **WHEN** `phase == .paused` and `RenderSchedule` runs with any `alpha`
- **THEN** `RenderSnapshot` positions remain frozen at the paused tick state

### Requirement: Gravity Sniper render schema and pass pipeline parity
The application SHALL render the entire frame through a `zrend.Pipeline` (`WorldPass`, `VfxPass`, `ClayUiPass`) achieving full visual parity with the existing playfield (arena backdrop/border, warped gravity grid, sniper rail, ghost trails, gravity wells, pulsing target, difficulty-scaled preview arc, sniper turret with charge gauge, active projectile and trail) and all Clay UI screens.

#### Scenario: Warped grid and world primitives batch collapse
- **WHEN** `WorldPass` renders a stage containing gravity wells, trails, target, sniper, and preview arc
- **THEN** the entire warped gravity grid and untextured world geometry collapse into minimal sorted mesh batches rather than thousands of per-primitive backend draw calls

#### Scenario: Playfield fits Clay playfield slot with uniform aspect ratio
- **WHEN** Clay lays out the window at any supported aspect ratio (standard, ultrawide, or compact)
- **THEN** `WorldPass` renders the `1200 x 720` playfield uniformly fitted and centered inside Clay's `playfield_slot` without stretching circles or overlapping HUD bars

### Requirement: Renderer-owned cosmetic VFX and sprite animation
The game rendering layer SHALL own a `VfxState` stepped by real display `frame_dt` that consumes `RenderSnapshot` events and plays cosmetic effects (such as muzzle flash, impact burst/ring, sprite-sheet clips, and subtle screen shake) continuously across simulation phase transitions.

#### Scenario: Impact VFX continues during stage clear overlay
- **WHEN** a projectile hits the target and simulation phase transitions immediately from `.playing` to `.stage_clear`
- **THEN** `VfxState` spawns the impact effect from the `.impact` event and advances it smoothly across subsequent frames while the `.stage_clear` overlay is displayed

### Requirement: Raylib-free Clay UI compositing and custom sprite rendering
The UI layer (`src/ui/`) SHALL have zero Raylib imports, measuring text exclusively via `zrend.FontAtlas` and rendering Clay's `[]const clay.RenderCommand` slice—including rectangles, rounded borders, clipped scissor regions, text, and custom animated/atlas sprite payloads—through `ClayUiPass` into `zrend.OrderedBatch`.

#### Scenario: Clay UI renders sprites and text through OrderedBatch
- **WHEN** Clay produces layout commands containing rounded cards, borders, text, scissor clips, and a custom sprite command referencing a schema atlas/clip region
- **THEN** `ClayUiPass` emits all elements in strict Clay order into `OrderedBatch` using `zrend.FontAtlas` glyph quads and atlas UVs without calling Raylib directly

### Requirement: Headless full-pipeline render tests
The test suite (`zig build test`) SHALL instantiate and run Gravity Sniper's full `GamePipeline` (`WorldPass`, `VfxPass`, `ClayUiPass`) against `zrend.NullBackend` across game phases and verify non-zero batched geometry, balanced scissor operations, VFX event progression, and zero memory leaks.

#### Scenario: Full game frame rendered headlessly
- **WHEN** `zig build test` executes a simulated shot sequence and renders frames across `.title`, `.playing`, and `.stage_clear` through `GamePipeline` on `NullBackend`
- **THEN** every frame completes with balanced scissor depth, bounded batch counts, emitted world + VFX + UI triangles, and zero allocator leaks
