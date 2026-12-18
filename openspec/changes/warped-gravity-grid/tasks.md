# Tasks

## 1. Difficulty Type Cleanup

- [x] 1.1 Remove `RingStyle` and `Difficulty.ringVisibility()` from `src/sim/types.zig`, update `Difficulty.description()` strings to omit field-ring references (so the Title screen reflects preview/ghost/HUD differences cleanly), and verify `zig build test` passes with zero remaining `RingStyle` or `ringVisibility` references

## 2. Overhead Pseudo-3D Warped Gravity Grid

- [x] 2.1 Implement pure grid-warp math helpers in `src/platform/world_renderer.zig` (`edgeTaper`, additive softened inverse-square depth + anti-fold radial pinch, overhead perspective projection from arena center, and multi-stop depth-level color ramp) and add headless unit tests verifying: zero wells leaves vertices unwarped, higher mass yields greater sink depth, overlapping wells combine additively into a valley/saddle, border vertices remain pinned at exact boundary coordinates, and projected vertices always stay within `[0, WORLD_WIDTH] x [0, WORLD_HEIGHT]`; verify with `zig build test`
- [x] 2.2 Replace `drawTacticalGrid` with `drawWarpedGrid(vp, snap)` in `src/platform/world_renderer.zig` to render the subdivided `40`-unit grid (`20`-unit substeps) with zero per-frame heap allocation and depth-shaded segments strictly beneath gameplay entities, and remove concentric influence rings and circular field auras from `drawGravityWells` while keeping each well's lethal core, accretion rim, and moving-well dot anchored at its exact 2D physics hitbox; verify with `zig build && zig build test`

## 3. Visual & Integration Verification

- [ ] 3.1 Launch the application via `zig build run` and visually verify across multiple stages and difficulties (`Cadet`, `Sniper`, `Master`, `Blind`) that: heavier wells plunge noticeably deeper than lighter wells, neighboring wells form combined valleys/saddles, moving wells smoothly deform the grid in real time, grid edges remain pinned flush to the arena border across window resizes, lethal cores stay aligned above funnel mouths, and preview arcs/ghost trails/projectiles remain crisp above the grid
