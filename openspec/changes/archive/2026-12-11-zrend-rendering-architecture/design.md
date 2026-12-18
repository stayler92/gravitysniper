# Design

## Context

See [proposal.md](proposal.md) for motivation. Gravity Sniper runs Zig 0.17 with a strictly headless `zecs 1.2.0` simulation (`src/sim/`, exposed as `gravity_sniper` in [build.zig](../../../../build.zig)) emitting a flat read-only `RenderSnapshot`, a headless `clay.zig` layout shell ([shell.zig](../../../../src/ui/shell.zig)), and immediate-mode Raylib 6.2 rendering ([world_renderer.zig](../../../../src/platform/world_renderer.zig), [clay_raylib.zig](../../../../src/ui/clay_raylib.zig)).

Key architectural constraints:
- `src/sim/` (`gravity_sniper` module) MUST remain 100% headless (`std` + `ecs` only).
- `src/zrend/` (`zrend` module) MUST import ONLY `std` so it can be tested headlessly without C/GL linkage and extracted cleanly into a standalone package repo later.
- Frame execution MUST incur zero steady-state heap allocations.
- Clay UI requires synchronous text measurement during `UiShell.buildFrame()` before the render pass executes, and strict painter's order + scissor stack preservation during rendering.

## Goals / Non-Goals

**Goals:**
- Provide a `zecs`-style comptime-verified `zrend.Schema` and `zrend.Pipeline` that catch invalid target reads, target read/write feedback loops, missing schema references, shader uniform type mismatches, and unsupported backend capabilities at compile time.
- Tessellate all 2D primitives and text glyphs in pure Zig into indexed vertex/index arenas so backends implement only a tiny ~10-operation GPU contract.
- Collapse Gravity Sniper's immediate-mode playfield and UI draw calls into minimal batches while preserving 100% visual parity with existing gameplay and all 8 Clay UI screens.
- Support sprite-sheet animations (world and Clay UI), fixed-timestep `alpha` interpolation, and renderer-owned cosmetic VFX driven by `seq`-stamped simulation events across phase transitions.
- Wire offscreen `RenderTexture2D` and `Shader` plumbing in `RaylibBackend` now so v2 GPU shaders and post-processing require zero backend changes.

**Non-Goals:**
- Offscreen `scene` render-target compositing, GLSL warped-grid shader, or multi-pass bloom in Gravity Sniper's v1 `GamePipeline` (deferred to v2).
- 3D rendering, skeletal animation, PBR materials, or runtime-dynamic render-graph recompilation.
- Replacing `clay.zig` with a custom layout engine.
- Extracting `src/zrend/` to an external repository in this change.

## Decisions

### 1. Module Graph & Spin-Out Structure
```text
  gravity_sniper (src/root.zig)     zrend (src/zrend/root.zig)
    imports: [ecs]                    imports: [std ONLY]
           \                               /         |
            \                             /          v
             v                           v     NullBackend (in zrend)
         gravity_sniper exe (src/main.zig)
           imports: [gravity_sniper, zrend, raylib, clay, assets]
           - src/platform/render_raylib.zig (thin Raylib 6.2 / rlgl backend)
           - src/game_render/ (GameRenderSchema, WorldPass, VfxPass, ClayUiPass, VfxState)
           - src/ui/ (UiShell + widgets + screens -- ZERO raylib imports)
```
- **Rationale**: Keeping `zrend` strictly `std`-only enforces clean separation in `build.zig` via compiler enforcement (importing `raylib`, `clay`, or `ecs` inside `src/zrend/` fails to compile) and gives `zig build test` a dedicated zero-C `zrend_tests` target.
- **Alternative considered**: Putting `zrend` inside `src/platform/` alongside Raylib. Rejected because it blurs the pure-Zig boundary and makes headless testing and future repo spin-out much harder.

### 2. Comptime `Schema` & Self-Announcing `Pipeline` (`zecs` Pattern)
`zrend.Schema(desc)` accepts a comptime struct describing named `.targets`, `.atlases`, `.fonts`, `.clips`, and `.shaders` (each shader declaring a concrete Zig `Uniforms` struct type):
- Generates strongly-typed enum IDs (`TargetId`, `AtlasId`, `FontId`, `ClipId`, `ShaderId`, plus built-in `.swapchain` target).
- Validates cross-references at comptime (e.g., every `ClipDesc.atlas` exists in `AtlasId`; clip grid/frame dims are non-zero).
- Generates `Resources` owning every backend handle with total `init(allocator, backend, init_desc)` and `deinit(backend)` teardown (using `errdefer` so partial init failures never leak).

