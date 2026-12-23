# Spec Delta

## Purpose

Provides a standalone, pure-Zig (`std`-only) game audio engine core (`zaudio`) with compile-time schema and bus-graph verification, unified multi-source sound and stream descriptors, hierarchical bus mixing with fades and ducking, fixed-capacity generational voice scheduling, 2D spatialization, procedural PCM synthesis utilities, and a comptime-verified backend contract with headless `NullBackend`.

## ADDED Requirements

### Requirement: Pure-Zig module isolation
The `zaudio` module SHALL depend exclusively on the Zig standard library (`std`) with zero imports of `zecs`, `raylib`, `clay`, `zrend`, or application modules.

#### Scenario: Headless build and test execution
- **WHEN** the `zaudio` module tests are compiled and executed with `zig build test`
- **THEN** compilation and all tests succeed without C headers, audio hardware, or a windowing context

### Requirement: Declarative audio schema with comptime bus-graph validation
The system SHALL allow callers to declare audio buses, buffered sounds, and long-form or real-time streams in a compile-time `Schema` that implicitly provides a `.master` root bus, generates strongly typed `BusId`, `SoundId`, and `StreamId` enums, validates all bus parent links and sound/stream bus references at compile time, rejects cyclic bus hierarchies at compile time, and manages total resource initialization and teardown.

#### Scenario: Strongly typed schema identifiers and total resource lifecycle
- **WHEN** a caller defines a schema containing named buses, sounds, and streams and initializes and later deinitializes the engine against a backend
- **THEN** distinct enum types are generated for each resource kind, every non-`.unloaded` declared sound and stream is created during initialization, and every live backend handle is destroyed during teardown with zero leaked resources

#### Scenario: Comptime rejection of invalid bus graphs and references
- **WHEN** a schema declares a bus cycle, declares `.master` manually, or references an unknown bus from another bus, sound, or stream
- **THEN** compilation fails with a diagnostic identifying the invalid bus graph or reference

### Requirement: Source-agnostic buffered sound and stream descriptors
The system SHALL represent buffered sounds via a `SoundSource` union (`.file`, `.encoded_bytes` for WAV/OGG/MP3/FLAC, `.pcm`, and `.unloaded`) and streams via a `StreamSource` union (`.file`, `.encoded_bytes`, `.procedural`, and `.unloaded`), supporting runtime lazy loading and hot-swap replacement that releases any previously bound backend handle without leaking.

#### Scenario: Lazy loading and atomic replacement of a sound or stream slot
- **WHEN** a schema slot initializes as `.unloaded` and the caller later invokes `loadSound` or `loadStream` twice with different sources
- **THEN** the first call creates the backend resource cleanly, the second call destroys the prior handle before or upon swapping in the replacement, and engine teardown leaves zero leaked resources

#### Scenario: Playing an unloaded sound or stream slot degrades safely
- **WHEN** a caller attempts to play a sound or stream whose slot is currently `.unloaded`
- **THEN** playback returns an invalid handle or safely no-ops without crashing or mutating unrelated voices

### Requirement: Hierarchical bus mixing, mute, fades, and ducking
The system SHALL maintain per-bus user gain, ducking/fade gain, and mute state in pure Zig, computing each bus's effective gain by multiplying gains up its ancestor chain to `.master` (yielding `0.0` whenever any ancestor bus is muted), and SHALL advance smooth bus gain fades and stream crossfades deterministically during `update(dt)` with zero heap allocations.

#### Scenario: Ancestor mute and hierarchical gain multiplication
- **WHEN** `.ui` is a child of `.sfx`, `.sfx` is a child of `.master`, gains are set to `master=0.5`, `sfx=0.8`, `ui=0.5`, and later `.sfx` is muted
- **THEN** `.ui`'s effective gain evaluates to `0.2` before muting and `0.0` while `.sfx` is muted, without losing `.ui`'s configured user gain upon unmuting

#### Scenario: Smooth bus ducking and stream crossfade over update ticks
- **WHEN** a caller ducks the `.music` bus toward `0.35` over `0.25s` or crossfades from stream A to stream B over `0.5s` and advances `update(dt)` across frames
- **THEN** gains interpolate smoothly toward their targets without allocating, and the outgoing stream stops automatically once its fade reaches `0.0`

### Requirement: Fixed-capacity generational voice pool and scheduling policies
The system SHALL manage active sound voices in a bounded fixed-capacity pool with zero steady-state per-frame heap allocations, returning generational `VoiceHandle` values so stale handles never affect recycled voice slots, and SHALL enforce per-sound polyphony limits, per-bus voice caps, per-sound cooldown windows, priority-based voice stealing, deterministic pitch/gain jitter, and live parameter modulation (`pitch`, `pan`, `gain`, `stop`).

#### Scenario: Generational handle invalidation after voice completion or stealing
- **WHEN** a voice finishes or is stolen and its pool slot is reused by a subsequent `play` call
- **THEN** calling `stopVoice` or `setVoicePitch` with the earlier stale `VoiceHandle` has no effect on the new voice

#### Scenario: Cooldown suppression and priority-based voice stealing
- **WHEN** rapid triggers arrive inside a sound's `cooldown_sec` window, or a high-priority sound plays when a bus or sound polyphony cap is full
- **THEN** triggers inside the cooldown window are suppressed, and a higher-priority sound steals the lowest-priority or oldest active voice rather than failing silently while lower-priority triggers are dropped

### Requirement: Pure-Zig 2D spatialization helper
The system SHALL provide a game-agnostic 2D spatialization helper mapping a `SpatialListener` and world-space source position to stereo pan in `[-1.0, 1.0]` and distance-attenuated gain in `[0.0, 1.0]`.

#### Scenario: Left, center, and right world positions map to expected stereo pan
- **WHEN** a listener sits at the center of a horizontal span and sources are evaluated at the left edge, center, and right edge
- **THEN** stereo pan evaluates to near `-1.0`, `0.0`, and `+1.0` respectively and clamps cleanly within `[-1.0, 1.0]`

### Requirement: Pure-Zig procedural PCM synthesis utilities
The system SHALL provide an optional pure-Zig PCM synthesis toolkit supporting standard waveforms (sine, triangle, saw, square, noise), ADSR envelopes, frequency sweeps, and basic filtering to produce normalized `PcmData` buffers suitable for `SoundSource.pcm`.

#### Scenario: Synthesizing a bounded normalized PCM buffer
- **WHEN** a caller renders an enveloped waveform sweep into a PCM buffer via the synth utilities
- **THEN** the output contains non-zero finite samples within `[-1.0, 1.0]` matching the requested sample rate and duration without external dependencies

### Requirement: Comptime-verified backend contract and headless NullBackend
The system SHALL validate backend implementations at compile time via `verifyBackend` against a minimal audio execution contract and `BackendCapabilities` declaration, degrade cleanly when `isDeviceReady()` reports `false`, and provide a built-in `NullBackend` that executes headlessly while recording created/destroyed resources, played/updated/stopped voices and streams, effective parameters, procedural pump counts, and leak status.

#### Scenario: Headless verification via NullBackend
- **WHEN** an `AudioEngine` initializes, plays spatialized sounds, updates bus fades and procedural streams, and deinitializes against `NullBackend`
- **THEN** `NullBackend` records exact voice, stream, parameter, and pump telemetry and reports zero resource leaks after teardown
