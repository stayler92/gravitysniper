const std = @import("std");
const z = @import("root.zig");
const core = @import("backend.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const MemoryBackend = @This();

pub const capabilities: z.BackendCapabilities = .{ .writable = true, .seekable = true, .atomic_write = true, .listable = true };

a: Allocator,
mutex: Io.Mutex = .init,
files: std.StringHashMapUnmanaged(*Version) = .empty,

// The map and each open reader retain one reference. An overwrite can publish
// immediately without copying the entire file into each input stream.
const Version = struct {
    a: Allocator,
    bytes: []u8,
    refs: std.atomic.Value(usize) = .init(1),

    fn release(ptr: *anyopaque) void {
        const self: *Version = @ptrCast(@alignCast(ptr));
        if (self.refs.fetchSub(1, .acq_rel) == 1) {
            self.a.free(self.bytes);
            self.a.destroy(self);
        }
    }
};

pub fn init(a: Allocator) MemoryBackend {
    return .{ .a = a };
}

pub fn deinit(self: *MemoryBackend) void {
    var it = self.files.iterator();
    while (it.next()) |item| {
        self.a.free(item.key_ptr.*);
        Version.release(item.value_ptr.*);
    }
    self.files.deinit(self.a);
}

fn lookup(self: *MemoryBackend, key: []const u8) ?z.EntryMeta {
    if (self.files.get(key)) |v| return .{ .kind = .file, .size = v.bytes.len };
    if (key.len == 0) return .{ .kind = .dir };
    var it = self.files.keyIterator();
    while (it.next()) |k| if (core.childOf(key, k.*)) return .{ .kind = .dir };
    return null;
}

pub fn stat(self: *MemoryBackend, io: Io, key: []const u8) anyerror!?z.EntryMeta {
    try self.mutex.lock(io);
    defer self.mutex.unlock(io);
    return self.lookup(key);
}

pub fn list(self: *MemoryBackend, io: Io, a: Allocator, prefix: []const u8, opts: z.ListOptions) anyerror![]z.ListEntry {
    var out: core.Listing = .{ .a = a };
    defer out.deinit();
    {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        var it = self.files.iterator();
        while (it.next()) |e| try out.addFile(prefix, opts, e.key_ptr.*, e.value_ptr.*.bytes.len);
    }
    return out.finish();
}

pub fn openRead(self: *MemoryBackend, io: Io, _: Allocator, key: []const u8) anyerror!z.ReadStream {
    try self.mutex.lock(io);
    defer self.mutex.unlock(io);
    const v = self.files.get(key) orelse return if (self.lookup(key) != null) error.IsDir else error.FileNotFound;
    _ = v.refs.fetchAdd(1, .monotonic);
    return .fromSlice(v.bytes, .{ .ptr = v, .release = Version.release });
}

pub fn delete(self: *MemoryBackend, io: Io, key: []const u8) anyerror!void {
    try self.mutex.lock(io);
    defer self.mutex.unlock(io);
    const old = self.files.fetchRemove(key) orelse return error.FileNotFound;
    self.a.free(old.key);
    Version.release(old.value);
}

pub fn openWrite(self: *MemoryBackend, _: Io, a: Allocator, key: []const u8, opts: z.WriteOptions) anyerror!z.WriteStream {
    const s = try a.create(Staged);
    errdefer a.destroy(s);
    s.* = .{ .store = self, .a = a, .key = try a.dupe(u8, key), .exclusive = opts.exclusive };
    return .{ .ptr = s, .write = Staged.write, .publish = Staged.publish, .close = Staged.close };
}

const Staged = struct {
    store: *MemoryBackend,
    a: Allocator,
    key: []u8,
    exclusive: bool,
    bytes: std.ArrayList(u8) = .empty,

    fn write(p: *anyopaque, _: Io, bytes: []const u8) anyerror!void {
        const s: *Staged = @ptrCast(@alignCast(p));
        try s.bytes.appendSlice(s.store.a, bytes);
    }

    fn publish(p: *anyopaque, io: Io) anyerror!void {
        const s: *Staged = @ptrCast(@alignCast(p));
        const db = s.store;
        try db.mutex.lock(io);
        defer db.mutex.unlock(io);
        var parent = z.path.dirname(s.key);
        while (parent) |dir| : (parent = z.path.dirname(dir)) if (db.files.contains(dir)) return error.NotDir;
        if (db.lookup(s.key)) |meta| {
            if (meta.kind == .dir) return error.IsDir;
            if (s.exclusive) return error.PathAlreadyExists;
        }
        // Finish every fallible allocation before replacing a committed value.
        const v = try db.a.create(Version);
        errdefer db.a.destroy(v);
        const old = db.files.getPtr(s.key);
        const new_key = if (old == null) try db.a.dupe(u8, s.key) else null;
        errdefer if (new_key) |key| db.a.free(key);
        if (old == null) try db.files.ensureUnusedCapacity(db.a, 1);
        v.* = .{ .a = db.a, .bytes = try s.bytes.toOwnedSlice(db.a) };
        if (old) |slot| {
            Version.release(slot.*);
            slot.* = v;
        } else db.files.putAssumeCapacity(new_key.?, v);
    }

    fn close(p: *anyopaque, _: Io) void {
        const s: *Staged = @ptrCast(@alignCast(p));
        s.bytes.deinit(s.store.a);
        s.a.free(s.key);
        s.a.destroy(s);
    }
};

const t = std.testing;
fn exercise(a: Allocator) !void {
    var m = init(a);
    defer m.deinit();
    const b = z.backend(&m);
    try b.writeAtomic(t.io, a, "folder/k", "old");
    var r = try b.openRead(t.io, t.failing_allocator, "folder/k");
    defer r.deinit(t.io);
    var w = try b.openWrite(t.io, a, "folder/k", .{});
    defer w.deinit(t.io);
    var buf: [2]u8 = undefined;
    var writer = w.writer(t.io, &buf);
    writer.interface.writeAll("replacement") catch return writer.err.?;
    writer.interface.flush() catch return writer.err.?;
    try w.commit(t.io);
    var reader = r.reader(t.io, &buf);
    var dst: [4]u8 = undefined;
    try t.expectEqual(3, try reader.interface.readSliceShort(&dst));
    try t.expectEqualStrings("old", dst[0..3]);
    try r.seekTo(1);
    try t.expectEqual(2, try r.readChunk(t.io, &buf));
    try t.expectEqualStrings("ld", &buf);
    try t.expectEqual(3, try r.getPos());
    var discarded = try b.openWrite(t.io, a, "folder/k", .{});
    defer discarded.deinit(t.io);
    try discarded.writeChunk(t.io, "partial");
    discarded.deinit(t.io);
    const bytes = try b.readAll(t.io, a, "folder/k", .{});
    defer a.free(bytes);
    try t.expectEqualStrings("replacement", bytes);
    const items = try b.list(t.io, a, "", .{ .recursive = true, .max_depth = 1 });
    defer z.freeList(a, items);
    try t.expectEqual(1, items.len);
    try t.expectEqualStrings("folder", items[0].key);
    try b.delete(t.io, "folder/k");
    try t.expect(!try b.exists(t.io, "folder/k"));
}

test "memory snapshots, tiny stream buffers, rollback and allocation failures" {
    try t.checkAllAllocationFailures(t.allocator, exercise, .{});
}
