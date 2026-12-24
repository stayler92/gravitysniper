# Spec Delta

## Purpose

Provides a pure-`std`, zero-dependency Tier-0 virtual filesystem and storage abstraction (`zstorage`) with backend-agnostic mounts, read-through overlays, atomic streaming I/O, `std.Io`-driven sync and async execution, and cross-platform OS application directory resolution for reuse across standalone Zig game repositories.

## ADDED Requirements

### Requirement: Pure-std Tier-0 module isolation
The `zstorage` module SHALL depend exclusively on the Zig standard library (`std`) with zero imports of game code, Raylib, Clay, `zecs`, `zrend`, `zaudio`, or `zlevel_editor`, and SHALL build and pass its own standalone unit test target in `build.zig`.

#### Scenario: Standalone module compilation and test execution
- **WHEN** the `zstorage` unit test suite is built and executed
- **THEN** it compiles and passes without linking Raylib, Clay, or any game-specific module

### Requirement: Comptime-verified backend contract with thin-vtable interface
Every storage backend implementation SHALL declare compile-time `BackendCapabilities` (`writable`, `seekable`, `atomic_write`, `listable`, `native_async`) and pass comptime verification before being wrapped into a concrete `Backend` handle. Backends SHALL accept `io: std.Io` on I/O operations and return clear compile-time errors when required contract methods or signatures are missing.

#### Scenario: Valid backend wraps into a concrete handle
- **WHEN** a concrete backend struct satisfies the required capability declarations and method signatures
- **THEN** comptime verification succeeds and produces a concrete `Backend` handle usable by `Vfs` and downstream libraries without generic type parameters

#### Scenario: Incomplete backend fails at compile time
- **WHEN** a backend type omits a required method or declares an incompatible signature
- **THEN** comptime verification rejects it with a descriptive compile error naming the missing or mismatched member

