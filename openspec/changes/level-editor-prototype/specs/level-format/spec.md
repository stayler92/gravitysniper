# Spec Delta

## Purpose

Defines a game-agnostic, JSON-serialized 2D level and course-pack format built around typed spatial entities, extensible properties, entity-to-entity links, analytical motion paths, and schema validation.

## ADDED Requirements

### Requirement: Generic level document structure
The format SHALL represent a 2D level as a versioned JSON document containing a `schema_version`, `game` identifier, level `id`, human-readable `name`, 2D world `bounds` (`width`, `height`), typed level-wide `meta` key-value entries, and an ordered list of spatial `entities`.

#### Scenario: Parse a valid level document
- **WHEN** a valid `.level.json` payload with version, game identifier, bounds, metadata, and entities is parsed
- **THEN** the parser produces a structured level document preserving all metadata, bounds, and entity fields

#### Scenario: Reject unsupported schema version
- **WHEN** a `.level.json` payload declares a `schema_version` greater than the supported format version or missing `schema_version`
- **THEN** parsing fails with a structured schema version error

### Requirement: Typed spatial entity geometry
Each entity in a level SHALL have a unique positive integer `id`, a string `kind`, a 2D anchor `pos`, an optional `rot` angle in radians (defaulting to `0`), and a `shape` supporting `point`, `circle` (`radius`), `rect` (`half_w`, `half_h`), and `segment` (`half_length`, `thickness`).

#### Scenario: Round-trip all supported entity shapes
- **WHEN** a level containing entities with `point`, `circle`, `rect`, and `segment` shapes is serialized to JSON and parsed back
- **THEN** every entity's `id`, `kind`, `pos`, `rot`, and shape dimensions match within floating-point precision

#### Scenario: Reject non-positive shape dimensions
- **WHEN** a level contains a `circle` with `radius <= 0`, a `rect` with `half_w <= 0` or `half_h <= 0`, or a `segment` with `half_length <= 0`
- **THEN** validation reports an invalid geometry diagnostic naming the offending entity `id`

### Requirement: Typed entity properties and entity-to-entity links
Each entity SHALL support optional typed `props` (`bool`, `int`, `float`, `string`, `enum`, `vec2`) and optional named `links` mapping a role name to another entity's `id` within the same level.

#### Scenario: Preserve typed properties and bidirectional links across round-trip
- **WHEN** a level with entities holding numeric, boolean, and enum properties plus paired entity links is serialized and parsed back
- **THEN** all property values, property types, and linked entity IDs are preserved identically

#### Scenario: Detect dangling entity links
- **WHEN** an entity declares a link referencing an entity `id` that does not exist in the level
- **THEN** validation reports a dangling-link diagnostic referencing both the source entity `id` and missing target `id`

### Requirement: Analytical motion paths anchored at entity position
Each entity SHALL optionally define a `motion` specification supporting `static`, `patrol` (`dx`, `dy`, `freq_hz`, `phase`), and `orbit` (`radius`, `angular_vel`, `phase`) evaluated analytically from `pos` as the anchor center at any time `t`.

#### Scenario: Evaluate motion at time t relative to anchor position
- **WHEN** an entity with `patrol` or `orbit` motion is evaluated at time `t`
- **THEN** its world position is computed deterministically using `pos` as the patrol origin or orbit center without duplicating anchor coordinates

#### Scenario: Moving anchor translates the entire motion path
- **WHEN** an entity's `pos` is translated by `(dx, dy)`
- **THEN** its evaluated motion trajectory at every time `t` shifts by `(dx, dy)`

### Requirement: Host-supplied schema validation
The format SHALL accept a declarative game schema defining allowed entity kinds, default shapes, axis/bounds constraints, allowed property types and numeric ranges, enum choices, and link rules, and SHALL validate level documents against that schema.

#### Scenario: Flag unknown entity kind or out-of-range property
- **WHEN** a level is validated against a game schema and contains an unknown entity `kind` or a numeric property outside its declared `[min, max]` range
- **THEN** validation returns structured diagnostics identifying each offending entity and field

#### Scenario: Enforce entity count and axis constraints
- **WHEN** a game schema requires an entity kind to appear within a count range or constrains an axis (such as locking a tee to a fixed `x` coordinate)
- **THEN** validation reports any violation of count or axis constraints

### Requirement: Ordered multi-level pack manifest
The format SHALL support an ordered `.pack.json` manifest containing a `schema_version`, `game` identifier, pack `name`, optional pack metadata, and an ordered list of relative `.level.json` paths.

#### Scenario: Parse and serialize a multi-level pack manifest
- **WHEN** a `.pack.json` manifest listing multiple ordered `.level.json` entries is serialized and parsed back
- **THEN** the pack name, game identifier, metadata, and exact level ordering are preserved
