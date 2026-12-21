# Spec Delta

## Purpose

Defines user-configurable display modes, display and decoupled internal playfield resolutions, logical UI scaling with readability safety bounds, the tabbed Settings screen, revert-guarded display changes, and atomic local settings persistence for Gravity Sniper.

## ADDED Requirements

### Requirement: Window display modes and resolution presets
The system SHALL support `Windowed`, `Borderless Fullscreen`, and `Exclusive Fullscreen` display modes alongside standard resolution presets (`1280x720`, `1280x800`, `1600x900`, `1920x1080`, `2560x1440`, `3840x2160`) filtered to fit the active monitor, while staying synchronized with manual window resizes and `F11` / `Alt+Enter` fullscreen toggles.

#### Scenario: Windowed resolution preset resizes window cleanly
- **WHEN** the user selects `1600x900` in `Windowed` mode and applies display settings on a monitor supporting at least `1600x900`
- **THEN** the desktop window resizes to `1600x900` and centers cleanly within the active monitor work area

#### Scenario: Borderless fullscreen fills native monitor resolution
- **WHEN** the user switches to `Borderless Fullscreen` (or toggles fullscreen via `F11` / `Alt+Enter`)
- **THEN** the window spans the active monitor at native resolution without OS mode flicker and the displayed settings state reflects the active mode

#### Scenario: Exclusive fullscreen applies chosen resolution
- **WHEN** the user selects `Exclusive Fullscreen` with a supported resolution preset and confirms the change
- **THEN** the window enters exclusive fullscreen at that resolution and restores windowed bounds cleanly if switched back to `Windowed`

### Requirement: Decoupled internal playfield render scale
The system SHALL allow users to select an internal playfield Render Scale (`50%`, `75%`, `100% (Native)`, `125%`, `150%`, `200%`) independently of window resolution so the offscreen `.scene` target scales proportionally to the physical playfield slot while HUD and menus remain crisp at native swapchain resolution.

#### Scenario: Explicit render scale decouples scene target from swapchain
- **WHEN** the window is `2560x1440` and the user sets Render Scale to `50%`
- **THEN** the offscreen `.scene` target resizes to half the physical playfield slot dimensions preserving aspect ratio, presents cleanly into the playfield slot, and keeps the Clay HUD at full `2560x1440` sharpness

#### Scenario: 100% Native render scale tracks physical playfield slot
- **WHEN** Render Scale is set to `100% (Native)` and the window or UI scale changes
- **THEN** the offscreen `.scene` target tracks the physical pixel dimensions of the playfield slot 1:1 without blurry upscaling

### Requirement: Logical UI scaling with safety floor
The system SHALL support UI scale presets `Auto`, `100%`, `125%`, `150%`, `175%`, `200%`, and `250%`, resolving `Auto` from active surface dimensions and OS DPI scale and clamping the effective scale so the logical UI canvas never drops below a usable `960x540` floor.

#### Scenario: High scale preset clamps safely on smaller windows
- **WHEN** the user selects `250%` UI scale while the window surface is `1280x800`
- **THEN** the requested preset remains `250%` while `effective_ui_scale` clamps to the maximum scale keeping logical UI dimensions at least `960x540`, preventing modal cards and HUD controls from clipping off-screen

#### Scenario: High scale preset applies fully on 1440p and 4K displays
- **WHEN** the user selects `250%` UI scale on a `2560x1440` or `3840x2160` display
- **THEN** `effective_ui_scale` resolves to `2.5` with logical UI dimensions above `960x540` and crisp native-pixel typography

#### Scenario: Auto scale adapts across resolutions
- **WHEN** UI scale is set to `Auto`
- **THEN** the system resolves `effective_ui_scale` to a discrete preset in `100%–250%` informed by OS DPI and surface height, updating automatically on window resize and displaying the resolved percentage in the UI

### Requirement: Tabbed Settings screen with Display and Controls tabs
The system SHALL provide a unified tabbed `Settings` modal accessible from Title, Pause, and gameplay HUD with `Display` and `Controls` tabs, replacing the standalone `Controls` screen while preserving full keyboard navigation and key rebinding.

#### Scenario: Switching between Display and Controls tabs
- **WHEN** the user opens `Settings` from Title or Pause and switches between `Display` and `Controls` tabs via mouse or keyboard navigation
- **THEN** `Display` presents two-column horizontal rows for Display Mode, Resolution (with Native badge), Render Scale, and UI Scale plus a fixed-footer Apply Changes button, and `Controls` presents the full interactive keybinding editor

#### Scenario: Closing Settings returns to prior phase
- **WHEN** the user presses `ESC` or activates `Back` while in `Settings` (and not capturing a key or confirming a display revert)
- **THEN** the application returns cleanly to Title or Pause and cancels any unapplied pending display mode/resolution draft

### Requirement: Hybrid immediate apply and timed display confirmation
The system SHALL apply `UI Scale` and `Render Scale` changes immediately with live preview, while applying `Display Mode` and `Resolution` changes via the pinned footer `Apply Changes` button followed by a 10-second `Keep / Revert` confirmation prompt that automatically reverts if unconfirmed.

#### Scenario: UI Scale and Render Scale update live without confirmation modal
- **WHEN** the user changes `UI Scale` or `Render Scale` in the `Display` tab
- **THEN** the UI layout, font atlases, or `.scene` target update immediately and persist without triggering a revert timer

#### Scenario: Unconfirmed window mode or resolution change auto-reverts after 10 seconds
- **WHEN** the user changes `Window Mode` or `Display Resolution`, clicks `Apply`, and does not click `Keep` within 10 seconds (or presses `ESC` / clicks `Revert`)
- **THEN** the application automatically restores the prior `Window Mode` and `Display Resolution` cleanly and clears the confirmation prompt

#### Scenario: Confirming Keep commits and persists the new display mode
- **WHEN** the user clicks `Keep` during the 10-second confirmation countdown
- **THEN** the new `Window Mode` and `Display Resolution` are committed as the active baseline and saved to disk

### Requirement: Atomic local settings persistence
The system SHALL serialize and deserialize display settings (`window_mode`, `window_resolution`, `render_scale`, `ui_scale`) and keybindings in a human-readable format saved atomically to `gravity_sniper_settings.txt`, restoring them on startup and falling back cleanly to defaults when the file is missing or malformed.

#### Scenario: Settings round-trip cleanly across restarts
- **WHEN** display settings and custom keybindings are saved to `gravity_sniper_settings.txt` and reloaded on a fresh startup
- **THEN** every valid display option and keybinding restores identically

#### Scenario: Missing or corrupt settings file falls back safely
- **WHEN** `gravity_sniper_settings.txt` does not exist or contains truncated/unrecognized lines
- **THEN** startup succeeds with default `1280x800` windowed display settings, `Auto` UI scale, `Native` render resolution, and default keybindings without crashing
