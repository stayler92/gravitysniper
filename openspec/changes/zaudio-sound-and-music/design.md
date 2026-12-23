# Design

## Context

Gravity Sniper enforces strict architectural layer boundaries (`src/sim/`, `src/zrend/`, `src/game_render/`, `src/ui/`, `src/platform/`, `src/app_shell.zig`, `src/main.zig`, `src/debug_io.zig`). Presentation consumers (`VfxState`, `GamePipeline`) read `RenderSnapshot` idempotently via `last_seen_seq`, and `zrend` demonstrates the project's preferred reusable engine pattern: pure `std`-only Zig, comptime-verified `Schema` and `Backend` contracts, allocation-free steady-state hot paths, and a deterministic headless `NullBackend`.

See [proposal.md](proposal.md) for motivation and capability scope. This design covers how `zaudio`, `RaylibAudioBackend`, `game_audio`, and the Settings/UI integration fit together on clean `main`.

## Goals / Non-Goals

**Goals:**
- Build `src/zaudio/` as a genuinely reusable, pure-Zig (`std`-only) audio engine module (`b.addModule("zaudio", ...)`) with zero Gravity Sniper, Raylib, Clay, or `zecs` imports.
- Support **all audio source kinds** natively in `zaudio`: disk files (`.file`), in-memory encoded bytes (`.encoded_bytes` for WAV/OGG/MP3/FLAC), raw decoded PCM (`.pcm`), main-thread pumped real-time procedural streams (`.procedural`), and lazy/hot-swappable `.unloaded` slots.
- Keep steady-state per-frame audio updates (`AudioEngine.update(dt)`, voice scheduling, bus fades, spatial math) allocation-free using bounded fixed-capacity pools.
- Enable 100% deterministic headless testing via `zaudio.NullBackend` (used by `zaudio` unit tests, `game_audio` unit tests, and `--debug-io --headless`) and graceful no-device degradation on `RaylibAudioBackend`.
- Ship an immediately playable Tron Grid soundscape and procedural ambient/pulse music in Gravity Sniper v1 with zero external binary assets, while proving `.file` and `.encoded_bytes` paths in automated tests.

**Non-Goals:**
- Pure-Zig software sample mixing, per-bus real-time DSP effects (reverb/EQ/sidechain), or custom OGG/MP3/FLAC decoders in `zaudio` v1 (explicitly deferred behind the `AudioBackend` seam).
- Real-time audio-thread callbacks requiring lock-free SPSC queues in v1 (procedural streams pump cleanly on the main thread during `update(dt)`).
- Modifying `src/sim/` physics, determinism, or `RenderSnapshot` event schemas unless a future iteration adds pure domain events.

## Decisions

### 1. Backend-Mixed Architecture Behind a Comptime-Verified `AudioBackend` Contract (Model A)
- **Choice:** `zaudio` owns declarative schema validation, hierarchical bus mixing (gains, mutes, smooth fades, ducking), fixed-capacity generational voice scheduling, polyphony/cooldown/stealing rules, deterministic jitter, and 2D spatialization in pure Zig; concrete audio decoding and voice/stream playback execute behind a comptime-verified `AudioBackend` contract (`RaylibAudioBackend` via `raudio`/`miniaudio`, and `zaudio.NullBackend` for headless tests).
- **Alternatives Considered:** Building a full pure-Zig software mixer pushing one stereo PCM stream to the OS. Rejected for v1 because it requires C codec bindings (or custom decoders), a real-time resampler, and lock-free audio-thread command queues before producing a single sound.
- **Trajectory:** Because bus hierarchy, source descriptors, and `BackendCapabilities` live in `zaudio`'s public API, a future `SoftwareMixerBackend` or raw `MiniaudioBackend` can slot under `zaudio.verifyBackend` later to unlock per-bus DSP or sample-locked stems without rewriting game schemas or callers.

