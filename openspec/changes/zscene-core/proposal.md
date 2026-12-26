# Proposal

## Why

Gravity Sniper's reusable `z*` engine packages (`zecs`, `zrend`, `zaudio`, `zstorage`, `zlevel_editor`) currently have no scene/overlay lifecycle module. Without a reusable scene-stack abstraction, game modes and modal overlays (Title, Gameplay, Level Editor, Pause, Settings, Practice Select, Leaderboard) end up split across simulation phases and ad-hoc shell flags. Introducing a standalone, pure-Zig `src/zscene/` package establishes the reusable foundation for stacked scenes, suspension policies, and deferred transitions before migrating Gravity Sniper onto it in a follow-up change.

## What Changes

- Add a new `std`-only, game-agnostic Zig module `src/zscene/` with zero imports of `zecs`, `zrend`, `zaudio`, `zstorage`, `zlevel_editor`, `src/sim/`, `src/platform/`, Raylib, or Clay.
- Provide a comptime-parameterized scene stack `zscene.Stack(SceneUnion, Context, opts)` backed by a fixed-capacity tagged-union array and static dispatch over optional comptime-detected lifecycle hooks (`init`, `deinit`, `onEnter`, `onExit`, `onSuspend`, `onResume`, `update`, `backgroundUpdate`).
- Provide per-scene `Policy` (`blocks_input`, `blocks_update`, `blocks_render`) definable either as a static constant (`pub const policy`) or a dynamic method (`pub fn policy(*const Self) Policy`).
- Provide a bounded deferred `CommandQueue` (`push`, `pop`, `replace`, `popTo`, `reset`, `quit`) supporting typed per-scene launch payloads and deterministic, synchronous application at frame boundaries with rollback/error safety.
- Provide generic traversal and query helpers (`visibleSlice`, `topDownIndices`, `top`, `topId`, `contains`, `depth`, `shouldQuit`) so host games drive their own UI, rendering, and audio passes without coupling `zscene` to any presentation layer.
- Register the `zscene` module and a standalone `zig build zscene_tests` step (wired into `zig build test`) in `build.zig`.

## Capabilities

### New Capabilities
- `zscene-core`: Pure-Zig, comptime-verified scene stack, blocking/transparency policies, optional lifecycle and suspension hooks, deferred command queue with typed launch payloads, and stack traversal helpers.

### Modified Capabilities
<!-- None — this change introduces a standalone engine package without altering existing game runtime behavior. -->

## Impact

- New files under `src/zscene/` (`root.zig`, `policy.zig`, `commands.zig`, `stack.zig`).
- `build.zig`: registers `zscene` module, `zscene_tests` build step, and includes `zscene_tests` in `zig build test` (and exposes `zscene` to the executable module).
- Zero breaking changes to existing Gravity Sniper simulation, UI, audio, render, editor, or `--debug-io` code; Gravity Sniper integration is scoped to the follow-up `game-scene-stack` change.
