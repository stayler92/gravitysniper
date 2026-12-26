# zscene-core Specification

## Purpose

Defines the pure-Zig, backend- and game-agnostic scene stack core (`src/zscene/`): comptime-verified tagged-union scene stacks, per-scene blocking/transparency policies, optional lifecycle and suspension hooks, bounded deferred transition commands with typed launch payloads, and generic traversal views.

## ADDED Requirements

### Requirement: Pure-Zig game-agnostic package boundary
The `zscene` module (`src/zscene/`) SHALL depend solely on the Zig standard library (`std`) with zero imports of `zecs`, `zrend`, `zaudio`, `zstorage`, `zlevel_editor`, `src/sim/`, `src/platform/`, Raylib, Clay, or game-specific types, and SHALL build and pass its unit tests standalone via `zig build zscene_tests` as well as `zig build test`.

#### Scenario: Standalone module compilation and test execution
- **WHEN** `zig build zscene_tests` is executed
- **THEN** `src/zscene/` compiles and passes all unit tests without linking or importing any game or platform modules

### Requirement: Comptime tagged-union scene stack with static dispatch
`zscene` SHALL provide a comptime-parameterized scene stack `Stack(SceneUnion, Context, opts)` over a user-defined tagged union of scene types with a configurable fixed maximum depth (defaulting to a bounded stack capacity) and zero heap allocations in the stack or command queue hot paths.

#### Scenario: Comptime validation rejects non-tagged-union scene definitions
- **WHEN** `Stack` is instantiated with a valid tagged union of scene structs and a context type
- **THEN** `Stack` derives the scene identifier enum (`SceneId`), launch payload union (`Launch`), and static dispatch helpers at compile time

#### Scenario: Bounded stack overflow returns an explicit error
- **WHEN** a `push` command is applied while the scene stack is already at `max_depth`
- **THEN** `applyCommands` returns `error.StackFull` without corrupting existing stack entries

### Requirement: Static and dynamic per-scene blocking policies
Each scene type SHALL control stack traversal through a `Policy` specifying `blocks_input`, `blocks_update`, and `blocks_render` (each defaulting to `true`), declared either as a static constant (`pub const policy: Policy`) or as a dynamic instance method (`pub fn policy(*const Self) Policy`), or omitted to use all-blocking defaults.

#### Scenario: Static overlay policy allows rendering underneath while blocking update
- **WHEN** a translucent modal scene declares `blocks_update = true` and `blocks_render = false` on top of an opaque gameplay scene
- **THEN** the stack stops `update` at the modal scene while including both the gameplay scene and the modal scene in the bottom-up visible render slice

#### Scenario: Dynamic policy updates traversal at runtime
- **WHEN** a scene implements `pub fn policy(*const Self) Policy` and toggles `blocks_render` from `true` to `false` at runtime
- **THEN** subsequent calls to `visibleSlice` immediately reflect the updated policy without pushing or popping scenes

### Requirement: Optional comptime-detected lifecycle and suspension hooks
`zscene` SHALL statically invoke optional hooks (`init`, `deinit`, `onEnter`, `onExit`, `onSuspend`, `onResume`, `update`, `backgroundUpdate`) when declared on a scene type, and SHALL compile cleanly when a scene omits any subset of those hooks.

#### Scenario: Push and pop invoke suspension and resume hooks in deterministic order
- **WHEN** scene B is pushed onto active scene A and later popped
- **THEN** `applyCommands` invokes `A.onSuspend`, then `B.init` and `B.onEnter`, and on pop invokes `B.onExit` and `B.deinit`, then `A.onResume`

#### Scenario: Replace swaps the top scene without resuming or double-suspending lower scenes
- **WHEN** scene B is stacked above suspended scene A and `replace(C)` is applied
- **THEN** `B.onExit` and `B.deinit` execute followed by `C.init` and `C.onEnter`, while scene A remains suspended without spurious `onResume` or `onSuspend` calls

#### Scenario: Suspended scenes receive background updates when opted in
- **WHEN** scene B (`blocks_update = true`) covers scene A and `stack.update(&ctx, &cmds, dt)` runs
- **THEN** `B.update` runs, `A.update` is skipped, and `A.backgroundUpdate` runs if declared on A

#### Scenario: Failed scene initialization preserves stack integrity
- **WHEN** `B.init` returns an error during `push(B)` on top of scene A
- **THEN** `applyCommands` propagates the error, does not leave a partially constructed entry on the stack, and ensures scene A remains the active top scene (resuming A if it was suspended)

### Requirement: Bounded deferred command queue with typed launch payloads
Scenes SHALL request stack transitions exclusively through a bounded deferred `CommandQueue` supporting `push`, `pop`, `replace`, `popTo`, `reset` (clear and push), and `quit`, where each scene launch variant carries that scene's declared `LaunchArgs` type (defaulting to `void`), and commands SHALL execute in FIFO order only when `applyCommands` is called.

#### Scenario: Scene mutations are deferred until applyCommands
- **WHEN** a scene calls `cmds.push(...)` or `cmds.pop()` inside `update`
- **THEN** the active stack depth and top scene remain unchanged until `applyCommands` runs at the frame boundary

#### Scenario: Typed launch payloads initialize target scenes
- **WHEN** a caller enqueues `cmds.reset(.{ .gameplay = .{ .hole = 3 } })`
- **THEN** `applyCommands` unwinds all existing scenes top-to-bottom (`onExit` + `deinit`) and initializes the new root scene with `hole = 3`

#### Scenario: popTo unwinds to the nearest matching scene
- **WHEN** stack contains `[A, B, C, D]` and `cmds.popTo(.B)` is applied
- **THEN** `D` and `C` exit and deinit in top-to-bottom order, `B.onResume` is called, and `B` becomes the active top scene

#### Scenario: Quit command flags termination without forcing stack teardown
- **WHEN** a scene enqueues `cmds.quit()` and `applyCommands` runs
- **THEN** `stack.shouldQuit()` returns `true` while stack teardown remains cleanly driven by `stack.deinit(&ctx)`

### Requirement: Generic stack traversal and query views
`Stack` SHALL expose allocation-free traversal and query helpers (`visibleSlice`, `topDownIndices`, `top`, `topId`, `contains`, `depth`, `isEmpty`, `shouldQuit`) so host applications can execute UI, render, input, and audio passes without `zscene` knowing about presentation subsystems.

#### Scenario: Visible slice starts at the lowest opaque scene and proceeds bottom-to-top
- **WHEN** stack contains `[Title (opaque), Gameplay (opaque), Pause (translucent), Settings (translucent)]`
- **THEN** `visibleSlice()` yields `[Gameplay, Pause, Settings]` in bottom-to-top order and omits `Title`

#### Scenario: Top-down traversal inspects overlays before underlying scenes
- **WHEN** a host queries `topDownIndices()` on `[Gameplay, Pause, Settings]`
- **THEN** indices are yielded in order `[2, 1, 0]` so input and audio policies inspect `Settings`, then `Pause`, then `Gameplay`
