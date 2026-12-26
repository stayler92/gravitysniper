# game-scene-host Specification

## Purpose

Defines Gravity Sniper's concrete `zscene`-powered scene roster (`TitleScene`, `GameplayScene`, `EditorScene`, and reusable modal overlays), shared platform-agnostic `AppHost`/`AppServices` loop driving both `DesktopApp` and `DebugSession`, and scene-stack-driven audio mood and ducking policies.

## ADDED Requirements

### Requirement: Concrete opaque root scenes with isolated world ownership
Gravity Sniper SHALL define opaque root scenes (`blocks_render = true`, `blocks_update = true`) under `src/scenes/` where each world-bearing scene owns its own isolated simulation/editor state: `TitleScene` owning a preview `Game` displaying Hole 1 of the selected course pack, `GameplayScene` owning an active `Game` (including HUD and `.hole_clear`/`.course_complete` summary overlays), and `EditorScene` owning an `EditorHost` (comptime-gated on `-Denable_editor`).

#### Scenario: Starting and exiting a gameplay run isolates world state
- **WHEN** the user starts a Course or Practice run from `TitleScene` and later returns to Title
- **THEN** `GameplayScene` initializes a fresh `Game` for the run and destroys it on `reset(.title)`, returning to a clean `TitleScene` with no leaked run state

#### Scenario: Disabling the editor omits EditorScene implementation cleanly
- **WHEN** the project is built with `-Denable_editor=false`
- **THEN** `EditorScene` compiles out `EditorHost` and `zlevel_editor.core` while the scene stack compiles and runs cleanly

### Requirement: Reusable translucent modal overlay scenes
Gravity Sniper SHALL provide translucent modal overlay scenes (`blocks_render = false`, `blocks_update = true`) for `PracticeSelectOverlay`, `LeaderboardOverlay`, `PauseOverlay`, and `SettingsOverlay` that push onto and pop from whichever underlying scene opened them, eliminating mode-specific overlay flags such as `AppMode` and `editor_settings_open`.

#### Scenario: SettingsOverlay works identically across Title, Pause, and Editor
- **WHEN** `SettingsOverlay` is pushed from `TitleScene`, `PauseOverlay`, or `EditorScene` and subsequently closed via Escape or the Close button
- **THEN** `SettingsOverlay` pops cleanly back to the exact calling scene without special-case mode flags or losing the underlying scene's state

#### Scenario: PracticeSelectOverlay opened from Practice Pause returns to Pause on cancel
- **WHEN** the user opens "Choose Hole" from `PauseOverlay` during Practice Mode and presses Escape
- **THEN** `PracticeSelectOverlay` pops back to `PauseOverlay` rather than resetting to `TitleScene`, while choosing a hole resets to `GameplayScene` on the selected hole

### Requirement: Suspension cleanup and background editor polling
When an overlay pushes on top of an active root scene, the scene stack SHALL invoke `onSuspend` to clear transient input or active drag state, and SHALL continue executing `backgroundUpdate` for suspended scenes that opt in (including `EditorScene` polling its background solvability worker while `SettingsOverlay` is open).

#### Scenario: Pausing during gameplay clears held simulation input
- **WHEN** `PauseOverlay` is pushed onto `GameplayScene` while movement/aim keys are held
- **THEN** `GameplayScene.onSuspend` clears held `SimInput` and `GameplayScene.update` stops advancing ticks until `PauseOverlay` pops

#### Scenario: Editor background solver keeps polling while Settings is open
- **WHEN** `SettingsOverlay` is pushed onto `EditorScene` while an asynchronous solvability check is running
- **THEN** `EditorScene.update` is suspended (blocking canvas edits) while `EditorScene.backgroundUpdate` continues polling the solver worker

### Requirement: Unified platform-agnostic AppHost across DesktopApp and DebugSession
`DesktopApp` and `DebugSession` (`--debug-io`) SHALL both drive a single shared platform-agnostic `AppHost` owning `AppServices` (settings, bindings, display confirm timer, audio config, course catalog, leaderboard, storage, and performance metrics) and the `zscene.Stack`, and `--debug-io` inspection SHALL report the active scene stack alongside the active world snapshot.

#### Scenario: DesktopApp and DebugSession execute identical scene transitions
- **WHEN** a `--debug-io` session triggers UI events for starting a course, pausing, opening settings, and closing settings
- **THEN** the transitions run through the exact same `AppHost` scene stack as interactive desktop play and `inspect` reflects the live stack (`["gameplay", "pause", "settings"]`)

### Requirement: Scene-stack-driven audio mood and ducking policy
`GameAudio` SHALL resolve active background music track selection and music-bus ducking from a scene-stack audio directive evaluated top-down across active scenes (`music_mood: ?MusicMood`, `duck_music: bool`), while continuing to drive spatial SFX and hole/course completion stingers from `RenderSnapshot`.

#### Scenario: SettingsOverlay inherits underlying music and ducks the music bus over any root scene
- **WHEN** `SettingsOverlay` (`music_mood = null`, `duck_music = true`) is pushed over `TitleScene`, `PauseOverlay` (`GameplayScene`), or `EditorScene`
- **THEN** `GameAudio` preserves the active root scene's music track and ducks the `.music` bus consistently across all three callers
