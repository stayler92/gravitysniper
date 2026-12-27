//! A trusted mount root. Resolve virtual path segments one handle at a
//! time so a link inside the mount cannot redirect an operation.
const core = @import("backend.zig");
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

fn directory(self: *FsBackend, io: Io, key: []const u8, create: bool, iterate: bool) !Io.Dir {
    if (!z.path.isCanonical(key)) return error.InvalidPath;
    if (create) try self.baseDir().createDirPath(io, self.root);
    const options: Io.Dir.OpenOptions = .{ .follow_symlinks = false, .iterate = iterate };
    var dir = try self.baseDir().openDir(io, self.root, options);
    errdefer dir.close(io);
    var parts = std.mem.tokenizeScalar(u8, key, '/');
    while (parts.next()) |part| {
        if (create) dir.createDir(io, part, .default_dir) catch |err| if (err != error.PathAlreadyExists) return err;
        const next = try dir.openDir(io, part, options);
        dir.close(io);
        dir = next;
    }
    return dir;
}
fn parentDir(self: *FsBackend, io: Io, key: []const u8, create: bool) !Io.Dir {
    try core.checkKey(key);
    return self.directory(io, z.path.dirname(key) orelse "", create, false);
}
fn checkedStat(dir: Io.Dir, io: Io, name: []const u8) !Io.File.Stat {
    const s = try dir.statFile(io, name, .{ .follow_symlinks = false });
    if (s.kind != .directory and s.kind != .file) return error.UnsafeEntry;
    return s;
}

pub fn createDir(self: *FsBackend, io: Io, key: []const u8) anyerror!void {
    const dir = try self.parentDir(io, key, false);
    defer dir.close(io);
    try dir.createDir(io, z.path.basename(key), .default_dir);
}
pub fn rename(self: *FsBackend, io: Io, key: []const u8, dest: []const u8) anyerror!void {
    try core.checkMove(key, dest);
    const from = try self.parentDir(io, key, false);
    defer from.close(io);
    const to = try self.parentDir(io, dest, false);
    defer to.close(io);
    const name = z.path.basename(key);
    _ = try checkedStat(from, io, name);
    try from.renamePreserve(name, to, z.path.basename(dest), io);
}
pub fn deleteDir(self: *FsBackend, io: Io, key: []const u8, mode: z.Removal) anyerror!void {
    const dir = try self.parentDir(io, key, false);
    defer dir.close(io);
    const name = z.path.basename(key);
    if ((try checkedStat(dir, io, name)).kind != .directory) return error.NotDir;
    switch (mode) {
        .empty_only => try dir.deleteDir(io, name),
        .recursive => try dir.deleteTree(io, name),
    }
}

fn meta(s: Io.File.Stat) z.EntryMeta {
    const dir = s.kind == .directory;
    return .{ .kind = if (dir) .dir else .file, .size = if (dir) 0 else s.size, .mtime_ns = s.mtime.nanoseconds };
}

pub fn stat(self: *FsBackend, io: Io, key: []const u8) anyerror!?z.EntryMeta {
    if (!z.path.isCanonical(key)) return error.InvalidPath;
    const dir = self.directory(io, z.path.dirname(key) orelse "", false, false) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    defer dir.close(io);
    const s = checkedStat(dir, io, if (key.len == 0) "." else z.path.basename(key)) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    return meta(s);
}

pub fn delete(self: *FsBackend, io: Io, key: []const u8) anyerror!void {
    const dir = try self.parentDir(io, key, false);
    defer dir.close(io);
    const name = z.path.basename(key);
    _ = try checkedStat(dir, io, name);
    try dir.deleteFile(io, name);
}

pub fn list(self: *FsBackend, io: Io, a: Allocator, prefix: []const u8, opts: z.ListOptions) anyerror![]z.ListEntry {
    if (!z.path.isCanonical(prefix)) return error.InvalidPath;
    var out: @import("backend.zig").Listing = .{ .a = a };
    defer out.deinit();
    if (opts.depth() == 0) return out.finish();
    const Folder = struct { key: []const u8, depth: u32 };
    var pending: std.ArrayList(Folder) = .empty;
    defer pending.deinit(a);
    try pending.append(a, .{ .key = prefix, .depth = 1 });
    while (pending.pop()) |folder| {
        const dir = self.directory(io, folder.key, false, true) catch |err| {
            if (err == error.FileNotFound and folder.depth == 1) return out.finish();
            return err;
        };
        defer dir.close(io);
        var it = dir.iterate();
        while (try it.next(io)) |entry| {
            if (entry.kind != .file and entry.kind != .directory) continue;
            if (!z.path.isCanonical(entry.name)) return error.InvalidPath;
            const key = try z.path.joinKey(a, folder.key, entry.name);
            defer a.free(key);
            const s = try checkedStat(dir, io, entry.name);
            try out.add(key, meta(s));
            if (s.kind == .directory and folder.depth < opts.depth()) try pending.append(a, .{ .key = out.entries.getKey(key).?, .depth = folder.depth + 1 });
        }
    }
    return out.finish();
}

