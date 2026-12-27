# Proposal

## Why

The editor hides motion timing when an entity is selected, truncates the outliner after twelve rows and leaves little space for group tools. Authors need reliable access to the whole level and a way to reclaim canvas space.

## What Changes

- Add an Activity Bar switching between a flat level Explorer and a collapsible Build sidebar. Make long lists and the selection-aware inspector scrollable.
- Group commands in File, Edit and View menus with matching shortcuts and protect the viewport from popup input.
- Move time controls into the Edit toolbar, mute them on static levels and distinguish motion playback from Playtest with vector icons and a tooltip.
- Preserve the Playtest controls and restore the Edit layout on return. Keep layout preferences in memory.

## Capabilities

### New Capabilities

- `editor-workspace` covers workspace layout, command routing, motion controls and semantic icons.

### Modified Capabilities

None. Existing UI ownership and render contracts still apply.

## Impact

Change the editor Clay screens, UiShell, UI contracts, platform polling, desktop input routing, EditorHost and ClayUiPass. Integrate the selection commands from editor-canvas-tools and independent library from campaign-manifest-decoupling. Leave file operations and TextField to editor-file-explorer. No new assets, engine packages, persistence formats or simulation changes.
