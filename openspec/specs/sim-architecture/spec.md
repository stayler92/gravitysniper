# sim-architecture Specification

## Purpose

Defines the headless simulation architecture contracts for Gravity Sniper: unified value-context physics queries, lifecycle-separated ECS singletons, single-path trajectory preview parity, runtime gravity-parameter-aware procedural stage verification, and explicit solid collider classification.

## Requirements

### Requirement: Unified physics API with cohesive value contexts
The headless simulation physics layer SHALL expose a single primary API for well acceleration, projectile stepping, full shot simulation, and trajectory previewing parameterized by cohesive value contexts (`FieldView`, `ProjectileState`, `ShotConfig`) rather than parallel `*WithParams` twin functions, and SHALL verify deterministic behavior across both default and non-default `GravityParams`.

#### Scenario: Varied GravityParams alter projectile deflection and preserve live-vs-preview parity
- **WHEN** a shot is previewed and fired under non-default `GravityParams` (varied `gravity_g`, `softening_radius`, `min_accel`, `max_accel`, and `mass_scale`) with moving wells and blocks
- **THEN** the live stepped projectile trajectory and terminal outcome match the Cadet preview bit-for-bit and differ measurably from default gravity

#### Scenario: Gravity tuning presets live in the headless simulation domain
- **WHEN** a caller or test requests the `classic`, `defaults`, or `hyper` gravity tuning presets
- **THEN** those presets are provided directly by the headless simulation types without importing UI modules

### Requirement: Lifecycle-separated simulation singletons
The headless ECS world SHALL separate tunable runtime configuration (`SimConfig`), simulation timing (`StageClock`), and run/stage progression (`RunState`) into distinct singleton stores, and SHALL keep non-ECS application shell flags (`quit_requested`, `phase_before_controls`) outside ECS stores while maintaining compile-time read-only enforcement on `RenderSchedule`.

#### Scenario: Configuration and clock updates remain decoupled from run progression
- **WHEN** a simulation tick advances motion or updates runtime gravity parameters
- **THEN** `StageClock` advances without mutating `SimConfig`, `SimConfig` updates without mutating `StageClock`, and `RenderSchedule` continues to pass compile-time read-only verification

### Requirement: Single-path trajectory preview recomputation
Immediate preview recomputation triggered by configuration changes (such as changing difficulty or `GravityParams`) or stage loading SHALL execute the exact same preview logic as the scheduled `PreviewSystem`, including phase gating, active-projectile clearing, and preview logging.

#### Scenario: Immediate recomputation matches scheduled preview system
- **WHEN** `setGravityParams` or `setDifficulty` is called during `.playing` (both with no projectile in flight and while a projectile is in flight) or during a non-`.playing` phase
- **THEN** the resulting `PreviewCache` points and outcome are identical to running `PreviewSystem` on the same world state

### Requirement: GravityParams-aware procedural stage verification
The procedural stage generator SHALL accept `GravityParams` and verify anti-triviality and shot reachability using those parameters, preserving deterministic output for identical `(run_seed, stage_index, gravity_params)` tuples.

#### Scenario: Procedural verification honors candidate tuning parameters
- **WHEN** `generateStage` is invoked with custom `GravityParams` (such as `classic` or `hyper`)
- **THEN** the returned stage passes clearance and reachability verification under those exact `GravityParams`, and standard gameplay using `GravityParams.defaults` remains deterministic for `(run_seed, stage_index)`

### Requirement: Explicit collider classification for indestructible solids
Collision resolution and trajectory previewing SHALL distinguish gravity-well cores (entities with `GravitySource`), damageable blocks/targets (entities with `Health`/`Objective`), and indestructible solid colliders (entities with `Collider` and neither `GravitySource`, `Health`, nor `Objective`), reporting `ShotOutcome.hit_solid` rather than `ShotOutcome.hit_well` for indestructible solids.

#### Scenario: Projectile hitting an indestructible solid collider
- **WHEN** a projectile or Cadet preview intersects a `Collider(.rect)` entity that has no `Health`, no `Objective`, and no `GravitySource`
- **THEN** the projectile terminates at the swept impact point, the collider entity is not destroyed, and both live resolution and preview report `ShotOutcome.hit_solid`
