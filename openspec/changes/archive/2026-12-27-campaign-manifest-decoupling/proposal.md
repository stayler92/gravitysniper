# Proposal

## Why

Opening, creating and saving a single level currently depends on chapter discovery and pack bookkeeping. Authors need to work on unpublished files and record solutions without changing campaign order or repairing a manifest first.

## What Changes

- **BREAKING** Replace folder pack manifests with a single ordered Gravity Sniper campaign and retire the reusable format's pack API.
- **BREAKING** Merge chapter solution files into one root map keyed by level ID. Allow verified clears for saved custom levels.
- Derive chapter numbers, hole positions and par at load time. Remove authored hole positions while accepting older metadata.
- Replace pack and loose sections with one recursive file list in the existing modal. Remove sequencing controls and all editor writes to campaign data.

## Capabilities

### New Capabilities

- `campaign-catalog` defines publication order, path resolution and gameplay compatibility.
- `level-authoring` covers single-document editing and independent level discovery.
- `reference-clears` defines solution storage, eligibility and campaign replay.

### Modified Capabilities

None. Existing UI and simulation architecture requirements remain in force.

## Impact

Platform storage, campaign tests, the simulation adapter, editor host, UI contracts and format exports change together with the shipped content and its README. Gameplay keeps CoursePack, CourseCatalog and existing leaderboard identities. Workspace chrome, a sidebar and additional file operations are deferred.
