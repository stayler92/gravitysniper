# Proposal

## Why

A flat modal hides the directory structure authors need to organize unpublished levels. Change 4 makes the workspace Explorer the place to manage files while protecting unsaved edits and stable solution identities.

## What Changes

- **BREAKING** Replace the modal browser with a scrollable Explorer tree, contextual commands, inline naming and drag moves. File → Open and Ctrl+O focus the sidebar.
- Add reusable text capture and editable Level Name and Level ID fields.
- Extend storage with directory operations and non-overwriting moves across writable backends.
- Confirm deletion and guard document replacement and editor exit. Preserve IDs on moves and allocate fresh IDs on copies.

## Capabilities

### New Capabilities
- `editor-file-explorer` covers tree interaction, file operations and document safety.
- `storage-directory-operations` defines portable directory and move semantics.

### Modified Capabilities
- `ui-architecture` gains reusable text editing and exclusive keyboard capture.
- `level-authoring` replaces Independent file browser from the pending campaign-manifest-decoupling change. Apply that baseline first.

## Impact

Depends on campaign-manifest-decoupling and editor-vscode-chrome. Affects zstorage implementers, platform controls and content storage, desktop dispatch, editor host and Clay UI. Reuse chrome icons and sidebars. No campaign, solution, level format or simulation migration.
