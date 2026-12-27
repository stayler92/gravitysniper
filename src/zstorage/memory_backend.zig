const std = @import("std");
const z = @import("root.zig");
const core = @import("backend.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const MemoryBackend = @This();

pub const capabilities: z.BackendCapabilities = .{ .writable = true, .seekable = true, .atomic_write = true, .listable = true };

a: Allocator,
mutex: Io.Mutex = .init,
// A null version represents a directory, including empty parents.
entries: std.StringHashMapUnmanaged(?*Version) = .empty,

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
    var it = self.entries.iterator();
    while (it.next()) |item| {
        self.a.free(item.key_ptr.*);
        if (item.value_ptr.*) |v| Version.release(v);
    }
    self.entries.deinit(self.a);
}

fn lookup(self: *MemoryBackend, key: []const u8) ?z.EntryMeta {
    if (key.len == 0) return .{ .kind = .dir };
    const v = (self.entries.get(key) orelse return null) orelse return .{ .kind = .dir };
    return .{ .kind = .file, .size = v.bytes.len };
}

fn checkParent(self: *MemoryBackend, key: []const u8) !void {
    const parent = self.lookup(z.path.dirname(key) orelse "") orelse return error.FileNotFound;
    if (parent.kind != .dir) return error.NotDir;
}
fn addDir(self: *MemoryBackend, key: []const u8) !void {
    const owned = try self.a.dupe(u8, key);
    errdefer self.a.free(owned);
    try self.entries.putNoClobber(self.a, owned, null);
}
pub fn createDir(self: *MemoryBackend, io: Io, key: []const u8) anyerror!void {
    try core.checkKey(key);
    try self.mutex.lock(io);
    defer self.mutex.unlock(io);
    try self.checkParent(key);
    if (self.entries.contains(key)) return error.PathAlreadyExists;
    try self.addDir(key);
}

pub fn rename(self: *MemoryBackend, io: Io, key: []const u8, dest: []const u8) anyerror!void {
    try core.checkMove(key, dest);
    try self.mutex.lock(io);
    defer self.mutex.unlock(io);
    if (!self.entries.contains(key)) return error.FileNotFound;
    if (self.entries.contains(dest)) return error.PathAlreadyExists;
    try self.checkParent(dest);
    // Stage owned paths and retain versions until the whole replacement is ready.
    var next = init(self.a);
    defer next.deinit();
    try next.entries.ensureTotalCapacity(self.a, self.entries.count());
    var it = self.entries.iterator();
    while (it.next()) |e| {
        const old = e.key_ptr.*;
        const path = if (std.mem.eql(u8, key, old) or core.childOf(key, old))
            try std.mem.concat(self.a, u8, &.{ dest, old[key.len..] })
        else
            try self.a.dupe(u8, old);
        if (e.value_ptr.*) |v| _ = v.refs.fetchAdd(1, .monotonic);
        next.entries.putAssumeCapacity(path, e.value_ptr.*);
    }
    std.mem.swap(@TypeOf(self.entries), &self.entries, &next.entries);
}

pub fn deleteDir(self: *MemoryBackend, io: Io, key: []const u8, mode: z.Removal) anyerror!void {
    try core.checkKey(key);
    try self.mutex.lock(io);
    defer self.mutex.unlock(io);
    if ((self.lookup(key) orelse return error.FileNotFound).kind != .dir) return error.NotDir;
    var it = self.entries.iterator();
    while (it.next()) |e| {
        const path = e.key_ptr.*;
        if (!core.childOf(key, path)) continue;
        if (mode == .empty_only) return error.DirNotEmpty;
        if (e.value_ptr.*) |v| Version.release(v);
        self.entries.removeByPtr(e.key_ptr);
        self.a.free(path);
    }
    self.a.free(self.entries.fetchRemove(key).?.key);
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
        var it = self.entries.iterator();
        while (it.next()) |e| {
            const key = e.key_ptr.*;
            if (!core.childOf(prefix, key)) continue;
            const start = if (prefix.len == 0) 0 else prefix.len + 1;
            if (std.mem.countScalar(u8, key[start..], '/') < opts.depth()) try out.add(key, self.lookup(key).?);
        }
    }
    return out.finish();
}

pub fn openRead(self: *MemoryBackend, io: Io, _: Allocator, key: []const u8) anyerror!z.ReadStream {
    try self.mutex.lock(io);
    defer self.mutex.unlock(io);
    const v = (self.entries.get(key) orelse return error.FileNotFound) orelse return error.IsDir;
    _ = v.refs.fetchAdd(1, .monotonic);
    return .fromSlice(v.bytes, .{ .ptr = v, .release = Version.release });
}

pub fn delete(self: *MemoryBackend, io: Io, key: []const u8) anyerror!void {
    try self.mutex.lock(io);
    defer self.mutex.unlock(io);
    if ((self.lookup(key) orelse return error.FileNotFound).kind == .dir) return error.IsDir;
    const old = self.entries.fetchRemove(key) orelse return error.FileNotFound;
    self.a.free(old.key);
    Version.release(old.value.?);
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
        while (parent) |dir| : (parent = z.path.dirname(dir)) {
            if (db.entries.get(dir)) |entry| {
                if (entry != null) return error.NotDir;
                break;
            }
        }
        for (s.key, 0..) |c, i| if (c == '/' and !db.entries.contains(s.key[0..i])) {
            try db.addDir(s.key[0..i]);
        };
        if (db.lookup(s.key)) |meta| {
            if (meta.kind == .dir) return error.IsDir;
            if (s.exclusive) return error.PathAlreadyExists;
        }
        // Finish every fallible allocation before replacing a committed value.
        const v = try db.a.create(Version);
        errdefer db.a.destroy(v);
        const old = db.entries.getPtr(s.key);
        const new_key = if (old == null) try db.a.dupe(u8, s.key) else null;
        errdefer if (new_key) |key| db.a.free(key);
        if (old == null) try db.entries.ensureUnusedCapacity(db.a, 1);
        v.* = .{ .a = db.a, .bytes = try s.bytes.toOwnedSlice(db.a) };
        if (old) |slot| {
            Version.release(slot.*.?);
            slot.* = v;
        } else db.entries.putAssumeCapacity(new_key.?, v);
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
