# Spec Delta

## Purpose

Provides the platform-isolated Raylib (`raudio`/`miniaudio`) implementation of the `zaudio` backend contract (`RaylibAudioBackend` in `src/platform/audio_raylib.zig`), supporting buffered and streamed audio across all source kinds with alias-based polyphony and graceful headless fallback.

## ADDED Requirements

### Requirement: Platform-isolated Raylib audio backend contract compliance
`RaylibAudioBackend` SHALL live under `src/platform/` and satisfy `zaudio.verifyBackend` at compile time, advertising accurate `BackendCapabilities` for WAV, OGG, MP3, and FLAC decoding, music streaming, main-thread pumped procedural streams, stereo panning, and pitch control.

#### Scenario: Backend passes comptime verification without leaking Raylib into zaudio
- **WHEN** `RaylibAudioBackend` is compiled with `zaudio.AudioEngine`
- **THEN** `zaudio.verifyBackend(RaylibAudioBackend)` passes at compile time and `src/zaudio/` retains zero imports of `raylib` or `src/platform/`

### Requirement: Multi-source sound and stream execution on raudio
`RaylibAudioBackend` SHALL create buffered sounds from `.file`, `.encoded_bytes`, and `.pcm` sources using `raudio` (`LoadWave`, `LoadWaveFromMemory`, raw `Wave` construction, `LoadSoundFromWave`) with sound-alias pools (`LoadSoundAlias`) matching requested polyphony, and SHALL create streams from `.file` (`LoadMusicStream`), `.encoded_bytes` (`LoadMusicStreamFromMemory`), and `.procedural` (`LoadAudioStream` pumped on `update(dt)` via `IsAudioStreamProcessed` / `UpdateAudioStream`).

#### Scenario: All source types load and clean up without leaking
- **WHEN** sounds from `.pcm`, `.encoded_bytes` (in-memory WAV), and `.file` (temp WAV on disk) and a `.procedural` stream are created, played, updated, and destroyed
- **THEN** each handle initializes and releases cleanly through `raudio` with zero leaked backend slots or memory

#### Scenario: Polyphonic sound playback uses alias pools
- **WHEN** multiple simultaneous voices are triggered for a buffered sound with `max_polyphony > 1`
- **THEN** each concurrent voice plays through a distinct sound alias with independent volume, pitch, and stereo pan rather than cutting off earlier active instances

### Requirement: Graceful degradation when audio device is unavailable
`RaylibAudioBackend` SHALL initialize the Raylib audio device safely and, whenever `IsAudioDeviceReady()` is `false` (such as headless environments or systems without an audio output device), report `isDeviceReady() == false` and treat all resource and playback operations as safe no-ops without crashing or leaking memory.

#### Scenario: No-device execution remains stable
- **WHEN** `RaylibAudioBackend` initializes in an environment where no audio device opens and the application creates, plays, updates, and destroys sounds and streams
- **THEN** `isDeviceReady()` returns `false`, no invalid `raudio` handles are dereferenced, and shutdown completes cleanly
