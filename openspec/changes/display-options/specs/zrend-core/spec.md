# Spec Delta

## MODIFIED Requirements

### Requirement: Dynamic render target sizing
The pipeline SHALL manage target resizing automatically for `.viewport` targets tracking frame dimensions and SHALL support `.dynamic` offscreen targets resized explicitly at runtime via `resizeTarget` without reinitializing the pipeline.

#### Scenario: Frame dimensions change between frames
- **WHEN** a frame begins with new viewport dimensions for a viewport-sized render target
- **THEN** the pipeline resizes that target through the backend before any pass writing to it executes

#### Scenario: Dynamic target resized explicitly at runtime
- **WHEN** a caller invokes `resizeTarget` on a `.dynamic` schema render target with new dimensions `(w, h)`
- **THEN** the backend recreates the target only when dimensions differ, updates cached target dimensions seen by subsequent `WriteTarget` and `ReadTarget` passes, and leaks zero GPU resources

### Requirement: Comptime-verified backend contract and headless NullBackend
The system SHALL validate backend implementations at compile time against a minimal GPU execution contract including `BackendCapabilities` (`render_targets`, `shaders`, `target_origin_bottom_left`), SHALL populate `ReadTarget.uv` from `target_origin_bottom_left` so offscreen target sampling is backend-agnostic, and SHALL provide a headless `NullBackend` recording pass, batch, vertex, triangle, state-transition, and scissor telemetry.

#### Scenario: Headless pipeline verification via NullBackend
- **WHEN** a multi-pass pipeline executes a frame against `NullBackend`
- **THEN** `NullBackend` records exact pass, batch, triangle, and state-transition telemetry and verifies balanced scissor push/pop calls without requiring a GPU or window

#### Scenario: Backend target origin orientation normalized on ReadTarget
- **WHEN** a pass declares `ReadTarget` on a backend with `target_origin_bottom_left == true` versus `false`
- **THEN** `zrend.Pipeline` automatically supplies vertically flipped UVs (`v0 = 1, v1 = 0`) for bottom-left backends and standard UVs (`v0 = 0, v1 = 1`) for top-left backends
