# Spec Delta

## Purpose

Defines the control-invariant reference clear format, per-pack sidecar persistence, headless virtual-player replay steering through real gameplay inputs, and data-driven campaign verification for Gravity Sniper chapters.

## ADDED Requirements

### Requirement: Control-invariant reference clear schema
A hole's reference clear SHALL store an ordered non-empty sequence of target shots expressed in physical simulation units (`angle_deg`, `power`, and optional `release_tick`) rather than input-curve-specific button hold counts.

#### Scenario: Static hole omits release tick
- **WHEN** a reference shot is stored for a hole with no moving entities
- **THEN** `release_tick` MAY be omitted (`null`), indicating the shot fires as soon as the controls reach `(angle_deg, power)` and no previous projectile is active

#### Scenario: Moving hole pins release tick
- **WHEN** a reference shot is stored for a hole containing any moving entity (`patrol` or `orbit`)
- **THEN** `release_tick` specifies the desired projectile release tick relative to hole load (`stage_time = 0.0`)

#### Scenario: Invalid shot bounds are rejected on load
- **WHEN** a reference clear entry contains zero shots, a non-finite angle/power, an angle outside `[AIM_MIN_ANGLE, AIM_MAX_ANGLE]`, or a power outside `[0.0, 1.0]`
- **THEN** parsing or validation SHALL return a typed error instead of silently clamping or accepting malformed data

### Requirement: Per-pack sidecar persistence
Reference clears for a chapter pack SHALL be stored in a game-owned `reference_clears.json` sidecar located in the same directory as the pack's `pack.json`, keyed by level `id`, without altering `zlevel_editor`'s `.level.json` or `pack.json` formats.

#### Scenario: Round-trip serialization preserves pack clears
- **WHEN** a pack's `reference_clears.json` is serialized and parsed back through the storage backend
- **THEN** `schema_version`, every level `id` key, and every shot's `angle_deg`, `power`, and optional `release_tick` SHALL round-trip identically within serialization precision (`0.01°` angle, `0.001` power)

#### Scenario: Reordering levels in pack.json does not invalidate reference clears
- **WHEN** levels are reordered inside a chapter's `pack.json`
- **THEN** each level's reference clear SHALL still resolve by its stable `level.id` key without editing `reference_clears.json`

#### Scenario: Content discovery remains unaffected by sidecar files
- **WHEN** `content_storage` scans `levels/` for packs and `.level.json` files
- **THEN** `reference_clears.json` files SHALL NOT produce discovery warnings or appear as loose levels

### Requirement: Virtual-player replay strictly through real SimInput controls
Replaying a reference clear against a headless `Game` SHALL steer aim angle and launch power exclusively by feeding fixed-tick `SimInput` button states (`aim_ccw`, `aim_cw`, `power_down`, `power_up`, `fire`)—never by calling pose-teleport helpers such as `setSniperPose`—and SHALL handle accelerated hold ramp-up, release-to-fine-tap settling, and shot windup automatically.

#### Scenario: Virtual player adapts across varied AimParams
- **WHEN** the same reference clear is replayed under default `AimParams`, a slower or faster ramp duration, and linear aiming (`ramp_duration = 0.0`)
- **THEN** the virtual player SHALL steer the launcher within half a minimum aim step and half a power step of each target shot without modifying the reference clear data

#### Scenario: Virtual player switches from coarse hold to fine taps to avoid overshoot
- **WHEN** holding the aim direction for another tick under active ramp acceleration would overshoot past the target angle by more than half a minimum aim step
- **THEN** the virtual player SHALL release aim input for one tick to reset the ramp and finish settling with fine-precision ticks

#### Scenario: Unreachable timing window fails loudly
- **WHEN** a timed reference shot specifies a `release_tick` earlier than the minimum ticks required to steer from the prior pose and complete shot windup
- **THEN** the replay driver SHALL fail with an explicit timing error rather than firing late or teleporting the pose

#### Scenario: Multi-shot replay waits for prior projectile termination before firing
- **WHEN** a reference clear contains multiple shots on a static hole (`release_tick = null`)
- **THEN** the virtual player MAY steer aim/power after windup clears, SHALL wait until the previous projectile is no longer active before committing the next `fire` input, and SHALL clear the hole in exactly `shots.len` strokes

### Requirement: Data-driven campaign verification
The campaign test suite SHALL load every shipped chapter pack from `levels/` and its companion `reference_clears.json` at runtime, verifying that every hole in every shipped chapter has a reference clear, clears under par (`shots.len < hole.par`), and reaches `.course_complete` under default controls.

#### Scenario: Missing reference clear fails campaign verification
- **WHEN** a shipped chapter pack is missing `reference_clears.json` or lacks an entry for any level `id` listed in `pack.json`
- **THEN** the campaign test suite SHALL fail naming the missing chapter and level `id`

#### Scenario: All shipped chapters clear under par from sidecar data
- **WHEN** `zig build test` executes the campaign replay test
- **THEN** every chapter pack in `levels/` SHALL load its clears from `reference_clears.json`, replay all holes via real `SimInput` controls, assert `strokes_this_hole == shots.len < hole.par`, and complete the course
