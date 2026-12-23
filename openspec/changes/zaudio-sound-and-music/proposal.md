# Proposal

## Why

Gravity Sniper currently has zero sound effects or music, leaving its Tron Grid visual feedback (`VfxState`, bloom, shockwaves, derezzing bursts) without matching audio punch or atmosphere. Building a standalone, game-agnostic pure-Zig audio engine (`zaudio`) alongside Gravity Sniper's game-specific audio director establishes a reusable foundation for all audio source types (files, embedded encoded bytes, raw PCM buffers, and procedural streams) while keeping simulation, UI, and platform layers strictly decoupled.

## What Changes

- Introduce `src/zaudio/` as a standalone, pure-Zig (`std`-only) audio engine module (`b.addModule("zaudio", ...)` with its own headless test suite) mirroring `zrend`'s architectural contract:
  - Comptime-verified `zaudio.Schema` declaring bus hierarchies (with implicit `.master` root and cycle/reference checks), sounds, and streams with strongly typed `BusId`, `SoundId`, and `StreamId`.
  - Source-agnostic `SoundSource` (`.file`, `.encoded_bytes`, `.pcm`, `.unloaded`) and `StreamSource` (`.file`, `.encoded_bytes`, `.procedural`, `.unloaded`) supporting lazy/hot-swapped loading.
  - Pure-Zig hierarchical bus mixer (user gain, mute, smooth fades, ducking), fixed-capacity generational `VoiceHandle` pool (polyphony limits, cooldowns, priority voice stealing, deterministic pitch/gain jitter, live voice modulation), 2D spatialization (`zaudio.spatial`), and a compact pure-Zig procedural PCM synthesis toolkit (`zaudio.synth`).
  - Comptime-verified `AudioBackend` contract (`zaudio.verifyBackend`, `BackendCapabilities`) and built-in deterministic headless `zaudio.NullBackend`.
- Introduce `src/platform/audio_raylib.zig` (`RaylibAudioBackend`) implementing the `zaudio` backend contract on top of Raylib's `raudio`/`miniaudio` across all supported audio sources with graceful no-op degradation when no audio device is available.
- Introduce `src/game_audio/` as Gravity Sniper's game-specific audio director (sibling of `src/game_render/`):
  - Declares `GameAudioSchema` (`.master`, `.sfx`, `.ui` -> `.sfx`, `.music` buses; gameplay/UI sounds; title/play music and flight hum streams).
  - Ships a pure-Zig procedural Tron SFX bank (`.pcm`) and procedural ambient/grid-pulse music stream (`.procedural`), with all `.file` and `.encoded_bytes` paths verified in engine/backend tests for effortless drop-in replacement later.
  - Consumes `RenderSnapshot` idempotently via `last_seen_seq`, drives music crossfades and pause ducking from `RunPhase`, modulates a stereo-panned projectile flight hum from live flight/gravity state, and routes UI cues from `UiEvent` + read-only `UiFeedback`.
- Extend Gravity Sniper's UI, shell, and persistence:
  - Add pure-Zig `src/ui/audio.zig` (`AudioConfig` with Master, Music, and SFX volume + mute toggles and serialization/parsing).
  - Add an `Audio` tab to Settings (`Display | Audio | Controls`) with live immediate apply and atomic persistence in `gravity_sniper_settings.txt` via `src/platform/storage.zig`.
  - Expose read-only `UiFeedback` from `UiShell` (`focus_changed`, `hover_changed`) so UI audio cues work with zero audio imports in `src/ui/`.
  - Wire `GameAudio(RaylibAudioBackend)` into `src/main.zig` and `GameAudio(zaudio.NullBackend)` into headless tests and `--debug-io`.

## Capabilities

### New Capabilities
- `zaudio-core`: Pure-Zig (`std`-only) reusable game audio engine core with comptime-validated schemas, unified multi-source descriptors (`.file`, `.encoded_bytes`, `.pcm`, `.procedural`, `.unloaded`), hierarchical bus mixing/fades/ducking, fixed-capacity generational voice scheduling, 2D spatialization, procedural PCM synthesis utilities, and comptime-verified backend contract with headless `NullBackend`.
- `raylib-audio-backend`: Platform-isolated Raylib (`raudio`/`miniaudio`) implementation of the `zaudio` backend contract supporting disk files, in-memory encoded bytes, raw PCM buffers, and main-thread pumped procedural streams with alias-based polyphony and graceful headless fallback.
- `game-audio-director`: Gravity Sniper audio director (`src/game_audio/`) consuming read-only `RenderSnapshot` events/phases/flight telemetry and UI feedback to drive spatialized procedural Tron SFX, continuous projectile flight hum, UI cues, music crossfades, and pause ducking without coupling `src/sim/` or `src/ui/` to audio.

### Modified Capabilities
- `ui-architecture`: Adds platform-agnostic `AudioConfig` (`src/ui/audio.zig`), `Settings -> Audio` tab (Master, Music, and SFX volume + mute controls), read-only `UiFeedback` for audio-free UI cue detection, `AppState.audio` shell ownership, and persistent settings storage.

## Impact

- **Build & Modules**: [build.zig](file:///home/stayler/git/gravitysniper-audio/build.zig) adds the standalone `zaudio` module and `zaudio` unit-test step alongside `zrend`.
- **New Source Directories**: `src/zaudio/`, `src/game_audio/`, `src/platform/audio_raylib.zig`, `src/ui/audio.zig`.
- **Modified Application Files**: `src/app_shell.zig`, `src/main.zig`, `src/debug_io.zig`, `src/platform/storage.zig`, `src/ui/shell.zig`, `src/ui/screens/settings.zig`.
- **Untouched Boundaries**: `src/sim/` and `src/zrend/` require zero audio imports or dependencies.
- **Dependencies**: Zero new external dependencies (uses Zig `std` in `zaudio` and existing Raylib `raudio`/`miniaudio` in `src/platform/audio_raylib.zig`).
