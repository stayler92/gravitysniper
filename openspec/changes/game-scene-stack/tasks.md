# Tasks: game-scene-stack

## 1. Narrow `src/sim/` to Pure Simulation Phases

- [x] 1.1 Narrow `RunPhase` in `src/sim/types.zig` to `.idle`, `.playing`, `.hole_clear`, and `.course_complete`, remove `phase_before_settings` from `src/sim/components.zig`, default `RenderSnapshot.phase` to `.idle` in `src/sim/snapshot.zig`, and remove UI/navigation methods and `quit_requested` from `src/sim/game.zig`. Verify `zig build test` passes on the headless `gravity_sniper` module (`mod_tests`) after migrating `src/sim/game.zig` tests to pure simulation phases.

## 2. Decouple `UiShell`, `FocusNavigator`, and `GameAudio`

- [x] 2.1 Refactor `FocusNavigator` (`src/ui/focus.zig`) to key per-screen focus memory by an opaque `u32` focus-scope key instead of `RunPhase` (removing `gravity_sniper` `RunPhase` coupling), and verify focus save/restore across multiple opaque scopes via unit tests.
- [x] 2.2 Evolve `UiShell` (`src/ui/shell.zig`, `src/ui/contract.zig`) to `beginFrame(surface, input, focus_key)` / per-scene screen building (with `setPointerSuppressed(!is_top)` for underlying visible layers) / `endFrame(floating_view)` and remove `editor_settings_open` from `UiView`. Migrate and run `src/ui/shell_tests.zig` verifying pointer occlusion, exclusive drag ownership, and layered layout with zero Clay errors.
- [x] 2.3 Add `AudioSceneDirective` (`music_mood`, `duck_music`) to `AudioFrameInput` in `src/game_audio/director.zig`, driving music crossfades and bus ducking from the directive while keeping spatial SFX and `.hole_clear`/`.course_complete` stingers driven by `RenderSnapshot`. Update and verify `src/game_audio/director.zig` unit tests across Title, Play, Pause, and Settings-over-Editor directives.

## 3. Concrete Scenes (`src/scenes/`) & Shared `AppHost`

- [x] 3.1 Add `EditorHost.cancelTransientInteraction()` in `src/editor/host.zig` (when `-Denable_editor=true`) to clear any active gizmo drag or hover state when suspended, and verify via editor unit test.
- [x] 3.2 Implement opaque root scenes in `src/scenes/` (`title.zig`, `gameplay.zig`, `editor.zig`): `TitleScene` owning a preview `*Game` synced to the selected pack's Hole 1, `GameplayScene` owning an active `*Game` (clearing held input in `onSuspend`, rendering HUD + `.hole_clear`/`.course_complete` summaries), and `-Denable_editor`-gated `EditorScene` owning `*EditorHost` (cancelling drag in `onSuspend`, polling solver in `backgroundUpdate`). Verify scene lifecycle and world isolation via unit tests.
- [x] 3.3 Implement translucent modal overlays in `src/scenes/` (`practice_select.zig`, `leaderboard.zig`, `pause.zig`, `settings.zig`) and `src/scenes/root.zig` (`AppScene` union + audio directive resolution), verifying pure `push`/`pop`/`reset` navigation (including `Pause -> PracticeSelect -> Esc -> Pause` and `Settings` over Title/Pause/Editor) via unit tests.
- [x] 3.4 Evolve `src/app_shell.zig` into `AppServices` + `AppHost` owning `zscene.Stack(AppScene, ...)` and deferred `CommandQueue`, deleting `AppMode` and `editor_settings_open`. Add unit tests covering full stack transitions, `display_confirm` countdown, leaderboard submission, and quit handling.

## 4. Migrate `DesktopApp` and `DebugSession` (`--debug-io`)

- [x] 4.1 Refactor `src/desktop_app.zig` to drive `AppHost` (removing `EditorSlot` and ad-hoc `mode == .editor` / `editor_settings_open` branches), wiring `UiShell` layered layout, `GamePipeline`, `GameAudio` directive, and persistence cleanly. Verify desktop compilation and existing `DesktopApp` tests pass.
- [x] 4.2 Refactor `src/debug_io.zig` and `src/debug_io/inspect.zig` to drive the same `AppHost`, expose the active `"scenes"` stack array in `inspect` output, route `save_snapshot`/`load_snapshot` through the active world scene, and update all `DebugSession(NullBackend)` tests to verify scene stack parity with `DesktopApp`.

## 5. End-to-End Verification

- [x] 5.1 Run `zig build test` with default options (`-Denable_editor=true`) and with `-Denable_editor=false`, confirming all test suites (`zscene_tests`, `zstorage_tests`, `zlevel_tests`, `zrend_tests`, `zaudio_tests`, `mod_tests`, `exe_tests`) pass with zero warnings or memory leaks.