`zrend.Pipeline(Schema, Backend, FrameCtx, passes_tuple)` inspects every pass's `pub fn run(...)` parameter list at comptime using `@typeInfo(Pass.run).@"fn".params`:
- Recognized parameter wrapper types:
  - `FrameCtx` (passed by value or `*const FrameCtx` / `*FrameCtx`)
  - `zrend.WriteTarget(target_id, opts)` (`.load = .clear | .load`)
  - `zrend.ReadTarget(target_id)`
  - `zrend.UseAtlas(atlas_id)`
  - `zrend.UseFont(font_id)`
  - `zrend.UseShader(shader_id)` (exposes `.bind(uniforms: ShaderUniformType)`)
  - `*zrend.SortedBatch` or `*zrend.OrderedBatch`
- Comptime validation rules:
  1. Every pass MUST declare exactly one `WriteTarget(...)`.
  2. A pass CANNOT declare both `ReadTarget(t)` and `WriteTarget(t)` (feedback loop).
  3. Any `ReadTarget(t)` (where `t != .swapchain`) MUST be preceded by an earlier pass with `WriteTarget(t)`.
  4. If any pass uses non-swapchain targets, `Backend.capabilities.render_targets` MUST be `true`; if any pass uses `UseShader`, `Backend.capabilities.shaders` MUST be `true`.
  5. `zrend.verifyBackend(Backend)` checks all required backend declarations at comptime with clear `@compileError` messages.
- Target resizing: viewport-sized targets declared with `.sizing = .viewport` or `.sizing = .custom` are checked in `Pipeline.beginFrame(frame_size)` and resized via `backend.resizeTarget(...)` before any pass executes.
- **Alternative considered**: Runtime string-keyed resource registries and dynamic render graph passes. Rejected because it loses compile-time safety, adds runtime hash lookups, and diverges from `zecs`'s design philosophy.

### 3. Pure-Zig 2D Tessellation + Grow-Once Arena Batchers (Approach B)
All 2D geometry tessellates in pure Zig into a single vertex format:
```zig
pub const Vertex2D = extern struct {
    x: f32,
    y: f32,
    u: f32,
    v: f32,
    color: Color, // extern struct { r: u8, g: u8, b: u8, a: u8 }
};
```
Untextured primitives bind `backend.whiteTexture()` with `(u = 0.5, v = 0.5)` so untextured shapes and textured quads share one uniform pipeline.

