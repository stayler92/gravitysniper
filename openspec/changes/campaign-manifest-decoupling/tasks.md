# Tasks

## 1. Capture and migrate content

- [ ] 1.1 Record old chapter order, effective PackIds, names, resolved paths, level IDs, computed pars and full shot sequences. Confirm 24 chapters, 74 published holes and two separate custom files sharing custom_01.
- [ ] 1.2 Generate levels/campaign.json in old chapter and hole order with root-relative keys. Merge 24 sidecars into levels/reference_clears.json without losing shot precision or overwriting conflicting IDs.
- [ ] 1.3 Strip meta.hole_index from only the 74 listed documents. Compare all other document data and both root files against the capture before deleting all 24 levels/*/pack.json and 24 levels/*/reference_clears.json files. Update levels/README.md links and authoring instructions.

## 2. Separate platform reads

- [ ] 2.1 Implement the platform campaign parser and Store.loadCampaign in src/platform/content_storage.zig or an adjacent platform module. Validate version, canonical VFS keys, PackId identity, chapter capacity and level conversion. Own and release aligned ID/path records with the catalog.
- [ ] 2.2 Route loadCatalog and loadCatalogFromDisk through that loader. Test array order across folders, dynamic par, invalid inputs, missing content, no partial publication and unchanged shipped identities.
- [ ] 2.3 Replace discoverContent and build_catalog with recursive level-only discovery. Remove pack I/O, path resolution, sorting and metadata helpers. Test deterministic paths, malformed-file warnings, declared IDs distinct from stems and independence from broken manifests.
- [ ] 2.4 In src/platform/reference_clear_storage.zig remove sidecar path helpers and pack_path parameters from load, save and upsertHole. Rename the collection and test first creation, preservation, deterministic precision, bad schema, shot bounds and malformed-file protection.

## 3. Migrate verification and editor consumers

- [ ] 3.1 In src/platform/campaign_test.zig use strict campaign records and one root map per run. Retain fixed-tick under-par checks for default and varied AimParams. Test missing solutions, unlisted nested IDs, duplicate matches, filename mismatches and genuine orphans.
- [ ] 3.2 Simplify src/editor/content_authoring.zig and src/editor/library.zig to one creation path and one owned level list. Remove createLevelInPack, reorderPackLevel and syncPackCoursePar. Test collision-free creation, first save and refresh.
- [ ] 3.3 Migrate src/editor/host.zig and src/ui/editor_contract.zig together. Remove active_pack_path, pack selection and split EditorEvent cases. Test path ownership, open/save, duplicate-ID warning and unchanged campaign bytes.
- [ ] 3.4 Update src/ui/screens/editor/{browser,toolbar,inspector,root}.zig and browser scroll state. Replace pack fixtures and exercise scrolling, modal capture and typed events. Verify src/scenes/editor.zig still forwards events and reloads the catalog on requested exit.
- [ ] 3.5 Share SAVE CLEAR eligibility between host and toolbar, retain replay verification and use root upsert. Replace loose-level rejection tests with custom success and cover dirty, unsaved, empty ID, abort, at-par, overflow, mismatched logs and pinned-pose replay failures.

## 4. Retire obsolete format and verify

- [ ] 4.1 Remove PACK_META_* and authored hole_index reads, writes and schema field in src/sim/level_adapter.zig. Adapt fixture round trips and test legacy metadata, standalone preview parity and CoursePack.init numbering.
- [ ] 4.2 Delete src/zlevel_editor/format/pack.zig and remove pack codecs, exports, tests and comments from format/json.zig, format/root.zig and src/zlevel_editor/root.zig. Clean stale format references in src/sim/course.zig and src/sim/test_fixtures.zig.
- [ ] 4.3 Run zig build test and zig build -Denable_editor=false. Verify Title, Practice Select, Leaderboards and --debug-io use the migrated catalog and confirm no obsolete pack-authoring dependencies remain.
