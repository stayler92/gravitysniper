# Tasks: zscene-core

## 1. Core Types & Policy (`src/zscene/policy.zig`)

- [x] 1.1 Create `src/zscene/policy.zig` defining `Policy` (`blocks_input`, `blocks_update`, `blocks_render`, all defaulting to `true`), convenience presets (`opaque_blocking`, `modal_overlay`, `passthrough_overlay`), and comptime-resolved `resolvePolicy(scene_ptr)` supporting static `pub const policy: Policy`, dynamic `pub fn policy(*const Self) Policy`, or omitted policy. Verify via unit tests in `policy.zig` covering static, dynamic, and default policy resolution.

## 2. Deferred Commands & Launch Payloads (`src/zscene/commands.zig`)

- [x] 2.1 Create `src/zscene/commands.zig` implementing comptime `LaunchUnion(SceneUnion)` (deriving per-variant payload types from optional `pub const LaunchArgs` or `void`) and bounded `CommandQueue(SceneUnion, max_commands)` supporting `push`, `pop`, `replace`, `popTo`, `reset`, `quit`, `clear`, and `isEmpty` with explicit `error.CommandQueueFull` on overflow. Verify via unit tests covering typed launch payloads, FIFO order, and overflow behavior.

## 3. Scene Stack Engine (`src/zscene/stack.zig`)

- [x] 3.1 Implement `Stack(SceneUnion, Context, opts)` in `src/zscene/stack.zig` with comptime validation of `SceneUnion`, fixed-capacity storage (`max_depth` default 8), `init`, `deinit` (unwinding top-to-bottom via `onExit` + `deinit`), and static `@hasDecl` hook dispatch for `init`, `deinit`, `onEnter`, `onExit`, `onSuspend`, `onResume`, `update`, and `backgroundUpdate`. Verify scenes omitting any subset of optional hooks compile cleanly.
- [x] 3.2 Implement `applyCommands(&ctx, &cmds)` handling `push`, `pop`, `replace`, `popTo`, `reset`, and `quit` with construct-before-mutate error safety (failed `init` leaves existing stack untouched, `error.StackFull` on overflow, `error.SceneNotFound` when `popTo` target is absent). Verify hook ordering (`onSuspend`/`onEnter`/`onExit`/`onResume`) and error rollback via dedicated unit tests.
- [x] 3.3 Implement `update(&ctx, &cmds, dt)` (top-down until first `blocks_update`, then `backgroundUpdate` for suspended scenes that declare it) and allocation-free traversal/query helpers (`visibleSlice`, `topDownIndices`, `top`, `topId`, `contains`, `depth`, `isEmpty`, `shouldQuit`). Verify with unit tests covering opaque/translucent stacks, dynamic policy changes, and suspended `backgroundUpdate` execution.

## 4. Module Entry & Build Integration

- [x] 4.1 Create `src/zscene/root.zig` re-exporting `Policy`, `LaunchUnion`, `CommandQueue`, `Stack`, `StackOptions`, and aggregating all module tests. Confirm zero imports outside `std`.
- [x] 4.2 Register `zscene` module, expose it to `exe`, add `zig build zscene_tests`, and wire `zscene_tests` into `zig build test` in `build.zig`. Verify with `zig build zscene_tests` and `zig build test` both passing with zero warnings or leaks.
