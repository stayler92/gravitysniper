## MODIFIED Requirements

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
