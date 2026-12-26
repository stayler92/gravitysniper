# Spec Delta: sim-architecture

## ADDED Requirements

### Requirement: Pure headless simulation run phases
`RunPhase` in `src/sim/` SHALL model only headless simulation states (`.idle`, `.playing`, `.hole_clear`, `.course_complete`), and `src/sim/` (`Game`, `RunState`, and `RenderSnapshot`) SHALL NOT contain UI menu screens, pause/settings transition methods, `phase_before_settings`, or application exit flags (`quit_requested`).

#### Scenario: Simulation compiles and runs with pure gameplay phases
- **WHEN** headless `Game` tests initialize a game, load a `HoleSpec`, play through holes to `.hole_clear` and `.course_complete`, and capture/restore `Game.Snapshot`
- **THEN** `RunPhase` only transitions among `.idle`, `.playing`, `.hole_clear`, and `.course_complete` with zero menu, pause, settings, or quit concepts in `src/sim/`

## MODIFIED Requirements

### Requirement: Lifecycle-separated simulation singletons
The headless ECS world SHALL separate tunable runtime configuration (`SimConfig`), simulation timing (`StageClock`), and run/stage progression (`RunState`) into distinct singleton stores, and SHALL keep all application shell and scene-navigation flags completely outside `src/sim/` while maintaining compile-time read-only enforcement on `RenderSchedule`.

#### Scenario: Configuration and clock updates remain decoupled from run progression
- **WHEN** a simulation tick advances motion or updates runtime gravity parameters
- **THEN** `StageClock` advances without mutating `SimConfig`, `SimConfig` updates without mutating `StageClock`, and `RenderSchedule` continues to pass compile-time read-only verification
