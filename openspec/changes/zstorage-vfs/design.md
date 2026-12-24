# Design

## Context

See [proposal.md](proposal.md) for motivation and capability scope, and [specs/zstorage-core/spec.md](specs/zstorage-core/spec.md) and [specs/game-storage-integration/spec.md](specs/game-storage-integration/spec.md) for behavioral requirements.

Gravity Sniper already establishes a clean reusable-module convention in `build.zig` (`zrend`, `zaudio`, `zlevel_editor`, plus external `zecs` in `build.zig.zon`). All `z*` modules are intended to become standalone Zig 0.17 repositories, where lower-level leaf modules (Tier 0: `zecs`, `zstorage`) serve as zero-dependency foundations for higher-level engine modules (Tier 1: `zrend`, `zaudio`, `zlevel_editor`, plus future platform/network storage backends like `zstorage_web`, `zstorage_blob`, `zstorage_pak`).

Today, Gravity Sniper's I/O lives in `src/platform/fs_util.zig` (pure `std`), `src/platform/storage.zig` (settings + leaderboard), `src/platform/content_storage.zig` (level/pack discovery & JSON I/O), `src/editor/content_authoring.zig`, `src/desktop_app.zig` (F5 shader reload), and `src/debug_io/json.zig` (`readFileZ`). Everything targets CWD-relative OS paths directly, has no in-memory test backend (tests write into `/tmp`), and silently swallows persistence errors on save.

## Goals / Non-Goals

**Goals:**
- Build `src/zstorage/` as a standalone-ready, pure-`std` Tier-0 Zig 0.17 module (`b.addModule("zstorage", ...)` with its own `zstorage_tests` step) and zero imports of game, Raylib, Clay, `zecs`, `zrend`, `zaudio`, or `zlevel_editor`.
- Provide one consistent virtual prefix-key storage abstraction that works identically across local disk (`FsBackend`), in-memory (`MemoryBackend`), embedded assets (`EmbedBackend`), and future external backends (Web OPFS/IndexedDB, HTTP/S3 Blob, `.pak` archives).
- Support both chunked streaming I/O (`ReadStream` / `WriteStream` integrated with Zig 0.17 `std.Io.Reader` / `std.Io.Writer` and atomic `commit`/`abort`) and convenient whole-file helpers (`readAll`, `readAllZ`, `writeAtomic`).
- Support both synchronous execution and non-blocking async execution by threading `io: std.Io` through every backend operation and layering `AsyncOp(T)` for 60 FPS frame-loop polling.
- Keep cross-package ergonomics clean (zero generic contagion across future `z*` repos) while still giving game code comptime mount typo safety and compile-time `.read_only` / `.read_write` enforcement.
- Migrate Gravity Sniper completely off `src/platform/fs_util.zig` onto `zstorage`, adopting OS user directories (`AppPaths`) with `--portable` override, legacy CWD fallback reads, logged save errors, and an `.assets` overlay for F5 shader hot-reload.

**Non-Goals:**
- Bundling format parsers (`kv`, JSON, PNG, TTF, OGG) inside `zstorage` core (`zstorage` moves bytes and streams only).
- Implementing Web/WASM, S3/HTTP Blob, or compressed `.pak` backends in this change (they will live in separate downstream repos implementing `zstorage.Backend`).
- Refactoring `zrend`, `zaudio`, or `zlevel_editor` internals to import `zstorage` directly in this first slice (explicitly deferred to follow-up changes so this change stays focused and reviewable).
- Migrating `storage.zig` keybindings from raw Raylib integer keycodes to portable key names (deferred to a focused follow-up).

## Decisions

