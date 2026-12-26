# Proposal

## Why

Gravity Sniper's navigation, menu, and mode state is currently split across three overlapping mechanisms: `src/sim/` (`RunPhase` mixing gameplay phases with `.title`, `.practice_select`, `.leaderboard`, `.paused`, `.settings`, plus `phase_before_settings` and `quit_requested`), `src/app_shell.zig` (`AppMode.game | .editor` and `editor_settings_open`), and `src/editor/host.zig`. Meanwhile, `DesktopApp` and `DebugSession` (`--debug-io`) separately orchestrate `AppState` and `Game`, and `GameAudio` / `UiShell` / `FocusNavigator` all couple directly to `RenderSnapshot.phase`. Migrating Gravity Sniper onto the standalone `zscene` stack (from `zscene-core`) unifies all modes and modal overlays under one clean architecture and restores strict layer boundaries.

## What Changes

- **BREAKING (`src/sim/`):** Narrow `RunPhase` to pure headless simulation states (`.idle`, `.playing`, `.hole_clear`, `.course_complete`) and remove UI/navigation state and methods (`phase_before_settings`, `quit_requested`, `openPracticeSelect`, `openLeaderboard`, `togglePause`, `openSettings`, `closeSettings`, `returnToTitle`) from `RunState` and `Game`.
- Introduce Gravity Sniper's concrete scenes under `src/scenes/` built on `zscene.Stack`:
  - Opaque root scenes: `TitleScene` (owns preview `*Game` for Hole 1 background), `GameplayScene` (owns active `*Game`, renders HUD + `.hole_clear`/`.course_complete` summaries), and `EditorScene` (owns `*EditorHost`, comptime-gated on `-Denable_editor`, polls background solver via `backgroundUpdate`).
  - Translucent modal overlays: `PracticeSelectOverlay`, `LeaderboardOverlay`, `PauseOverlay`, and `SettingsOverlay` (reused identically over Title, Pause, and Editor — deleting `AppMode` and `editor_settings_open`).
- Introduce a shared platform-agnostic scene host (`AppHost` + `AppServices` evolving `src/app_shell.zig`) driven identically by both `DesktopApp` (`src/desktop_app.zig`) and `DebugSession` (`src/debug_io.zig`), exposing active scene-stack state in `--debug-io` inspection.
- **BREAKING (`src/ui/`):** Evolve `UiShell` to a layered `beginFrame` / per-scene build (with `setPointerSuppressed(!is_top)`) / floating tool windows / `endFrame` flow, and decouple `FocusNavigator` from `RunPhase` via opaque `u32` focus-scope keys.
- **BREAKING (`src/game_audio/`):** Decouple `GameAudio` music track selection and pause/settings ducking from `RunPhase`, driving them from a scene-stack audio directive (`music_mood`, `duck_music`) while keeping spatial SFX and clear stingers driven by `RenderSnapshot`.

## Capabilities

### New Capabilities
- `game-scene-host`: Gravity Sniper's concrete scene roster (`TitleScene`, `GameplayScene`, `EditorScene`, and reusable modal overlays), shared `AppHost`/`AppServices` loop driving both `DesktopApp` and `DebugSession`, and scene-stack-driven audio mood/ducking resolution.

### Modified Capabilities
- `sim-architecture`: Narrow `RunPhase` and `Game` strictly to headless simulation lifecycle (`.idle`, `.playing`, `.hole_clear`, `.course_complete`), removing UI menu phases, pause/settings transitions, and `quit_requested` from `src/sim/`.
- `ui-architecture`: Evolve `UiShell` to layered per-scene layout (`beginFrame`/`endFrame`) with automatic underlying pointer suppression and opaque focus-scope keys in `FocusNavigator`, replacing monolithic `RunPhase` screen routing and `AppState` mode/settings flags.

## Impact

- Depends on `zscene-core` (`src/zscene/` module in `build.zig`).
- Affected areas: `src/sim/` (`types.zig`, `components.zig`, `game.zig`, `snapshot.zig`), new `src/scenes/` modules, `src/app_shell.zig`, `src/desktop_app.zig`, `src/debug_io.zig` + `src/debug_io/inspect.zig`, `src/ui/` (`shell.zig`, `focus.zig`, `contract.zig`, `shell_tests.zig`), `src/game_audio/director.zig`, and `src/editor/host.zig` (if minor drag-cancel hook is exposed for `onSuspend`).
- `src/game_render/` pipeline shape remains unchanged (lowest opaque scene provides `RenderSnapshot` + optional `EditorRenderOverlay`, `UiShell` provides combined Clay commands).
