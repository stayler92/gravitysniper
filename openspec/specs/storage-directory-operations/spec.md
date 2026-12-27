# storage-directory-operations Specification

## Purpose

Provide consistent directory management for writable storage backends and explicit rejection on read-only storage.

## Requirements

### Requirement: Directory lifecycle
Filesystem and memory storage SHALL support exclusive directory creation, directory stat, depth-aware listing including empty directories, and explicit empty-only or recursive removal.

#### Scenario: Empty child
- **WHEN** the last file in a nested directory is deleted
- **THEN** both backends list its directory once under its parent and report directory kind until explicitly removed

#### Scenario: Nonempty removal
- **WHEN** empty-only removal fails on a populated folder and recursive removal is then requested
- **THEN** the first operation leaves everything intact and the second removes only that subtree

### Requirement: Safe mutations
Storage SHALL move files and entire directory trees within one writable mount without replacement and reject invalid keys, root mutations, cycles, missing parents, cross-mount moves and read-only writes.

#### Scenario: Moved directory
- **WHEN** a directory containing files and empty children moves to a free key
- **THEN** all descendants retain their relative paths and contents and the old key disappears

#### Scenario: Rejected request
- **WHEN** a move collides, crosses mounts, targets a descendant or traverses a link outside the root, or embedded storage receives a mutation
- **THEN** the operation reports failure without changing source or destination
