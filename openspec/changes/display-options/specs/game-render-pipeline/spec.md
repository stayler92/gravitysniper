# Spec Delta

## MODIFIED Requirements

### Requirement: Gravity Sniper render schema and pass pipeline parity
The application SHALL render each frame through a 4-pass `zrend.Pipeline` (`WorldPass` and `VfxPass` writing to a dynamic offscreen `.scene` target, `PresentPass` blitting `.scene` into the swapchain playfield slot via `ReadTarget.uv`, and `ClayUiPass` compositing scaled UI on `.swapchain`), preserving full visual parity across playfield elements and all UI screens.

#### Scenario: Warped grid and world primitives batch collapse
- **WHEN** `WorldPass` renders a hole containing black holes, white holes, reflectors, accelerator/decelerator zones, wormhole pairs, moving goals, ghost trail, and straight aim ray into `.scene`
- **THEN** the entire warped gravity grid and untextured world geometry collapse into minimal sorted mesh batches rather than thousands of per-primitive backend draw calls

#### Scenario: Playfield fits Clay playfield slot with uniform aspect ratio
- **WHEN** Clay lays out the window at any supported aspect ratio or UI scale
- **THEN** `.scene` and `PresentPass` render the `1200 x 720` playfield uniformly fitted and centered inside the physical `playfield_slot` without stretching circles, flipping vertically, or overlapping HUD bars

#### Scenario: Decoupled internal playfield render resolution blits cleanly into swapchain
- **WHEN** `.scene` is configured to an explicit internal render resolution different from the swapchain playfield slot
- **THEN** `WorldPass` and `VfxPass` render at `.scene` dimensions, `PresentPass` presents `.scene` into the physical playfield slot using `scene_in.uv`, and `ClayUiPass` draws crisp UI at native swapchain resolution

### Requirement: Raylib-free Clay UI compositing and custom sprite rendering
The UI layer (`src/ui/`) SHALL have zero direct or transitive imports of `src/platform/` or Raylib, measuring text exclusively via `zrend.FontAtlas`, and `ClayUiPass` SHALL render Clay's logical-space `[]const clay.RenderCommand` slice—scaling rectangles, corner radii, border widths, scissor rects, text, custom sprites, perf graphs, and sliders uniformly by `ui_scale`—into `zrend.OrderedBatch`.

#### Scenario: Clay UI renders sprites and text through OrderedBatch
- **WHEN** Clay produces layout commands containing rounded cards, borders, text, scissor clips, and a custom `.sprite` command carrying a semantic `UiSpriteId` and animation time
- **THEN** `ClayUiPass` resolves the clip UV via `GameRenderSchema.clipDesc(...)` and emits all elements in strict Clay order into `OrderedBatch` using `zrend.FontAtlas` glyph quads and atlas UVs without calling Raylib directly or duplicating atlas grid coordinates inside `src/ui/`

#### Scenario: ClayUiPass scales UI geometry, scissors, typography, and custom widgets uniformly
- **WHEN** `ClayUiPass` executes with `ui_scale > 1.0` (such as `1.5` or `2.5`)
- **THEN** all emitted bounding boxes, corner radii, borders, scissor clips, text sizes/positions, and slider/graph dimensions scale by `ui_scale` with balanced scissor depth

### Requirement: Headless full-pipeline render tests
The test suite (`zig build test`) SHALL instantiate and run Gravity Sniper's full 4-pass `GamePipeline` (`WorldPass`, `VfxPass`, `PresentPass`, `ClayUiPass`) against `zrend.NullBackend` across game phases, varied resolutions, and UI scales, verifying non-zero batched geometry, `.scene` resizing, balanced scissors, VFX progression, and zero memory leaks.

#### Scenario: Full game frame rendered headlessly
- **WHEN** `zig build test` executes a simulated shot sequence and renders frames across `.title`, `.playing`, and `.hole_clear` through `GamePipeline` on `NullBackend`
- **THEN** every frame executes all 4 passes cleanly with balanced scissor depth, bounded batch counts, emitted world + VFX + UI triangles, and zero allocator leaks

#### Scenario: Multi-resolution and multi-scale frames render headlessly with zero leaks
- **WHEN** `GamePipeline` renders frames across varied swapchain dimensions, decoupled `.scene` resolutions, and UI scales (`1.0`, `1.5`, `2.5`) on `NullBackend`
- **THEN** `.scene` resizes cleanly without leaks, scissor stacks stay balanced, and physical playfield slot placement matches `playfield_box * ui_scale`
