# Design

## Context

`WorldRenderer` ([src/platform/world_renderer.zig](../../../src/platform/world_renderer.zig)) renders the canonical `1200 x 720` playfield uniformly scaled inside Clay's `playfield_slot` via `ViewportTransform`. Currently, `drawTacticalGrid` draws flat static lines every `80` world units, and `drawGravityWells` draws concentric influence circles scaled by `snap.difficulty.ringVisibility()` (`RingStyle` in [src/sim/types.zig](../../../src/sim/types.zig)).

`RenderSnapshot` already delivers every active well's live `pos`, `core_radius` (`16..40`), `mass` (`1600..4200`), and `is_moving` (up to `MAX_WELLS = 8`, typically `1..6`). See [proposal.md](proposal.md) for motivation and [specs/gravity-field-visualization/spec.md](specs/gravity-field-visualization/spec.md) for behavioral requirements.

## Goals / Non-Goals

**Goals:**
- Render an intuitive overhead pseudo-3D spacetime funnel grid purely through 2D math inside `WorldRenderer`, preserving exact alignment with `ViewportTransform` and zero heap allocations per frame.
- Match the visual falloff intuitively to the actual softened inverse-square gravity law (`mass / (r^2 + softening^2)`) so deeper funnels reliably indicate stronger pull and overlapping wells form clear valleys and saddles.
- Keep well lethal cores (`core_radius`) anchored at exact 2D `z = 0` physics coordinates above the warped grid.
- Make the grid potential, border taper, and projection helpers pure functions testable headlessly under `zig build test`.
- Simplify difficulty configuration by removing `RingStyle` and `Difficulty.ringVisibility()` so field readability is consistent across all difficulties.

