# zrend-core Specification

## Purpose

Provides a standalone, pure-Zig (`std`-only) rendering engine core with compile-time resource and pass verification, pure-Zig 2D geometry and glyph-quad batching, coordinate-space safety, sprite-sheet animation, and headless testing support.

## Requirements

### Requirement: Pure-Zig module isolation
The `zrend` module SHALL depend exclusively on the Zig standard library (`std`) with zero imports of `zecs`, `raylib`, `clay`, or application modules.

#### Scenario: Headless build and test execution
- **WHEN** the `zrend` module tests are compiled and executed with `zig build test`
- **THEN** compilation succeeds without C headers, GPU libraries, or a windowing context

### Requirement: Declarative render schema and resource lifecycle
The system SHALL allow callers to declare render targets, texture atlases, fonts, sprite animation clips, and shaders with typed uniform structs in a compile-time schema that generates strongly typed resource identifiers and manages total resource creation and teardown.

#### Scenario: Strongly typed schema identifiers
- **WHEN** a caller defines a schema containing named targets, atlases, fonts, clips, and shaders
- **THEN** the schema exposes distinct compile-time identifier types for each resource kind and rejects cross-referencing an unknown atlas from a clip definition at compile time

#### Scenario: Total resource initialization and teardown
- **WHEN** a pipeline initializes and later deinitializes against a backend
- **THEN** every declared target, atlas, font, and shader resource is created during initialization and released cleanly during teardown with zero leaked allocations

### Requirement: Comptime pass signature validation
The pipeline SHALL inspect each render pass's declared target reads, target writes, resource bindings, shader uniform bindings, and batch writers at compile time and reject invalid pass graphs before runtime.

#### Scenario: Reject uninitialized render target read
- **WHEN** a pass declares a read of a non-swapchain render target that no earlier pass writes
- **THEN** compilation fails with a diagnostic identifying the uninitialized target read

#### Scenario: Reject target read-write feedback loop
- **WHEN** a single pass declares both a read and a write on the same render target
- **THEN** compilation fails with a diagnostic identifying the feedback loop

#### Scenario: Reject unsupported backend capability
- **WHEN** a pipeline uses offscreen render targets or custom shaders with a backend that reports that capability as unsupported
- **THEN** compilation fails with a diagnostic identifying the missing backend capability

#### Scenario: Enforce typed shader uniforms
- **WHEN** a pass binds uniforms for a declared shader
- **THEN** the compiler accepts only the exact uniform struct type declared for that shader in the schema

### Requirement: Dynamic render target sizing
The pipeline SHALL manage target resizing automatically for targets configured to track frame or viewport dimensions without requiring pass code to manage GPU target lifecycles.

#### Scenario: Frame dimensions change between frames
- **WHEN** a frame begins with new viewport dimensions for a viewport-sized render target
- **THEN** the pipeline resizes that target through the backend before any pass writing to it executes

### Requirement: Pure-Zig 2D tessellation and sorted batching
The system SHALL tessellate 2D primitives (rectangles, rounded rectangles, rounded borders, thick lines, circles, rings, and textured sprite quads) into indexed vertex buffers in pure Zig using grow-once pre-allocated arenas that incur zero per-frame allocations in steady state, and SHALL sort `SortedBatch` submissions by `(layer, sub_order, blend, shader, texture)` while coalescing adjacent compatible draw items into minimal backend mesh submissions.

#### Scenario: Coalescing same-material primitives
- **WHEN** a pass submits hundreds of untextured lines and circles on the same layer with identical blend mode and shader into a `SortedBatch`
- **THEN** flushing the batch coalesces them into a single contiguous indexed mesh submission using the backend's default white texture

#### Scenario: Layer ordering independent of submission order
- **WHEN** a pass submits an item on layer 20 followed by an item on layer 5 into a `SortedBatch`
- **THEN** flushing the batch emits the layer 5 geometry before the layer 20 geometry

#### Scenario: Zero steady-state frame allocations
- **WHEN** the pipeline renders repeated frames with bounded primitive counts after warmup
- **THEN** frame arenas are cleared retaining capacity and perform zero heap allocations during frame execution

### Requirement: Painter-ordered UI batching with scissor stack
The system SHALL provide an `OrderedBatch` that preserves exact submission order across overlapping primitives and scissor state transitions while coalescing only consecutive items with identical blend mode, shader, texture, and scissor rectangle.

#### Scenario: Preserve order across overlapping elements and scissors
- **WHEN** a pass submits a background rectangle, pushes a scissor rectangle, submits clipped text and a foreground rectangle, and pops the scissor rectangle
- **THEN** flushing emits draw batches and scissor changes in exact submission order without reordering across overlaps or scissor boundaries

### Requirement: Pure-Zig font atlas measurement and glyph-quad rendering
The system SHALL represent rasterized fonts as a pure-Zig `FontAtlas` storing glyph metrics and a texture handle, providing deterministic text measurement and emitting text as textured glyph quads through the shared mesh batcher without backend text drawing calls.

#### Scenario: Text measurement and quad emission consistency
- **WHEN** a caller measures a UTF-8 string with a `FontAtlas` and submits the same string for drawing at a screen position
- **THEN** measurement returns non-negative pixel dimensions derived from the glyph table and drawing emits one textured quad per visible glyph using the font's texture handle

### Requirement: Coordinate-space type safety and viewport projection
The system SHALL distinguish world-space coordinates from screen-space coordinates via distinct types and provide an aspect-preserving `ViewportTransform` that maps logical world coordinates uniformly into a screen viewport rectangle.

#### Scenario: Uniform aspect-preserving viewport fit
- **WHEN** a `ViewportTransform` fits a logical world rectangle into a wide or tall screen viewport
- **THEN** the fitted draw area stays completely inside the viewport, is centered with letterboxing or pillarboxing, and applies equal horizontal and vertical scale

### Requirement: Sprite-sheet animation sampling
The system SHALL provide pure-Zig sprite-sheet clip definitions and playback helpers supporting looping, one-shot, ping-pong, elapsed-time sampling, and normalized `0..1` progress sampling to produce UV sub-rectangles.

#### Scenario: One-shot and normalized clip sampling
- **WHEN** a caller samples a multi-frame one-shot clip past its total duration or samples a clip with normalized progress `t` in `[0.0, 1.0]`
- **THEN** the one-shot clip clamps to its final frame and reports completion, and normalized sampling returns the UV sub-rectangle corresponding to `t`

### Requirement: Comptime-verified backend contract and headless NullBackend
The system SHALL validate backend implementations at compile time against a minimal GPU execution contract and SHALL provide a built-in `NullBackend` that executes pipelines headlessly while recording pass counts, batch counts, vertex and triangle totals, shader/blend/target transitions, and scissor stack balance.

#### Scenario: Headless pipeline verification via NullBackend
- **WHEN** a multi-pass pipeline executes a frame against `NullBackend`
- **THEN** `NullBackend` records exact pass, batch, triangle, and state-transition telemetry and verifies balanced scissor push/pop calls without requiring a GPU or window
