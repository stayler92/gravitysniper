# Spec Delta

## Purpose

Migrates Gravity Sniper's user persistence, level/pack content storage, editor authoring, and asset/shader loading onto `zstorage`, eliminating duplicated platform filesystem code, moving user saves to OS-standard directories with `--portable` and legacy CWD migration support, and ensuring persistence failures are logged cleanly.

## ADDED Requirements

### Requirement: Gravity Sniper storage mounts via zstorage Schema
Gravity Sniper SHALL configure its runtime storage through a typed `zstorage.Schema` defining `.config` (`.read_write`), `.save` (`.read_write`), `.levels` (`.read_write`), and `.assets` (`.read_only`) mounts, eliminating `src/platform/fs_util.zig` as a separate utility module.

#### Scenario: Desktop runtime boots with unified VFS mounts
- **WHEN** `DesktopApp` initializes in standard desktop mode
- **THEN** settings load from `.config`, leaderboards load from `.save`, level packs discover from `.levels`, and shipped shaders/fonts resolve through `.assets`

### Requirement: OS-standard user directories with --portable override and legacy CWD fallback
Gravity Sniper SHALL persist settings (`settings.txt`) in the OS `config_dir` and leaderboards (`leaderboard.txt`) in the OS `data_dir` for `app_id = "gravity_sniper"`, override both to CWD when `--portable` is passed, and fall back to reading legacy CWD files (`gravity_sniper_settings.txt` / `gravity_sniper_leaderboard.txt`) when absent in OS user directories.

#### Scenario: Legacy CWD settings and leaderboard migrate transparently
- **WHEN** Gravity Sniper starts in default OS-dir mode with no files in the OS user directory, and legacy `gravity_sniper_settings.txt` or `gravity_sniper_leaderboard.txt` exist in CWD
- **THEN** startup loads the legacy data cleanly and subsequent saves persist to the OS user directory

#### Scenario: --portable flag keeps persistence in CWD
- **WHEN** Gravity Sniper is launched with `--portable`
- **THEN** CLI parsing enables portable mode and settings/leaderboards read and write relative to CWD instead of OS user directories

### Requirement: Persistence save failures are logged rather than silently swallowed
When saving settings or leaderboards fails at runtime, Gravity Sniper SHALL log a structured warning/error message including the target and error name instead of silently discarding the error.

#### Scenario: Failed save emits diagnostic log without crashing gameplay
- **WHEN** `saveSettings` or `saveLeaderboard` fails during `DesktopApp.flushPersistence`
- **THEN** an error is logged and the desktop loop continues running without crashing

### Requirement: Content storage and editor authoring operate on zstorage
Level/pack JSON I/O, recursive `levels/` discovery (`content_storage.zig`), and editor authoring mutations (`editor/content_authoring.zig`) SHALL execute through `zstorage` backends and path normalization rather than calling raw `std.Io.Dir` / `fs_util` directly, enabling deterministic in-memory unit tests via `zstorage.MemoryBackend`.

#### Scenario: Level and pack discovery runs cleanly on both FsBackend and MemoryBackend
- **WHEN** `discoverContent` runs against a `zstorage.MemoryBackend` populated with a valid `pack.json` and `.level.json` files
- **THEN** it discovers the pack, validates playable holes into `CourseCatalog`, and excludes packed levels from `loose_levels` without touching host disk

#### Scenario: Editor authoring persists new levels and pack edits atomically through zstorage
- **WHEN** `createLooseLevel`, `createLevelInPack`, or `reorderPackLevel` executes against a `zstorage` backend
- **THEN** created/updated `.level.json` and `pack.json` documents persist atomically and reload identically

### Requirement: Asset and live shader hot-reload use an assets overlay
Gravity Sniper SHALL mount `.assets` with `EmbedBackend` containing shipped embedded shaders and fonts, layered underneath a dev `FsBackend("assets")` overlay when debug I/O / live shader reload is enabled. Both initial shader/font reads and F5 live shader hot-reload SHALL read through the `.assets` mount.

#### Scenario: F5 shader reload picks up disk edits and falls back to embedded shaders
- **WHEN** `assets/shaders/bloom_extract.fs` exists on disk in dev mode
- **THEN** reading `"shaders/bloom_extract.fs"` from `.assets` returns the disk version; when absent on disk, it transparently returns the embedded shader source
