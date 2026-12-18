# Spec Delta

## Purpose

Defines a comptime-strippable, runtime-filtered structured debug logging facility modeled on `zecs` across all simulation systems, routed to stdout for deterministic AI and developer debugging.

## ADDED Requirements

### Requirement: Comptime-strippable zecs-style simulation logger
The simulation SHALL provide a logging module (`src/sim/log.zig`) supporting ordered severity levels (`off`, `err`, `warn`, `info`, `debug`, `trace`), per-system category bitmask filtering (`stage`, `sniper`, `motion`, `physics`, `damage`, `impact`, `objective`, `preview`, `render`), lock-free runtime toggling, and an optional test sink callback, while compiling out to zero bytes of state and zero emission code when `enable_logging` is false.

#### Scenario: Logging compiles out cleanly in release builds
- **WHEN** the project is built in a Release mode without `-Denable_logging=true`
- **THEN** simulation logging state occupies zero bytes, `compiled_in` is false, runtime level queries return `.off`, and all log calls compile to no-ops

#### Scenario: Runtime level and category filters isolate specific systems
- **WHEN** logging is compiled in, the runtime level is set to `.debug`, and categories are restricted to `.{ .physics = true, .damage = true }`
- **THEN** `.debug` and `.info` emissions from `physics` and `damage` are delivered while `.trace` messages and messages from other categories are suppressed

### Requirement: Instrumentation across all simulation systems
Every simulation system and stage lifecycle entry point SHALL emit structured, grep-friendly `key=value` log lines tagged with its system category at appropriate verbosity levels (`.info` for stage loads, shots fired, and stage clears; `.debug` for collisions, HP changes, destructions, power/abort actions, and preview outcome changes; `.trace` for per-tick motion, substep physics, and render snapshot extraction).

#### Scenario: Firing and destroying a block emits coherent cross-system trace
- **WHEN** logging is enabled at `.debug` with all categories active and a fired projectile damages and destroys a block or clears a stage
- **THEN** structured log entries are emitted in execution order across `sniper`, `physics`, `damage`, `impact`, and (when cleared) `objective`

### Requirement: Stdout routing with build-time and CLI configuration
The desktop entry point SHALL route scoped `.sim` and `.zecs` logs to stdout via `std.options.logFn` and expose build-time options (`-Denable_logging`, `-Dlog_level`, `-Decs_log_level`) alongside runtime CLI flags (`--log-level=<lvl>`, `--log-categories=<csv>`, `--ecs-log-level=<lvl>`) so debugging output can be captured on stdout without code edits.

#### Scenario: CLI flags enable stdout system logging at runtime
- **WHEN** a debug build is launched with `--log-level=debug --log-categories=physics,damage`
- **THEN** the application enables the requested simulation log level and category filter at startup and prints matching `[sim][<category>]` lines to stdout
