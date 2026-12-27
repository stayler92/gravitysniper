# Tasks

## 1. Storage and discovery

- [ ] 1.1 Verify the upstream independent library and chrome contracts, including Ctrl+N and Ctrl+O, and reconcile the level-authoring delta against their merged baseline.
- [ ] 1.2 Extend zstorage verification, dispatch, Schema, Vfs and EmbedBackend for exclusive directory creation, no-replace rename and explicit recursive deletion.
- [ ] 1.3 Implement rooted filesystem operations and explicit memory directories with staged subtree moves. Run shared backend tests for depth, empty parents, retained readers, collisions, cycles, permissions, links and mount boundaries.
- [ ] 1.4 Extend Store and EditorLibrary with directory inventory, normalized paths, generation checks, diagnostics and ID lookup. Test hidden entries, malformed levels, duplicate IDs and failed refresh.

## 2. Text capture and inspector

- [ ] 2.1 Add bounded UiInput text frames and editing keys, route platform character polling once and test repeats, overflow and player-name isolation.
- [ ] 2.2 Implement TextField in widgets.zig and shell capture with caret, error retention, commit and cancellation. Test synthetic UTF-8 edits and dismissal.
- [ ] 2.3 Extend chrome input arbitration in desktop, scene and debug replay paths. Verify global, canvas and tree shortcuts stay suppressed on acquisition and release.
- [ ] 2.4 Bind Level Name and Level ID to typed inspector commits. Test validation, duplicate rejection, undo, dirty tracking and saved round trips.

## 3. Authoring and safety

- [ ] 3.1 Implement segment validation, exclusive starter creation, directory creation and saved-file duplication through Store. Test suffixes, fallback IDs, repeated copies and occupied targets.
- [ ] 3.2 Add host clipboard and shared rename/move handling. Test ancestor rebasing, similarly prefixed siblings, stale targets, failed moves and preserved drafts.
- [ ] 3.3 Guard open, create and exit with a single pending command and typed modal responses. Test each outcome, pathless Save, failed persistence and exactly-once continuation.
- [ ] 3.4 Add recursive deletion preview, confirmation and recovery. Test hidden file counts, changed inventory, cancellation, active reset, unrelated drafts and partial failure.

## 4. Workspace integration

- [ ] 4.1 Replace flat Explorer rows with clipped tree rows and header icons. Test sorting, expansion, collapse, refresh, selection, dirty styling and wheel isolation.
- [ ] 4.2 Connect typed inline edits, target-specific popup menus, shortcuts and confirmation overlays. Route File and keyboard commands through the same host actions. Remove browser.zig, BrowserState, obsolete modal routes and pagination tests.
- [ ] 4.3 Wire exclusive drag ownership, threshold, drop highlights, folder and root destinations. Test invalid drops, popup occlusion, Playtest transitions and session teardown.
- [ ] 4.4 Run zig build test and exercise a temporary nested workspace with both sidebar states. Verify unchanged campaign and reference files, preserved move IDs, unique copy IDs and correct save destinations after moves.
