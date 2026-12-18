# raylib-render-backend Specification

## Purpose

Provides a thin Raylib 6.2 and `rlgl` execution backend implementing the `zrend` GPU contract for mesh submission, textures, offscreen render targets, shaders, blend/scissor state, and embedded TrueType font atlas creation.

## Requirements

### Requirement: Thin Raylib GPU backend contract conformance
The Raylib backend SHALL conform to the compile-time `zrend` backend contract using only low-level frame, target, texture, shader, scissor, blend, and indexed mesh operations, without implementing 2D shape or text layout helpers.

#### Scenario: Comptime backend verification
- **WHEN** `zrend.Pipeline` is instantiated with the Raylib backend
- **THEN** compile-time backend contract verification succeeds and declares support for textures, offscreen render targets, and shaders

### Requirement: Indexed mesh submission via rlgl
The Raylib backend SHALL execute indexed 2D vertex/index mesh batches through `rlgl` with the active texture bound, flushing active `rlgl` batches before any scissor, blend, shader, or render-target state change and respecting `rlgl` batch vertex limits.

#### Scenario: Large geometry batch exceeding rlgl internal buffer
- **WHEN** a pass submits an indexed mesh batch whose triangle vertex count exceeds a single `rlgl` internal batch buffer
- **THEN** the backend splits or flushes chunks cleanly without dropping triangles or corrupting vertex attributes

### Requirement: Default white texture for untextured primitives
The Raylib backend SHALL expose a valid `1x1` white texture handle so untextured geometric primitives render through the exact same textured mesh path as sprites and glyphs.

#### Scenario: Untextured primitive batch rendering
- **WHEN** `zrend` submits untextured rectangles, lines, or circles referencing the backend's `whiteTexture()` handle
- **THEN** the backend binds the white texture and renders the vertices with their exact vertex colors

### Requirement: Offscreen render target and shader lifecycle
The Raylib backend SHALL support creating, resizing, binding, clearing, and destroying offscreen render targets (`RenderTexture2D`) as well as loading, binding, uploading typed uniform values for, and destroying shaders (`Shader`).

#### Scenario: Render target lifecycle and resize
- **WHEN** a pipeline creates an offscreen render target, resizes it on viewport change, renders into it, and destroys it on teardown
- **THEN** the backend recreates the underlying `RenderTexture2D` at the new dimensions, releases the previous target, and frees all GPU resources during teardown

### Requirement: Embedded TrueType font atlas extraction
The Raylib backend SHALL rasterize embedded TrueType font bytes at configured pixel sizes into GPU textures and populate pure-Zig `zrend.FontAtlas` glyph metric tables, releasing intermediate CPU glyph data cleanly on unload.

#### Scenario: Native-size font atlas creation
- **WHEN** the application initializes font atlases from embedded Open Sans Regular and Semibold TTF data
- **THEN** each configured `(weight, size)` produces a valid GPU texture handle and populated `zrend.FontAtlas` whose metrics match the rasterized glyphs, and unloading frees all owned textures
