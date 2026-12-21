# Spec Delta

## MODIFIED Requirements

### Requirement: Shared UI geometry, budget threshold, and layout constants
Slider track padding and minimum width, performance frame-budget color tiers, HUD bar heights, and logical UI scale resolution bounds (`MIN_LOGICAL_UI_WIDTH`, `MIN_LOGICAL_UI_HEIGHT`) SHALL each be defined once in `src/ui/` and consumed consistently across logical UI layout/hit-testing and scaled physical rendering (`ClayUiPass`, `main.zig`).

#### Scenario: Slider pointer hit-testing and visual rendering stay aligned
- **WHEN** the user drags a slider to either endpoint of its track at `100%` or scaled UI (`150%`, `250%`)
- **THEN** logical pointer hit-testing in `src/ui/widgets.zig` and scaled track/thumb rendering in `src/game_render/clay_pass.zig` agree pixel-for-pixel via shared `SLIDER_PAD_X`, `SLIDER_MIN_WIDTH`, and `ui_scale`

#### Scenario: Logical UI scaling preserves pointer alignment and floating window bounds
- **WHEN** `UiShell` builds a frame with `ui_scale = 1.5` and physical pointer coordinates `(px, py)`
- **THEN** `UiShell` maps pointer coordinates to `(px / 1.5, py / 1.5)`, lays out Clay in `(surface_w / 1.5, surface_h / 1.5)`, clamps floating windows within logical bounds, and exposes `playfieldBoxPhysical()` equal to `playfieldBox() * 1.5`

### Requirement: Consolidated desktop shell state and unified CLI log flag parsing
The desktop entrypoint SHALL encapsulate UI/shell state (`bindings`, `capturing_action`, `display_config`, `pending_display`, `revert_countdown`, `settings_tab`, tool window visibility flags, leaderboard state, and `PerfMetrics`) in `AppState`, route Settings (`Display | Controls`) through `RunPhase.settings`, and parse CLI log flags through a single shared parsing path.

#### Scenario: CLI log flags parse identically across slice and process-argument inputs
- **WHEN** `--log-level=debug --log-categories=physics,damage --ecs-log-level info` is supplied to the CLI parser
- **THEN** both simulation and ECS runtime log filters update cleanly without duplicated parsing logic

#### Scenario: Tabbed Settings routing handles Display and Controls without sim coupling
- **WHEN** the user opens Settings from Title, Pause, or HUD and switches between `Display` and `Controls` tabs
- **THEN** `RunPhase.settings` pauses/suspends simulation cleanly while `AppState` owns all display configuration, pending revert timers, and active tab state outside `src/sim/`
