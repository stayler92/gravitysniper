//! Background solvability worker (`AsyncSolver`) for the Level Editor.
//!
//! Executes `course.findWinningShot` on a lazily-spawned worker thread against a
//! value copy of `types.HoleSpec` (zero shared mutable ECS/editor state), supporting
//! cooperative cancellation, live progress reporting, generation-guarded completion,
//! and deterministic thread teardown on `deinit`.
const std = @import("std");
const gravity_sniper = @import("gravity_sniper");

const types = gravity_sniper.types;
const course = gravity_sniper.course;

pub const SolveCompletion = struct {
    revision: u64,
    winning_shot: ?course.WinningShot,
};

const Job = struct {
    id: u64,
    revision: u64,
    hole: types.HoleSpec,
    gravity: types.GravityParams,
};

const WorkerState = struct {
    io: std.Io,
    mutex: std.Io.Mutex = .init,
    cond: std.Io.Condition = .init,
    done_cond: std.Io.Condition = .init,

    next_job_id: u64 = 1,
    active_job_id: u64 = 0,
    job_active: bool = false,
    stop_requested: bool = false,
    pending: ?Job = null,
    completed: ?SolveCompletion = null,

    // Atomic mirrors readable lock-free from `EditorHost.buildUiView()` (*const self).
    running_atomic: std.atomic.Value(bool) = .init(false),
    cancel_requested: std.atomic.Value(bool) = .init(false),
    evaluated: std.atomic.Value(u32) = .init(0),
};

pub const AsyncSolver = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    state: ?*WorkerState = null,
    thread: ?std.Thread = null,

    pub fn init(allocator: std.mem.Allocator, io: std.Io) AsyncSolver {
        return .{
            .allocator = allocator,
            .io = io,
        };
    }

    pub fn deinit(self: *AsyncSolver) void {
        if (self.state) |state| {
            state.cancel_requested.store(true, .release);
            {
                state.mutex.lockUncancelable(self.io);
                defer state.mutex.unlock(self.io);
                state.stop_requested = true;
                state.pending = null;
                state.job_active = false;
                state.running_atomic.store(false, .release);
                state.cond.broadcast(self.io);
                state.done_cond.broadcast(self.io);
            }
            if (self.thread) |thread| {
                thread.join();
                self.thread = null;
            }
            self.allocator.destroy(state);
            self.state = null;
        }
    }

    /// Starts (or replaces) a background solvability search for `hole` at `revision`.
    /// Any previously running job is cooperatively canceled before the new job begins.
    pub fn start(self: *AsyncSolver, revision: u64, hole: types.HoleSpec, gravity: types.GravityParams) !void {
        const state = if (self.state) |s| s else blk: {
            const s = try self.allocator.create(WorkerState);
            s.* = .{ .io = self.io };
            self.state = s;
            break :blk s;
        };

        // Cooperatively cancel any currently executing job before queuing the new one.
        state.cancel_requested.store(true, .release);

        state.mutex.lockUncancelable(self.io);
        defer state.mutex.unlock(self.io);

        const id = state.next_job_id;
        state.next_job_id += 1;
        state.active_job_id = id;
        state.pending = .{
            .id = id,
            .revision = revision,
            .hole = hole,
            .gravity = gravity,
        };
        state.completed = null;
        state.job_active = true;
        state.evaluated.store(0, .monotonic);
        state.running_atomic.store(true, .release);

        if (self.thread == null) {
            errdefer {
                state.pending = null;
                state.job_active = false;
                state.running_atomic.store(false, .release);
            }
            self.thread = try std.Thread.spawn(.{}, workerMain, .{state});
        }
        state.cond.signal(self.io);
    }

    /// Cancels any active or queued solvability job and clears unread completions.
    pub fn cancel(self: *AsyncSolver) void {
        const state = self.state orelse return;
        state.cancel_requested.store(true, .release);
        state.mutex.lockUncancelable(self.io);
        defer state.mutex.unlock(self.io);

        state.pending = null;
        state.completed = null;
        state.job_active = false;
        state.evaluated.store(0, .monotonic);
        state.running_atomic.store(false, .release);
        state.done_cond.broadcast(self.io);
    }

    /// Returns true while a solvability search is in flight.
    pub fn isRunning(self: *const AsyncSolver) bool {
        const state = self.state orelse return false;
        return state.running_atomic.load(.acquire);
    }

    /// Returns an approximate completion percentage in `0..99` while running.
    pub fn progressPercent(self: *const AsyncSolver) u8 {
        const state = self.state orelse return 0;
        const done = state.evaluated.load(.monotonic);
        const total = course.SHOT_SEARCH_TOTAL_CANDIDATES;
        if (total == 0) return 0;
        const pct: u32 = (done * 100) / total;
        return @intCast(@min(pct, 99));
    }

    /// Non-blocking poll for a finished solve result.
    pub fn poll(self: *AsyncSolver) ?SolveCompletion {
        const state = self.state orelse return null;
        state.mutex.lockUncancelable(self.io);
        defer state.mutex.unlock(self.io);

        const res = state.completed;
        state.completed = null;
        return res;
    }

    /// Blocks until the active job finishes (or was canceled) and returns its completion.
    pub fn waitForCompletion(self: *AsyncSolver) ?SolveCompletion {
        const state = self.state orelse return null;
        state.mutex.lockUncancelable(self.io);
        defer state.mutex.unlock(self.io);

        while (state.job_active and !state.stop_requested) {
            state.done_cond.waitUncancelable(self.io, &state.mutex);
        }
        const res = state.completed;
        state.completed = null;
        return res;
    }

    fn workerMain(state: *WorkerState) void {
        state.mutex.lockUncancelable(state.io);
        defer state.mutex.unlock(state.io);

        while (!state.stop_requested) {
            const job = state.pending orelse {
                state.cond.waitUncancelable(state.io, &state.mutex);
                continue;
            };
            state.pending = null;
            // Clear cancel flag under mutex right before executing the latest pending job
            // so any subsequent `cancel()` or `start()` strictly orders after this point.
            state.cancel_requested.store(false, .release);
            state.evaluated.store(0, .monotonic);

            state.mutex.unlock(state.io);
            const win = course.findWinningShot(&job.hole, .{
                .gravity = job.gravity,
                .control = .{
                    .cancel = &state.cancel_requested,
                    .evaluated = &state.evaluated,
                },
            });
            state.mutex.lockUncancelable(state.io);

            // Publish completion only if this exact job is still the active, uncanceled job.
            if (!state.stop_requested and
                state.pending == null and
                state.job_active and
                state.active_job_id == job.id and
                !state.cancel_requested.load(.acquire))
            {
                state.completed = .{
                    .revision = job.revision,
                    .winning_shot = win,
                };
                state.job_active = false;
                state.running_atomic.store(false, .release);
                state.done_cond.broadcast(state.io);
            }
        }
    }
};

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

