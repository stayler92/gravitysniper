# Spec Delta

## MODIFIED Requirements

### Requirement: Thin Raylib GPU backend contract conformance
The Raylib backend SHALL conform to the compile-time `zrend` backend contract using only low-level frame, target, texture, shader, scissor, blend, and indexed mesh operations, declaring `render_targets = true`, `shaders = true`, and `target_origin_bottom_left = true` to reflect OpenGL framebuffer orientation.

#### Scenario: Comptime backend verification
- **WHEN** `zrend.Pipeline` is instantiated with the Raylib backend
- **THEN** compile-time backend contract verification succeeds and declares support for textures, offscreen render targets, shaders, and bottom-left render-target origin

### Requirement: Embedded TrueType font atlas extraction
The Raylib backend SHALL rasterize embedded TrueType font bytes at scale-adjusted pixel sizes (`round(base_size * ui_scale)`) into GPU textures and populate pure-Zig `zrend.FontAtlas` glyph metric tables tagged with `raster_scale`, releasing intermediate CPU glyph data immediately and destroying prior GPU textures cleanly on rebuild or unload.

#### Scenario: Native-size font atlas creation
- **WHEN** the application initializes font atlases from embedded Open Sans Regular and Semibold TTF data
- **THEN** each configured `(weight, size)` produces a valid GPU texture handle and populated `zrend.FontAtlas` whose metrics match the rasterized glyphs, and unloading frees all owned textures

#### Scenario: Scale-aware font atlas re-rasterization
- **WHEN** `effective_ui_scale` changes (for example from `1.0` to `1.5` or `2.5`)
- **THEN** `loadFontSet` rasterizes each `(weight, size)` at `round(size * effective_ui_scale)` pixels, records `raster_scale`, and releases all previous font atlas textures without leaking GPU handles
