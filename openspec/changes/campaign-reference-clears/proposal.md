# Proposal

## Why

[src/platform/campaign_test.zig](../../../src/platform/campaign_test.zig) currently hardcodes raw fixed-tick hold counts (`aim`, `fine`, `power`, `tick`) for all 24 chapters (74 holes). Any change to aiming/power curves or shot windup forces recalculating every hole's input ticks even when no hole physics changed, and high expected level-design churn forces manually finding and transcribing shots back into Zig test code after every layout edit.

## What Changes

- Introduce a control-invariant reference clear format storing physical shot targets (`angle_deg`, `power`, and optional `release_tick` for holes with moving obstacles) in a game-owned per-pack JSON sidecar (`levels/<pack>/reference_clears.json`) rather than inside Zig test source or the game-agnostic `zlevel_editor` `.level.json` schema.
- Add a headless virtual-player replay driver in `src/sim/` that steers the launcher to each reference shot's target `(angle_deg, power, release_tick)` strictly via real `SimInput` button inputs (`aim_ccw`, `aim_cw`, `power_down`, `power_up`, `fire`)—automatically handling hold ramp-up, release-to-fine-tap settling, and windup timing.
- Migrate `src/platform/campaign_test.zig` to load every shipped chapter pack's `reference_clears.json` and verify all holes clear under par via the control-invariant driver, removing the hardcoded 24-chapter tick table.
- Add Playtest clear recording in the Level Editor (`EditorHost` and Playtest toolbar) that captures each committed shot during playtest, verifies clean under-par clears from the hole's default starting pose through the same control-invariant driver, and saves verified clears directly into the active pack's `reference_clears.json`.

### Out of Scope

- Automated multi-shot search/solving or a headless CLI batch solver (tracked separately in `IDEAS.md`).
- Recording reference clears for standalone loose levels not belonging to a chapter pack.
- Storing game-specific shot data inside `zlevel_editor`'s generic `.level.json` or `pack.json` formats.

## Capabilities

### New Capabilities
- `campaign-reference-clears`: Control-invariant reference shot schema, per-pack `reference_clears.json` sidecar persistence, headless `SimInput` virtual-player replay steering, and data-driven campaign verification.
- `editor-playtest-recording`: Recording committed shots during Level Editor playtest, validating clean under-par clears from the default pose via the replay driver, and saving them to the active pack's reference clears from the Playtest toolbar.

### Modified Capabilities
<!-- No existing main specs under openspec/specs/ require requirement changes. -->

## Impact

- **`src/sim/`**: New headless `reference_clear.zig` module (pure POD shot/clear types and `SimInput` replay driver); zero changes to `zlevel_editor` or `src/sim/` layer boundaries.
- **`src/platform/`**: New JSON persistence helper for `reference_clears.json` over `content_storage.Store` (`zstorage.Backend`), and refactored `campaign_test.zig`.
- **`src/editor/` & `src/ui/`**: Playtest shot recorder and pre-save verification in `EditorHost`, plus `EditorView` fields and `EditorEvent.save_reference_clear` wired into the Playtest toolbar (still fully compiled out when `-Denable_editor=false`).
- **`levels/`**: 24 new `levels/<pack>/reference_clears.json` sidecar files seeded from the existing 74 verified clears.
