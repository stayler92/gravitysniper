# Design

## Context

The checkout still has pack-aware EditorLibrary records, browser pagination and host events. Target the independent library from campaign-manifest-decoupling and the flat Explorer from editor-vscode-chrome. Chrome owns Activity Bar layout, Build, popup placement and vector icons. Change 4 owns the tree and authoring commands. Reconcile upstream requirement names before archive, especially the intermediate modal wording.

## Goals / Non-Goals

Keep document identity, filesystem identity and keyboard focus independent. Share text editing between inline rows and inspector fields. Exclude folder duplication, OS clipboard integration, watchers, campaign repair, reference migration and filesystem undo.

## Decisions

### Storage and discovery

Extend verifyBackend, erased dispatch and concrete implementations together. Use createDir, rename with no replacement and deleteDir with explicit recursive intent. Preserve existing file deletion. Forward through Schema and Vfs with access checks on both keys and reject cross-mount moves. Embed rejects writes. FsBackend already walks empty directories. Use rooted operations without following links, reject unsafe ancestors and use exclusive destination publication. MemoryBackend currently infers parents from files. Track directory keys including parents created on write, deduplicate listings and stage subtree key replacements before swapping maps. Preserve outstanding read versions on rename and removal.

Store owns mount-relative IO. Extend its independent discovery with directory entries and ID diagnostics. Keep the unfiltered inventory separate from visible rows for deletion counts and collisions. EditorLibrary owns a sorted snapshot keyed by canonical relative paths, including malformed level rows with diagnostics. Replace only after successful enumeration. Pass borrowed paths and a generation through EditorView. Resolve EditorEvent targets before refresh, copy pending paths and reject stale generations. Avoid indices that change after sorting.

### Interaction and capture

UiShell retains expansion, scroll, selected path, menu anchor, drag source and a single focused field with owned draft and byte caret. Flatten expanded nodes into a clipped list using stable path IDs. Reuse chrome's sidebar, popup occlusion, UiCustomPayload.icon and Clay pass, adding glyphs only where missing. Header targets the selected folder, file parent or root. Delay file activation until release below drag threshold. Use existing exclusive drag ownership and consume wheel, popup and drop events before canvas dispatch. Clear transient ownership on hide, mode change or teardown.

Drain GetCharPressed once per frame in controls, routing to the existing player-name consumer or UiInput. Preserve whole UTF-8 scalars within capacity. Repeat movement and erasure only. widgets.TextField returns draft changes, commit or cancellation. Enter submits, Escape discards, outside click cancels and consumes that click. Retain rejected drafts with keyed errors. Carry capture through the release frame. Gate DesktopApp.handleGlobalShortcuts and pollSceneInput before early dispatch, including pointer-down transitions into fields. Use modal, text, popup, focused tree, canvas priority and preserve unrelated player-name behavior.

### Documents and commands

EditorHost owns the clipboard (operation and owned source key), pending commands, validation and mutations via content_authoring and content_storage.Store. UI emits typed intents only. Revalidate segments, parent kind, collisions and subtree boundaries at execution. Strip one optional level suffix before appending it once. Use the trimmed stem for starter name and a normalized slug with numeric fallback for ID. Build a fresh ID set from all valid documents including hidden subtrees and the active draft. Preserve legacy duplicates with warnings. Reject new duplicates, report incomplete scans and warn before explicit ID changes that clears stay under the old key. Commit metadata as one undoable document edit per field through inspector events.

Copy reads the saved source at paste, changes only ID and serializes through exclusive openWrite and commit. Ordinary save retains replacement semantics. Duplicate targets the source parent. Cut and drag share rename. Prepare owned replacements for active, selected, expanded and clipboard paths by whole segments before moving. Publish them only on success, without reloading the draft or losing history. Clear consumed cuts and invalidate deleted sources. Refresh after mutation and report stale listings separately from mutation failures.

### Destructive actions

Represent pending open, named create or exit as one owned union. Guard all entry points including menus and shortcuts before any write or exit signal. Finalize inspector drags before testing dirtiness. Save must succeed first. A pathless Save uses inline naming to persist the current draft exclusively before resuming. Cancel naming cancels the continuation. Don't Save retains the old document until replacement succeeds. Consume a continuation exactly once and recheck targets.

Delete has its own explicit confirmation. Count all files recursively, disclose hidden content and dirty draft loss for an affected active path. Reconfirm changed inventories. Prepare a clean pathless starter before deletion and install it only if the active file disappears. Reset history, selection, solver and pinned shot via the normal load lifecycle. On partial recursive failure rescan, report the failure and preserve affected edits as a recoverable pathless draft.

## Risks / Trade-offs

- Published paths may break after moves or deletion. Warn that campaign paths need manual repair and never rewrite either root JSON file.
- A full scan costs IO. Run on refresh and operation boundaries outside simulation ticks, never during layout.
- Recursive deletion can partially succeed. Avoid promising rollback and test reconciliation. Concurrent external writers can invalidate a preview, so recheck immediately before committing.
- Keep focus in the existing shell and confirmations in the editor overlay flow. A general input bindings service or window manager would exceed the two consumers here.
