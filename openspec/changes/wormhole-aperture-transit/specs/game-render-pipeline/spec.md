# Spec Delta

## ADDED Requirements

### Requirement: Wormhole transit snapshot projection, lifecycle events, and sub-tick interpolation
`RenderSystem` SHALL project active wormhole transit progress (`[0, 1]`), pair/mouth geometry, and recent post-exit metadata onto `RenderSnapshot.projectile`, interpolated by `RenderCtx.alpha` during `.playing` and frozen when paused. The headless simulation SHALL emit distinct monotonic `RenderEvent` records for warp entry and warp exit at their respective ticks without importing renderer, audio, or platform modules into `src/sim/`.

#### Scenario: Sub-tick transit progress advances smoothly during play and freezes on pause
- **WHEN** a projectile is inside wormhole transit and `RenderSchedule` runs across fractional `alpha` values during `.playing`
- **THEN** `RenderSnapshot.projectile.wormhole_transit.progress` advances monotonically across `[0, 1]` without snapping only to integer ticks, `ProjectileView.inFlight()` returns `false` during transit, and switching `phase` to `.paused` freezes transit progress regardless of `alpha`

#### Scenario: Separate entry and exit warp events fire at their true simulation ticks
- **WHEN** a projectile enters Mouth A of a wormhole pair and completes transit `N` ticks later to emerge at Mouth B
- **THEN** `RenderSnapshot` exposes a warp-entry event on the entry tick carrying Mouth A's coordinates and a warp-exit event `N` ticks later carrying Mouth B's release coordinates with strictly increasing `seq` values

#### Scenario: Aborted transit emits no warp-exit event
- **WHEN** a projectile enters a wormhole and is aborted before the release tick
- **THEN** `RenderSnapshot` records the warp-entry event and the `.aborted` impact event, and never emits a warp-exit event

### Requirement: Phase-Locked Aperture wormhole visuals and sympathetic proximity wake
`WorldPass` SHALL render each wormhole pair as a Phase-Locked Aperture anchored strictly to physical collision radius `r` (no external protrusions), with folded-space interior depth rings, twin phase-locked rotational inner arcs, omnidirectional 1–4 pair marks (a centered eye for pair 1; 2–4 evenly spaced orbital nodes for pairs 2–4, readable paused and in grayscale), and a sympathetic proximity wake brightening both paired mouths on approach.

#### Scenario: Omnidirectional pair marks distinguish 1 to 4 pairs without directional bias
- **WHEN** `WorldPass` renders a stage containing 1 to 4 wormhole pairs
- **THEN** pair 1 displays a centered aperture eye and pairs 2, 3, and 4 display 2, 3, and 4 evenly spaced orbital nodes rotating in phase lock across both mouths of each pair, with no right-pointing curved chevrons and all collision rims anchored at exact scaled radius `r`

#### Scenario: Sympathetic wake illuminates both paired mouths on projectile approach
- **WHEN** an in-flight projectile approaches within wake range of one mouth of a wormhole pair
- **THEN** both the approached mouth and its paired exit mouth render heightened rim luminance and directional rim crescents aligned with the projectile's incoming and predicted outgoing rim edges

### Requirement: Synchronized centre-to-centre spiral transit rendering and warp VFX
During wormhole transit, `WorldPass` SHALL synchronize entry and exit so the incoming ball spirals clockwise from rim to dead centre (`100% → 0%`) while the outgoing ball emerges from the exit centre (`0% → 100%`) and spirals clockwise outward tangent to its preserved velocity at `r + 2` as entry reaches `0%`. `WorldPass` and `VfxState` SHALL pair entry with an inward pinch/intake burst and exit with a dilation kick, emergence burst, unfurling ribbon, and trail break.

#### Scenario: Entry fade-out and centre-out exit fade-in remain synchronized across transit
- **WHEN** `WorldPass` renders frames spanning normalized transit progress `u` from `0.0` to `1.0`
- **THEN** the incoming ball contracts and fades along an inward clockwise spiral toward the entry mouth's center while the outgoing ball grows and fades in along an outward clockwise spiral from the exit mouth's center, reaching full opacity at the exit rim as the incoming ball reaches zero opacity

#### Scenario: Entry and exit warp VFX trigger at distinct moments and survive shot termination
- **WHEN** `VfxState` consumes a warp-entry event followed `N` ticks later by a warp-exit event and an immediate post-exit target impact
- **THEN** collapsing intake VFX spawns at the entry mouth on entry, expanding emergence VFX spawns at the exit mouth on release, and active exit VFX continues advancing across subsequent display frames even if the projectile terminates right after exit

#### Scenario: Headless full-pipeline test verifies wormhole transit rendering without leaks
- **WHEN** `zig build test` executes a shot through a wormhole pair and renders frames across approach, mid-transit, and post-exit through `GamePipeline` on `zrend.NullBackend`
- **THEN** every frame completes with balanced scissor depth, non-zero world and VFX geometry, and zero allocator leaks
