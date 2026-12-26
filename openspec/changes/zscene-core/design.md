# Design: zscene-core

## Context

See `proposal.md` for motivation. Gravity Sniper's engine packages (`src/zrend/`, `src/zaudio/`, `src/zstorage/`, `src/zlevel_editor/`) are all `std`-only, pure-Zig modules with zero cross-dependencies, comptime-verified schemas, and allocation-free fixed-capacity hot paths. `src/zscene/` follows this exact pattern so it can be developed, tested, and reused standalone before Gravity Sniper migrates onto it in the follow-up `game-scene-stack` change.

## Goals / Non-Goals

**Goals:**
- Provide a small, deep, idiomatic Zig scene-stack package (`src/zscene/`) with zero imports outside `std`.
- Support arbitrary concrete scene structs via a comptime tagged union so scenes may own an ECS world, a level editor, lightweight UI state, or nothing at all.
- Guarantee safe, deterministic transition semantics via a deferred `CommandQueue` applied at frame boundaries.
- Expose clean read-only traversal helpers so host applications implement their own UI, rendering, input, and audio passes.

**Non-Goals:**
- Depending on `zecs`, `zrend`, `zaudio`, `zstorage`, Clay, or Raylib.
- Built-in animated/timed transitions (fades, wipes, async loading screens) in v1 — transitions apply synchronously at `applyCommands` while preserving a clean seam for a future transition wrapper.
- Runtime plugin/vtable dynamic scene registration.
- Migrating Gravity Sniper's existing `DesktopApp`, `DebugSession`, `sim`, `ui`, or `game_audio` (handled in `game-scene-stack`).

## Decisions

### 1. Comptime Tagged-Union Stack (`Stack(SceneUnion, Context, opts)`) over Type-Erased Vtables
- **Choice:** Parameterize `Stack` on a game-defined tagged union `SceneUnion` (e.g., `union(enum) { title: TitleScene, gameplay: GameplayScene, ... }`), an opaque host `Context` type, and `Options{ max_depth = 8, max_commands = 16 }`.
- **Rationale:** Matches `zrend`/`zaudio`/`zstorage` comptime idioms; eliminates indirect vtable calls and heap allocation per push/pop; gives callers a strongly typed `SceneId = std.meta.Tag(SceneUnion)` for `topId()`, `contains(id)`, and `popTo(id)`.
- **Alternative considered:** `*anyopaque` + `SceneVtable` with per-scene heap allocations. Rejected because it adds boilerplate, weakens static typing, and is unnecessary without dynamic third-party scene plugins.
- **Large-scene note:** Because a tagged union is sized to its largest variant, heavy scenes (owning `Game` or `EditorHost`) should store heap-allocated pointers (`*Game`, `*EditorHost`) inside small scene structs. `zscene` remains agnostic to how a scene allocates its internal state.

### 2. Per-Scene Typed `LaunchArgs` Derived at Comptime
- **Choice:** For each variant `field` of `SceneUnion`, if `field.type` declares `pub const LaunchArgs = T;`, the generated `Launch` tagged union has payload type `T` for that variant; otherwise its payload type is `void`.
- **Rationale:** Lets callers write `cmds.reset(.{ .gameplay = .{ .practice_hole = 3 } })` or `cmds.push(.settings)` with full compile-time type safety and zero casting or global hand-off scratch fields.
- **Initialization convention:** `zscene` invokes `Scene.init(ctx, args)` when `LaunchArgs != void` (or `Scene.init(ctx)` when `LaunchArgs == void`, or defaults to `.{}` when `init` is omitted).

### 3. Optional Hooks via `@hasDecl` + Static or Dynamic `Policy`
- **Choice:** Detect optional hooks at comptime (`init`, `deinit`, `onEnter`, `onExit`, `onSuspend`, `onResume`, `update`, `backgroundUpdate`) and detect `policy` as either `pub const policy: Policy` or `pub fn policy(*const Self) Policy` (defaulting to all-blocking `Policy.opaque_blocking`).
- **Rationale:** Simple overlay scenes only write the hooks they actually need (no empty stub boilerplate), while complex scenes like `EditorScene` can opt into `backgroundUpdate` (e.g., polling background solver workers while suspended) or dynamic policies.