### 2. Declarative `zaudio.Schema` Mirroring `zrend.Schema`
- **Choice:** `zaudio.Schema(comptime desc)` accepts `.buses`, `.sounds`, and `.streams`:
  - `.master` is implicitly present as the root bus (declaring `.master` manually is a compile error, mirroring `.swapchain` in `zrend`).
  - Each bus declares `.parent` (default `.master`) and `.max_voices`. Comptime checks reject unknown parents and cyclic parent chains.
  - Each sound declares `.bus`, `.max_polyphony` (default `4`), `.cooldown_sec` (default `0.0`), `.pitch_jitter` (default `0.0`), `.gain_jitter` (default `0.0`), `.default_gain` (default `1.0`), and `.priority` (default `0`).
  - Each stream declares `.bus`, `.looping` (default `true`), and `.default_gain` (default `1.0`).
  - Synthesizes `BusId`, `SoundId`, `StreamId`, `SoundsInit`, `StreamsInit`, `InitDesc`, and `AudioEngine(Schema, Backend)` with total `init` / `deinit` plus runtime `loadSound` / `loadStream` / `unloadSound` / `unloadStream` for `.unloaded` or hot-swapped slots.
- **Alternatives Considered:** Purely runtime string-keyed maps or raw integer handle registries. Rejected because comptime schemas prevent typos, enforce bus-graph invariants before runtime, avoid string hashing on hot paths, and match `zrend`'s ergonomics.

### 3. Unified Source-Agnostic `SoundSource` and `StreamSource` Unions
- **Choice:**
  - `AudioFormat = enum { wav, ogg, mp3, flac }`, `SampleFormat = enum { i16, f32 }`, `PcmData = struct { sample_rate: u32, channels: u16, sample_format: SampleFormat, bytes: []const u8 }`.
  - `SoundSource = union(enum) { file, encoded_bytes, pcm, unloaded }`.
  - `StreamSource = union(enum) { file, encoded_bytes, procedural, unloaded }`.
  - `.procedural` carries `{ sample_rate, channels, buffer_frames, callback, userdata }` and is pumped on the main thread during `AudioEngine.update(dt)` (deterministic, single-threaded, works identically on `NullBackend` and `RaylibAudioBackend`).
- **Alternatives Considered:** Separate APIs for procedural audio vs. file audio. Rejected because games should be able to start with procedural `.pcm` / `.procedural` audio and swap to `.file` or `.encoded_bytes` `.ogg`/`.wav` assets with a one-line change.

### 4. Fixed-Capacity Generational `VoiceHandle` Pool & Bus Mix Math
- **Choice:** `AudioEngine` stores a fixed-capacity `[MAX_VOICES]VoiceSlot` table (default 64) with generational `VoiceHandle { index: u16, gen: u16 }`.
  - Each `BusState` separates `user_gain` (Settings), `duck_gain` (fades/ducking), and `muted`. `effectiveGain(bus)` multiplies `(user_gain * duck_gain)` up to `.master` (returning `0.0` if any ancestor is muted).
  - Active voices and streams recompute final backend volume as `voice_gain * sound_default_gain * effectiveGain(bus)` whenever bus gains/mutes/fades change or on `update(dt)`.
  - `crossfadeStreams(from, to, duration_sec)` fades `from` down to `0.0` (stopping it automatically at `0.0`) while fading `to` up to `1.0`.
  - Pitch/gain jitter uses a small deterministic xorshift PRNG owned by the engine so repeated collisions sound organic while tests remain reproducible.

### 5. Compact Pure-Zig `zaudio.synth` Toolkit
- **Choice:** Include `src/zaudio/synth.zig` with pure-Zig oscillators (`sine`, `triangle`, `saw`, `square`, deterministic white noise), ADSR envelope, linear/exponential pitch sweep, one-pole low-pass/high-pass filters, and a `PcmBuffer` builder (`mix`, `normalize`, `toPcmData`, plus a tiny WAV encoder helper for tests!).
- **Rationale:** Keeps procedural sound generation reusable across games (just like `zrend` includes pure-Zig 2D tessellation) and enables self-contained round-trip tests of `.encoded_bytes` and `.file` WAV loading with zero checked-in binary fixtures.

