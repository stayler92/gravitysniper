# Proposal

## Why

Gravity Sniper's current persistence is split across `src/platform/fs_util.zig`, `src/platform/storage.zig`, and `src/platform/content_storage.zig`, hardcoding CWD-relative flat files (`gravity_sniper_settings.txt`, `gravity_sniper_leaderboard.txt`), silently swallowing save failures, and duplicating filesystem plumbing directly in platform code. As the project grows a suite of standalone reusable `z*` Zig packages (`zecs`, `zrend`, `zaudio`, `zlevel_editor`), we need a pure-`std`, backend-agnostic Tier-0 storage and virtual filesystem module (`zstorage`) supporting local disk, in-memory testing, embedded assets, streaming I/O, and future Web/Blob/Pak backends across games.

## What Changes

- Introduce a new pure-`std` Tier-0 Zig module `src/zstorage/` (registered in `build.zig` as `zstorage` with its own unit test suite, zero game/Raylib/Clay/`zecs` imports, designed for standalone repository extraction):
  - Comptime-verified `Backend` contract (`verifyBackend`, `BackendCapabilities`) wrapped in a thin `zstorage.Backend` vtable interface (matching Zig 0.17's `std.Io` and `std.mem.Allocator` pattern) so downstream packages accept concrete non-generic storage handles without generic contagion.
  - Concrete `Vfs` mount table with virtual forward-slash prefix keys (implicit parent directories, consistent across HDD, Memory, Embed, Web, and Blob) and read-through overlay stacks.
  - Optional zero-cost comptime `Schema` view providing typed mount enums (e.g., `.config`, `.save`, `.levels`, `.assets`) with compile-time `.read_only` / `.read_write` access enforcement.
  - First-class streaming via value-returned `ReadStream` (`std.Io.Reader` + optional seek) and `WriteStream` (`std.Io.Writer` + atomic `commit(io)` / auto-`abort(io)` on `deinit`).
  - Dual sync and async execution leveraging `io: std.Io` directly (synchronous calls, `io.async`/structured concurrency, and a non-blocking `AsyncOp(T)` polling primitive for 60 FPS frame loops).
  - Built-in pure-`std` backends: `FsBackend` (local disk with atomic `.tmp` + rename), `MemoryBackend` (deterministic in-memory tree for tests), and `EmbedBackend` (read-only `@embedFile` slice table).
  - Cross-platform OS user-directory resolution (`AppPaths`: Linux XDG, macOS Application Support, Windows `%APPDATA%`/`%LOCALAPPDATA%`, plus portable/custom-root override).
- Migrate Gravity Sniper onto `zstorage`:
  - **BREAKING** (internal platform API): Replace `src/platform/fs_util.zig` with `zstorage` across `storage.zig`, `content_storage.zig`, `editor/content_authoring.zig`, `desktop_app.zig`, and `debug_io/json.zig`, and delete `src/platform/fs_util.zig`.
  - Wire Gravity Sniper's mounts (`config`, `save`, `levels`, `assets`) using `zstorage.Schema`, storing settings and leaderboards in OS user directories by default with a `--portable` CLI flag for CWD mode and one-time fallback reads from legacy CWD `gravity_sniper_settings.txt` / `gravity_sniper_leaderboard.txt`.
  - Log persistence save failures instead of silently ignoring them in `DesktopApp.flushPersistence`.
  - Route F5 live shader hot-reload and shipped shader/font reads through the `assets` mount (dev disk overlay over `EmbedBackend`).
- Explicitly defer direct `zlevel_editor`, `zrend`, and `zaudio` module imports of `zstorage`, portable keybinding name migration, and external `zstorage_web`/`zstorage_blob`/`zstorage_pak` repos to follow-up changes.

## Capabilities

### New Capabilities
- `zstorage-core`: Pure-`std` Tier-0 virtual filesystem, comptime-verified thin-vtable `Backend` contract, mount/overlay `Vfs`, optional comptime `Schema` access enforcement, streaming `ReadStream`/`WriteStream` with atomic commit/abort, `std.Io`-driven sync/async `AsyncOp`, built-in `FsBackend`/`MemoryBackend`/`EmbedBackend`, and OS `AppPaths` resolution.
- `game-storage-integration`: Gravity Sniper's adoption of `zstorage` for user settings, leaderboards, level/pack content discovery and authoring, asset/shader loading, OS user-directory persistence with `--portable` mode and legacy CWD fallback, and error logging.

### Modified Capabilities
<!-- None; no existing specs under openspec/specs/ define storage requirements. -->

## Impact

- **Build & Modules:** `build.zig` adds `zstorage` module + `zstorage_tests` step; executable (`main.zig`) imports `zstorage`.
- **New Code:** `src/zstorage/` (`root.zig`, `backend.zig`, `path.zig`, `stream.zig`, `vfs.zig`, `schema.zig`, `async_op.zig`, `app_paths.zig`, `fs_backend.zig`, `memory_backend.zig`, `embed_backend.zig`).
- **Updated Code:** `src/platform/storage.zig`, `src/platform/content_storage.zig`, `src/editor/content_authoring.zig`, `src/editor/host.zig`, `src/desktop_app.zig`, `src/cli.zig`, `src/main.zig`, `src/debug_io.zig`, `src/debug_io/json.zig`.
- **Removed Code:** `src/platform/fs_util.zig` (absorbed into `zstorage`).
- **Tests:** New comprehensive `zstorage` unit tests (in-memory + disk atomic/overlay/stream/async tests) plus migrated Gravity Sniper storage/editor tests using `MemoryBackend` where appropriate.