### 4. Deferred FIFO `CommandQueue` with Error-Safe `applyCommands`
- **Choice:** Scenes enqueue commands into a fixed-capacity `CommandQueue(Launch, SceneId, max_commands)` during `update` or host event dispatch; the host flushes commands via `stack.applyCommands(&ctx)` at a controlled point in the frame.
- **Lifecycle order per command:**
  - `push(launch)`: check capacity first (`error.StackFull`), initialize new scene **before** mutating the stack (or if `onSuspend` runs first, ensure `errdefer` restores consistency). Specifically: construct `new_scene = try initScene(ctx, launch)` first, *then* call `old_top.onSuspend(ctx)`, push `new_scene`, and call `new_top.onEnter(ctx)`. Constructing first guarantees that an `init` failure leaves the stack completely untouched with zero spurious `onSuspend`/`onResume` churn!
  - `pop()`: require non-empty stack (no-op if empty), call `old_top.onExit(ctx)` + `old_top.deinit(ctx)`, decrement depth, then call `new_top.onResume(ctx)` if a scene remains.
  - `replace(launch)`: construct `new_scene` first so `init` failure leaves the old scene intact; then `old_top.onExit(ctx)` + `old_top.deinit(ctx)`, overwrite top slot, and call `new_top.onEnter(ctx)`. (Underlying scenes stay suspended.)
  - `popTo(id)`: if `id` is present on the stack (searching top-down), pop scenes above it (`onExit` + `deinit` top-down) and call `target.onResume(ctx)` if at least one scene was popped. If `id` is not present, return `error.SceneNotFound`.
  - `reset(launch)`: construct `new_scene` first so an `init` error does not wipe the running stack (note: if a scene must release a singleton resource before replacement, callers can `pop`/`replace` or allocate fresh state); then unwind existing entries top-to-bottom (`onExit` + `deinit`), place `new_scene` at slot 0, and call `new_scene.onEnter(ctx)`.
  - `quit()`: sets `quit_requested = true`.
- **Re-entrancy safety:** `onEnter`/`onResume`/`onExit` take `&ctx` (not `&cmds`) by default, or if `applyCommands` processes a drained snapshot of queued commands, commands enqueued from hooks cannot corrupt iteration. Keeping hooks focused on state setup/teardown (`onEnter(self, ctx)`, `onExit(self, ctx)`, `onSuspend(self, ctx)`, `onResume(self, ctx)`) keeps transition graphs simple and acyclic.

### 5. Module File Layout
- `src/zscene/root.zig` — public re-exports + test aggregator.
- `src/zscene/policy.zig` — `Policy` struct (`blocks_input`, `blocks_update`, `blocks_render`) and presets (`opaque_blocking`, `modal_overlay`, `passthrough_overlay`), plus comptime policy resolution helper.
- `src/zscene/commands.zig` — `LaunchUnion(SceneUnion)` comptime generator and bounded `CommandQueue(SceneUnion, max_commands)`.
- `src/zscene/stack.zig` — `Stack(SceneUnion, Context, opts)` implementation, traversal helpers (`visibleSlice`, `topDownIndices`, `top`, `topId`, `contains`), and comprehensive unit tests.

## Risks / Trade-offs

- **Construct-before-destroy in `reset` / `replace`:** Constructing the new scene before tearing down old scenes protects against leaving an empty stack on `OutOfMemory`, at the cost of briefly having both the old and new scene alive simultaneously during a swap. For pointer-backed scenes (e.g., two `*Game` instances), memory footprint is small (~few hundred KB) and avoids dangling/empty stack states. If a future scene ever owns an exclusive OS resource (like a hardware handle), it should live in `Context` rather than per-scene ownership.
- **Fixed `max_depth` / `max_commands`:** Bounded arrays keep hot paths allocation-free; `max_depth = 8` and `max_commands = 16` are generous defaults and configurable via `opts`.
- **No built-in fade transitions in v1:** Synchronous `applyCommands` keeps v1 lean and testable; a future `TransitionController` can wrap `CommandQueue` and call `applyCommands` at the midpoint of a fade without changing `Stack` internals.
