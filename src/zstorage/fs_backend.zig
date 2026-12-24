//! A trusted host directory containing mount-relative keys. Like std.Io.Dir,
//! this follows host symlinks and is not a sandbox for untrusted disk trees.
const std = @import("std");
const z = @import("root.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const FsBackend = @This();

pub const capabilities: z.BackendCapabilities = .{ .writable = true, .atomic_write = true, .seekable = true, .listable = true };
/// Borrowed host path (relative or absolute).
root: []const u8 = ".",
dir: ?Io.Dir = null,

fn baseDir(self: *FsBackend) Io.Dir {
    return self.dir orelse .cwd();
}

fn openRoot(self: *FsBackend, io: Io) !Io.Dir {
    return self.baseDir().openDir(io, self.root, .{});
}

fn meta(s: Io.File.Stat) z.EntryMeta {
    const dir = s.kind == .directory;
    return .{ .kind = if (dir) .dir else .file, .size = if (dir) 0 else s.size, .mtime_ns = s.mtime.nanoseconds };
}

pub fn stat(self: *FsBackend, io: Io, key: []const u8) anyerror!?z.EntryMeta {
    if (!z.path.isCanonical(key)) return error.InvalidPath;
    const dir = self.openRoot(io) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    defer dir.close(io);
    const s = dir.statFile(io, if (key.len == 0) "." else key, .{}) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    return meta(s);
}

pub fn delete(self: *FsBackend, io: Io, key: []const u8) anyerror!void {
    if (!z.path.isCanonical(key)) return error.InvalidPath;
    const dir = try self.openRoot(io);
    defer dir.close(io);
    try dir.deleteFile(io, key);
}

pub fn list(self: *FsBackend, io: Io, a: Allocator, prefix: []const u8, opts: z.ListOptions) anyerror![]z.ListEntry {
    if (!z.path.isCanonical(prefix)) return error.InvalidPath;
    var out: @import("backend.zig").Listing = .{ .a = a };
    defer out.deinit();
    if (opts.depth() == 0) return out.finish();
    const base = try std.fs.path.join(a, &.{ self.root, prefix });
    defer a.free(base);
    const dir = self.baseDir().openDir(io, base, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return out.finish(),
        else => return err,
    };
    defer dir.close(io);
    var walk = try dir.walkSelectively(a);
    defer {
        while (walk.stack.items.len > 1) walk.leave(io);
        walk.deinit();
    }
    while (try walk.next(io)) |entry| {
        if (entry.kind != .file and entry.kind != .directory) continue;
        if (!z.path.isCanonical(entry.basename)) continue;
        const key = try z.path.joinKey(a, prefix, entry.path);
        defer a.free(key);
        const s = entry.dir.statFile(io, entry.basename, .{}) catch |err| switch (err) {
            error.FileNotFound => continue,
            else => return err,
        };
        try out.add(key, meta(s));
        if (entry.kind == .directory and entry.depth() < opts.depth()) try walk.enter(io, entry);
    }
    return out.finish();
}

pub fn openRead(self: *FsBackend, io: Io, a: Allocator, key: []const u8) anyerror!z.ReadStream {
    if (!z.path.isCanonical(key)) return error.InvalidPath;
    const dir = try self.openRoot(io);
    defer dir.close(io);
    const state = try a.create(Read);
    errdefer a.destroy(state);
    state.* = .{ .a = a, .file = try dir.openFile(io, key, .{ .allow_directory = false }) };
    return .{ .source = .{ .custom = .{ .ptr = state, .read = Read.read, .seekable = true, .close = Read.close } } };
}

const Read = struct {
    a: Allocator,
    file: Io.File,
    fn read(p: *anyopaque, io: Io, pos: u64, buf: []u8) anyerror!usize {
        const s: *Read = @ptrCast(@alignCast(p));
        return s.file.readPositional(io, &.{buf}, pos);
    }
    fn close(p: *anyopaque, io: Io) void {
        const s: *Read = @ptrCast(@alignCast(p));
        s.file.close(io);
        s.a.destroy(s);
    }
};

pub fn openWrite(self: *FsBackend, io: Io, a: Allocator, key: []const u8, opts: z.WriteOptions) anyerror!z.WriteStream {
    if (!z.path.isCanonical(key)) return error.InvalidPath;
    const parent = try std.fs.path.join(a, &.{ self.root, z.path.dirname(key) orelse "" });
    defer a.free(parent);
    const dir = try self.baseDir().createDirPathOpen(io, parent, .{});
    errdefer dir.close(io);
    const dest = try a.dupe(u8, z.path.basename(key));
    errdefer a.free(dest);
    const s = try a.create(Write);
    errdefer a.destroy(s);
    // Exclusive creation handles simultaneous writers and leftovers after a crash.
    var id: u64 = undefined;
    io.random(std.mem.asBytes(&id));
    var tmp: [30]u8 = undefined;
    _ = std.fmt.bufPrint(&tmp, ".zstorage-{x:0>16}.tmp", .{id}) catch unreachable;
    const file = try dir.createFile(io, &tmp, .{ .exclusive = true });
    s.* = .{ .a = a, .file = file, .dir = dir, .tmp = tmp, .dest = dest, .exclusive = opts.exclusive };
    return .{ .ptr = s, .write = Write.write, .publish = Write.publish, .close = Write.close };
}

const Write = struct {
    a: Allocator,
    file: ?Io.File,
    dir: Io.Dir,
    tmp: [30]u8,
    dest: []u8,
    exclusive: bool,
    committed: bool = false,

    fn write(p: *anyopaque, io: Io, bytes: []const u8) anyerror!void {
        const s: *Write = @ptrCast(@alignCast(p));
        const file = s.file orelse return error.Closed;
        try file.writeStreamingAll(io, bytes);
    }
    fn publish(p: *anyopaque, io: Io) anyerror!void {
        const s: *Write = @ptrCast(@alignCast(p));
        const file = s.file orelse return error.Closed;
        try file.sync(io);
        file.close(io);
        s.file = null;
        if (s.exclusive) try s.dir.renamePreserve(&s.tmp, s.dir, s.dest, io) else try s.dir.rename(&s.tmp, s.dir, s.dest, io);
        s.committed = true;
    }
    fn close(p: *anyopaque, io: Io) void {
        const s: *Write = @ptrCast(@alignCast(p));
        if (s.file) |file| file.close(io);
        if (!s.committed) {
            const protection = io.swapCancelProtection(.blocked);
            defer _ = io.swapCancelProtection(protection);
            s.dir.deleteFile(io, &s.tmp) catch {};
        }
        s.dir.close(io);
        s.a.free(s.dest);
        s.a.destroy(s);
    }
};

test "disk, memory and embedded backend parity, commit and rollback" {
    const t = std.testing;
    const a = t.allocator;
    const io = t.io;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var disk: FsBackend = .{ .dir = tmp.dir, .root = "new" };
    var mem = z.MemoryBackend.init(a);
    defer mem.deinit();
    const key = "nested/deep/save.dat";
    var embed = z.EmbedBackend.init(&.{.{ .key = key, .bytes = "data" }});
    const real = try tmp.dir.realPathFileAlloc(io, ".", a);
    defer a.free(real);
    var abs: FsBackend = .{ .root = real };
    for ([_]z.Backend{ z.backend(&disk), z.backend(&mem) }) |b| {
        try b.writeAtomic(io, a, key, "old");
        var w = try b.openWrite(io, a, key, .{});
        defer w.deinit(io);
        try w.writeChunk(io, "da");
        var w2 = try b.openWrite(io, a, key, .{});
        defer w2.deinit(io);
        try w2.writeChunk(io, "oops");
        w2.abort(io);
        try t.expectEqual(3, (try b.stat(io, key)).?.size);
        try w.writeChunk(io, "ta");
        try w.commit(io);
        var fail = try b.openWrite(io, a, key, .{ .exclusive = true });
        defer fail.deinit(io);
        try t.expectError(error.PathAlreadyExists, fail.commit(io));
    }
    try t.expect(try z.backend(&abs).exists(io, "new/" ++ key));
    try z.backend(&abs).writeAtomic(io, a, "new/root.txt", "root");
    try t.expect(try z.backend(&disk).exists(io, "root.txt"));
    try t.expectError(error.InvalidPath, z.backend(&disk).writeAtomic(io, a, "../escape", "bad"));
    try t.expect(!try z.backend(&abs).exists(io, "escape"));
    for ([_]z.Backend{ z.backend(&disk), z.backend(&mem), z.backend(&embed) }) |b| {
        const items = try b.list(io, a, ".\\nested", .{ .recursive = true });
        defer z.freeList(a, items);
        try t.expectEqual(2, items.len);
        try t.expectEqualStrings(key, items[1].key);
        try t.expectEqual(4, items[1].meta.size);
        try t.expectEqual(.dir, items[0].meta.kind);
        var r = try b.openRead(io, a, key);
        defer r.deinit(io);
        try r.seekTo(2);
        var buf: [3]u8 = undefined;
        try t.expectEqual(2, try r.readChunk(io, &buf));
        try t.expectEqualStrings("ta", buf[0..2]);
        const bytes = try b.readAll(io, a, key, .{});
        defer a.free(bytes);
        try t.expectEqualStrings("data", bytes);
        if (b.capabilities().writable) {
            try b.delete(io, key);
            try t.expect(!try b.exists(io, key));
        }
    }
}
