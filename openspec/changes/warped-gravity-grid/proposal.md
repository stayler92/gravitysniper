# Proposal

## Why

Concentric circles around each gravity well fail to convey relative gravitational mass intuitively and cannot show how overlapping wells interact (such as saddle points and combined valleys between neighboring wells). Replacing those flat circles with an overhead pseudo-3D warped background grid lets players immediately read field depth, strength, and live motion directly from the playfield—even on higher difficulties without trajectory previews.

## What Changes

- Replace the static flat tactical grid and concentric gravity-well influence circles in `WorldRenderer` with a live, subdivided background grid warped by additive gravitational potential and projected via an overhead 3D perspective camera ("glass box diorama").
- Drive grid sink depth and color/brightness levels from each well's live mass and position so heavier wells visibly plunge deeper, combined wells form natural valleys/saddles, and moving wells ripple the grid in real time.
- Keep each well's solid lethal core (`core_radius`), luminous accretion rim, and moving-well indicator anchored on top at its exact 2D `z = 0` physics hitbox.
- Remove difficulty-based gravity-field ring visibility scaling: render the warped gravity grid consistently across all difficulty levels (`Cadet`, `Sniper`, `Master`, `Blind`), remove `RingStyle` and `Difficulty.ringVisibility()`, and update `Difficulty.description()` labels accordingly.

## Capabilities

### New Capabilities
- `gravity-field-visualization`: Overhead pseudo-3D spacetime grid warping, depth-level shading, lethal well core anchoring, and difficulty-independent gravity field presentation on the playfield.

### Modified Capabilities
<!-- None: `openspec/specs/` currently has no archived main specs (`gravity-sniper-mvp` is still in progress). When both changes are reconciled/archived, `gravity-field-visualization` supersedes the concentric-ring field guidance clauses in `gravity-sniper-mvp`. -->

## Impact

- **Renderer (`src/platform/world_renderer.zig`)**: Replaces `drawTacticalGrid` with a potential-warped overhead perspective grid (`drawWarpedGrid`), removes concentric ring/aura drawing from `drawGravityWells`, and adds headless unit tests for grid potential/projection math.
- **Core Types (`src/sim/types.zig`)**: Removes `RingStyle` and `Difficulty.ringVisibility()`; updates `Difficulty.description()` to drop ring-visibility mentions (automatically reflected in `src/ui/screens/title.zig`).
- **Physics & ECS (`src/sim/physics.zig`, `src/sim/snapshot.zig`, `src/sim/systems.zig`)**: No changes required—`RenderSnapshot` already provides every well's live `pos`, `core_radius`, `mass`, and `is_moving`.
- **Dependencies**: None—pure 2D projected math rendered with existing Raylib line primitives.
