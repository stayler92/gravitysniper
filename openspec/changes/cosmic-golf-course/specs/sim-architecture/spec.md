# Spec Delta

## MODIFIED Requirements

### Requirement: Unified physics API with cohesive value contexts
The headless simulation physics layer SHALL expose a single primary API for signed well acceleration (black holes and white holes), projectile stepping (swept lethal colliders, elastic reflectors, scalar speed zones, and wormhole pairs), and full shot simulation parameterized by cohesive value contexts (`FieldView`, `ProjectileState`, `ShotConfig`), verifying deterministic behavior across default and non-default `GravityParams`.

#### Scenario: Varied GravityParams alter projectile deflection and preserve live-vs-preview parity
- **WHEN** a shot is simulated and fired under non-default `GravityParams` (varied `gravity_g`, `softening_radius`, `min_accel`, `max_accel`, and `mass_scale`) with moving wells and obstacles
- **THEN** the live stepped projectile trajectory and terminal outcome match headless `simulateShot` bit-for-bit and differ measurably from default gravity

#### Scenario: Varied FieldView obstacles and GravityParams step deterministically
- **WHEN** a projectile steps through a `FieldView` containing black holes, white holes, angled reflectors, accelerator/decelerator zones, and wormhole pairs under default or varied `GravityParams`
- **THEN** `stepProjectileTick` and `simulateShot` produce bit-for-bit identical trajectories, bounce points, warp transitions, and terminal outcomes

#### Scenario: Gravity tuning presets live in the headless simulation domain
- **WHEN** a caller or test requests the `classic`, `defaults`, or `hyper` gravity tuning presets
- **THEN** those presets are provided directly by the headless simulation types without importing UI modules

### Requirement: Single-path trajectory preview recomputation
Immediate aim-ray recomputation triggered by pose updates or hole loading SHALL execute the exact same straight gravity-free aim-ray logic as the scheduled `PreviewSystem`, including phase gating and active-projectile clearing, without difficulty-tiered gravity curve prediction or outcome leakage.

#### Scenario: Immediate recomputation matches scheduled preview system
- **WHEN** `setSniperPose` or `loadHole` is called during `.playing` (both with no projectile in flight and while a projectile is in flight) or during a non-`.playing` phase
- **THEN** the resulting `PreviewCache` contains the exact same 2-point power-scaled straight ray (or is empty when a projectile is active or phase is not `.playing`) as running `PreviewSystem`, with outcome `.in_flight`

## REMOVED Requirements

### Requirement: GravityParams-aware procedural stage verification
**Reason**: Primary gameplay pivots from infinite procedural stages to a shipped catalog of 10 predetermined Cosmic Golf levels.
**Migration**: Deterministic solvability and bounds verification is now applied to the 10 predetermined levels in `golf-course-modes`.
