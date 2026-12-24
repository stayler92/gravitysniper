# Tasks

## 1. Module Scaffolding & Path Normalization

- [x] 1.1 Add `zstorage` pure-`std` module (`src/zstorage/root.zig`) and `zstorage_tests` step to `build.zig` and wire `zstorage` import into the `gravity_sniper` executable; verify `zig build test` discovers and compiles the empty `zstorage` test suite cleanly.
- [x] 1.2 Implement `src/zstorage/path.zig` with canonical forward-slash normalization (`normalizeKey`, `joinKey`, `dirname`, `basename`, `extension`), mount-escape rejection for `..` traversal, and unit tests covering Windows backslashes, `./` prefixes, duplicate slashes, empty/root keys, and rejected traversal paths; verify via `zig build test`.

## 2. Backend Contract, Streaming I/O, and Built-in Backends

- [x] 2.1 Implement `src/zstorage/backend.zig` and `src/zstorage/stream.zig` defining `BackendCapabilities`, `EntryKind`, `EntryMeta`, `ListEntry`, `ListOptions`, `ReadOptions`, `WriteOptions`, comptime `verifyBackend(T)`, thin-vtable `Backend`, `ReadStream` (chunked `readChunk`, optional `seekTo`/`getPos`, and `std.Io.Reader` adapter over caller buffer), `WriteStream` (chunked `writeChunk`, `std.Io.Writer` adapter, atomic `commit(io)`, `abort(io)`, and auto-abort on uncommitted `deinit(io)`), plus shared helpers (`readAll`, `readAllZ`, `writeAtomic`, `exists`, `copy`); verify comptime contract validation and helper behavior with unit tests via `zig build test`.
- [x] 2.2 Implement `src/zstorage/memory_backend.zig` (`MemoryBackend`: thread-safe via `std.Io.Mutex`, OOM-safe staged `WriteStream` commit/abort, seekable `ReadStream`, `stat`, `delete`, recursive/depth-limited `list`) and unit tests verifying chunked streaming across small buffers, rollback on uncommitted `deinit`, overwrite atomicity, and zero leaks under `std.testing.allocator`; verify via `zig build test`.
- [x] 2.3 Implement `src/zstorage/embed_backend.zig` (`EmbedBackend`: comptime-constructed read-only slice table for `@embedFile` assets, zero-allocation seekable `ReadStream`, `stat`, prefix/depth `list`, read-only rejection on write/delete) and unit tests matching `MemoryBackend` semantics; verify via `zig build test`.
- [x] 2.4 Implement `src/zstorage/fs_backend.zig` (`FsBackend`: rooted `std.Io.Dir` persistence supporting relative and absolute roots, implicit parent directory creation on write, uniquely suffixed sibling temp-file + atomic rename on `commit(io)`, temp cleanup on `abort(io)` / uncommitted `deinit(io)`, seekable `ReadStream`, `stat`, `delete`, and normalized prefix/depth `list`) and unit tests verifying parity with `MemoryBackend` and `EmbedBackend` on round-trips, nested writes, rollback, and deletion; verify via `zig build test`.

## 3. Vfs Mount Table, Overlays, Schema, AsyncOp, and AppPaths

- [x] 3.1 Implement `src/zstorage/vfs.zig` (`Vfs`: heterogeneous mount registration with `.read_only`/`.read_write` layers, top-to-bottom read/`stat`/`exists` resolution, highest-writable-layer routing for writes/deletes, merged deduplicated `list` across overlay stacks, and `mountBackend` view helpers) and unit tests covering overlay precedence, fallback, deduplicated listings, and read-only write rejection; verify via `zig build test`.
- [x] 3.2 Implement `src/zstorage/schema.zig` (comptime `zstorage.Schema` generating typed mount enums and compile-time `.read_only` / `.read_write` access checks over `*Vfs`) and unit tests verifying typed mount reads/writes and overlay binding; verify via `zig build test`.
- [x] 3.3 Implement `src/zstorage/async_op.zig` (`AsyncOp(T)` built on `io: std.Io` `io.async` + atomic state transitions providing `startReadAll`, `startWriteAtomic`, non-blocking `poll() -> .pending | .ready(T) | .failed(anyerror)`, `cancel(io)`, and `deinit(io)`) and unit tests covering completion, error propagation, and leak-free cancellation under `std.testing.allocator`; verify via `zig build test`.
- [x] 3.4 Implement `src/zstorage/app_paths.zig` (`AppPaths.resolve` with injectable env lookup for deterministic cross-platform testing across Linux XDG/`$HOME`, macOS Application Support, Windows `%APPDATA%`/`%LOCALAPPDATA%`, portable/custom root override, and safe fallback) and unit tests covering all platform branches and portable overrides; verify via `zig build test`.

## 4. Gravity Sniper Persistence & CLI Migration

- [x] 4.1 Add `--portable` flag parsing to `src/cli.zig` (`CliOptions.portable`) and unit tests verifying `--portable` alongside existing CLI flags; verify via `zig build test`.
- [x] 4.2 Refactor `src/platform/storage.zig` to define `GameStorageSchema` (`.config`, `.save`, `.levels`, `.assets`) and `GameStorage` (heap-stable mount ownership, OS `AppPaths` with `--portable` CWD override, `.assets` `EmbedBackend` + dev `FsBackend("assets")` overlay, `loadSettings` / `saveSettings` / `loadLeaderboard` / `saveLeaderboard` over `.config` and `.save` with one-time legacy CWD fallback reads for `gravity_sniper_settings.txt` and `gravity_sniper_leaderboard.txt`), and migrate `storage.zig` unit tests to run cleanly on `MemoryBackend` plus legacy-fallback verification; verify via `zig build test`.

## 5. Content Storage, Editor Authoring, and App/Debug Integration

- [x] 5.1 Migrate `src/platform/content_storage.zig` to execute level/pack JSON I/O, recursive discovery, and path normalization through `zstorage.Backend` and `zstorage.path` (retaining convenient directory-rooted entry points backed by `FsBackend`), and add `MemoryBackend`-backed discovery tests alongside existing real-`levels/` parity tests; verify via `zig build test`.
- [x] 5.2 Migrate `src/editor/content_authoring.zig` and `src/editor/host.zig` to use `zstorage` backends/paths instead of `fs_util.zig` and raw `std.Io.Dir` calls in authoring paths, verifying editor storage lifecycle and authoring unit tests pass via `zig build test`.
- [x] 5.3 Update `src/desktop_app.zig`, `src/main.zig`, `src/debug_io.zig`, and `src/debug_io/json.zig` to boot `GameStorage` (passing `cli_opts.portable`), load initial fonts/shaders and F5 live shader hot-reload through the `.assets` mount overlay, log save errors in `DesktopApp.flushPersistence` instead of swallowing them with `catch {}`, and remove `src/platform/fs_util.zig` completely; verify zero remaining `fs_util` references and passing tests via `zig build test`.

## 6. Final Integration Verification

- [x] 6.1 Run `zig fmt --check .`, full `zig build test`, and release-configuration compilation (`zig build -Denable_editor=false -Denable_debug_io=false`) to verify all suites (`zstorage`, `zlevel_editor`, `zrend`, `zaudio`, `gravity_sniper`, `exe`) pass with zero leaks or warnings.
