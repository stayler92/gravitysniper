const std = @import("std");
const Io = std.Io;

pub const ReadStream = struct {
    pub const Owner = struct {
        ptr: *anyopaque,
        release: *const fn (*anyopaque) void,
    };

    pos: u64 = 0,
    source: union(enum) {
        slice: struct { bytes: []const u8, owner: ?Owner = null },
        custom: struct {
            ptr: *anyopaque,
            read: *const fn (*anyopaque, Io, u64, []u8) anyerror!usize,
            seekable: bool,
            close: *const fn (*anyopaque, Io) void,
        },
    },

    pub fn fromSlice(bytes: []const u8, owner: ?Owner) ReadStream {
        return .{ .source = .{ .slice = .{ .bytes = bytes, .owner = owner } } };
    }

    pub fn deinit(self: *ReadStream, io: Io) void {
        switch (self.source) {
            .slice => |s| if (s.owner) |o| o.release(o.ptr),
            .custom => |s| s.close(s.ptr, io),
        }
        self.* = undefined;
    }

    /// Zero bytes signals EOF for a nonempty destination.
    pub fn readChunk(self: *ReadStream, io: Io, buf: []u8) !usize {
        if (buf.len == 0) return 0;
        const n = switch (self.source) {
            .slice => |s| blk: {
                if (self.pos >= s.bytes.len) return 0;
                const rest = s.bytes[@intCast(self.pos)..];
                const len = @min(buf.len, rest.len);
                @memcpy(buf[0..len], rest[0..len]);
                break :blk len;
            },
            .custom => |s| try s.read(s.ptr, io, self.pos, buf),
        };
        self.pos += n;
        return n;
    }

    pub fn getPos(self: *const ReadStream) !u64 {
        if (self.source == .custom and !self.source.custom.seekable) return error.NotSeekable;
        return self.pos;
    }

    pub fn seekTo(self: *ReadStream, pos: u64) !void {
        _ = try self.getPos();
        self.pos = pos;
    }

    /// The adapter borrows this stream. Discard buffered reads before seeking.
    pub fn reader(self: *ReadStream, io: Io, buf: []u8) Reader {
        return .{ .source = self, .io = io, .interface = .{ .vtable = &.{ .stream = Reader.stream }, .buffer = buf, .seek = 0, .end = 0 } };
    }

    pub const Reader = struct {
        source: *ReadStream,
        io: Io,
        interface: Io.Reader,
        err: ?anyerror = null,

        fn stream(r: *Io.Reader, w: *Io.Writer, limit: Io.Limit) Io.Reader.StreamError!usize {
            const self: *Reader = @fieldParentPtr("interface", r);
            if (limit == .nothing) return 0;
            // Unbuffered writers have no writable slice to borrow.
            var scratch: [1024]u8 = undefined;
            const dst = limit.slice(if (w.buffer.len == 0) &scratch else try w.writableSliceGreedy(1));
            const n = self.source.readChunk(self.io, dst) catch |err| {
                self.err = err;
                return error.ReadFailed;
            };
            if (n == 0) return error.EndOfStream;
            if (w.buffer.len == 0) try w.writeAll(dst[0..n]) else w.advance(n);
            return n;
        }
    };
};

/// Always defer deinit, including on failed writes and commits.
pub const WriteStream = struct {
    ptr: ?*anyopaque,
    write: *const fn (*anyopaque, Io, []const u8) anyerror!void,
    publish: *const fn (*anyopaque, Io) anyerror!void,
    close: *const fn (*anyopaque, Io) void,

    pub fn writeChunk(self: *WriteStream, io: Io, bytes: []const u8) !void {
        try self.write(self.ptr orelse return error.Closed, io, bytes);
    }

    pub fn commit(self: *WriteStream, io: Io) !void {
        try self.publish(self.ptr orelse return error.Closed, io);
        self.deinit(io);
    }

    pub fn abort(self: *WriteStream, io: Io) void {
        self.deinit(io);
    }

    pub fn deinit(self: *WriteStream, io: Io) void {
        if (self.ptr) |p| self.close(p, io);
        self.ptr = null;
    }

    /// Flush the borrowed adapter's interface before committing the stream.
    pub fn writer(self: *WriteStream, io: Io, buf: []u8) Writer {
        return .{ .dest = self, .io = io, .interface = .{ .vtable = &.{ .drain = Writer.drain }, .buffer = buf } };
    }

    pub const Writer = struct {
        dest: *WriteStream,
        io: Io,
        interface: Io.Writer,
        err: ?anyerror = null,

        fn send(self: *Writer, bytes: []const u8) Io.Writer.Error!void {
            if (bytes.len == 0) return;
            self.dest.writeChunk(self.io, bytes) catch |err| {
                self.err = err;
                return error.WriteFailed;
            };
        }

        fn drain(w: *Io.Writer, data: []const []const u8, splat: usize) Io.Writer.Error!usize {
            const self: *Writer = @fieldParentPtr("interface", w);
            try self.send(w.buffered());
            w.end = 0;
            for (data[0 .. data.len - 1]) |part| try self.send(part);
            for (0..splat) |_| try self.send(data[data.len - 1]);
            return Io.Writer.countSplat(data, splat);
        }
    };
};

test "buffered reads span refills and stream to an unbuffered writer" {
    const t = std.testing;
    const z = @import("root.zig");
    var m = z.MemoryBackend.init(t.allocator);
    defer m.deinit();
    const b = z.backend(&m);
    var bytes: [8192]u8 = undefined;
    for (&bytes, 0..) |*byte, i| byte.* = @truncate(i);
    var r = ReadStream.fromSlice(&bytes, null);
    defer r.deinit(t.io);
    var w = try b.openWrite(t.io, t.allocator, "large", .{});
    defer w.deinit(t.io);
    var buf: [7]u8 = undefined;
    var input = r.reader(t.io, &buf);
    var output = w.writer(t.io, &.{});
    for (bytes[0..25]) |byte| try t.expectEqual(byte, try input.interface.takeByte());
    try t.expectEqual(bytes.len - 25, try input.interface.streamRemaining(&output.interface));
    try output.interface.flush();
    try w.commit(t.io);
    const saved = try b.readAll(t.io, t.allocator, "large", .{});
    defer t.allocator.free(saved);
    try t.expectEqualStrings(bytes[25..], saved);
}