### 1. Pragmatic Thin-VTable `Backend` + Concrete `Vfs` + Optional Comptime `Schema`
- **Choice:** Backends (`FsBackend`, `MemoryBackend`, `EmbedBackend`, and future external backends) are concrete, vtable-free structs validated at comptime via `zstorage.verifyBackend(T)` + `BackendCapabilities`. Calling `zstorage.backend(&impl)` generates a thin `{ ptr: *anyopaque, vtable: *const VTable }` handle (identical to Zig 0.17's `std.Io` and `std.mem.Allocator`). `zstorage.Vfs` is a concrete, non-generic struct mounting heterogeneous backends and read-through overlay stacks. An optional zero-cost comptime `zstorage.Schema(.{ .config = .read_write, .assets = .read_only, ... })` wraps `*Vfs` to provide typed mount enum tags and compile-time `.read_only` write rejection.
- **Alternatives Considered:** Pure comptime `Vfs(Schema, Backends)` with zero vtables. Rejected because storage is cross-cutting across future standalone repos (`zlevel_editor`, `zrend`, `zaudio`, `EditorHost`, `AsyncOp`); forcing every consumer to be generic over the game's mount tuple creates viral `anytype`/generic contagion and makes runtime overlays (dev disk vs. release embedded, CLI `--portable`, dynamic mod `.pak`s, `MemoryBackend` test swaps) cumbersome — for only ~2 ns saved per syscall/network-bound I/O operation (especially since Zig 0.17 `std.Io.Reader`/`Writer` already use buffered vtables).
- **Ownership safety:** Backends are instantiated at the application composition root (e.g., `DesktopApp` / test harness, mirroring `gpa` and `init.io`) or owned cleanly with explicit lifetime ordering so `Vfs` never holds dangling pointers to moved stack structs.

### 2. Virtual Forward-Slash Prefix Keys (Universal Across HDD, Web, and Blob)
- **Choice:** Every backend operates on normalized, mount-relative forward-slash keys (e.g., `"01_black_hole/h01.level.json"`). Leading `./`, backslashes `\`, redundant `//`, and trailing `/` are normalized in `path.zig`; any `..` segment escaping the mount root returns `error.InvalidPath`. There is no explicit `mkdir` primitive in the backend contract: writing `"a/b/c.txt"` implicitly creates parent directories on `FsBackend` and is a no-op on key-value/blob backends. `list(io, alloc, prefix, opts)` accepts `.recursive: bool` and `.max_depth: ?u32`, mapping cleanly to directory walks on HDD, prefix scans on Memory/Embed/Web, and `ListObjectsV2` prefix/delimiter on S3/Blob.
- **Alternatives Considered:** Exposing POSIX directory handles, explicit `createDir`, and OS path strings. Rejected because Blob storage (S3/R2), IndexedDB, and `EmbedBackend` have no real empty directories or OS paths.

### 3. Unified Streaming & Atomic Writes (`ReadStream` / `WriteStream` + `std.Io`)
- **Choice:** The core `Backend` contract has 5 primitives (all taking `io: std.Io`):
  - `capabilities() -> BackendCapabilities` (`.writable`, `.seekable`, `.atomic_write`, `.listable`, `.native_async`)
  - `stat(io, key) -> !?EntryMeta` (`kind: .file | .dir`, `size: u64`, `mtime_ns: ?i128`)
  - `openRead(io, allocator, key) -> !ReadStream` — returns a stream handle with `readChunk(io, buf)`, optional `seekTo(io, pos)` / `getPos()`, `reader(io, buf)` adapter returning a Zig 0.17 `std.Io.Reader` over the caller's buffer (no self-referential pinned pointers in the returned handle), and `deinit(io)`.
  - `openWrite(io, allocator, key, opts) -> !WriteStream` — returns a staged write stream with `writeChunk(io, bytes)`, `writer(io, buf)` adapter returning a Zig 0.17 `std.Io.Writer`, explicit `commit(io)`, `abort(io)`, and `deinit(io)` (auto-aborts if uncommitted).
  - `delete(io, key) -> !void`
  - `list(io, allocator, prefix, opts) -> ![]Entry`
  High-level helpers (`readAll`, `readAllZ`, `writeAtomic`, `exists`, `copy`) are implemented once on `Backend` / `Vfs` / `Schema` on top of these primitives, with configurable `max_bytes` (default e.g. 16 MiB instead of the old hardcoded 1 MiB cap).
- **Atomic strategy per backend:**
  - `FsBackend`: creates a uniquely suffixed sibling temp file in the same directory (avoiding fixed-512-byte stack path limits and concurrent `.tmp` collisions), streams to it, flushes, and renames atomically on `commit(io)`; `abort(io)` / uncommitted `deinit(io)` deletes the temp file.
  - `MemoryBackend`: streams into a staged `ArrayListUnmanaged(u8)` buffer; `commit(io)` swaps the committed entry under its `std.Io.Mutex`; `abort(io)` discards the staged buffer.
  - `EmbedBackend`: `.writable = false`; `openRead` reads directly from the static `@embedFile` slice with zero allocations.
- **Alternatives Considered:** Separate `writeBytesAtomic` and non-atomic `openWrite` APIs. Rejected because unifying staging + `commit()`/`abort()` inside `WriteStream` guarantees atomic safety for both small saves and streamed large files with one concept.

### 4. Dual Sync & Async Execution via `io: std.Io` + `AsyncOp(T)`
- **Choice:** Every backend operation takes `io: std.Io`, enabling:
  1. Direct synchronous calls (`vfs.readAll(io, alloc, ...)`),
  2. Structured concurrency via the caller's `io.async(...)` / `std.Io.Group`, and
  3. Non-blocking 60 FPS frame-loop polling via `zstorage.AsyncOp(T)` (`startReadAll`, `startWriteAtomic`, `poll() -> .pending | .ready(T) | .failed(anyerror)`, `cancel(io)`, `deinit(io)`), implemented cleanly on `io.async` + atomic state transitions (mirroring the lock-free `poll` pattern proven in `src/editor/solver_worker.zig`).
- **Alternatives Considered:** Making the entire `Backend` contract callback/future-based from day one. Rejected because it forces state machines into every startup/CLI/editor caller; keeping `io: std.Io` as the core effect interface covers native `Threaded`/`Evented` runtimes and Web Worker OPFS cleanly while `AsyncOp(T)` provides non-blocking game-loop integration (and `capabilities.native_async` leaves room for future main-thread Web backends if needed).

### 5. Cross-Platform `AppPaths` & Gravity Sniper Migration Strategy
- **Choice:** `zstorage.AppPaths.resolve(allocator, opts)` resolves `config_dir` and `data_dir` for a given `app_id`:
  - If `opts.portable_root` is set (e.g., `--portable` CLI flag or test dir), both resolve directly under `portable_root`.
  - Linux: `$XDG_CONFIG_HOME/<app_id>` (fallback `$HOME/.config/<app_id>`) and `$XDG_DATA_HOME/<app_id>` (fallback `$HOME/.local/share/<app_id>`).
  - macOS: `$HOME/Library/Application Support/<app_id>` for both.
  - Windows: `%APPDATA%\<app_id>` for config and `%LOCALAPPDATA%\<app_id>` (fallback `%APPDATA%\<app_id>`) for data.
  - Safe fallback to `"."` if environment variables are missing.
- **Gravity Sniper wiring:**
  - `GameStorage` (in `src/platform/storage.zig`) owns `FsBackend` instances for `config`, `save`, `levels`, and optional dev `assets`, plus `EmbedBackend` for shipped assets (`assets/assets.zig`), bound to `zstorage.Vfs` and `GameMounts = zstorage.Schema(.{ .config = .read_write, .save = .read_write, .levels = .read_write, .assets = .read_only })`.
  - Settings use key `"settings.txt"` on `.config`; leaderboards use `"leaderboard.txt"` on `.save`. On startup in OS-dir mode, if `"settings.txt"` / `"leaderboard.txt"` is absent from the OS dir, `storage.zig` checks legacy CWD `"gravity_sniper_settings.txt"` / `"gravity_sniper_leaderboard.txt"` once so existing users keep their settings and scores without manual migration.
  - `DesktopApp.flushPersistence` logs save failures via `std.log.scoped(.app).err(...)` instead of swallowing them with `catch {}`.
  - `content_storage.zig` and `editor/content_authoring.zig` accept a `zstorage.Backend` (or `*zstorage.Vfs` mount) for level/pack JSON I/O, discovery, and authoring — keeping a thin convenience wrapper for path-based callers (`--debug-io`, CLI) while allowing editor/content tests to run purely on `MemoryBackend`.
  - `src/platform/fs_util.zig` is deleted once all callers (`storage.zig`, `content_storage.zig`, `editor/content_authoring.zig`, `desktop_app.zig`, `debug_io/json.zig`, `main.zig`) are migrated.

## Risks / Trade-offs

- **Heap-allocated stream state behind thin-vtable `ReadStream`/`WriteStream`** -> Opening a stream allocates a tiny backend state struct (or uses an inline scratch union for small handles) once per file open, while chunk reads/writes use the caller's stack buffer with zero per-chunk allocations. Strict `errdefer` and `deinit(io)` tests with `std.testing.allocator` verify zero leaks on both normal and error/abort paths.
- **Backend lifetime in `DesktopApp` (`Vfs` holds pointers to backend structs)** -> `DesktopApp` is already heap-allocated in place (`gpa.create(DesktopApp)`) specifically for address stability (matching `audio_backend` and `fonts`). Encapsulating `GameStorage` cleanly and initializing `Vfs` mounts after address stabilization (or owning `GameStorage` on the heap / via an explicit `bindMounts()` method) eliminates any risk of moved-struct dangling pointers.
- **OS env var reading on Zig 0.17 (`std.process.Environ.Map` / `std.c.getenv`)** -> `AppPaths.resolve` accepts an injectable env-lookup callback or `Environ` map (plus a default host helper) so all Linux/macOS/Windows path resolution branches are 100% deterministically unit-testable on Linux without mutating process environment variables.
- **Atomic rename across platforms on `FsBackend`** -> Creating the temp file in the *same* parent directory as the target guarantees same-filesystem rename atomicity; temp filenames use a monotonic counter/tag (`<name>.<id>.tmp`) to avoid collisions between concurrent writers, and parent directory creation handles both relative and absolute root paths cleanly.
- **Legacy CWD compatibility for existing Gravity Sniper players** -> Fallback read of `gravity_sniper_settings.txt` and `gravity_sniper_leaderboard.txt` when OS user dir has no file yet ensures seamless upgrade; `--portable` preserves exact CWD behavior for portable/USB/dev workflows.

## Migration Plan

1. Implement `src/zstorage/` and wire `zstorage` module + `zstorage_tests` into `build.zig`; verify all standalone `zstorage` unit tests pass (`zig build test`).
2. Add `--portable` flag to `src/cli.zig` and `GameStorage` / `GameMounts` wiring in `src/platform/storage.zig` (with OS `AppPaths`, legacy CWD fallback, and `MemoryBackend`-backed unit tests).
3. Migrate `src/platform/content_storage.zig`, `src/editor/content_authoring.zig`, and `src/editor/host.zig` to operate on `zstorage` backends and `zstorage.path` utilities (eliminating raw `std.Io.Dir` / `fs_util` calls in production paths).
4. Migrate `src/desktop_app.zig` (boot `GameStorage`, mount `.assets` overlay for F5 shader reload and embedded shaders/fonts, log save errors in `flushPersistence`), `src/debug_io.zig`, `src/debug_io/json.zig`, and `src/main.zig`.
5. Delete `src/platform/fs_util.zig` and verify zero remaining references across `src/`.
6. Run `zig build test` across all test suites (`zstorage`, `zlevel_editor`, `zrend`, `zaudio`, `gravity_sniper`, `exe`) and verify clean compilation in both Debug and Release (`-Denable_editor=false -Denable_debug_io=false`).