Supported pure-Zig tessellation primitives:
- Filled rectangle, outlined rectangle, rounded rectangle (quarter-circle fan corners), rounded border (4 straight edges + 4 corner ring arcs matching Clay's per-side widths and per-corner radii).
- Thick line segment (quad along perpendicular normal; optional miter/bevel or simple polyline segments).
- Filled circle (triangle fan), circle outline, ring / partial arc (inner/outer radius strip).
- Textured sprite quad (source `UvRect`, destination rect, rotation around pivot, tint).
- Glyph quads emitted from `FontAtlas`.

Two explicit batchers backed by grow-once `ArrayListUnmanaged` arenas (pre-sized via `ensureTotalCapacity` at `Pipeline.init`, reset with `clearRetainingCapacity()` at `beginFrame` -> zero steady-state allocations):
- **`SortedBatch` (World)**: Appends vertices to `verts`, indices to `raw_indices`, and lightweight `DrawItem { sort_key: u64, first_index: u32, index_count: u32, texture: TextureHandle, shader: ?ShaderHandle, blend: BlendMode, scissor: ?Rect }` entries. `sort_key` packs `(layer: u16, sub_order: u16, blend: u4, shader_idx: u12, tex_idx: u16)` (stable tie-break by submission order). On `flush()`, items are sorted by `sort_key`, their index ranges are copied into a contiguous `sorted_indices` buffer, and adjacent items with identical `(blend, shader, texture, scissor)` coalesce into a single `backend.submitMesh(verts, slice, texture)` call.
- **`OrderedBatch` (UI / Overlays)**: Appends directly in exact submission order with an explicit scissor stack (`pushScissor(rect)` intersects with current clip rect; `popScissor()` restores). Never reorders across overlapping elements or scissor transitions; coalesces only consecutive items with identical `(blend, shader, texture, scissor)`.
- **Alternative considered**: High-level backend shape commands (`drawCircle`, `drawRing`, `drawRoundedRect`). Rejected because every new backend would have to re-implement 2D shape rendering, and Raylib's immediate-mode helpers cannot coalesce thousands of grid lines into a single draw batch.

### 4. Pure-Zig `FontAtlas` & Glyph Quads (3b)
`zrend.FontAtlas` stores:
- `texture: TextureHandle`, `tex_width: f32`, `tex_height: f32`, `base_size: f32`, `line_height: f32`
- Compact glyph lookup table (fast direct array for ASCII `32..127` + sorted sparse slice for Latin-1/typographic codepoints like `0x2013`, `0x2014`, `0x2022`, `0x2026`, `0x2039`, `0x203A` matching existing [clay_raylib.zig](../../../../src/ui/clay_raylib.zig#L14-L31)) storing `{ uv: UvRect, width, height, offset_x, offset_y, advance_x }`.
- `FontAtlas.measureText(utf8_slice, font_size, letter_spacing) -> Dimensions`: pure-Zig UTF-8 measurement (used directly by Clay's `measureText` callback).
- `batch.drawText(font_atlas, utf8_slice, pos, font_size, letter_spacing, color)`: snaps origin to whole pixels for native-size crispness and emits one textured quad per visible glyph into `OrderedBatch`/`SortedBatch`.
- **Rationale**: Unifies text with sprite batching, removes `drawText` from the backend contract completely, guarantees 1:1 agreement between Clay layout measurement and rendered glyphs, and removes Raylib from `src/ui/` entirely.
- **Alternative considered**: Keeping `drawText` on the backend. Rejected in favor of 3b because `rl.Font` already exposes `recs`, `glyphs`, and `texture` directly, making pure-Zig extraction small (~80 LOC) with huge architectural payoff.

### 5. Minimal Comptime `Backend` Contract (`RaylibBackend` + `NullBackend`)
Required operations verified by `zrend.verifyBackend(Backend)`:
- `pub const capabilities: BackendCapabilities` (`render_targets`, `shaders`)
- `whiteTexture(*Self) TextureHandle`
- `createTexture(*Self, TextureDesc) !TextureHandle` / `destroyTexture(*Self, TextureHandle) void`
- `createTarget(*Self, TargetDesc, width: u32, height: u32) !TargetHandle` / `resizeTarget(*Self, TargetHandle, width: u32, height: u32) !void` / `destroyTarget(*Self, TargetHandle) void`
- `createShader(*Self, ShaderSource) !ShaderHandle` / `destroyShader(*Self, ShaderHandle) void`
- `beginFrame(*Self, width: u32, height: u32) void` / `endFrame(*Self) void`
- `beginPass(*Self, target: ?TargetHandle, clear_color: ?Color) void` / `endPass(*Self) void`
- `setScissor(*Self, rect: ?Rect) void`
- `setBlendMode(*Self, mode: BlendMode) void`
- `setShader(*Self, shader: ?ShaderHandle, uniform_bindings: []const UniformBinding) void`
- `submitMesh(*Self, verts: []const Vertex2D, indices: []const u32, texture: TextureHandle) void`

In `RaylibBackend` (`src/platform/render_raylib.zig`):
- `submitMesh` binds `rl.rlSetTexture(tex_id)` and streams indexed triangles via `rl.rlBegin(rl.RL_TRIANGLES)` / `rl.rlColor4ub` / `rl.rlTexCoord2f` / `rl.rlVertex2f` / `rl.rlEnd()`, calling `rl.rlCheckRenderBatchLimit(chunk_verts)` before triangle chunks so arbitrarily large batches never overflow `rlgl`'s internal buffer.
- State changes (`setScissor`, `setBlendMode`, `setShader`, `endPass`) call `rl.rlDrawRenderBatchActive()` first so pending triangles flush under the old state.
- `whiteTexture()` wraps `rl.rlGetTextureIdDefault()` (or a managed 1x1 white `Texture2D`) so untextured batches work uniformly.
- `loadFontAtlasFromTtf(ttf_bytes, size, codepoints)` calls `rl.LoadFontFromMemory`, copies glyph rects/metrics into a `zrend.FontAtlas`, takes ownership of the `Texture2D`, and frees the CPU `GlyphInfo`/`Rectangle` buffers immediately.
- Note on `rlgl` bindings: confirm whether `raylib` module in `build.zig` already exports `rlgl` symbols or needs `@cImport("rlgl.h")` in `src/platform/c.zig` (tracked in tasks).

In `zrend.NullBackend` (`src/zrend/null_backend.zig`):
- Pure Zig, zero C/GL; allocates sequential handle IDs, validates live handles on use/destroy (catching use-after-free or leaked handles in tests!), tracks `FrameStats { pass_count, batch_count, vertex_count, triangle_count, scissor_changes, blend_changes, shader_changes, target_resizes, max_scissor_depth, current_scissor_depth }`, and asserts `current_scissor_depth == 0` at `endPass`.

### 6. Clay UI Integration & Custom Sprite Rendering
- `UiShell` in [shell.zig](../../../../src/ui/shell.zig) switches its font measurement from `clay_raylib.measureText` to a pure-Zig `FontSet` wrapper backed by `zrend.FontAtlas` (with a fallback bitmap/mock metric table when running headless tests without TTF rasterization, or a deterministic synthetic `FontAtlas` created in tests).
- `ClayUiPass` (`src/game_render/clay_pass.zig`) iterates `[]const clay.RenderCommand`:
  - `.rectangle` -> `ordered.drawRect` or `ordered.drawRoundedRect`
  - `.border` -> `ordered.drawRoundedBorder`
  - `.text` -> `ordered.drawText(font_set.pick(font_id, font_size), ...)`
  - `.scissor_start` / `.scissor_end` -> `ordered.pushScissor(bb)` / `ordered.popScissor()`
  - `.custom` -> checks typed `UiCustomPayload` (e.g., `.sprite { atlas, uv, tint }` stored in `UiShell`'s per-frame scratch arena) -> `ordered.drawSprite(bb, atlas, uv, tint)`.
- `src/ui/clay_raylib.zig` is removed completely; `src/ui/` contains zero Raylib imports.

### 7. Simulation Boundary, `alpha` Interpolation, & Animation Architecture
- **`RenderEvent` ring buffer (`src/sim/`)**:
  - `RenderEventPayload = union(enum) { shot_fired: struct { pos: Vec2, aim_angle: f32, charge: f32 }, impact: struct { pos: Vec2, outcome: ShotOutcome }, stage_loaded: struct { stage_index: u32 } }`.
  - `RenderEvent = struct { seq: u64, payload: RenderEventPayload }`.
  - `RenderEvents` singleton in `GameWorld` holds `[16]RenderEvent`, `count`, `head`, `next_seq: u64`. `SniperControlSystem` pushes `.shot_fired`; `ProjectileSystem` pushes `.impact` right before destroying the projectile; `Game.loadStageSpec` pushes `.stage_loaded`.
  - `RenderSystem` copies the ring into `RenderSnapshot.events` (read-only).
- **`alpha` interpolation (`src/sim/`)**:
  - Add `PrevPosition` (or `prev_x`/`prev_y` fields on `Position`, and `prev_aim_angle` on `Sniper`) updated at the start of each simulation tick before movement/integration.
  - During `RenderSystem.run(ctx: RenderCtx, ...)`: if `rs.phase == .playing` and `ctx.alpha > 0.0`, evaluate `MotionPath.positionAt(rs.stage_time + ctx.alpha * types.FIXED_DT)` for wells and targets (exact analytical sub-tick curves), and lerp `prev -> curr` by `ctx.alpha` for sniper position/aim and active projectile position. When `phase != .playing`, emit exact tick values with zero drift.
- **Sprite-sheet animation & renderer-owned VFX (`src/zrend/` + `src/game_render/`)**:
  - `zrend` provides `ClipDesc` (atlas ID, grid cols/rows or explicit rects, fps, loop mode `.repeat | .once | .ping_pong`), `ClipDesc.sample(elapsed) -> UvRect`, `ClipDesc.sampleNormalized(t) -> UvRect`, and `ClipPlayer { clip, elapsed, playing }` with `advance(dt) -> bool`.
  - `src/game_render/vfx.zig` defines `VfxState`: consumes `RenderSnapshot` events where `ev.seq > self.last_seen_seq`, spawns muzzle flash / impact burst / particle sparks / expanding shockwave ring / decaying screen shake offset, and steps them with real `frame_dt` every frame regardless of `snap.phase`.
  - Include a clean procedural sprite-sheet atlas generated in pure Zig at startup (e.g., 4-frame muzzle flash + 6-frame impact burst + glowing reticle/badge icons embedded/synthesized into an RGBA pixel buffer uploaded via `createTexture`) so sprite-sheet animation works out-of-the-box in both `WorldPass`/`VfxPass` and `ClayUiPass` without blocking on external art files, while supporting external PNG assets identically.

### 8. Planned File Layout
```text
src/zrend/
  root.zig           # Public API surface + refAllDecls tests
  types.zig          # Color, Rect, UvRect, WorldPos, ScreenPos, BlendMode, Handles, Vertex2D
  viewport.zig       # ViewportTransform (uniform aspect-preserving fitBox, toScreen, scaleLen)
  schema.zig         # Schema(...), TargetDesc, AtlasDesc, FontDesc, ClipDesc, ShaderDesc, Resources
  clip.zig           # ClipPlayer, sample(), sampleNormalized()
  font.zig           # FontAtlas, GlyphMetric, UTF-8 measureText(), glyph iteration
  tess.zig           # Pure-Zig 2D tessellator (rect, rounded rect/border, line, circle, ring, quad)
  batch.zig          # SortedBatch, OrderedBatch, DrawItem, sort key packing, coalescing
  backend.zig        # BackendCapabilities, UniformBinding, comptime verifyBackend()
  pipeline.zig       # Pipeline(Schema, Backend, FrameCtx, Passes) comptime pass validator & runner
  null_backend.zig   # Headless NullBackend with handle validation & FrameStats telemetry

src/platform/
  render_raylib.zig  # Thin Raylib 6.2 / rlgl Backend + TTF FontAtlas loader

src/game_render/
  root.zig           # GameRenderSchema, GamePipeline, FrameCtx, ProceduralAtlas helper, headless tests
  grid.zig           # Pure-Zig warped gravity grid math (moved from platform/world_renderer.zig)
  world_pass.zig     # WorldPass (playfield visuals ported to SortedBatch + WorldPos/ViewportTransform)
  vfx.zig            # VfxState + VfxPass (RenderEvent consumer, frame_dt particles/clips/shake)
  clay_pass.zig      # ClayUiPass (Clay commands + UiCustomPayload sprites -> OrderedBatch)
```

## Risks / Trade-offs

- **[Risk] `rlgl` vertex/color/UV submission order or batch buffer overflow on dense frames** → Mitigation: In `RaylibBackend.submitMesh`, check `rlCheckRenderBatchLimit` before emitting triangle chunks, always set `rlColor4ub` and `rlTexCoord2f` before `rlVertex2f` (matching `rlgl`'s state machine), call `rlDrawRenderBatchActive()` prior to every scissor/blend/shader/target transition, and verify live rendering visually on `zig build run`.
- **[Risk] Visual discrepancy in Open Sans text metrics or glyph baseline alignment under 3b** → Mitigation: Extract exact `Font.recs`, `Font.glyphs` (`offsetX`, `offsetY`, `advanceX`), `baseSize`, and `glyphPadding` from Raylib's rasterized `rl.Font`, snap glyph positions to whole pixels just as [clay_raylib.zig](../../../../src/ui/clay_raylib.zig#L184-L192) did, and add unit tests asserting `FontAtlas.measureText` + glyph quad bounds across ASCII and Latin-1/typographic characters.
- **[Risk] Comptime error messages in `zrend.Pipeline` becoming cryptic on invalid pass signatures** → Mitigation: Write explicit, structured `@compileError` messages naming the pass type, parameter index/type, and target/resource name, and cover valid/expected pass graph invariants in `zrend` unit tests.
- **[Risk] `PrevPosition` drift when entities spawn or teleport on `loadStageSpec`** → Mitigation: Initialize `prev_pos = pos` (and `prev_aim_angle = aim_angle`) on spawn and stage load, and snapshot `prev = curr` at the start of each simulation tick before integration so freshly spawned projectiles or reloaded stages never streak across the arena.
- **[Risk] `raylib` Zig module may not re-export `rlgl` symbols directly** → Mitigation: Inspect `raylib` dependency exports first during implementation; if `rlgl` is separate, import `rlgl` cleanly in `src/platform/c.zig` alongside `raylib`.

## Migration Plan

1. **Build `src/zrend/` + `zrend` module tests first** (pure Zig, zero impact on running game).
2. **Add `RenderEvent` ring and `alpha` interpolation in `src/sim/`** with headless `gravity_sniper` unit tests verifying existing tests remain green.
3. **Implement `src/platform/render_raylib.zig`** conforming to `zrend.verifyBackend`.
4. **Implement `src/game_render/`** (`GameRenderSchema`, `WorldPass`, `VfxPass`, `ClayUiPass`, `VfxState`) and headless `NullBackend` full-pipeline tests.
5. **Switch `src/ui/` and `src/main.zig`** to `zrend.FontAtlas` + `GamePipeline` + `RaylibBackend`, then delete `src/platform/world_renderer.zig` and `src/ui/clay_raylib.zig`.
6. **Verify**: Run `zig build test` (all modules: `gravity_sniper`, `zrend`, `exe`) and `zig build` to confirm clean compilation and full test pass, plus manual visual verification via `zig build run`.
