# ui-architecture Specification

## Purpose

Defines the platform-agnostic UI input contracts, exclusive pointer drag ownership for floating tool windows and sliders, and shared single-source layout/threshold constants for Gravity Sniper's Clay UI layer.

## Requirements

### Requirement: Platform-agnostic UI input contracts
The UI layer (`src/ui/`) SHALL define its action identifiers, formatted key-name view, menu navigation state, and pointer input structs without importing `src/platform/` or Raylib, and the platform input layer SHALL map physical keybindings into those UI contracts strictly one-way.

#### Scenario: Headless UI and render pipeline tests run without platform controls imports
- **WHEN** `UiShell` or `GamePipeline(NullBackend)` tests lay out all screens (including HUD hints and Controls rebind rows)
- **THEN** they supply default `ActionKeyNames` directly from `src/ui/input.zig` with zero imports of `src/platform/` or `raylib`

### Requirement: Exclusive pointer drag ownership across floating tool windows and sliders
`UiShell` SHALL maintain a single active pointer drag owner across all interactive sliders and draggable floating tool windows so at most one widget or floating window captures pointer drags at any time, and clicking or dragging an overlapping topmost floating window SHALL NOT drag or activate windows beneath it.

#### Scenario: Overlapping floating windows only drag the topmost window
- **WHEN** the floating Gravity Lab window (`z = 41`) overlaps the floating Performance window (`z = 40`) and the user presses and drags over the overlapping title-bar region
- **THEN** only the topmost window (`Gravity Lab`) moves while the underlying `Performance` window stays fixed

#### Scenario: Dragging a slider inside a floating window never initiates window drag
- **WHEN** the user presses and drags a slider inside a floating tool window and moves the pointer across the window's title bar while holding the mouse button
- **THEN** the slider retains exclusive drag ownership and the window position does not shift

### Requirement: Shared UI geometry, budget threshold, and layout constants
Slider track padding and minimum width, performance frame-budget color tiers, and HUD bar heights SHALL each be defined once in `src/ui/` and consumed directly by both UI layout/interaction logic and downstream render/shell consumers (`ClayUiPass`, `main.zig`).

#### Scenario: Slider pointer hit-testing and visual rendering stay aligned
- **WHEN** the user drags a slider to either endpoint of its track
- **THEN** the pointer-to-value calculation in `src/ui/widgets.zig` and the rendered track/thumb in `src/game_render/clay_pass.zig` use the exact same `SLIDER_PAD_X` and `SLIDER_MIN_WIDTH` constants

### Requirement: Consolidated desktop shell state and unified CLI log flag parsing
The desktop entrypoint SHALL encapsulate UI/tool-window shell state (`seed_counter`, `capturing_action`, tool window visibility flags, `KeyBindings`, and `PerfMetrics`) in a cohesive `AppState` struct and parse `--log-level`, `--log-categories`, and `--ecs-log-level` through a single shared parsing path supporting both `--flag=value` and `--flag value` forms.

#### Scenario: CLI log flags parse identically across slice and process-argument inputs
- **WHEN** `--log-level=debug --log-categories=physics,damage --ecs-log-level info` is supplied to the CLI parser
- **THEN** both simulation and ECS runtime log filters update cleanly without duplicated parsing logic

### Requirement: Exclusive text editing
UI SHALL accept bounded per-frame UTF-8 and editing keys independently of platform imports. A reusable single-line TextField SHALL display a caret and inline validation errors, handle repeated editing keys and exclusively capture keyboard commands while focused.

#### Scenario: Headless editing
- **WHEN** synthetic frames insert multibyte text and exercise Left, Right, Home, End, Backspace and Delete with repeats
- **THEN** the caret and deletions respect character boundaries and capacity never splits an encoded character

#### Scenario: Invalid commit
- **WHEN** Enter submits invalid input
- **THEN** the field retains focus, draft and visible feedback until correction or Escape cancellation

#### Scenario: Input isolation
- **WHEN** a field receives typing, Delete, Enter or Escape from focus acquisition through dismissal
- **THEN** only that field consumes the input, no canvas, tree or global shortcut fires and normal routing resumes afterward