### Requirement: Virtual forward-slash prefix key normalization and safety
All logical storage paths SHALL be normalized to canonical forward-slash relative keys (converting `\`, collapsing redundant `//`, stripping leading `./` and trailing `/`), and path traversal segments (`..`) that attempt to escape a mount root SHALL be rejected with an error.

#### Scenario: Relative path normalization across platforms
- **WHEN** a caller supplies `".\\01_black_hole//./bh_01.level.json/"`
- **THEN** normalization produces `"01_black_hole/bh_01.level.json"`

#### Scenario: Path traversal escape is rejected
- **WHEN** a caller supplies `"../outside.txt"` or `"sub/../../outside.txt"` against a mount
- **THEN** the operation fails with an invalid-path error and does not access locations outside the mount root

### Requirement: Unified VFS mount table and read-through overlays
`Vfs` SHALL support mounting one or more concrete `Backend` layers under named mount points with explicit access modes (`.read_only` or `.read_write`). Reads, `stat`, and `exists` SHALL resolve top-to-bottom across an overlay stack; writes and deletes SHALL target the highest `.read_write` layer; and `list` SHALL merge entries across layers while deduplicating overridden paths (higher layer wins).

#### Scenario: Overlay read-through precedence
- **WHEN** mount `"assets"` stacks a writable dev layer above a read-only embedded layer and `"shaders/bloom.fs"` exists in both
- **THEN** reading `"shaders/bloom.fs"` returns the dev layer's bytes, while reading `"fonts/OpenSans-Regular.ttf"` (present only in the embedded layer) falls through cleanly to the embedded layer

#### Scenario: Overlay listing merges and deduplicates
- **WHEN** two mounted layers under `"levels"` each contain files including one shared path
- **THEN** listing `"levels"` returns the union of unique logical paths with metadata from the highest layer for any shared path

#### Scenario: Writing to a read-only mount is rejected
- **WHEN** a caller attempts to open a write stream or delete a key on a mount with no `.read_write` layer
- **THEN** the operation fails with a read-only error without mutating any layer

### Requirement: Optional comptime mount schema enforcement
`zstorage` SHALL provide an optional comptime `Schema` wrapper binding a concrete `Vfs` to strongly typed mount enum tags and declared `.read_only` / `.read_write` access modes. Attempting to invoke write or delete operations on a `.read_only` mount tag through the typed schema view SHALL fail at compile time.

#### Scenario: Typed mount read succeeds and write to read-only mount fails at compile time
- **WHEN** a schema declares `.assets = .read_only` and `.save = .read_write`
- **THEN** reading `.assets` and writing `.save` compile cleanly, whereas calling `openWrite`, `writeAtomic`, or `delete` on `.assets` produces a compile error

### Requirement: Streaming reads and atomic streaming writes
`zstorage` SHALL provide chunked `ReadStream` (exposing a `std.Io.Reader` over a caller-provided buffer plus optional seeking when `capabilities.seekable` is true) and chunked `WriteStream` (exposing a `std.Io.Writer` over a caller-provided buffer with explicit `commit(io)` and `abort(io)` semantics). Dropping or calling `deinit(io)` on an uncommitted `WriteStream` SHALL automatically abort and clean up staged data so existing targets are never corrupted by partial writes.

#### Scenario: Chunked streaming read across caller buffer boundaries
- **WHEN** a file larger than the caller's read buffer is opened with `openRead` and read incrementally through its `std.Io.Reader`
- **THEN** all bytes are read in exact order without requiring the full file to be buffered at once

#### Scenario: Atomic commit replaces existing content cleanly
- **WHEN** a caller streams new bytes to an existing key via `openWrite` and calls `commit(io)`
- **THEN** subsequent reads observe the complete new payload and no temporary staging artifact remains

#### Scenario: Uncommitted write stream rolls back on error or deinit
- **WHEN** a caller writes partial bytes to an existing key via `openWrite` and calls `deinit(io)` without calling `commit(io)`
- **THEN** the previously committed file content remains intact and any staged temporary artifact is cleaned up

### Requirement: Built-in FsBackend, MemoryBackend, and EmbedBackend
`zstorage` SHALL ship three pure-`std` backends implementing the full backend contract: `FsBackend` (rooted `std.Io` disk storage with implicit parent directories and atomic temp+rename commits), `MemoryBackend` (OOM-safe, thread-safe in-memory tree), and `EmbedBackend` (read-only comptime `@embedFile` slice table with zero-allocation reads).

#### Scenario: All three built-in backends share identical read and listing behavior
- **WHEN** the same files and nested relative keys are stored in `FsBackend`, `MemoryBackend`, and `EmbedBackend`
- **THEN** `stat`, `exists`, `readAll`, chunked `openRead`, and `list` produce equivalent logical paths, sizes, and payloads across all three backends

#### Scenario: FsBackend implicitly creates missing parent directories on write
- **WHEN** a caller writes `"nested/deep/save.dat"` to `FsBackend` whose parent subdirectories do not yet exist
- **THEN** `FsBackend` creates the missing parent directories and commits `"nested/deep/save.dat"` atomically

### Requirement: Sync and non-blocking async execution via std.Io
All storage operations SHALL accept `io: std.Io` for direct synchronous execution and `io.async` / structured concurrency, and `zstorage` SHALL provide a non-blocking `AsyncOp(T)` polling primitive (`poll() -> .pending | .ready(T) | .failed(Err)`, `cancel(io)`, `deinit(io)`) so frame-driven game loops can load or write storage without stalling frame updates.

#### Scenario: Non-blocking async read completes without blocking poll calls
- **WHEN** a caller starts an asynchronous read via `startReadAll` and polls it until completion
- **THEN** `poll()` returns `.pending` while in flight without blocking and transitions deterministically to `.ready(bytes)` (or `.failed(err)`) once the `std.Io` task finishes

#### Scenario: Canceling an in-flight async operation cleans up safely
- **WHEN** a caller cancels and deinits an in-flight `AsyncOp` before reading its result
- **THEN** owned buffers are freed cleanly with zero memory leaks

### Requirement: Cross-platform OS application directory resolution
`zstorage` SHALL provide an `AppPaths` resolver parameterized by `app_id` (with optional portable/override root) that resolves OS-standard writable `config_dir` and `data_dir` paths on Linux (XDG env vars with `$HOME/.config` and `$HOME/.local/share` fallbacks), macOS (`~/Library/Application Support/<app_id>`), and Windows (`%APPDATA%\<app_id>` / `%LOCALAPPDATA%\<app_id>`), falling back safely to a portable relative path if environment variables are unavailable.

#### Scenario: Explicit portable or custom root overrides OS environment variables
- **WHEN** `AppPaths` is resolved with an explicit portable root directory
- **THEN** both `config_dir` and `data_dir` resolve under that override root regardless of host environment variables

#### Scenario: Platform environment variables select standard user directories
- **WHEN** `AppPaths` is resolved on Linux with `XDG_CONFIG_HOME` and `XDG_DATA_HOME` set
- **THEN** `config_dir` resolves to `<XDG_CONFIG_HOME>/<app_id>` and `data_dir` resolves to `<XDG_DATA_HOME>/<app_id>`
