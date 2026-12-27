# Gravity Sniper — TODOs

Tracked backlog of bugs and UX improvements split out for focused sessions.

## 1. Settings: Display Resolution & Cursor Alignment *(Complete)*

- [x] **1a. Windowed mode resolution resize:** Restore maximized windows, center before resizing, and reconcile the size accepted by the window manager.
- [x] **1b. Cursor alignment after resolution changes:** Use the actual framebuffer and current client pointer for UI and editor input, including Keep and Revert.

## 2. Level Editor Ergonomics

- [ ] **2a. Wormhole pair radius sync:** Editing the second wormhole's radius changes its gizmo/inspector without affecting the first wormhole or the simulated/rendered pair (`populateHoleSpec` reads only hole A's radius while `WormholePairSpec` has one shared `radius`). Decide between syncing paired shapes via schema (`pair_sync_shape`) vs. supporting independent `radius_a` / `radius_b`.
- [x] **2b & 2c. Draw.io-style line/box manipulation for Reflectors & Walls:** Drag to draw reflectors, walls and rectangular speed zones, or click to stamp the default. All eight rectangle handles and both segment endpoints pin the opposite side, with Ctrl (center), Shift (square / 45°) and Alt (no snap) modifiers. `.level.json` geometry is unchanged and walls stay axis-aligned (see 2f).
- [ ] **2d. Clarify `PLAY t` toolbar button:** The motion-preview toggle (`PLAY t` / `t=0.0s` / `0`) sits near `PLAYTEST` and looks cryptic—especially on static levels where it visibly does nothing. Rename/restyle or dim/hide when no moving entities exist.
- [x] **2e. Orbit start position (phase) editing:** Orbit has separate radius and start-phase canvas handles, and the inspector exposes a 0–360° Start Phase slider for Orbit and Patrol. Phases are still stored in radians and match `MotionPath.positionAt`.
- [ ] **2f. Rotated Wall Blocks & Rectangular Speed Zones in `src/sim/`** *(deferred)*: `BlockSpec` and rectangular `SpeedZoneSpec` shapes are axis-aligned in collision, so the editor keeps their rotation at zero. Supporting angled boxes needs an orientation in the specs, oriented collision and zone tests, adapter and render support, then `supports_rotation` in the schema.

## 3. Engine Subsystems

Candidate reusable `z*` engine subsystems surfaced while evolving Gravity Sniper.

- [x] **3a. Scene Stack & Overlay Flow (`zscene`):** Implemented standalone pure-Zig `src/zscene/` (`Stack`, `Policy`, `CommandQueue`) and migrated Gravity Sniper (`src/scenes/`, `AppHost`/`AppServices`, pure `src/sim/` `RunPhase`, layered `UiShell`, opaque `FocusNavigator` scopes, `AudioSceneDirective`, `DesktopApp`, and `--debug-io`) onto the unified scene stack.

## 4. Rendering Performance & `zrend` Pipeline

Post-procedural-grid baseline (`01_black_hole` Hole 5, 1280×800): **~0.34 ms** ReleaseFast / **~2.12 ms** Debug (`Flush` is 47% of ReleaseFast and 74% of Debug).

- [ ] **4a. Optimize C deps (`raylib`, `clay_zig`) in Debug builds (`build.zig`):** Build `raylib` and `clay_zig` with `.optimize = .release_fast` by default even in Debug (optionally gated behind a `-Ddebug_deps` build flag) for a trivial Debug-mode `Flush` + UI layout speedup without sacrificing debuggability of Zig code.
- [ ] **4b. Dynamic indexed VBO/EBO in `RaylibBackend.submitMesh` (`src/platform/render_raylib.zig`):** Replace the per-index `rlColor4ub` / `rlTexCoord2f` / `rlVertex2f` immediate-mode loop with a reusable VAO + dynamic VBO/EBO (`rlUpdateVertexBuffer` + `rlDrawVertexArrayElements`, chunked for `u16` indices if >65k verts) to remove the linear-in-vertex CPU bottleneck (~2.1 ms → <0.5 ms Debug; ~0.34 → ~0.20 ms ReleaseFast; keeps headroom as particles/trails/editor overlays grow).
- [ ] **4c. `zrend.Pipeline` FBO & empty-pass hygiene (`src/zrend/pipeline.zig`):** Coalesce consecutive passes writing the same render target (`GravityLens → World → Vfx` on `.scene`, `Present → ClayUi` on `.swapchain`) to avoid redundant `EndTextureMode`/`BeginTextureMode` + batch flushes, and skip binding/unbinding FBOs for empty `.load` passes (e.g., `Vfx` with 0 items).
- [ ] **4d. Reduce `ClayUi` draw-call interleaving (`src/game_render/clay_pass.zig`) *(low priority — revisit only if heavy screens like Level Editor regress)*:** Currently ~38 draws in HUD / ~83 with F3 open (~0.09 ms ReleaseFast) due to alternating white-texture rects and font-atlas glyph quads in painter's order.
