# reference-clears Specification

## Purpose

Store verified solutions by stable level identity and check every published hole.

## Requirements

### Requirement: Root solution storage
The platform SHALL read and upsert levels/reference_clears.json using schema_version 1 and a holes object mapping level IDs to objects containing ordered shots with angle_deg and power.

#### Scenario: Update after relocation
- **WHEN** a level moves and a new clear is saved under its unchanged ID
- **THEN** only that ID's solution is replaced and other shot sequences retain their precision

#### Scenario: Unsafe overwrite
- **WHEN** an existing map is malformed or unsupported
- **THEN** upsert reports failure without overwriting it

### Requirement: Playtest eligibility
SAVE CLEAR SHALL support any saved clean level with a nonempty ID and a completed, abort-free, strictly under-par playtest. The host SHALL require a complete nonempty recording matching the stroke count and successful replay from the default pose before writing.

#### Scenario: Unpublished clear
- **WHEN** a saved custom level meets all conditions and the author invokes SAVE CLEAR
- **THEN** its verified shots are stored by ID without consulting campaign membership

#### Scenario: Invalid attempt
- **WHEN** a level is unsaved, dirty or ID-less, or the attempt is unfinished, aborted, at or above par, overflowed, incomplete or fails replay
- **THEN** the host prevents the write even for a directly dispatched save intent

### Requirement: Campaign replay and orphan detection
Campaign verification SHALL require a matching solution that clears every listed hole strictly under par through fixed-tick controls with both default and varied AimParams. A solution SHALL be classified as orphaned if and only if no .level.json anywhere beneath levels/ declares its ID.

#### Scenario: Missing or ineffective solution
- **WHEN** a campaign solution is absent or fails under either control configuration
- **THEN** verification fails identifying the affected chapter and level

#### Scenario: Work in progress
- **WHEN** an unlisted nested document declares a solution's ID
- **THEN** that solution is accepted for membership and the document has no campaign replay obligation

#### Scenario: Last matching document removed
- **WHEN** the last document declaring a stored ID disappears even though a file with that filename stem remains
- **THEN** verification reports the orphaned ID
