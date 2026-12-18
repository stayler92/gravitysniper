# Spec Delta

## ADDED Requirements

### Requirement: Runtime GravityParams visual parity and indestructible solid rendering
`RenderSystem` SHALL populate `WellView.mass` with each well's truthful base mass, `WorldPass` and the warped grid SHALL derive funnel depth, throat softening, and black-hole strength from `RenderSnapshot.gravity` (`gravity_g`, `softening_radius`, `mass_scale`), and `BlockView` SHALL represent indestructible solids with `hp = 0, max_hp = 0` so `WorldPass` renders armored styling without HP pips.

#### Scenario: Warped grid and well visuals respond live to full GravityParams
- **WHEN** `RenderSnapshot.gravity` changes `gravity_g`, `softening_radius`, or `mass_scale` away from defaults
- **THEN** warped grid vertex sink depth and softening respond monotonically while default `GravityParams.defaults` produces the baseline funnel geometry

#### Scenario: Indestructible solid block renders without HP pips
- **WHEN** `RenderSnapshot` contains a `BlockView` with `max_hp == 0`
- **THEN** `WorldPass` draws the block with solid armored styling and emits zero HP pip circles

## MODIFIED Requirements

### Requirement: Renderer-owned cosmetic VFX and sprite animation
The game rendering layer SHALL own a `VfxState` stepped by real display `frame_dt` that consumes `RenderSnapshot` events and plays cosmetic effects (such as muzzle flash, impact burst/ring, sprite-sheet clips, and subtle screen shake) continuously across simulation phase transitions, including distinct impact feedback for `.hit_target`, `.block_destroyed`, `.hit_block`, `.hit_well`, and `.hit_solid`.

#### Scenario: Impact VFX continues during stage clear overlay
- **WHEN** a projectile hits the target and simulation phase transitions immediately from `.playing` to `.stage_clear`
- **THEN** `VfxState` spawns the impact effect from the `.impact` event and advances it smoothly across subsequent frames while the `.stage_clear` overlay is displayed

#### Scenario: Indestructible solid hit emits neutral steel sparks rather than well absorption VFX
- **WHEN** `VfxState` consumes an `.impact` event with `outcome == .hit_solid`
- **THEN** it emits distinct neutral metallic impact sparks and ring feedback rather than purple well-absorption effects