### 6. Gravity Sniper Director (`src/game_audio/`) & Layer Isolation
- **Choice:**
  - `GameAudioSchema` defines buses `.sfx` (parent `.master`), `.ui` (parent `.sfx`), `.music` (parent `.master`); SFX cues for every `RenderEvent` / `ShotOutcome`, UI cues (`ui_focus`, `ui_confirm`, `ui_back`), stingers (`stinger_hole_clear`, `stinger_course_complete`), and looping `flight_hum`; plus `.procedural` streams for title ambient and gameplay grid pulse (or a single adaptive procedural music synth with smooth mood crossfade across two streams `.bgm_title` and `.bgm_play`).
  - `GameAudio(Backend)` mirrors `VfxState`: tracks `last_seen_seq`, previous `RunPhase`, active flight `VoiceHandle`, and last applied `AudioConfig`.
  - `src/ui/audio.zig` mirrors `src/ui/display.zig` (pure-Zig `AudioConfig` with `master`, `music`, `sfx` volumes `0..100` and mute booleans, plus `serializeAudioConfig` / `parseAudioLine`).
  - `UiShell` exposes read-only `UiFeedback { focus_changed: bool, hover_changed: bool }` updated at the end of `buildFrame` so `src/ui/` stays 100% free of audio imports.
  - `main.zig` drives `GameAudio(RaylibAudioBackend)`; `debug_io.zig` uses `GameAudio(zaudio.NullBackend)` (or `AudioConfig` parity in `AppState`) so `--debug-io --headless` never requires audio hardware.

## Risks / Trade-offs

- **Raylib `LoadMusicStreamFromMemory` lifetime contract** -> Document clearly on `StreamSource.encoded_bytes` that the caller's byte slice must outlive the loaded stream (always true for `@embedFile` and owned buffers); enforce explicit teardown order in `Resources.deinit`.
- **Main-thread procedural stream buffer underruns during frame hiccups** -> Use a generous `buffer_frames` size (e.g. `2048` frames at `44100 Hz` ≈ 46ms per chunk, double-buffered by `raudio`) and clamp `dt` cleanly so normal 60 FPS frames never starve the stream; if a hiccup occurs, `raudio` recovers cleanly on the next `update()`.
- **No audio device in headless Linux / CI environments** -> `RaylibAudioBackend.init` checks `rl.IsAudioDeviceReady()` and records `device_ready`; all backend methods guard on `device_ready` so headless runs and CI tests never crash or warn excessively.
- **No per-bus DSP reverb/EQ in Model A** -> Accepted for v1; pause atmosphere is achieved cleanly via smooth `.music` bus ducking (`fadeBus(.music, 0.35, 0.25)`), and `AudioBackend` + `BackendCapabilities` leaves room for a future `SoftwareMixerBackend`.
- **Rapid collision spam (multiple reflector bounces / impacts)** -> Mitigated natively by `zaudio`'s per-sound `cooldown_sec` and `max_polyphony` caps + subtle deterministic pitch jitter.

## Migration Plan

1. Add `zaudio` module and tests in [build.zig](file:///home/stayler/git/gravitysniper-audio/build.zig) (zero impact on existing modules).
2. Implement `src/zaudio/` and verify all headless unit tests pass via `zig build test`.
3. Implement `src/platform/audio_raylib.zig` and verify comptime backend compliance and source-loading tests (including headless graceful fallback).
4. Add `src/ui/audio.zig`, `UiFeedback`, `Settings -> Audio` tab, `AppState.audio`, and `storage.zig` persistence (backward-compatible with existing `gravity_sniper_settings.txt` files, which default cleanly to default audio volumes).
5. Implement `src/game_audio/` (procedural Tron SFX bank, procedural music stream, `GameAudio` director) and wire into `src/main.zig` and `src/debug_io.zig`.
6. Run full `zig build test` and interactive audio smoke checks.