test "AsyncSolver solves solvable and unsolvable holes off the main thread and supports cancel" {
    var solver = AsyncSolver.init(testing.allocator, testing.io);
    defer solver.deinit();

    try testing.expect(!solver.isRunning());
    try testing.expect(solver.poll() == null);

    // 1. Solvable shipped Hole 1 completes with a valid winning shot and matching revision.
    const hole1 = gravity_sniper.test_fixtures.holeByIndex(1);
    try solver.start(7, hole1, types.GravityParams.defaults);
    const done1 = solver.waitForCompletion().?;
    try testing.expectEqual(@as(u64, 7), done1.revision);
    try testing.expect(done1.winning_shot != null);
    try testing.expect(!solver.isRunning());

    // 2. Unsolvable sealed hole completes with `winning_shot == null`.
    var sealed = hole1;
    sealed.block_count = 1;
    sealed.blocks[0] = .{
        .half_extents = .{ .x = 24.0, .y = 360.0 },
        .max_hp = 0,
        .motion = .{ .static = .{ .x = 300.0, .y = 360.0 } },
    };
    try solver.start(9, sealed, types.GravityParams.defaults);
    const done2 = solver.waitForCompletion().?;
    try testing.expectEqual(@as(u64, 9), done2.revision);
    try testing.expect(done2.winning_shot == null);

    // 3. Starting on a heavy unsolvable hole and immediately canceling returns cleanly with no stale result.
    try solver.start(10, sealed, types.GravityParams.defaults);
    solver.cancel();
    try testing.expect(!solver.isRunning());
    try testing.expect(solver.waitForCompletion() == null);
}
