# Design

## Context

Store.discoverContent currently joins recursive scanning, pack resolution and optional catalog construction. EditorLibrary copies both pack and loose records. Campaign tests use the discovered records to recover IDs absent from gameplay holes. The editor also rewrites chapter par and level positions. These dependencies make publication an accidental part of editing.

## Goals / Non-Goals

Keep publication explicit, browsing independent and solutions portable across folder moves. Preserve gameplay types, leaderboard keys and fixed-tick verification. Exclude a campaign editor, workspace redesign, sidebar, file management beyond existing create/open/save, new engine packages and simulation changes to scoring or replay.

## Decisions

### Resolve the campaign at the levels mount

Use a platform-owned versioned JSON reader with this illustrative chapter.

```json
{
  "schema_version": 1,
  "chapters": [
    {
      "id": "01_black_hole",
      "name": "Chapter 1: Black Hole Solo",
      "levels": [
        "01_black_hole/bh_01_first_pull.level.json",
        "01_black_hole/bh_02_power_curve.level.json"
      ]
    }
  ]
}
```

Store.loadCampaign reads campaign.json through zstorage, validates normalized relative keys before reads and uses loadLevelJson plus levelToHoleSpec for listed paths only. Reject empty chapters, duplicate or lossy PackId values and counts above MAX_COURSE_HOLES before CoursePack.init can truncate. Report chapter and path on resolution errors. Build in manifest order without directory sorting. Use one-based chapter offsets, CoursePack.init for hole positions and totalPar() for sums.

Return an owned catalog with aligned level IDs and paths for verification. Copy strings before releasing parsed documents and clean up partial results on errors. Store.loadCatalog transfers the catalog and releases the mapping. Preserve its allocator-only error surface by logging content failures and returning an empty catalog, while tests use the strict loader. Keep loadCatalogFromDisk and scene reload consumers on this path. A second test-only parser could silently diverge from gameplay.

### Treat files as editor records

Replace the build_catalog switch with independent recursive level discovery. Sort by normalized path, retain warnings for malformed files and distinguish identical display names by path. EditorLibrary owns one list and exposes borrowed BrowserLevelItem views. Resolve typed open indices before refreshing the list and copy the active path independently. Retain the modal's scrolling, input isolation, refresh and new-document behavior. Use the existing custom_NN naming convention and avoid overwriting existing files. No save operation edits campaign.json.

Remove pack exports and codecs from zlevel_editor and pack metadata constants from the game adapter. Keep unknown metadata readable. Both preview and validated conversion use standalone index 1 regardless of legacy metadata. The inverse conversion can derive fixture IDs from runtime indices without persisting an ordering field.

### One solution map

Use reference_clears.json at the same mount with schema_version 1 and holes keyed by document ID. Drop pack path helpers and rename PackReferenceClears. Preserve deterministic serialization, shot precision and bounds checks. Only a missing file permits initialization on first upsert. Fail without replacing malformed data. Share the host's eligibility checks between view and action, then replay from the default pose before committing. UI emits intents only.

Campaign verification loads the map once per run and pairs catalog holes with the loader's IDs. Separately collect declared IDs recursively across the entire mount, including unpublished documents regardless of playability. Never substitute filename stems. Report unreadable scan inputs separately from orphan diagnoses. Only campaign levels require successful replay.

## Risks / Trade-offs

- Both tracked custom_01.level.json and custom_02.level.json declare custom_01. The map can represent only one solution per ID. Warn about duplicates with both paths and explain shared-key replacement before saving. Preserve ID-based upsert and membership semantics. Do not silently rename either document or reject duplicates as orphans.
- A single bad manifest reference can disable campaign loading. Keep the editor usable and diagnostics specific. A whole-map upsert costs more than a chapter write but occurs only on explicit save.

## Migration Plan

Capture the ordered chapter IDs, names, paths, pars and shot sequences before deleting inputs. Sort by old chapter metadata, preserve effective IDs and prefix each old relative filename with its source folder. Discard redundant pack metadata. Merge 24 solution maps, stopping on conflicting keys. Strip only meta.hole_index from the 74 published files. Leave the two custom documents as legacy inputs. Compare the new catalog and solutions against the capture, then remove the 48 old files and fix README links. Land reader, content and callers together. Roll back together from version control if parity fails.
