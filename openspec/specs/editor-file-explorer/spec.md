# editor-file-explorer Specification

## Purpose

Manage level files and folders directly in the editor while preserving document identity and protecting unsaved work.

## Requirements

### Requirement: Explorer tree
Explorer SHALL show the levels/ hierarchy with expandable chevron and folder icons, alphabetic folders before alphabetic .level.json files, wheel scrolling and separate selection and active highlights. It SHALL hide dot entries, campaign.json, reference_clears.json and other non-level files.

#### Scenario: Browse while dirty
- **WHEN** a user selects a folder while a visible open level has edits
- **THEN** the folder shows selection and the open file retains its own highlight and star

#### Scenario: Header controls
- **WHEN** the author uses Refresh and Collapse All beside New Level and New Folder in the EXPLORER icon header
- **THEN** external changes and empty folders appear on refresh, collapse closes all branches, and scrolling stays in bounds without zooming the canvas

### Requirement: Context and focus
Explorer SHALL provide floating right-click menus with shortcut hints, scoped to the clicked target. Tree shortcuts SHALL operate only with tree focus.

#### Scenario: File
- **WHEN** a file menu opens
- **THEN** it offers Open, Rename (F2), Copy (Ctrl+C), Cut (Ctrl+X), Duplicate and Delete (Del)

#### Scenario: Folder or background
- **WHEN** a folder or empty background menu opens
- **THEN** both offer New Level, New Folder and Paste (Ctrl+V) when the clipboard holds a source, with only Paste conditional, and folders additionally offer Rename (F2) and Delete (Del)

### Requirement: Inline creation and rename
New Level, New Folder and Rename SHALL use inline fields and reject blank, unsafe, hidden or colliding segments without overwriting data. File editing SHALL use the stem and supply exactly one .level.json suffix.

#### Scenario: Create within an empty folder
- **WHEN** the author creates a folder and then confirms a new level in it
- **THEN** the folder expands and the editor writes and opens a clean starter with name and unique ID derived from its stem

#### Scenario: Rename
- **WHEN** F2 or Rename changes a file stem or ancestor folder
- **THEN** the active path follows affected segments, unrelated siblings remain untouched and document ID, history and unsaved edits survive

### Requirement: Clipboard and drag operations
Explorer SHALL copy files, duplicate beside the source and move files or folders through cut and paste or drag onto a highlighted folder or root zone. Operations SHALL leave campaign and reference data unchanged.

#### Scenario: Copy twice
- **WHEN** Ctrl+C followed by two Ctrl+V actions copies name.level.json into its original folder with both copy names available
- **THEN** name_copy.level.json and name_copy_2.level.json contain the saved source with distinct fresh IDs unused anywhere in the library

#### Scenario: Move an open subtree
- **WHEN** Ctrl+X and Ctrl+V or a drop moves an ancestor of the active document
- **THEN** the active path follows the subtree without reload or ID change and a successful cut clears the clipboard

#### Scenario: Invalid destination
- **WHEN** a destination exists, a source disappeared or a folder targets itself or its descendant
- **THEN** no move or overwrite occurs and the active document stays intact

### Requirement: Inspector metadata
Level Settings SHALL edit Level Name and Level ID with the shared field, reject empty values and prevent newly introduced ID collisions.

#### Scenario: Explicit ID change
- **WHEN** an author commits an unused ID
- **THEN** the edit is undoable and marks the document dirty without renaming the file or migrating existing clears

### Requirement: Confirm deletion
Del and menu Delete SHALL always ask Delete "<name>"? with Cancel and Delete, counting all files recursively for populated folders and disclosing affected unsaved edits.

#### Scenario: Cancel
- **WHEN** deletion of a folder containing one level and one hidden file is cancelled
- **THEN** the prompt reports two files and the folder and active draft survive

#### Scenario: Confirm
- **WHEN** confirmed deletion removes the active file directly or through an ancestor
- **THEN** the editor presents a clean unsaved starter with no active path or old undo history

### Requirement: Pending document actions
Opening a different file, creating a level or exiting while dirty SHALL prompt Unsaved changes in <filename> with Save, Don't Save and Cancel before any replacement, creation or exit.

#### Scenario: Save and resume
- **WHEN** Save succeeds including any required first-save naming
- **THEN** the pending action executes once after persistence

#### Scenario: Cancellation or failure
- **WHEN** the user cancels or saving fails
- **THEN** the draft remains available and no pending action executes

#### Scenario: Discard
- **WHEN** Don't Save is chosen
- **THEN** the action proceeds without saving and a failed open or create preserves the current draft