**Non-Goals:**
- Switching `WorldRenderer` to a Raylib `BeginMode3D` camera or 3D mesh/shader pipeline (unnecessary complexity and risks aspect/letterbox mismatch with Clay's `playfield_slot`).
- Changing gravitational physics constants, collision rules, `RenderSnapshot` layout, or procedural stage generation.
- Rendering warped grids over HUD overlays or outside the `1200 x 720` playfield rectangle.

## Decisions

### 1. Pure-2D Overhead Perspective Projection ("Glass Box Diorama")

Model the background grid as a 3D elastic sheet `(x, y, -depth(x, y))` hanging beneath the `z = 0` playfield plane, viewed from a virtual overhead camera at `(cx, cy, CAMERA_HEIGHT)` where `(cx, cy) = (600, 360)` and `CAMERA_HEIGHT ≈ 1350`:

```text
  z = 0 plane (1200 x 720):  sniper, target, lethal well cores, arena border
  z < 0 warped grid sheet:   sinks downward by depth(x, y) under each well

  For each grid vertex p = (x, y):
    1. Compute additive field depth & gentle local radial pinch from all wells
    2. Apply smooth border taper so boundary vertices stay pinned at depth = 0
    3. Apply gentle local membrane pull p' = p + pinch_vec (clamped < r to prevent folding)
    4. Project from overhead camera:
         persp = CAMERA_HEIGHT / (CAMERA_HEIGHT + depth)
         proj  = C + (p' - C) * persp
```

*Rationale:*
- `z = 0` aligns 1:1 with the 2D arena, and because `0 < persp <= 1`, interior vertices strictly project inward toward arena center and can never escape outside the playfield border.
- Tuning `CAMERA_HEIGHT ≈ 1350` with a bounded max sink depth (`~260` world units) produces unmistakable 3D inner-wall parallax on off-center wells while keeping the funnel throat visually anchored beneath the lethal core orb (`core_radius = 16..40`).
- Adding a modest, non-folding radial membrane pinch keeps even off-center funnels clearly centered around their own well rather than looking purely sheared toward screen center.

*Alternatives considered:*
- **Raylib `BeginMode3D` + custom 3D camera**: Rejected because syncing a 3D viewport with Clay's arbitrary letterboxed `playfield_slot` adds scissor/matrix boilerplate with no visual benefit for a wireframe grid.
- **Oblique downward (`+Y`) textbook droop**: Rejected because user selected overhead perspective (`Option A`), which better preserves top-down 2D tactical alignment and creates true 3D glass-box parallax.

### 2. Additive Softened Inverse-Square Depth Law with Border Taper

For each well `w` and grid vertex `p` (`delta = w.pos - p`, `r2 = delta.lenSq()`):
- Field intensity contribution: `contrib = w.mass / (r2 + GRID_SOFTENING_SQ)` with `GRID_SOFTENING_SQ ≈ 3600.0` (`60^2`).
- Total raw intensity: `raw = sum(contrib)`.
- Smooth saturation to bounded sink depth: `depth = edge_taper * MAX_SINK_DEPTH * (raw / (raw + DEPTH_KNEE))` (or linear-then-clamped scale calibrated over `mass in [1600, 4200]`), ensuring:
  - A `4200`-mass well plunges substantially deeper than a `1600`-mass well.
  - Overlapping wells add cleanly into shared valleys and saddle points without blowing up depth or causing inverted geometry.
  - Far from wells (`r > 350`), intensity drops near zero so flat space remains calm and straight.
- **Border taper (`edgeTaper`)**: Smooth cubic Hermite (`smoothstep`) fade from `0.0` at the arena edges (`x = 0, 1200`, `y = 0, 720`) to `1.0` over an interior margin (`~72` units). Since `procgen.zig` keeps wells inside `x in [240, 940], y in [90, 630]`, no well funnel is clipped prematurely, while every grid line stays pinned flush to the arena frame.
- **Local pinch anti-fold clamping**: Accumulate radial membrane pull vectors capped per-well to at most a fraction of the vertex's distance to that well (e.g., `<= 0.45 * r`), guaranteeing grid lines never invert across a well center even for close heavy wells.

*Alternative considered:* Pure `1/r` Newtonian potential. Rejected because `1/r` has a very wide tail across a `1200`-unit arena that sags the entire board uniformly when 4–6 wells are present, reducing local contrast between wells and flat space.

### 3. Subdivided Polyline Mesh & Depth-Level Shading

- **Grid density**: Draw `31` vertical lines and `19` horizontal lines spaced every `40.0` world units (`30 x 18` cells — crisp and uncluttered), sampling each line every `20.0` world units (`61` points per horizontal line, `37` points per vertical line).
- **Zero-allocation rendering**: Evaluate one polyline at a time into a fixed stack array (`[61]GridSample`) and emit Raylib `DrawLineV` segments (batched automatically by `rlgl`). At `<= 6` wells, the entire frame evaluates `~2,300` lightweight vertex projections (~2–5 microseconds on CPU).
- **Depth-level color ramp**: Compute each segment's normalized depth `t = clamp((d0 + d1) * 0.5 / COLOR_REF_DEPTH, 0.0, 1.0)` and interpolate across clear visual tiers:
  - Flat space (`t = 0.0`): dim navy (`rgb(22, 32, 58, 135)`) — stays quiet behind trails and previews.
  - Mild pull (`t ≈ 0.35`): cool steel-blue (`rgb(48, 84, 168, 175)`).
  - Moderate funnel (`t ≈ 0.70`): electric indigo (`rgb(106, 92, 232, 210)`).
  - Deep well throat (`t = 1.0`): luminous violet (`rgb(168, 114, 255, 235)`).
- **Painter's order**: `drawWarpedGrid` renders immediately after the arena background fill, strictly underneath the sniper rail, ghost trails, well lethal cores, target, trajectory preview, sniper, and active projectile.

### 4. Difficulty-Independent Field Rendering & Type Cleanup

- Remove `RingStyle` and `Difficulty.ringVisibility()` from [src/sim/types.zig](../../../src/sim/types.zig).
- Remove all concentric ring and aura circle draw calls from `drawGravityWells` in [src/platform/world_renderer.zig](../../../src/platform/world_renderer.zig), keeping only the solid dark lethal core, strength-tinted accretion rim, and moving-well indicator dot.
- Update `Difficulty.description()` strings in [src/sim/types.zig](../../../src/sim/types.zig) to remove "field rings" / "subtle rings" phrasing:
  - `cadet`: `"Full live curve, 3 ghost trails"`
  - `sniper`: `"Partial curve preview, 1 ghost trail"`
  - `master`: `"Muzzle vector only, 1 faint ghost trail"`
  - `blind`: `"No curve or ghost trails, minimal HUD"`

## Risks / Trade-offs

- **Excessive grid brightness competing with preview/ghost trails** → Keep flat-space grid alpha low (`~135`) and cap peak funnel brightness/saturation below the bright cyan/gold/green palettes used by preview arcs, projectiles, and targets.
- **Off-center parallax looking detached from small lethal cores** → Use a conservative overhead camera height (`CAMERA_HEIGHT ≈ 1350`) combined with a gentle local radial pinch so the funnel rim visibly surrounds the core while its throat still shows clear 3D perspective depth beneath it.
- **Spec overlap with in-flight `gravity-sniper-mvp` change** → `gravity-sniper-mvp` still references concentric rings in its unarchived delta spec; once `warped-gravity-grid` is applied, keep in mind that `gravity-field-visualization` supersedes those ring clauses when syncing/archiving specs.
