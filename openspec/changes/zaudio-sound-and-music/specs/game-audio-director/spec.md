# Spec Delta

## Purpose

Defines Gravity Sniper's game-specific audio director (`src/game_audio/`) consuming read-only `RenderSnapshot` state and UI feedback to drive spatialized procedural Tron SFX, continuous projectile flight audio, UI cues, music crossfades, and pause ducking without coupling simulation or UI layers to audio.

## ADDED Requirements

### Requirement: Pure presentation-layer consumption of RenderSnapshot
`GameAudio` SHALL consume `RenderSnapshot` read-only via monotonic `last_seen_seq` event tracking (mirroring `VfxState`) and SHALL never mutate simulation state or require `src/sim/` to import `zaudio` or `game_audio`.

#### Scenario: Idempotent consumption of simulation events
- **WHEN** `GameAudio.update` is invoked multiple times with the same `RenderSnapshot` without advancing simulation ticks
- **THEN** each `seq`-stamped event (`shot_fired`, `reflected`, `warped`, `impact`, `stage_loaded`) triggers its audio cue at most once

### Requirement: Spatialized Tron gameplay SFX and continuous flight audio
`GameAudio` SHALL map every `RenderEvent` variant and `ShotOutcome` to distinct synthesized Tron SFX cues panned across the playfield via `zaudio.spatial` (scaling launch audio by shot power and offsetting warp pitch by `pair_id`), and SHALL drive a continuous looping flight hum during active `.playing` shots whose stereo pan and pitch track projectile motion and gravity-well proximity.

#### Scenario: Distinct spatialized SFX per gameplay event and shot outcome
- **WHEN** a shot fires, reflects near the left side of the playfield, warps through a wormhole, and impacts a target on the right side
- **THEN** `GameAudio` emits distinct sound cues for each event with left-biased pan for the reflection and right-biased pan for the target impact

#### Scenario: Flight hum starts, modulates in flight, and stops cleanly on pause or impact
- **WHEN** a projectile launches during `.playing`, travels near a gravity well, and later pauses or terminates on impact
- **THEN** the flight hum starts on launch, modulates pitch and stereo pan during flight, and stops cleanly when the phase leaves `.playing` or the projectile becomes inactive

### Requirement: Phase-driven procedural music, crossfades, and pause ducking
`GameAudio` SHALL synthesize a procedural Tron ambient/grid-pulse music stream for v1 through `zaudio`'s `.procedural` stream source, smoothly crossfading between menu/title mood and active gameplay mood on `RunPhase` transitions, ducking the `.music` bus during `.paused` and `.settings` and restoring it upon resuming, and triggering celebratory stingers on `.hole_clear` and `.course_complete`.

#### Scenario: Pause ducking and resume restoration
- **WHEN** the game transitions from `.playing` to `.paused` (or `.settings`) and later resumes `.playing`
- **THEN** the `.music` bus ducks smoothly toward a reduced duck gain while paused and restores smoothly to `1.0` duck gain upon resuming without altering the user's configured music volume

#### Scenario: Hole clear and course complete stingers
- **WHEN** `RunPhase` transitions into `.hole_clear` or `.course_complete`
- **THEN** `GameAudio` triggers the corresponding victory stinger once per transition

### Requirement: Audio-free UI cue routing and live AudioConfig synchronization
`GameAudio` SHALL translate typed `UiEvent` slices and read-only `UiFeedback` focus/hover transitions into `.ui` bus cues (focus tick, confirm click, back/revert tone) and SHALL synchronize `AudioConfig` volume and mute state onto the `.master`, `.music`, and `.sfx` buses immediately whenever settings change.

#### Scenario: UI events and focus changes emit UI cues without coupling src/ui to audio
- **WHEN** the user moves focus across menu buttons, activates a button, or closes Settings
- **THEN** `GameAudio` triggers the corresponding `.ui` bus cues via `UiFeedback` and `UiEvent` while `src/ui/` maintains zero audio imports
