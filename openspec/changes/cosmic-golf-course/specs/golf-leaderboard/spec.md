# Spec Delta

## Purpose

Defines headless ranking logic and local persistent storage for Cosmic Golf's full-course (10-hole) leaderboard and per-stage (per-hole) leaderboards under strict no-handicap, no-freebie rules.

## ADDED Requirements

### Requirement: Course and per-stage leaderboard ranking
The headless simulation layer SHALL maintain a leaderboard data model storing up to `MAX_LEADERBOARD_ENTRIES` (10) ranked entries for the full 10-hole Course AND up to `MAX_LEADERBOARD_ENTRIES` (10) ranked entries for each individual stage (Holes 1 through 10), sorted strictly by lowest total strokes (equivalently lowest score relative to Par) with deterministic oldest-first tie-breaking.

#### Scenario: Lower stroke score ranks higher and evicts overflow beyond top 10
- **WHEN** 11 Course Mode completions are recorded with varying total stroke counts
- **THEN** the Course Leaderboard retains strictly the 10 lowest-stroke entries in ascending stroke order, preserving earlier entries first on equal stroke counts

#### Scenario: Single Course Mode completion feeds both Course and Per-Stage leaderboards
- **WHEN** a player completes a 10-hole Course Mode run and submits their player name/initials
- **THEN** the total 10-hole score is evaluated for insertion into the Course Leaderboard
- **AND** each of the 10 individual hole stroke counts from that completed run is evaluated for insertion into that hole's Per-Stage Leaderboard

### Requirement: Strict Practice Mode exclusion from leaderboards
Practice Mode completions SHALL NEVER be inserted into either the Course Leaderboard or any Per-Stage Leaderboard.

#### Scenario: Sinking a hole in Practice Mode does not record a per-stage score
- **WHEN** a player sinks Hole 3 in 1 stroke during Practice Mode
- **THEN** neither the Course Leaderboard nor Hole 3's Per-Stage Leaderboard is modified

### Requirement: Local persistent leaderboard storage across sessions
The platform layer SHALL serialize and persist the Course and Per-Stage leaderboards to a local file on disk whenever a new Course Mode score is recorded, and SHALL load existing leaderboards on startup while gracefully starting empty if no file exists or if the file is unreadable.

#### Scenario: Leaderboard round-trips cleanly across serialization and reload
- **WHEN** Course and Per-Stage leaderboard entries (including player names, stroke counts, and par deltas) are serialized to disk and loaded in a fresh session
- **THEN** all ranked entries, ordering, and player names match the saved state identically

#### Scenario: Missing or corrupted leaderboard file falls back safely
- **WHEN** the application starts and no leaderboard file exists (or its contents are malformed)
- **THEN** the application initializes an empty leaderboard without crashing
