# Spec Delta

## ADDED Requirements

### Requirement: Strict shader compilation validation
`RaylibBackend.createShader` SHALL reject compiled shaders that fail Raylib validity checks or fall back to Raylib's default shader ID, returning `error.ShaderCreationFailed` without registering an invalid handle or leaking GPU state.

#### Scenario: Invalid GLSL source fails shader creation cleanly
- **WHEN** `createShader` is invoked with malformed GLSL fragment source
- **THEN** `createShader` returns `error.ShaderCreationFailed`, does not insert a broken entry into the shader table, and leaves previously registered shaders unaffected

### Requirement: Deterministic offscreen PNG frame capture
`RaylibBackend` SHALL support redirecting swapchain rendering into an offscreen capture render target at explicit `(width, height)` dimensions and exporting the rendered pixels vertically oriented to a PNG file on disk, working reliably in both hidden-window and visible-window modes.

#### Scenario: Capturing a rendered frame to PNG at requested dimensions
- **WHEN** a caller enables offscreen capture at `(1280, 800)`, executes a pipeline frame, and exports to a `.png` file path
- **THEN** the backend renders the frame into the capture target, flips the texture image into top-left screen orientation, writes a valid `1280x800` PNG file, and releases temporary CPU image memory cleanly
