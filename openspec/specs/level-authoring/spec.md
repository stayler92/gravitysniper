# level-authoring Specification

## Purpose

Allow authors to create and edit a level without assigning a campaign position.

## Requirements

### Requirement: Single-level format
zlevel_editor SHALL expose only single-level document operations with no pack types or codecs. Gravity Sniper SHALL omit hole_index from editable schema, starter metadata and newly converted documents and ignore legacy ordering metadata.

#### Scenario: Older document
- **WHEN** a level includes meta.hole_index of 8 and unrelated extra metadata
- **THEN** it loads without metadata errors and both preview and validated standalone conversion use index 1

#### Scenario: New document
- **WHEN** a starter or a document converted from a runtime hole is serialized
- **THEN** no meta.hole_index is written

### Requirement: Independent file browser
The editor SHALL expose recursive .level.json discovery through the Explorer sidebar, identify levels by path and support open, create, save and refresh without pack state, ordering controls or campaign writes. File → Open and Ctrl+O SHALL reveal and focus Explorer in place of the browser modal.

#### Scenario: Manifest unavailable
- **WHEN** campaign.json is missing or broken and files exist at root and in nested folders
- **THEN** all readable levels remain accessible, malformed levels produce warnings and unrelated JSON is ignored

#### Scenario: Create and edit
- **WHEN** an author creates a level, saves it and reopens it after refresh
- **THEN** the editor uses an unused path, restores the saved document and leaves campaign membership and other files unchanged

#### Scenario: Hidden sidebar
- **WHEN** the author invokes Open with Build selected and the left sidebar collapsed
- **THEN** Explorer receives focus without opening a modal or replacing the document
