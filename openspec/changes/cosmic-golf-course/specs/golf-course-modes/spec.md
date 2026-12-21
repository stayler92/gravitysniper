# Spec Delta

## Purpose

Defines the 10 predetermined shipped Cosmic Golf levels, unlimited-attempt Par stroke play, ranked sequential Course Mode with no freebies, and unranked Practice Mode.

## ADDED Requirements

### Requirement: Ten predetermined shipped levels
The game SHALL ship with a deterministic catalog of 10 predetermined, hand-crafted levels (Holes 1 through 10) built into the game rather than randomly generated at runtime, and each level SHALL specify a hole number, name, Par value, fixed left-boundary tee position, static or moving goal, and obstacle configuration.

#### Scenario: All 10 shipped levels are valid and deterministically solvable
- **WHEN** the test suite inspects all 10 shipped levels in the course catalog
- **THEN** every level has a `tee_y` within `[SNIPER_MIN_Y, SNIPER_MAX_Y]`, a `par >= 1`, at least one goal, all entities within arena bounds, collective coverage of all 6 obstacle types and moving goals across the 10-hole course, and a verified deterministic winning `(aim_angle, power, release_time)` shot

### Requirement: Par benchmark scoring with unlimited attempts until sink
On every hole, each fired shot SHALL increment the hole stroke count by 1, and the player SHALL continue shooting from the fixed tee until the projectile hits the goal (no hard stroke cap). Hole and course scores SHALL be calculated relative to Par (`strokes - par`), where lower scores are better.

#### Scenario: Sinking a hole computes stroke count relative to Par
- **WHEN** the player sinks a Par-3 hole on their 2nd shot
- **THEN** the hole clears with `strokes = 2` and a relative-to-par delta of `-1` (Birdie)

#### Scenario: Missing repeatedly never prematurely fails the hole
- **WHEN** the player misses 12 consecutive shots on a Par-3 hole
- **THEN** the hole remains active in `.playing` with `strokes = 12` until the player sinks the goal (or quits/restarts the full course)

### Requirement: Ranked sequential Course Mode with no freebies
In Course Mode, the player SHALL play Holes 1 through 10 strictly in order, tracking per-hole strokes and cumulative score relative to Course Par, and SHALL NOT be permitted to reset or replay an individual hole mid-course to wipe strokes. Completing Hole 10 SHALL transition to a Course Complete summary showing the full 10-hole scorecard and submitting eligible scores to the leaderboards.

#### Scenario: Advancing through Holes 1 to 10 accumulates scorecard totals
- **WHEN** the player sinks Hole `N` (`1 <= N < 10`) in Course Mode and continues from the Hole Scorecard
- **THEN** Hole `N`'s stroke count is locked into the course scorecard, cumulative strokes and Course Par delta update, and Hole `N + 1` loads

#### Scenario: Mid-hole free reset is blocked in Course Mode
- **WHEN** the player pauses during Course Mode after taking strokes on a hole
- **THEN** no "Replay Hole" option is offered; restarting resets the entire course back to Hole 1 with zeroed totals

#### Scenario: Completing Hole 10 finishes the course run
- **WHEN** the player sinks Hole 10 in Course Mode
- **THEN** the simulation transitions to `.course_complete` with the complete 10-hole scorecard and total score relative to Course Par

### Requirement: Unranked Practice Mode with free hole selection and replay
In Practice Mode, the player SHALL be able to select any of the 10 shipped levels directly, freely replay the active hole to reset strokes and stage time, and switch holes at any time without ever submitting or modifying Course or Per-Stage leaderboards.

#### Scenario: Practice Mode allows selecting and replaying any hole without leaderboard impact
- **WHEN** the player selects Hole 7 in Practice Mode, sinks it in 1 stroke, and replays or exits
- **THEN** the hole summary displays strokes vs. Par for Practice, offers immediate replay or hole selection, and makes zero changes to the Course Leaderboard or Hole 7 Per-Stage Leaderboard
