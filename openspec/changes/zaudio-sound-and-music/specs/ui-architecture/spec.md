# Spec Delta

## ADDED Requirements

### Requirement: Platform-agnostic AudioConfig and persistent settings storage
The UI layer SHALL define pure-Zig `AudioConfig` in `src/ui/audio.zig` (Master, Music, and SFX `0..100` volumes and mute flags with tolerant key-value serialization and zero audio or platform imports), `AppState` SHALL own `audio: AudioConfig`, and `src/platform/storage.zig` SHALL atomically persist and reload `audio.*` settings in `gravity_sniper_settings.txt` with safe default fallback.

#### Scenario: AudioConfig round-trips through settings storage with tolerant fallback
- **WHEN** non-default Master, Music, and SFX volumes and mute flags are saved via `storage.saveSettings` and reloaded via `storage.loadSettings`
- **THEN** all audio fields round-trip identically, while missing or out-of-range/corrupt lines fall back safely to valid clamped defaults

### Requirement: Settings Audio tab with immediate live apply
The Settings modal (`src/ui/screens/settings.zig`) SHALL provide a three-tab header (`Display | Audio | Controls`) where the `Audio` tab exposes Master, Music, and SFX volume controls and mute toggles that emit typed `UiEvent`s applied immediately to `AppState.audio` and persisted via `settings_dirty` without requiring a confirmation modal.

#### Scenario: Adjusting audio settings in the Audio tab updates state immediately
- **WHEN** the user switches to `Settings -> Audio` and adjusts Master, Music, or SFX volume or toggles mute
- **THEN** `handleUiEvents` updates `AppState.audio` immediately and sets `app.settings_dirty = true` with no pending display confirmation modal

### Requirement: Read-only UI interaction feedback for downstream consumers
`UiShell` SHALL expose a read-only per-frame `UiFeedback` summary reporting whether keyboard focus or pointer hover changed during the frame so presentation consumers such as `GameAudio` can trigger subtle UI cues without introducing audio dependencies into `src/ui/`.

#### Scenario: Focus or hover transition sets UiFeedback without mutating audio
- **WHEN** keyboard navigation moves focus to a different widget or the pointer hovers a new interactive widget during `UiShell.buildFrame`
- **THEN** `UiShell.feedback()` reports `focus_changed` or `hover_changed` for that frame and resets cleanly on the following idle frame
