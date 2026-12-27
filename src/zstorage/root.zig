//! Backend-independent storage and virtual filesystems.
pub const path = @import("path.zig");

pub const ReadStream = @import("stream.zig").ReadStream;
pub const WriteStream = @import("stream.zig").WriteStream;
pub const BackendCapabilities = @import("backend.zig").BackendCapabilities;
pub const EntryKind = @import("backend.zig").EntryKind;
pub const EntryMeta = @import("backend.zig").EntryMeta;
pub const ListEntry = @import("backend.zig").ListEntry;
pub const ListOptions = @import("backend.zig").ListOptions;
pub const ReadOptions = @import("backend.zig").ReadOptions;
pub const Removal = @import("backend.zig").Removal;
pub const WriteOptions = @import("backend.zig").WriteOptions;
pub const freeList = @import("backend.zig").freeList;
pub const verifyBackend = @import("backend.zig").verifyBackend;
pub const backend = @import("backend.zig").backend;
pub const Backend = @import("backend.zig").Backend;

pub const MemoryBackend = @import("memory_backend.zig");
pub const EmbedBackend = @import("embed_backend.zig");
pub const FsBackend = @import("fs_backend.zig");
pub const Vfs = @import("vfs.zig");
pub const Schema = @import("schema.zig").Schema;
pub const AsyncOp = @import("async_op.zig").AsyncOp;
pub const startReadAll = @import("async_op.zig").startReadAll;
pub const startWriteAtomic = @import("async_op.zig").startWriteAtomic;
pub const AppPaths = @import("app_paths.zig");

test {
    _ = path;
    _ = Backend;
    _ = MemoryBackend;
    _ = AppPaths;
    _ = AsyncOp;
    _ = Schema;
    _ = Vfs;
    _ = FsBackend;
    _ = EmbedBackend;
}
