# Spec Delta

## Purpose

Defines hand-crafted, data-driven target and destructible block formation templates—including moving blocks and multi-target clusters—and how procedural stage generation pairs them with deterministic gravity well layouts.

## ADDED Requirements

### Requirement: Data-driven target formation templates
The simulation SHALL define a catalog of hand-crafted target formation templates specifying relative offsets, dimensions, initial health, and optional scripted motion paths for both destructible blocks and objective targets, stamped into ECS entities around a target-zone anchor.

#### Scenario: Six distinct formation archetypes available
- **WHEN** stages are generated across the progression curve
- **THEN** the template catalog provides distinct styles covering front shield walls (`front_wall`), multi-layer health bunkers (`layered_bunker`), flankable enclosures (`open_vault`), patrolling moving shields (`shutter_gate`), orbiting block guards (`orbital_guard`), and multi-target split clusters (`twin_pods`)

#### Scenario: Template includes moving blocks via shared motion paths
- **WHEN** a stage stamps a `shutter_gate` or `orbital_guard` template
- **THEN** its moving cover blocks are spawned with `patrol` or `orbit` motion components anchored to the stage's target-zone position and stay within arena bounds throughout their motion cycle

### Requirement: Stage-scaled deterministic template selection
Procedural stage generation SHALL deterministically select a formation template from `(run_seed, stage_index)`, introducing simpler static formations on early stages and unlocking armored, multi-target, and moving-block templates as stage index increases.

#### Scenario: Identical seed and stage produce identical formation and wells
- **WHEN** stage generation is invoked twice with the same `(run_seed, stage_index)`
- **THEN** both generated stages select the exact same template, anchor position, block placements, motion parameters, target placements, and gravity wells

#### Scenario: Early stages start accessible before introducing moving blocks
- **WHEN** generating stage 1 versus stage 4 or higher
- **THEN** stage 1 selects a static introductory formation while stage 4 and beyond unlock templates containing patrolling or orbiting blocks

### Requirement: Spatial clearance and reachability verification
Procedural stage generation SHALL enforce corridor clearance between all gravity wells and the formation's swept bounding envelope (including moving blocks and targets) and verify via headless shot probing that valid trajectories can reach the formation's targets or outer cover blocks.

#### Scenario: Gravity wells never overlap formation blocks or targets
- **WHEN** a candidate stage is generated for any seed and stage index
- **THEN** every gravity well's swept motion envelope stays separated from the swept envelopes of all formation blocks and targets

#### Scenario: Fallback stage satisfies template clearance and reachability
- **WHEN** random generation attempts fail clearance or reachability verification
- **THEN** the generator emits a deterministic fallback stage whose formation and wells pass clearance and have verified hitting trajectories
