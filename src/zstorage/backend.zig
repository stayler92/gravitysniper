const std = @import("std");
const path = @import("path.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const ReadStream = @import("stream.zig").ReadStream;
const WriteStream = @import("stream.zig").WriteStream;

pub const BackendCapabilities = struct {
    writable: bool = false,
    seekable: bool = false,
    atomic_write: bool = false,
    listable: bool = false,
    native_async: bool = false,
};
pub const EntryKind = enum { file, dir };
pub const EntryMeta = struct { kind: EntryKind, size: u64 = 0, mtime_ns: ?i128 = null };
pub const ListEntry = struct { key: []const u8, meta: EntryMeta };
pub const ListOptions = struct {
    recursive: bool = false,
    /// Direct children are depth 1.
    max_depth: ?u32 = null,

    pub fn depth(self: ListOptions) u32 {
        const cap = self.max_depth orelse std.math.maxInt(u32);
        return if (self.recursive) cap else @min(1, cap);
    }
};
pub const ReadOptions = struct { max_bytes: usize = 16 * 1024 * 1024 };
pub const Removal = enum { empty_only, recursive };
pub const WriteOptions = struct { exclusive: bool = false };

pub fn freeList(a: Allocator, entries: []ListEntry) void {
    for (entries) |e| a.free(e.key);
    a.free(entries);
}

fn require(comptime T: type, comptime name: []const u8, comptime Expected: type) void {
    if (!@hasDecl(T, name)) @compileError(@typeName(T) ++ " missing backend member " ++ name);
    if (@TypeOf(@field(T, name)) != Expected) @compileError(@typeName(T) ++ "." ++ name ++ " must have type " ++ @typeName(Expected));
}

pub fn verifyBackend(comptime T: type) void {
    require(T, "capabilities", BackendCapabilities);
    require(T, "stat", fn (*T, Io, []const u8) anyerror!?EntryMeta);
    require(T, "openRead", fn (*T, Io, Allocator, []const u8) anyerror!ReadStream);
    require(T, "openWrite", fn (*T, Io, Allocator, []const u8, WriteOptions) anyerror!WriteStream);
    require(T, "createDir", fn (*T, Io, []const u8) anyerror!void);
    require(T, "rename", fn (*T, Io, []const u8, []const u8) anyerror!void);
    require(T, "deleteDir", fn (*T, Io, []const u8, Removal) anyerror!void);
    require(T, "delete", fn (*T, Io, []const u8) anyerror!void);
    require(T, "list", fn (*T, Io, Allocator, []const u8, ListOptions) anyerror![]ListEntry);
}

/// The handle borrows the concrete backend. Its address must remain stable.
pub fn backend(impl: anytype) Backend {
    const T = @TypeOf(impl.*);
    comptime verifyBackend(T);
    const Adapter = struct {
        fn caps(p: *anyopaque) BackendCapabilities {
            return if (@hasDecl(T, "effectiveCapabilities")) cast(p).effectiveCapabilities() else T.capabilities;
        }
        fn cast(p: *anyopaque) *T {
            return @ptrCast(@alignCast(p));
        }
        fn stat(p: *anyopaque, io: Io, k: []const u8) anyerror!?EntryMeta {
            return cast(p).stat(io, k);
        }
        fn openRead(p: *anyopaque, io: Io, a: Allocator, k: []const u8) anyerror!ReadStream {
            return cast(p).openRead(io, a, k);
        }
        fn openWrite(p: *anyopaque, io: Io, a: Allocator, k: []const u8, o: WriteOptions) anyerror!WriteStream {
            return cast(p).openWrite(io, a, k, o);
        }
        fn createDir(p: *anyopaque, io: Io, k: []const u8) anyerror!void {
            return cast(p).createDir(io, k);
        }
        fn rename(p: *anyopaque, io: Io, k: []const u8, dest: []const u8) anyerror!void {
            return cast(p).rename(io, k, dest);
        }
        fn deleteDir(p: *anyopaque, io: Io, k: []const u8, mode: Removal) anyerror!void {
            return cast(p).deleteDir(io, k, mode);
        }
        fn delete(p: *anyopaque, io: Io, k: []const u8) anyerror!void {
            return cast(p).delete(io, k);
        }
        fn list(p: *anyopaque, io: Io, a: Allocator, k: []const u8, o: ListOptions) anyerror![]ListEntry {
            return cast(p).list(io, a, k, o);
        }
    };
    return .{ .ptr = impl, .vtable = &.{
        .caps = Adapter.caps,
        .stat = Adapter.stat,
        .openRead = Adapter.openRead,
        .openWrite = Adapter.openWrite,
        .createDir = Adapter.createDir,
        .rename = Adapter.rename,
        .deleteDir = Adapter.deleteDir,
        .delete = Adapter.delete,
        .list = Adapter.list,
    } };
}

// Canonical keys (including all listing results) never need temporary storage.
const Key = struct {
    value: []const u8,
    owner: ?Allocator = null,
    fn init(a: Allocator, raw: []const u8) !Key {
        if (path.isCanonical(raw)) return .{ .value = raw };
        return .{ .value = try path.normalizeKey(a, raw), .owner = a };
    }
    fn deinit(self: Key) void {
        if (self.owner) |a| a.free(self.value);
    }
};

pub const Backend = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    const VTable = struct {
        caps: *const fn (*anyopaque) BackendCapabilities,
        stat: *const fn (*anyopaque, Io, []const u8) anyerror!?EntryMeta,
        openRead: *const fn (*anyopaque, Io, Allocator, []const u8) anyerror!ReadStream,
        openWrite: *const fn (*anyopaque, Io, Allocator, []const u8, WriteOptions) anyerror!WriteStream,
        createDir: *const fn (*anyopaque, Io, []const u8) anyerror!void,
        rename: *const fn (*anyopaque, Io, []const u8, []const u8) anyerror!void,
        deleteDir: *const fn (*anyopaque, Io, []const u8, Removal) anyerror!void,
        delete: *const fn (*anyopaque, Io, []const u8) anyerror!void,
        list: *const fn (*anyopaque, Io, Allocator, []const u8, ListOptions) anyerror![]ListEntry,
    };

    pub fn capabilities(self: Backend) BackendCapabilities {
        return self.vtable.caps(self.ptr);
    }

    pub fn stat(self: Backend, io: Io, raw: []const u8) !?EntryMeta {
        const k = try Key.init(std.heap.page_allocator, raw);
        defer k.deinit();
        return self.vtable.stat(self.ptr, io, k.value);
    }

    pub fn exists(self: Backend, io: Io, key: []const u8) !bool {
        return try self.stat(io, key) != null;
    }

    pub fn openRead(self: Backend, io: Io, a: Allocator, raw: []const u8) !ReadStream {
        const k = try Key.init(a, raw);
        defer k.deinit();
        if (k.value.len == 0) return error.IsDir;
        return self.vtable.openRead(self.ptr, io, a, k.value);
    }

    pub fn openWrite(self: Backend, io: Io, a: Allocator, raw: []const u8, opts: WriteOptions) !WriteStream {
        const k = try Key.init(a, raw);
        defer k.deinit();
        if (k.value.len == 0) return error.IsDir;
        if (!self.capabilities().writable) return error.ReadOnly;
        return self.vtable.openWrite(self.ptr, io, a, k.value, opts);
    }

    pub fn createDir(self: Backend, io: Io, k: []const u8) !void {
        try checkKey(k);
        if (!self.capabilities().writable) return error.ReadOnly;
        return self.vtable.createDir(self.ptr, io, k);
    }
    pub fn rename(self: Backend, io: Io, k: []const u8, dest: []const u8) !void {
        try checkMove(k, dest);
        if (!self.capabilities().writable) return error.ReadOnly;
        return self.vtable.rename(self.ptr, io, k, dest);
    }
    pub fn deleteDir(self: Backend, io: Io, k: []const u8, mode: Removal) !void {
        try checkKey(k);
        if (!self.capabilities().writable) return error.ReadOnly;
        return self.vtable.deleteDir(self.ptr, io, k, mode);
    }
    pub fn delete(self: Backend, io: Io, raw: []const u8) !void {
        const k = try Key.init(std.heap.page_allocator, raw);
        defer k.deinit();
        if (k.value.len == 0) return error.IsDir;
        if (!self.capabilities().writable) return error.ReadOnly;
        return self.vtable.delete(self.ptr, io, k.value);
    }

    /// Returns sorted full keys, owned by the caller. Release with freeList.
    pub fn list(self: Backend, io: Io, a: Allocator, raw: []const u8, opts: ListOptions) ![]ListEntry {
        const k = try Key.init(a, raw);
        defer k.deinit();
        return self.vtable.list(self.ptr, io, a, k.value, opts);
    }

    fn collect(self: Backend, io: Io, a: Allocator, key: []const u8, opts: ReadOptions, comptime sentinel: ?u8) !if (sentinel != null) [:0]u8 else []u8 {
        var s = try self.openRead(io, a, key);
        defer s.deinit(io);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(a);
        var buf: [8192]u8 = undefined;
        while (true) {
            const n = try s.readChunk(io, &buf);
            if (n == 0) break;
            if (n > opts.max_bytes - out.items.len) return error.StreamTooLong;
            try out.appendSlice(a, buf[0..n]);
        }
        return if (sentinel) |z| out.toOwnedSliceSentinel(a, z) else out.toOwnedSlice(a);
    }

    pub fn readAll(self: Backend, io: Io, a: Allocator, key: []const u8, opts: ReadOptions) ![]u8 {
        return self.collect(io, a, key, opts, null);
    }

    pub fn readAllZ(self: Backend, io: Io, a: Allocator, key: []const u8, opts: ReadOptions) ![:0]u8 {
        return self.collect(io, a, key, opts, 0);
    }

    pub fn writeAtomic(self: Backend, io: Io, a: Allocator, key: []const u8, bytes: []const u8) !void {
        var s = try self.openWrite(io, a, key, .{});
        defer s.deinit(io);
        try s.writeChunk(io, bytes);
        try s.commit(io);
    }

    pub fn copy(self: Backend, io: Io, a: Allocator, src: []const u8, dest: Backend, target: []const u8) !void {
        var r = try self.openRead(io, a, src);
        defer r.deinit(io);
        var w = try dest.openWrite(io, a, target, .{});
        defer w.deinit(io);
        var buf: [8192]u8 = undefined;
        while (true) {
            const n = try r.readChunk(io, &buf);
            if (n == 0) break;
            try w.writeChunk(io, buf[0..n]);
        }
        try w.commit(io);
    }
};

