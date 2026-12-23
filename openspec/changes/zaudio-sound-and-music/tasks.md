# Tasks

## 1. `zaudio` Module Setup & Backend Contract

- [x] 1.1 Register the standalone `zaudio` module (`src/zaudio/root.zig`) and `zaudio_tests` step in `build.zig` (pure `std`-only, zero external imports), and verify `zig build test` compiles and runs the empty `zaudio` suite cleanly
- [x] 1.2 Implement core types, generational `VoiceHandle`, backend handles (`BackendSoundHandle`, `BackendVoiceHandle`, `BackendStreamHandle`), and source-agnostic unions (`SoundSource`, `StreamSource`, `PcmData`, `AudioFormat`, `SampleFormat`) in `src/zaudio/types.zig` and `src/zaudio/sources.zig`, and verify unit tests cover handle validity and source construction
- [x] 1.3 Implement `BackendCapabilities`, `BackendVoiceParams`, and comptime `verifyBackend(Backend)` in `src/zaudio/backend.zig` alongside the headless `NullBackend` in `src/zaudio/null_backend.zig` (tracking resource counts, leaks, played/updated/stopped voices and streams, and procedural pump counts), and verify unit tests pass on `NullBackend`

## 2. `zaudio` Core Engine, Spatialization & Synth Toolkit

- [x] 2.1 Implement declarative `zaudio.Schema(comptime desc)` in `src/zaudio/schema.zig` generating strongly typed `BusId` (with implicit `.master`), `SoundId`, and `StreamId` with comptime validation of bus parent chains, cycle rejection, and sound/stream bus references, and verify unit tests cover valid schemas and lifecycle init/deinit against `NullBackend`
- [x] 2.2 Implement hierarchical bus mixing (`user_gain`, `duck_gain`, `muted`, ancestor chain multiplication, smooth `fadeBus` / `duckBus`) and stream crossfading (`crossfadeStreams`, auto-stop at zero) in `src/zaudio/mixer.zig` and `src/zaudio/engine.zig`, and verify unit tests assert deterministic gain multiplication, ancestor mute restoration, and zero-allocation fade convergence
- [x] 2.3 Implement the fixed-capacity generational voice pool in `src/zaudio/voices.zig` and integrate it into `AudioEngine` (per-sound `max_polyphony`, per-bus `max_voices`, `cooldown_sec`, priority-based voice stealing, deterministic pitch/gain jitter, live `setVoicePitch`/`setVoicePan`/`setVoiceGain`/`stopVoice`, and lazy/hot-swap `loadSound`/`loadStream`/`unloadSound`/`unloadStream`), and verify unit tests confirm stale handles are ignored, cooldowns suppress rapid triggers, voice stealing respects priority, and hot-swap leaves zero leaks
- [x] 2.4 Implement 2D spatialization (`SpatialListener`, pan/attenuation calculation) in `src/zaudio/spatial.zig` and verify unit tests check left/center/right pan clamping and distance falloff
- [x] 2.5 Implement the pure-Zig procedural PCM synthesis toolkit (`oscillators`, ADSR envelope, frequency sweeps, basic filters, `PcmBuffer` builder, and minimal WAV encoder helper) in `src/zaudio/synth.zig`, and verify unit tests confirm finite normalized PCM output and valid WAV header/payload generation

## 3. Raylib Audio Backend

- [x] 3.1 Implement `RaylibAudioBackend` in `src/platform/audio_raylib.zig` satisfying `zaudio.verifyBackend`, supporting `.pcm`, `.encoded_bytes`, and `.file` buffered sounds with `LoadSoundAlias` polyphony pools, `.file` and `.encoded_bytes` music streams, and main-thread pumped `.procedural` streams (`LoadAudioStream` / `IsAudioStreamProcessed` / `UpdateAudioStream`), plus safe no-op degradation whenever `IsAudioDeviceReady()` is `false`, and verify compilation and unit tests cover all four source types (using synthesized PCM, in-memory WAV, and temp-file WAV) with zero leaked resources

## 4. UI Audio Settings, Shell Ownership & Persistence

- [x] 4.1 Implement platform-agnostic `AudioConfig` (Master, Music, SFX volumes `0..100` and mute flags with clamped helpers and key-value serialization/parsing) in `src/ui/audio.zig`, and verify unit tests cover round-trip serialization and corrupt/out-of-range fallback
- [x] 4.2 Extend `src/platform/storage.zig` to persist and reload `audio.*` entries alongside display config and keybindings in `gravity_sniper_settings.txt` with backward-compatible defaults, and verify storage round-trip and corrupt-file tests pass
- [x] 4.3 Extend `src/ui/shell.zig`, `src/ui/screens/settings.zig`, and `src/app_shell.zig` to add `SettingsTab.audio`, the `Settings -> Audio` tab (Master, Music, SFX volume controls + mute toggles), typed audio `UiEvent`s, `AppState.audio` immediate apply + `settings_dirty`, and read-only `UiShell.feedback()` (`focus_changed`, `hover_changed`), and verify headless UI and `handleUiEvents` unit tests pass with zero audio imports in `src/ui/`

## 5. Gravity Sniper Audio Director & Procedural Tron Soundscape

- [x] 5.1 Define `GameAudioSchema` (`.sfx`, `.ui` -> `.sfx`, `.music` buses; gameplay/UI/stinger sounds; title/play music streams) and implement the pure-Zig procedural Tron SFX bank and procedural ambient/grid-pulse music generator in `src/game_audio/schema.zig` and `src/game_audio/sound_bank.zig`, and verify unit tests validate all generated buffers and procedural stream frames are finite and non-empty
- [x] 5.2 Implement `GameAudio(Backend)` director in `src/game_audio/director.zig` and `src/game_audio/root.zig` consuming `RenderSnapshot` idempotently via `last_seen_seq`, mapping every `RenderEvent` and `ShotOutcome` to spatialized SFX, managing the looping projectile flight hum (stereo pan + speed/gravity-well pitch bend), driving `RunPhase` music crossfades/pause ducking/victory stingers, routing `UiEvent` + `UiFeedback` to `.ui` cues, and syncing `AudioConfig`, and verify headless unit tests on `zaudio.NullBackend` cover event idempotency, spatial pan direction, flight hum lifecycle, pause ducking, stingers, and UI cues

## 6. Application Wiring & Integration Verification

- [x] 6.1 Wire `RaylibAudioBackend` and `GameAudio(RaylibAudioBackend)` into `src/main.zig` (loading persisted `AudioConfig`, stepping `audio.update` each frame, and passing `UiEvent`/`UiFeedback`) and wire `GameAudio(zaudio.NullBackend)` / `AppState.audio` parity into `src/debug_io.zig`, verifying `--debug-io --headless` runs cleanly without audio hardware
- [x] 6.2 Run full `zig build test` across all modules (`zaudio`, `zrend`, `gravity_sniper`, desktop executable) and verify zero leaks, zero compiler warnings, preserved layer boundaries (`src/sim/` and `src/ui/` free of audio imports), and clean audio behavior across varied `AudioConfig` states