pub fn openRead(self: *FsBackend, io: Io, a: Allocator, key: []const u8) anyerror!z.ReadStream {
    const dir = try self.parentDir(io, key, false);
    defer dir.close(io);
    const state = try a.create(Read);
    errdefer a.destroy(state);
    state.* = .{ .a = a, .file = try dir.openFile(io, z.path.basename(key), .{ .allow_directory = false, .follow_symlinks = false }) };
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
    const dir = try self.parentDir(io, key, true);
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

test "shared directory lifecycle, no-clobber subtree move and retained reader" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var disk: FsBackend = .{ .dir = tmp.dir };
    var mem = z.MemoryBackend.init(t.allocator);
    defer mem.deinit();
    for ([_]z.Backend{ z.backend(&disk), z.backend(&mem) }) |b| {
        try t.expectError(error.InvalidPath, b.createDir(t.io, ""));
        try t.expectError(error.InvalidPath, b.deleteDir(t.io, "..", .recursive));
        try t.expectError(error.FileNotFound, b.createDir(t.io, "missing/dir"));
        try b.createDir(t.io, "a");
        try t.expectError(error.PathAlreadyExists, b.createDir(t.io, "a"));
        try b.createDir(t.io, "a/empty");
        try b.writeAtomic(t.io, t.allocator, "a/sub/file", "ok");
        try b.writeAtomic(t.io, t.allocator, "ab", "sibling");
        var r = try b.openRead(t.io, t.allocator, "a/sub/file");
        defer r.deinit(t.io);
        try t.expectError(error.InvalidPath, b.rename(t.io, "a", "a/sub/new"));
        try t.expectError(error.PathAlreadyExists, b.rename(t.io, "a/sub/file", "ab"));
        try t.expectError(error.FileNotFound, b.rename(t.io, "a", "missing/a"));
        try t.expectError(error.DirNotEmpty, b.deleteDir(t.io, "a", .empty_only));
        try b.rename(t.io, "a", "moved");
        try t.expect(!try b.exists(t.io, "a"));
        try t.expectEqual(.dir, (try b.stat(t.io, "moved/empty")).?.kind);
        const rows = try b.list(t.io, t.allocator, "", .{ .recursive = true, .max_depth = 2 });
        defer z.freeList(t.allocator, rows);
        try t.expectEqual(4, rows.len);
        try b.rename(t.io, "moved/sub/file", "moved/file");
        try b.delete(t.io, "moved/file");
        const dirs = try b.list(t.io, t.allocator, "moved", .{});
        defer z.freeList(t.allocator, dirs);
        try t.expectEqual(2, dirs.len);
        try b.deleteDir(t.io, "moved/sub", .empty_only);
        try b.deleteDir(t.io, "moved", .recursive);
        try t.expect(!try b.exists(t.io, "moved/empty") and try b.exists(t.io, "ab"));
        var buf: [2]u8 = undefined;
        try t.expectEqual(2, try r.readChunk(t.io, &buf));
        try t.expectEqualStrings("ok", &buf);
    }
}

test "link ancestors cannot redirect reads, writes, moves or deletion" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(t.io, "mount", .default_dir);
    try tmp.dir.createDir(t.io, "outside", .default_dir);
    try tmp.dir.symLink(t.io, "../outside", "mount/link", .{ .is_directory = true });
    var disk: FsBackend = .{ .dir = tmp.dir, .root = "mount" };
    const b = z.backend(&disk);
    try b.createDir(t.io, "ok");
    if (b.rename(t.io, "ok", "link/moved")) return error.FollowedLink else |_| {}
    if (b.createDir(t.io, "link/child")) return error.FollowedLink else |_| {}
    if (b.deleteDir(t.io, "link", .recursive)) return error.FollowedLink else |_| {}
    if (b.writeAtomic(t.io, t.allocator, "link/target", "bad")) return error.FollowedLink else |_| {}
    try t.expect(try b.exists(t.io, "ok"));
    const out = try tmp.dir.openDir(t.io, "outside", .{ .iterate = true });
    defer out.close(t.io);
    var it = out.iterate();
    try t.expect(try it.next(t.io) == null);
}
