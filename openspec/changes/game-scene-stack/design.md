# Design: game-scene-stack

## Context

See `proposal.md` for motivation. This change builds directly on the standalone `src/zscene/` module introduced by `zscene-core` and migrates Gravity Sniper's application shell, simulation boundary, UI composition, audio director, desktop loop, and `--debug-io` session onto a single scene-stack architecture.

## Goals / Non-Goals

**Goals:**
- Remove all UI/navigation state (`.title`, `.practice_select`, `.leaderboard`, `.paused`, `.settings`, `phase_before_settings`, `quit_requested`) from `src/sim/` in one clean API evolution with zero compatibility shims.
- Implement Gravity Sniper's concrete scenes under `src/scenes/` on top of `zscene.Stack` with isolated per-scene world ownership.
- Share one platform-agnostic `AppHost` (owning `AppServices` + `zscene.Stack`) across both `DesktopApp` and `DebugSession`.
- Evolve `UiShell`, `FocusNavigator`, and `GameAudio` cleanly so adding future scenes/modes requires zero edits to central screen or audio switches.

**Non-Goals:**
- Changing `GamePipeline`'s render pass graph (`src/game_render/` continues to take one `*const RenderSnapshot`, optional `*const EditorRenderOverlay`, and `clay_commands`).
- Adding animated fade/wipe scene transitions (synchronous `applyCommands` per `zscene-core` v1).
- Pulling `hole_clear` or `course_complete` summary screens out of `GameplayScene` into a separate overlay (they directly read and mutate `GameplayScene`'s active `Game`).
- Rewriting `zlevel_editor` internals or changing level/pack file formats.

## Decisions

### 1. Narrow `src/sim/` `RunPhase` to 4 Simulation States
- **Choice:** `pub const RunPhase = enum(u8) { idle, playing, hole_clear, course_complete };`
- **Rationale:** Auditing `src/sim/systems.zig` and `src/sim/render_system.zig` confirms ECS systems only check `phase == .playing` and transition to `.hole_clear` / `.course_complete`. `.idle` represents a loaded preview world (e.g., Title Hole 1 backdrop) that does not accept gameplay shots or advance play timers.
- **Migration:** Delete `phase_before_settings` from `RunState` and delete `quit_requested`, `shouldQuit`, `requestQuit`, `openPracticeSelect`, `openLeaderboard`, `togglePause`, `openSettings`, `closeSettings`, and `returnToTitle` from `Game`. Update `sim/game.zig` unit tests to test pure sim lifecycle only (moving Pause/Settings/Title transition tests to `AppHost` tests).

### 2. Concrete Scene Roster (`src/scenes/`) & Pointer-Backed Heavy Worlds
- **Choice:** Define `AppScene = union(enum)` in `src/scenes/root.zig` with 7 variants:
  - `title: TitleScene` — opaque (`Policy.opaque_blocking`); owns heap-allocated `*Game` synced to Hole 1 of the active pack (re-synced when `step_pack` / `select_pack` changes `selected_pack_index`). Audio: `music_mood = .title`, `duck_music = false`.
  - `gameplay: GameplayScene` — opaque (`Policy.opaque_blocking`); `LaunchArgs = union(enum) { course, practice: u32 }`; owns heap-allocated `*Game`, renders HUD + `.hole_clear`/`.course_complete` summary cards. `onSuspend` calls `game.setInput(.{})` so held aim/power keys never stick across Pause. Audio: `music_mood = .play`, `duck_music = false`.
  - `editor: EditorScene` — opaque (`Policy.opaque_blocking`); comptime-gated on `app_build_options.enable_editor` (zero-size stub when disabled); owns heap-allocated `*EditorHost`. `onSuspend` cancels any active editor drag; `backgroundUpdate` calls `eh.pollSolver()` so background solvability checks finish while `SettingsOverlay` is open. Audio: `music_mood = .title` (or `.play` while playtesting via dynamic audio policy), `duck_music = false`.
  - `practice_select: PracticeSelectOverlay` — translucent (`Policy.modal_overlay`); pushed on `TitleScene` or `PauseOverlay`. Esc/Back pops; selecting a hole calls `cmds.reset(.{ .gameplay = .{ .practice = hole_idx } })`. Audio: `music_mood = null` (inherits caller), `duck_music = false`.
  - `leaderboard: LeaderboardOverlay` — translucent (`Policy.modal_overlay`); pushed on `TitleScene`. Esc/Back pops. Audio: `music_mood = null`, `duck_music = false`.
  - `pause: PauseOverlay` — translucent (`Policy.modal_overlay`); pushed on `GameplayScene`. Resume/Esc pops; Replay Hole resets to `.{ .gameplay = .{ .practice = current_hole } }`; Restart Course resets to `.{ .gameplay = .course }`; Choose Hole pushes `.practice_select`; Settings pushes `.settings`; Main Menu resets to `.title`. Audio: `music_mood = null`, `duck_music = true`.
  - `settings: SettingsOverlay` — translucent (`Policy.modal_overlay`); pushed on `TitleScene`, `PauseOverlay`, or `EditorScene`. `onEnter` syncs `display_draft` and clears `capturing_action`; Esc/Close reverts active `display_confirm` or pops. Audio: `music_mood = null`, `duck_music = true`.
- **Rationale:** Every transition is pure `push` / `pop` / `reset` with zero cross-scene callbacks, and pointer-backed `*Game` / `*EditorHost` keeps `AppScene` small (~64 bytes) and address-stable.

### 3. Shared `AppServices` + `AppHost` Across `DesktopApp` and `DebugSession`
- **Choice:** Evolve `src/app_shell.zig` from `AppState` (which held `mode: AppMode` and `editor_settings_open`) into:
  - `AppServices`: persistent cross-scene state (`bindings`, `capturing_action`, `settings_tab`, `perf_metrics`, `show_perf`, `show_gravity`, `audio`, `display`, `display_draft`, `display_confirm`, `display_apply_requested`, `settings_dirty`, `catalog`, `selected_pack_index`, `leaderboard`, `leaderboard_tab`, `leaderboard_dirty`, `player_name_buf`, `content_store` handle, `allocator`).
  - `AppHost`: owns `services: AppServices`, `stack: zscene.Stack(AppScene, AppContext, .{})`, and `cmds: zscene.CommandQueue(AppScene, 16)`. Exposes unified per-frame methods (`stepFrame`, `buildUi`, `dispatchEvents`, `activeSnapshot`, `activeEditorOverlay`, `resolveAudioDirective`, `shouldQuit`) consumed by both `DesktopApp` and `DebugSession`.
- **Rationale:** Eliminates duplicated frame/dispatch logic between `desktop_app.zig` and `debug_io.zig`. `--debug-io`'s `inspect` gains a `"scenes"` array (`stack` bottom-to-top tag names, e.g. `["gameplay", "pause", "settings"]`) while `"snapshot"` continues to serialize the active root scene's `RenderSnapshot` (with pure `RunPhase`).
- **DebugSession snapshot compatibility:** `--debug-io`'s `save_snapshot` / `load_snapshot` commands operate on the active `Game` (when root is `TitleScene` or `GameplayScene`), returning a clean JSON error if invoked in a scene without a `Game` (e.g., `EditorScene`).

### 4. Layered `UiShell` (`beginFrame` / `endFrame`) & Opaque Focus Keys
- **Choice:**
  - Replace `FocusNavigator.memory: std.EnumArray(RunPhase, u32)` with a small fixed-capacity associative map `[MAX_FOCUS_SCOPES]struct { key: u32, focused_id: u32 }` (e.g., `MAX_FOCUS_SCOPES = 16`) keyed by an opaque `focus_key: u32` (`@intFromEnum(scene_id)` or composite `(scene_id << 8) | sub_state` so `GameplayScene`'s `.hole_clear`/`.course_complete` or `EditorScene`'s `.menu` each keep independent focus memory).
  - Replace monolithic `UiShell.buildFrame` with:
    1. `ui.beginFrame(surface, input, focus_key)` — resets scratch buffers, updates `FocusNavigator`, calls `clay.beginLayout()`.
    2. Caller loops over `stack.visibleSlice()` bottom-to-top: sets `ui.setPointerSuppressed(!is_top)` and calls `scene.buildUi(&ui, view)`.
    3. `ui.endFrame(floating_view)` — clears `pointer_suppressed`, builds optional global floating tool windows (`gravity_window`, `perf_window`), runs `clay.endLayout()`, captures `playfield_box` and floating occluders, resolves keyboard focus, and records `last_feedback`.
- **Rationale:** Decouples `src/ui/` from `RunPhase` screen routing; guarantees modal pointer suppression across arbitrary stack depths; preserves `UiShell`'s exclusive drag ownership and floating tool window z-order (`z = 41 -> 40`).

### 5. Scene-Stack Audio Directive in `GameAudio`
- **Choice:** Add `AudioSceneDirective = struct { music_mood: ?MusicMood = null, duck_music: bool = false }` to `AudioFrameInput` in `src/game_audio/director.zig`.
  - `AppHost.resolveAudioDirective()` walks `stack.topDownIndices()`: the first scene with non-null `music_mood` picks the desired track (`title` -> `.bgm_title`, `play` -> `.bgm_play`), and `duck_music` is `true` if any visible/active overlay sets `duck_music = true`.
  - `GameAudio` stops inspecting `snapshot.phase` for `.title`/`.paused`/`.settings`, reading `snapshot.phase` only for `.hole_clear` / `.course_complete` stingers and `snapshot.eventSlice()` for spatial SFX.
- **Rationale:** Cleanly separates presentation-layer music/ducking policy from simulation outcomes and automatically fixes Settings ducking over the Level Editor.

## Risks / Trade-offs

- **Touch surface across tests (`sim/game.zig`, `ui/shell_tests.zig`, `game_audio/director.zig`, `debug_io.zig`):** Narrowing `RunPhase` and evolving `UiShell`/`GameAudio` updates existing test suites. **Mitigation:** Migrate each layer's tests directly in the same change per `AGENTS.md` §3, and add dedicated `AppHost` integration tests covering Title -> PracticeSelect -> Gameplay -> Pause -> Settings -> Editor stack flows and `--debug-io` parity.
- **Title background pack switching:** Because `TitleScene` owns its own preview `*Game`, changing `selected_pack_index` via `step_pack`/`select_pack` must sync the preview `*Game` in `TitleScene` (and similarly `GameplayScene` always clones the active pack at launch). **Mitigation:** `TitleScene` observes `services.catalog_revision` / `selected_pack_index` (or handles `.step_pack`/`.select_pack` directly) to keep its Hole 1 preview in sync.
- **Editor `onSuspend` drag cleanup:** If a user opens Settings while dragging a gizmo handle in `EditorHost`, cancelling the active drag requires a small helper on `EditorHost` (calling `editor.cancelDrag()` or resetting drag state). **Mitigation:** Add a tiny `EditorHost.cancelTransientInteraction()` method called by `EditorScene.onSuspend`.

## Migration Plan

1. Verify `zscene-core` is implemented and passing `zig build zscene_tests`.
2. Narrow `src/sim/` `RunPhase` and `Game` APIs and update `src/sim/` unit tests.
3. Evolve `src/ui/focus.zig`, `src/ui/shell.zig`, `src/ui/contract.zig`, and `src/game_audio/director.zig` + their unit tests.
4. Implement `src/scenes/` and evolve `src/app_shell.zig` into `AppServices` + `AppHost`.
5. Cut over `src/desktop_app.zig` and `src/debug_io.zig` + `src/debug_io/inspect.zig` to drive `AppHost` directly, deleting obsolete `AppMode` / `editor_settings_open` / `EditorSlot` plumbing.
6. Run `zig build test` (both default `-Denable_editor=true` and `-Denable_editor=false`) to verify full parity and zero leaks.
