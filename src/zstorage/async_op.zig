//! Operations own their input and result buffers. The backend and thread-safe
//! allocator must outlive the operation. Only the worker publishes a result.
const std = @import("std");
const z = @import("root.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub fn AsyncOp(comptime T: type) type {
    return struct {
        const Self = @This();
        pub const Result = union(enum) { pending, ready: T, failed: anyerror };
        const State = struct {
            a: Allocator,
            done: std.atomic.Value(bool) = .init(false),
            result: Result = .pending,

            fn run(s: *State, io: Io, b: z.Backend, key: []u8, arg: if (T == void) []u8 else z.ReadOptions) void {
                defer s.a.free(key);
                defer if (T == void) s.a.free(arg);
                const value = if (T == void) b.writeAtomic(io, s.a, key, arg) else b.readAll(io, s.a, key, arg);
                s.result = if (value) |v| .{ .ready = v } else |err| .{ .failed = err };
                s.done.store(true, .release);
            }
        };
        state: *State,
        future: Io.Future(void),

        fn start(io: Io, a: Allocator, b: z.Backend, key: []const u8, arg: if (T == void) []const u8 else z.ReadOptions) !Self {
            const s = try a.create(State);
            errdefer a.destroy(s);
            s.* = .{ .a = a };
            const name = try a.dupe(u8, key);
            errdefer a.free(name);
            const input = if (T == void) try a.dupe(u8, arg) else arg;
            return .{ .state = s, .future = io.async(State.run, .{ s, io, b, name, input }) };
        }

        /// Ready bytes are borrowed until deinit. Polling never joins the task.
        pub fn poll(self: *const Self) Result {
            if (!self.state.done.load(.acquire)) return .pending;
            return self.state.result;
        }

        pub fn cancel(self: *Self, io: Io) void {
            self.future.cancel(io);
        }

        pub fn deinit(self: *Self, io: Io) void {
            self.cancel(io);
            const s = self.state;
            if (T == []u8 and s.result == .ready) s.a.free(s.result.ready);
            s.a.destroy(s);
            self.* = undefined;
        }
    };
}

pub fn startReadAll(io: Io, a: Allocator, b: z.Backend, key: []const u8, opts: z.ReadOptions) !AsyncOp([]u8) {
    return AsyncOp([]u8).start(io, a, b, key, opts);
}

pub fn startWriteAtomic(io: Io, a: Allocator, b: z.Backend, key: []const u8, bytes: []const u8) !AsyncOp(void) {
    return AsyncOp(void).start(io, a, b, key, bytes);
}

test "async completion, error propagation and unobserved cancellation" {
    const t = std.testing;
    var m = z.MemoryBackend.init(t.allocator);
    defer m.deinit();
    const b = z.backend(&m);
    var w = try startWriteAtomic(t.io, t.allocator, b, "key", "value");
    defer w.deinit(t.io);
    w.future.await(t.io);
    try t.expect(w.poll() == .ready);
    var r = try startReadAll(t.io, t.allocator, b, "key", .{});
    defer r.deinit(t.io);
    while (r.poll() == .pending) std.atomic.spinLoopHint();
    try t.expectEqualStrings("value", r.poll().ready);
    var missing = try startReadAll(t.io, t.allocator, b, "gone", .{});
    defer missing.deinit(t.io);
    missing.future.await(t.io);
    try t.expectEqual(error.FileNotFound, missing.poll().failed);
    var canceled = try startReadAll(t.io, t.allocator, b, "key", .{});
    canceled.cancel(t.io);
    canceled.deinit(t.io);
}
