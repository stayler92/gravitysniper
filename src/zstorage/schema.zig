const std = @import("std");
const z = @import("root.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub fn Schema(comptime mounts: anytype) type {
    return struct {
        const Self = @This();
        pub const Mount = std.meta.FieldEnum(@TypeOf(mounts));
        vfs: *z.Vfs,

        pub fn access(comptime tag: Mount) z.Vfs.Access {
            return @field(mounts, @tagName(tag));
        }
        fn checkWrite(comptime tag: Mount) void {
            if (comptime access(tag) == .read_only) @compileError("cannot write to read-only mount " ++ @tagName(tag));
        }
        pub fn mount(self: Self, comptime tag: Mount, b: z.Backend, comptime mode: z.Vfs.Access) !void {
            if (mode == .read_write) checkWrite(tag);
            try self.vfs.mount(@tagName(tag), b, mode);
        }
        pub fn mountBackend(self: Self, tag: Mount) !z.Backend {
            return self.vfs.mountBackend(@tagName(tag));
        }
        pub fn stat(self: Self, io: Io, tag: Mount, key: []const u8) !?z.EntryMeta {
            return (try self.mountBackend(tag)).stat(io, key);
        }
        pub fn exists(self: Self, io: Io, tag: Mount, key: []const u8) !bool {
            return (try self.mountBackend(tag)).exists(io, key);
        }
        pub fn list(self: Self, io: Io, a: Allocator, tag: Mount, key: []const u8, opts: z.ListOptions) ![]z.ListEntry {
            return (try self.mountBackend(tag)).list(io, a, key, opts);
        }
        pub fn openRead(self: Self, io: Io, a: Allocator, tag: Mount, key: []const u8) !z.ReadStream {
            return (try self.mountBackend(tag)).openRead(io, a, key);
        }
        pub fn readAll(self: Self, io: Io, a: Allocator, tag: Mount, key: []const u8, opts: z.ReadOptions) ![]u8 {
            return (try self.mountBackend(tag)).readAll(io, a, key, opts);
        }
        pub fn readAllZ(self: Self, io: Io, a: Allocator, tag: Mount, key: []const u8, opts: z.ReadOptions) ![:0]u8 {
            return (try self.mountBackend(tag)).readAllZ(io, a, key, opts);
        }
        pub fn openWrite(self: Self, io: Io, a: Allocator, comptime tag: Mount, key: []const u8, opts: z.WriteOptions) !z.WriteStream {
            checkWrite(tag);
            return (try self.mountBackend(tag)).openWrite(io, a, key, opts);
        }
        pub fn writeAtomic(self: Self, io: Io, a: Allocator, comptime tag: Mount, key: []const u8, bytes: []const u8) !void {
            checkWrite(tag);
            try (try self.mountBackend(tag)).writeAtomic(io, a, key, bytes);
        }
        pub fn copy(self: Self, io: Io, a: Allocator, src: Mount, key: []const u8, comptime dest: Mount, target: []const u8) !void {
            checkWrite(dest);
            try (try self.mountBackend(src)).copy(io, a, key, try self.mountBackend(dest), target);
        }
        pub fn delete(self: Self, io: Io, comptime tag: Mount, key: []const u8) !void {
            checkWrite(tag);
            try (try self.mountBackend(tag)).delete(io, key);
        }
    };
}

test "typed writable overlay and read-only view" {
    const t = std.testing;
    const S = Schema(.{ .assets = .read_only, .save = .read_write });
    var fs = z.Vfs.init(t.allocator);
    defer fs.deinit();
    var mem = z.MemoryBackend.init(t.allocator);
    defer mem.deinit();
    var base = z.EmbedBackend.init(&.{.{ .key = "x", .bytes = "base" }});
    const view: S = .{ .vfs = &fs };
    try view.mount(.assets, z.backend(&base), .read_only);
    try view.mount(.save, z.backend(&base), .read_only);
    try view.mount(.save, z.backend(&mem), .read_write);
    try view.copy(t.io, t.allocator, .assets, "x", .save, "copy");
    try t.expect(try view.exists(t.io, .save, "copy"));
    try view.writeAtomic(t.io, t.allocator, .save, "x", "new");
    try t.expectEqual(3, (try view.stat(t.io, .save, "x")).?.size);
    try view.delete(t.io, .save, "x");
    const bytes = try view.readAll(t.io, t.allocator, .assets, "x", .{});
    defer t.allocator.free(bytes);
    try t.expectEqualStrings("base", bytes);
    try t.expectEqual(4, (try view.stat(t.io, .save, "x")).?.size);
}
