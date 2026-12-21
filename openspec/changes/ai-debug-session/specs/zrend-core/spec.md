# Spec Delta

## ADDED Requirements

### Requirement: Atomic shader reload preserving previous valid shader on error
`Schema.Resources` and `zrend.Pipeline` SHALL provide a typed `reloadShader` method that compiles replacement `ShaderSource` through the backend before modifying resource state, swapping the stored handle and destroying the previous shader only upon success, and leaving the previous shader active and untouched if compilation fails.

#### Scenario: Successful shader reload swaps handle and destroys previous shader
- **WHEN** `pipeline.reloadShader(&backend, .black_hole, new_src)` succeeds on `NullBackend` or a GPU backend
- **THEN** the schema resource stores the newly created shader handle, the previous shader handle is destroyed cleanly, and subsequent render passes bind the new handle

#### Scenario: Failed shader reload preserves active shader without leaks
- **WHEN** `pipeline.reloadShader(&backend, .black_hole, bad_src)` fails during `backend.createShader`
- **THEN** `reloadShader` returns the backend error, the previously active shader handle remains stored and valid, and subsequent render passes continue rendering without invalid handle uses