pub fn checkKey(key: []const u8) !void {
    if (key.len == 0 or !path.isCanonical(key)) return error.InvalidPath;
}
pub fn checkMove(src: []const u8, dest: []const u8) !void {
    try checkKey(src);
    try checkKey(dest);
    if (childOf(src, dest)) return error.InvalidPath;
    if (std.mem.eql(u8, src, dest)) return error.PathAlreadyExists;
}
pub fn childOf(prefix: []const u8, key: []const u8) bool {
    return prefix.len == 0 or (key.len > prefix.len and key[prefix.len] == '/' and std.mem.startsWith(u8, key, prefix));
}

/// Owns the first entry for each key. Flat stores infer directories from files.
pub const Listing = struct {
    a: Allocator,
    entries: std.StringHashMapUnmanaged(EntryMeta) = .empty,

    pub fn deinit(self: *Listing) void {
        var keys = self.entries.keyIterator();
        while (keys.next()) |k| self.a.free(k.*);
        self.entries.deinit(self.a);
    }

    pub fn add(self: *Listing, key: []const u8, meta: EntryMeta) !void {
        if (self.entries.contains(key)) return;
        const owned = try self.a.dupe(u8, key);
        errdefer self.a.free(owned);
        try self.entries.put(self.a, owned, meta);
    }

    pub fn addFile(self: *Listing, prefix: []const u8, opts: ListOptions, key: []const u8, size: u64) !void {
        if (!childOf(prefix, key)) return;
        var start = if (prefix.len == 0) @as(usize, 0) else prefix.len + 1;
        for (0..opts.depth()) |_| {
            const end = std.mem.findScalarPos(u8, key, start, '/') orelse return self.add(key, .{ .kind = .file, .size = size });
            try self.add(key[0..end], .{ .kind = .dir });
            start = end + 1;
        }
    }

    fn less(_: void, x: ListEntry, y: ListEntry) bool {
        return std.mem.lessThan(u8, x.key, y.key);
    }

    pub fn finish(self: *Listing) ![]ListEntry {
        const out = try self.a.alloc(ListEntry, self.entries.count());
        var it = self.entries.iterator();
        for (out) |*entry| {
            const item = it.next().?;
            entry.* = .{ .key = item.key_ptr.*, .meta = item.value_ptr.* };
        }
        self.entries.clearRetainingCapacity();
        std.mem.sort(ListEntry, out, {}, less);
        return out;
    }
};

test "verified backend helpers normalize keys, limit reads and copy across stores" {
    const t = std.testing;
    const Memory = @import("memory_backend.zig");
    comptime verifyBackend(Memory);
    var src = Memory.init(t.allocator);
    defer src.deinit();
    var dst = Memory.init(t.allocator);
    defer dst.deinit();
    const b = backend(&src);
    try b.writeAtomic(t.io, t.allocator, "./a\\b", "hello");
    try t.expect(try b.exists(t.io, "a/b"));
    try t.expectError(error.InvalidPath, b.delete(t.io, "a/../../b"));
    try t.expectError(error.StreamTooLong, b.readAll(t.io, t.allocator, "a/b", .{ .max_bytes = 4 }));
    try b.copy(t.io, t.allocator, "a/b", backend(&dst), "c");
    const z = try backend(&dst).readAllZ(t.io, t.allocator, "c", .{ .max_bytes = 5 });
    defer t.allocator.free(z);
    try t.expectEqualStrings("hello", z);
    try t.expectEqual(0, z[z.len]);
}
