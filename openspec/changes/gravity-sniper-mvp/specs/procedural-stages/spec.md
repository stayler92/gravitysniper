# Spec Delta

## Purpose

Defines deterministic seeded procedural stage generation governed by spatial zoning, clearance constraints, progressive difficulty budgets, anti-triviality rules, and forward-search solvability verification.

## ADDED Requirements

### Requirement: Procedural stage generation is deterministic per seed and stage index
Given a run seed and a stage number, the stage generator MUST deterministically produce the same sniper spawn rail position, target configuration, and gravity well layout every time.

#### Scenario: Same seed and stage produce identical layout
- **WHEN** the stage generator is invoked twice with the same run seed and stage index
- **THEN** both outputs contain identical well positions, sizes, masses, motion paths, and target parameters

### Requirement: Stage layouts obey spatial zoning and clearance rules
Generated stages MUST place the sniper on the left launch rail, gravity wells within the interior gravity field, and the target within the right target lane, enforcing minimum clearances between well cores, swept motion envelopes, arena borders, and the target's path.

#### Scenario: Wells do not overlap sniper rail, target lane, or each other
- **WHEN** a stage is generated for any stage index
- **THEN** every gravity well's swept motion envelope stays inside the interior gravity field margins
- **AND** no two gravity wells have overlapping cores or violate the configured minimum corridor clearance
- **AND** no gravity well enters the target's exclusion radius along the target's path

### Requirement: Stage complexity scales progressively with stage index
As the stage index increases, the procedural rules MUST smoothly scale difficulty parameters including well count, well size/mass variety, fraction and speed of moving wells, target radius, and target movement unlock.

#### Scenario: Early stages introduce static gravity curves before moving obstacles
- **WHEN** generating Stage 1
- **THEN** the stage contains static gravity well(s) and a stationary target so the player learns trajectory bending first

#### Scenario: Later stages introduce moving wells and moving targets
- **WHEN** generating higher stages beyond the introductory tier
- **THEN** the stage rules unlock moving gravity wells (patrol or orbit paths) and subsequently a moving target along the right target lane with progressively tighter margins

### Requirement: Non-introductory stages enforce anti-triviality
For stages past the opening tutorial stage, the generator MUST prefer layouts where a naive horizontal straight shot from the sniper's starting position does not trivially hit the target without meaningful gravitational deflection.

#### Scenario: Straight-line shot is obstructed or deflected on standard stages
- **WHEN** generating a stage at index 2 or higher
- **THEN** the generator rejects candidates whose uncurved straight line from initial sniper position to target center hits the target cleanly unless fallback retries are exhausted

### Requirement: Generated stages pass deterministic solvability verification
Before returning a procedural stage, the generator MUST run a headless forward simulation over a grid of valid sniper positions, aim angles, and launch powers (accounting for moving-body phases) and MUST accept only candidates with at least the minimum required hit-window margin.

#### Scenario: Candidate with valid solution window is accepted
- **WHEN** a candidate stage yields at least the configured minimum number of distinct target-hitting shots within the allowed flight-time window
- **THEN** the generator accepts the stage and returns it with its verified seed metadata

#### Scenario: Unsolvable candidate triggers deterministic reroll
- **WHEN** a candidate stage fails clearance, anti-triviality, or solvability verification
- **THEN** the generator deterministically advances an internal attempt counter to roll the next candidate
- **AND** falls back to a guaranteed solvable template if the maximum retry budget is exceeded
