//! Register layers from lowest to highest priority before sharing handles.
const std = @import("std");
const z = @import("root.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Vfs = @This();
pub const Access = enum { read_only, read_write };

a: Allocator,
mounts: std.StringHashMapUnmanaged(*Stack) = .empty,

pub fn init(a: Allocator) Vfs {
    return .{ .a = a };
}

pub fn deinit(self: *Vfs) void {
    var it = self.mounts.iterator();
    while (it.next()) |item| {
        self.a.free(item.key_ptr.*);
        const stack = item.value_ptr.*;
        stack.layers.deinit(self.a);
        self.a.destroy(stack);
    }
    self.mounts.deinit(self.a);
}

pub fn mount(self: *Vfs, name: []const u8, b: z.Backend, access: Access) !void {
    if (access == .read_write and !b.capabilities().writable) return error.ReadOnly;
    const layer: Layer = .{ .b = b, .access = access };
    if (self.mounts.get(name)) |stack| return stack.layers.insert(self.a, 0, layer);
    const key = try self.a.dupe(u8, name);
    errdefer self.a.free(key);
    const stack = try self.a.create(Stack);
    errdefer self.a.destroy(stack);
    stack.* = .{};
    try stack.layers.append(self.a, layer);
    errdefer stack.layers.deinit(self.a);
    try self.mounts.put(self.a, key, stack);
}

pub fn mountBackend(self: *const Vfs, name: []const u8) !z.Backend {
    return z.backend(self.mounts.get(name) orelse return error.UnknownMount);
}

pub fn rename(self: *const Vfs, io: Io, src: []const u8, key: []const u8, dest: []const u8, target: []const u8) !void {
    const from = try self.mountBackend(src);
    const to = try self.mountBackend(dest);
    if (!from.capabilities().writable or !to.capabilities().writable) return error.ReadOnly;
    if (!std.mem.eql(u8, src, dest)) return error.CrossMount;
    try from.rename(io, key, target);
}
const Layer = struct { b: z.Backend, access: Access };
const Stack = struct {
    layers: std.ArrayList(Layer) = .empty,
    pub const capabilities: z.BackendCapabilities = .{ .writable = true, .atomic_write = true, .seekable = true, .listable = true };

    pub fn effectiveCapabilities(self: *Stack) z.BackendCapabilities {
        var caps = capabilities;
        caps.writable = false;
        caps.atomic_write = false;
        for (self.layers.items) |l| {
            const c = l.b.capabilities();
            caps.seekable = caps.seekable and c.seekable;
            caps.listable = caps.listable and c.listable;
            if (!caps.writable and l.access == .read_write) {
                caps.writable = true;
                caps.atomic_write = c.atomic_write;
            }
        }
        return caps;
    }

    fn writable(self: *Stack) !z.Backend {
        for (self.layers.items) |l| if (l.access == .read_write) return l.b;
        return error.ReadOnly;
    }
    pub fn openWrite(self: *Stack, io: Io, a: Allocator, k: []const u8, o: z.WriteOptions) anyerror!z.WriteStream {
        return (try self.writable()).openWrite(io, a, k, o);
    }
    pub fn createDir(self: *Stack, io: Io, k: []const u8) anyerror!void {
        if (try self.stat(io, k) != null) return error.PathAlreadyExists;
        try (try self.writable()).createDir(io, k);
    }
    pub fn rename(self: *Stack, io: Io, k: []const u8, dest: []const u8) anyerror!void {
        if (try self.stat(io, dest) != null) return error.PathAlreadyExists;
        try (try self.writable()).rename(io, k, dest);
    }
    pub fn deleteDir(self: *Stack, io: Io, k: []const u8, mode: z.Removal) anyerror!void {
        try (try self.writable()).deleteDir(io, k, mode);
    }
    pub fn delete(self: *Stack, io: Io, k: []const u8) anyerror!void {
        try (try self.writable()).delete(io, k);
    }
    pub fn stat(self: *Stack, io: Io, k: []const u8) anyerror!?z.EntryMeta {
        for (self.layers.items) |l| if (try l.b.stat(io, k)) |m| return m;
        return null;
    }
    pub fn openRead(self: *Stack, io: Io, a: Allocator, k: []const u8) anyerror!z.ReadStream {
        for (self.layers.items) |l| {
            return l.b.openRead(io, a, k) catch |err| switch (err) {
                error.FileNotFound => continue,
                else => return err,
            };
        }
        return error.FileNotFound;
    }
    pub fn list(self: *Stack, io: Io, a: Allocator, k: []const u8, o: z.ListOptions) anyerror![]z.ListEntry {
        var out: @import("backend.zig").Listing = .{ .a = a };
        defer out.deinit();
        for (self.layers.items) |l| {
            const items = l.b.list(io, a, k, o) catch |err| switch (err) {
                error.FileNotFound => continue,
                else => return err,
            };
            defer z.freeList(a, items);
            for (items) |e| try out.add(e.key, e.meta);
        }
        return out.finish();
    }
};

test "overlay precedence, fallthrough, merged metadata and writable routing" {
    const t = std.testing;
    const a = t.allocator;
    const io = t.io;
    var base = z.EmbedBackend.init(&.{ .{ .key = "a", .bytes = "shipped" }, .{ .key = "b", .bytes = "font" } });
    var dev = z.MemoryBackend.init(a);
    defer dev.deinit();
    var fs = init(a);
    defer fs.deinit();
    try fs.mount("assets", z.backend(&base), .read_only);
    const b = try fs.mountBackend("assets");
    try t.expect(!b.capabilities().writable);
    try t.expectError(error.ReadOnly, b.delete(io, "a"));
    try t.expectError(error.ReadOnly, b.writeAtomic(io, a, "a", "dev"));
    try fs.mount("assets", z.backend(&dev), .read_write);
    try b.writeAtomic(io, a, "a", "dev");
    try b.writeAtomic(io, a, "c", "new");
    const bytes = try b.readAll(io, a, "a", .{});
    defer a.free(bytes);
    try t.expectEqualStrings("dev", bytes);
    try t.expect(try b.exists(io, "b"));
    const items = try b.list(io, a, "", .{});
    defer z.freeList(a, items);
    try t.expectEqual(3, items.len);
    try t.expectEqual(3, items[0].meta.size);
    try fs.mount("assets", z.backend(&base), .read_only);
    try b.delete(io, "a");
    try t.expect(!try z.backend(&dev).exists(io, "a"));
    try t.expectEqual(7, (try b.stat(io, "a")).?.size);
}
