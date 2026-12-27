//! Borrowed immutable table. Both the table and its bytes outlive all readers.
const std = @import("std");
const z = @import("root.zig");
const core = @import("backend.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const EmbedBackend = @This();

pub const capabilities: z.BackendCapabilities = .{ .seekable = true, .listable = true };
pub const File = struct { key: []const u8, bytes: []const u8 };
files: []const File,

pub fn init(comptime files: []const File) EmbedBackend {
    comptime {
        for (files, 0..) |file, i| {
            if (file.key.len == 0 or !z.path.isCanonical(file.key)) @compileError("invalid embedded key: " ++ file.key);
            for (files[0..i]) |prev| {
                if (std.mem.eql(u8, prev.key, file.key) or core.childOf(prev.key, file.key) or core.childOf(file.key, prev.key)) @compileError("conflicting embedded keys: " ++ file.key);
            }
        }
    }
    return .{ .files = files };
}

pub fn stat(self: *EmbedBackend, _: Io, key: []const u8) anyerror!?z.EntryMeta {
    if (key.len == 0) return .{ .kind = .dir };
    for (self.files) |file| {
        if (std.mem.eql(u8, file.key, key)) return .{ .kind = .file, .size = file.bytes.len };
        if (core.childOf(key, file.key)) return .{ .kind = .dir };
    }
    return null;
}
pub fn openRead(self: *EmbedBackend, io: Io, _: Allocator, key: []const u8) anyerror!z.ReadStream {
    for (self.files) |file| if (std.mem.eql(u8, file.key, key)) return .fromSlice(file.bytes, null);
    return if (try self.stat(io, key) != null) error.IsDir else error.FileNotFound;
}
pub fn openWrite(_: *EmbedBackend, _: Io, _: Allocator, _: []const u8, _: z.WriteOptions) anyerror!z.WriteStream {
    return error.ReadOnly;
}
pub fn createDir(_: *EmbedBackend, _: Io, _: []const u8) anyerror!void {
    return error.ReadOnly;
}
pub fn rename(_: *EmbedBackend, _: Io, _: []const u8, _: []const u8) anyerror!void {
    return error.ReadOnly;
}
pub fn deleteDir(_: *EmbedBackend, _: Io, _: []const u8, _: z.Removal) anyerror!void {
    return error.ReadOnly;
}
pub fn delete(_: *EmbedBackend, _: Io, _: []const u8) anyerror!void {
    return error.ReadOnly;
}
pub fn list(self: *EmbedBackend, _: Io, a: Allocator, prefix: []const u8, opts: z.ListOptions) anyerror![]z.ListEntry {
    var out: core.Listing = .{ .a = a };
    defer out.deinit();
    for (self.files) |file| try out.addFile(prefix, opts, file.key, file.bytes.len);
    return out.finish();
}

test "embedded files borrow static data and expose implicit directories" {
    const t = std.testing;
    var store = init(&.{.{ .key = "a/b/c", .bytes = @embedFile("root.zig") }});
    const b = z.backend(&store);
    var stream = try b.openRead(t.io, t.failing_allocator, "a/b/c");
    defer stream.deinit(t.io);
    try stream.seekTo(2);
    var buf: [1]u8 = undefined;
    try t.expectEqual(1, try stream.readChunk(t.io, &buf));
    try t.expectEqual('!', buf[0]);
    try t.expectEqual(.dir, (try b.stat(t.io, "a")).?.kind);
    const files = try b.list(t.io, t.allocator, "./a/", .{ .recursive = true, .max_depth = 1 });
    defer z.freeList(t.allocator, files);
    try t.expectEqual(1, files.len);
    try t.expectEqualStrings("a/b", files[0].key);
    try t.expectError(error.ReadOnly, b.writeAtomic(t.io, t.allocator, "x", "y"));
    try t.expectError(error.ReadOnly, b.delete(t.io, "a/b/c"));
}
