# campaign-catalog Specification

## Purpose

Define how Gravity Sniper publishes ordered chapters from independently authored levels.

## Requirements

### Requirement: Ordered campaign publication
The platform SHALL load only levels/campaign.json schema_version 1 for campaign membership. Each ordered chapter SHALL supply id, name and an ordered levels array of normalized levels-root-relative .level.json keys. Chapter and hole numbers SHALL be one-based array positions and total par SHALL be the sum of current hole pars.

#### Scenario: Folders differ from chapters
- **WHEN** chapter two lists files from two unrelated folders in reverse lexical order
- **THEN** CourseCatalog exposes chapter 2 with the declared ID and name and holes 1 and 2 in listed order regardless of legacy metadata

#### Scenario: Unpublished changes
- **WHEN** an author changes a listed level's par and creates another file outside the manifest
- **THEN** reload updates totalPar() and leaves membership and numbering unchanged

### Requirement: Reliable catalog identity
The loader SHALL preserve existing CoursePack and CourseCatalog behavior and PackId identities and diagnose invalid campaign data without silently shortening or renumbering courses.

#### Scenario: Shipped content migration
- **WHEN** the migrated campaign loads
- **THEN** all 24 chapters from 01_black_hole through 24_gravity_sniper retain their names, leaderboard IDs, ordered 74 holes and total pars

#### Scenario: Invalid campaign
- **WHEN** the manifest is missing, malformed, unsupported or contains an invalid or duplicate chapter ID, empty or oversized chapter, unsafe key, missing file or invalid level
- **THEN** strict loading fails with context and gameplay receives no partial catalog or fallback folder campaign
