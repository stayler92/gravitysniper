# Spec Delta: ui-architecture

## ADDED Requirements

### Requirement: Layered scene-driven UI composition and opaque focus scopes
`UiShell` SHALL expose a layered frame lifecycle (`beginFrame` -> per-scene UI building in bottom-up visibility order -> global floating tool windows -> `endFrame`) that automatically suppresses pointer interaction for non-top visible scene layers, and `FocusNavigator` SHALL store per-screen focus memory keyed by an opaque `u32` focus-scope identifier rather than importing `RunPhase`.

#### Scenario: Underlying visible scene chrome does not intercept clicks behind a modal overlay
- **WHEN** `GameplayScene` builds its HUD layer followed by `PauseOverlay` as the top layer with pointer suppression enabled for non-top layers
- **THEN** pointer clicks over underlying HUD widgets behind the pause overlay do not trigger gameplay HUD events while `PauseOverlay` controls remain interactive

#### Scenario: Focus memory persists per scene scope without RunPhase coupling
- **WHEN** the user moves keyboard focus in `PauseOverlay`, pushes `SettingsOverlay`, and pops back to `PauseOverlay`
- **THEN** `FocusNavigator` restores the previously focused control in `PauseOverlay` using opaque `u32` focus scope keys without depending on `sim.types.RunPhase`

## MODIFIED Requirements

### Requirement: Consolidated desktop shell state and unified CLI log flag parsing
The application shell SHALL encapsulate shared cross-scene services (key bindings, display/audio config, course catalog, leaderboard, tool window flags, and `PerfMetrics`) in a cohesive `AppServices`/`AppHost` layer shared by `DesktopApp` and `DebugSession` without mode-specific overlay flags, and SHALL parse `--log-level`, `--log-categories`, and `--ecs-log-level` through a single shared parser supporting `--flag=value` and `--flag value`.

#### Scenario: CLI log flags parse identically across slice and process-argument inputs
- **WHEN** `--log-level=debug --log-categories=physics,damage --ecs-log-level info` is supplied to the CLI parser
- **THEN** both simulation and ECS runtime log filters update cleanly without duplicated parsing logic

#### Scenario: Shared AppHost eliminates mode-specific settings flags
- **WHEN** Settings is opened from Title, Gameplay Pause, or the Level Editor
- **THEN** `AppServices` stores only shared settings/display/binding state while the active `zscene.Stack` tracks overlay presence uniformly
