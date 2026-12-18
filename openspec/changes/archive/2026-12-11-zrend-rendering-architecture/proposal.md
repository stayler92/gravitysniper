# Proposal

## Why

Gravity Sniper currently renders the playfield and UI through immediate-mode Raylib calls ([world_renderer.zig](../../../../src/platform/world_renderer.zig) emits ~2,064 `DrawLineV` calls per frame for the warped grid alone, and [clay_raylib.zig](../../../../src/ui/clay_raylib.zig) couples UI rendering directly to Raylib), with no unified batching, sprite-sheet animation, offscreen render-target/shader architecture, or headless render testability. Introducing `zrend`—a pure-Zig, `comptime`-verified rendering module modeled on `zecs`—fixes performance, unlocks sprite animations and future GPU shaders/post-processing, decouples `src/ui/` from Raylib, and establishes a standalone-ready Zig rendering library with a thin Raylib 6.2 execution backend and headless `NullBackend`.

## What Changes

- **Add `zrend` pure-Zig rendering module (`src/zrend/`, `@import("zrend")` in `build.zig`, importing only `std`)**:
  - Declarative `zrend.Schema` (render targets, texture atlases, fonts, sprite animation clips, shaders with typed Zig `Uniforms` structs) generating strongly-typed resource IDs and total `init`/`deinit` lifecycle.
  - Comptime-verified `zrend.Pipeline` inspecting self-announcing pass `run(...)` signatures (`WriteTarget`, `ReadTarget`, `UseAtlas`, `UseFont`, `UseShader`, `*SortedBatch`, `*OrderedBatch`) to reject uninitialized target reads, read/write feedback loops, missing schema resources, uniform mismatches, and backend capability gaps at compile time.
  - Pure-Zig 2D geometry tessellator and grow-once, zero-steady-state-allocation arena batchers: `SortedBatch` (world geometry sorted by `(layer, sub_order, blend, shader, texture)` and coalesced) and `OrderedBatch` (UI geometry preserving painter's order and scissor stack with adjacent coalescing).
  - Pure-Zig `FontAtlas` holding rasterized glyph metrics and providing both Clay-compatible `measureText` and textured glyph-quad emission through the same mesh batcher (eliminating backend text draw calls).
  - Coordinate-space newtypes (`WorldPos`, `ScreenPos`, `ViewportTransform`), sprite-sheet animation primitives (`ClipDesc`, `ClipPlayer`, `sample`, `sampleNormalized`), comptime-verified `Backend` contract, and headless `NullBackend` with frame telemetry.
- **Add thin Raylib 6.2 / `rlgl` backend (`src/platform/render_raylib.zig`)**:
  - Implements `zrend`'s minimal ~10-operation GPU contract (indexed mesh submission via `rlgl`, `whiteTexture`, textures, `RenderTexture2D` targets, `Shader` + typed uniform upload, scissor, blend mode) plus embedded TTF-to-`FontAtlas` creation.
  - Wires offscreen render-target and shader plumbing in v1 so v2 GPU shaders/bloom require zero backend changes.
- **Extend headless simulation boundary minimally (`src/sim/`)**:
  - Add a small `seq`-stamped `RenderEvent` ring buffer (`shot_fired`, `impact`, `stage_loaded`) to `GameWorld` and `RenderSnapshot` so renderer VFX consume exact simulation events once without leaking art data into `zecs`.
  - Use `RenderCtx.alpha` inside `RenderSystem` to interpolate moving wells, targets, sniper, and active projectile smoothly between fixed 60 Hz ticks.
- **Port Gravity Sniper rendering onto `zrend` (`src/game_render/`)**:
  - Implement `GameRenderSchema` and `GamePipeline` (`WorldPass`, `VfxPass`, `ClayUiPass`) achieving full visual parity with the existing playfield and Clay UI while collapsing immediate-mode shape and UI calls into minimal batches.
  - Add renderer-owned `VfxState` stepped by real `frame_dt` (surviving `.stage_clear`/`.paused` phase transitions) and Clay custom-command sprite rendering.
  - **BREAKING (internal)**: Remove [world_renderer.zig](../../../../src/platform/world_renderer.zig) and [clay_raylib.zig](../../../../src/ui/clay_raylib.zig), removing all Raylib imports from `src/ui/`.
  - Add headless full-pipeline `zig build test` coverage running `GamePipeline` against `zrend.NullBackend`.
- **Deferred to v2 (explicitly out of scope for v1)**:
  - Offscreen `scene` render-target compositing in `GamePipeline`, GLSL warped-grid shader, bloom ping-pong passes, and spinning `src/zrend/` out into a separate repository.

## Capabilities

### New Capabilities
- `zrend-core`: Pure-Zig (`std`-only) rendering engine core covering declarative `Schema`, comptime-verified `Pipeline` pass graph, pure-Zig 2D tessellator and arena batchers (`SortedBatch` / `OrderedBatch`), pure-Zig `FontAtlas` text measurement and glyph quads, coordinate-space types, sprite-sheet animation clips, comptime `Backend` contract, and headless `NullBackend`.
- `raylib-render-backend`: Thin Raylib 6.2 / `rlgl` execution backend implementing the `zrend` GPU contract (mesh submission, textures, render targets, shaders/uniforms, scissor/blend state, and TTF-to-`FontAtlas` loading).
- `game-render-pipeline`: Gravity Sniper rendering integration covering headless `RenderEvent` emission and `alpha` interpolation in `src/sim/`, `GameRenderSchema` and `GamePipeline` (`WorldPass`, `VfxPass`, `ClayUiPass`), Clay UI custom sprite rendering, renderer-owned `frame_dt` VFX, and headless `NullBackend` pipeline tests.

### Modified Capabilities
<!-- None: no existing specs under openspec/specs/ yet. -->

## Impact

- **`build.zig`**: Adds standalone pure-Zig `zrend` module (`src/zrend/root.zig`, `std`-only) and its headless unit test step; wires `zrend` into the `gravity_sniper` executable (never into the headless `gravity_sniper` sim module).
- **`src/sim/`**: Minor additive updates to `components.zig`, `world.zig`, `systems.zig`, `snapshot.zig`, and `game.zig` for `RenderEvent` ring and `alpha` interpolation; remains 100% headless (`ecs`-only).
- **`src/ui/`**: Drops Raylib dependency completely by switching `UiShell` text measurement to `zrend.FontAtlas` and replacing `clay_raylib.zig` with `ClayUiPass`.
- **`src/platform/` & `src/main.zig`**: Replaces `world_renderer.zig` with `render_raylib.zig` and updates the frame loop in `main.zig` to drive `GamePipeline` and `VfxState`.
- **Dependencies**: No new external dependencies; continues using Zig 0.17, `zecs 1.2.0`, Raylib 6.2, and `clay.zig`.
