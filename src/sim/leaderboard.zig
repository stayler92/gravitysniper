//! Headless Cosmic Golf leaderboard model and pure text serialization.
//!
//! Tracks Top `MAX_LEADERBOARD_ENTRIES` (10) scores for the full 10-hole Course AND
//! Top 10 scores for each individual stage (Holes 1..10), sorted strictly by lowest
//! stroke count with oldest-first deterministic tie-breaking. Zero platform/OS I/O here.
const std = @import("std");
const types = @import("types.zig");
const course = @import("course.zig");

pub const MAX_NAME_LEN: usize = 12;

pub const PlayerName = struct {
    bytes: [MAX_NAME_LEN]u8 = @splat(0),
    len: u8 = 0,

    pub fn fromSlice(raw: []const u8) PlayerName {
        var out: PlayerName = .{};
        for (raw) |ch| {
            if (out.len >= MAX_NAME_LEN) break;
            if (isAllowedChar(ch)) {
                out.bytes[out.len] = std.ascii.toUpper(ch);
                out.len += 1;
            }
        }
        if (out.len == 0) {
            return fromLiteral("ACE");
        }
        return out;
    }

    pub fn fromLiteral(comptime lit: []const u8) PlayerName {
        var out: PlayerName = .{};
        const n = @min(lit.len, MAX_NAME_LEN);
        @memcpy(out.bytes[0..n], lit[0..n]);
        out.len = @intCast(n);
        return out;
    }

    pub fn slice(self: *const PlayerName) []const u8 {
        return self.bytes[0..self.len];
    }

    pub fn isAllowedChar(ch: u8) bool {
        return std.ascii.isAlphanumeric(ch) or ch == '_' or ch == '-' or ch == ' ';
    }
};

pub const ScoreEntry = struct {
    name: PlayerName = PlayerName.fromLiteral("ACE"),
    strokes: u32 = 0,
    par: u32 = 0,
    seq: u64 = 0,

    pub fn parDelta(self: ScoreEntry) i32 {
        return types.parDelta(self.strokes, self.par);
    }
};

pub const LeaderboardBoard = struct {
    entries: [types.MAX_LEADERBOARD_ENTRIES]ScoreEntry = @splat(.{}),
    count: usize = 0,

    pub fn slice(self: *const LeaderboardBoard) []const ScoreEntry {
        return self.entries[0..self.count];
    }

    /// Inserts `entry` into the board sorted by ascending `strokes` (oldest `seq` first on ties).
    /// Returns the 0-based rank index if placed within Top 10, or `null` if it did not qualify.
    pub fn insert(self: *LeaderboardBoard, entry: ScoreEntry) ?usize {
        if (entry.strokes == 0) return null;

        var pos: usize = self.count;
        for (0..self.count) |i| {
            const cur = self.entries[i];
            if (entry.strokes < cur.strokes or (entry.strokes == cur.strokes and entry.seq < cur.seq)) {
                pos = i;
                break;
            }
        }

        if (pos >= types.MAX_LEADERBOARD_ENTRIES) return null;

        const new_count = @min(self.count + 1, types.MAX_LEADERBOARD_ENTRIES);
        var j: usize = new_count - 1;
        while (j > pos) : (j -= 1) {
            self.entries[j] = self.entries[j - 1];
        }
        self.entries[pos] = entry;
        self.count = new_count;
        return pos;
    }
};

pub const RecordOutcome = struct {
    course_rank: ?usize = null,
    stage_ranks: [types.COURSE_HOLE_COUNT]?usize = @splat(null),
};

pub const LeaderboardStore = struct {
    course_board: LeaderboardBoard = .{},
    stage_boards: [types.COURSE_HOLE_COUNT]LeaderboardBoard = @splat(.{}),
    next_seq: u64 = 1,

    pub fn init() LeaderboardStore {
        return .{};
    }

    /// Records a completed 10-hole run into both the full-course board and each individual
    /// stage board. Strictly rejects any non-`.course` mode (Practice Mode never mutates).
    pub fn recordCourseRun(
        self: *LeaderboardStore,
        mode: types.PlayMode,
        player_name: []const u8,
        hole_strokes: [types.COURSE_HOLE_COUNT]u32,
    ) RecordOutcome {
        var out: RecordOutcome = .{};
        if (mode != .course) return out;

        var total_strokes: u32 = 0;
        for (hole_strokes) |s| {
            if (s == 0) return out;
            total_strokes += s;
        }

        const name = PlayerName.fromSlice(player_name);
        const seq = self.next_seq;
        self.next_seq += 1;

        out.course_rank = self.course_board.insert(.{
            .name = name,
            .strokes = total_strokes,
            .par = course.totalCoursePar(),
            .seq = seq,
        });

        for (0..types.COURSE_HOLE_COUNT) |i| {
            const hole_par = course.COURSE_HOLES[i].par;
            out.stage_ranks[i] = self.stage_boards[i].insert(.{
                .name = name,
                .strokes = hole_strokes[i],
                .par = hole_par,
                .seq = seq,
            });
        }
        return out;
    }

    /// Serializes the full leaderboard store to a clean versioned line-based text format.
    pub fn serialize(self: *const LeaderboardStore, writer: *std.Io.Writer) !void {
        try writer.print("GRAVITY_SNIPER_LEADERBOARD v1\n", .{});
        try writer.print("NEXT_SEQ {d}\n", .{self.next_seq});
        for (self.course_board.slice()) |e| {
            try writer.print("C|{d}|{d}|{d}|{s}\n", .{ e.strokes, e.par, e.seq, e.name.slice() });
        }
        for (0..types.COURSE_HOLE_COUNT) |idx| {
            for (self.stage_boards[idx].slice()) |e| {
                try writer.print("S|{d}|{d}|{d}|{d}|{s}\n", .{ idx + 1, e.strokes, e.par, e.seq, e.name.slice() });
            }
        }
    }

    /// Parses a previously serialized leaderboard buffer. Silently ignores malformed lines
    /// and returns an empty store if the header is missing or invalid.
    pub fn deserialize(data: []const u8) LeaderboardStore {
        var store = LeaderboardStore.init();
        var lines = std.mem.splitScalar(u8, data, '\n');

        const header = std.mem.trim(u8, lines.next() orelse return store, " \t\r");
        if (!std.mem.eql(u8, header, "GRAVITY_SNIPER_LEADERBOARD v1")) {
            return store;
        }

        var max_seq: u64 = 0;
        while (lines.next()) |raw_line| {
            const line = std.mem.trim(u8, raw_line, " \t\r");
            if (line.len == 0) continue;

            if (std.mem.startsWith(u8, line, "NEXT_SEQ ")) {
                const val = std.fmt.parseInt(u64, line["NEXT_SEQ ".len..], 10) catch continue;
                store.next_seq = @max(store.next_seq, val);
                continue;
            }

            if (std.mem.startsWith(u8, line, "C|")) {
                var parts = std.mem.splitScalar(u8, line[2..], '|');
                const strokes = std.fmt.parseInt(u32, parts.next() orelse continue, 10) catch continue;
                const par = std.fmt.parseInt(u32, parts.next() orelse continue, 10) catch continue;
                const seq = std.fmt.parseInt(u64, parts.next() orelse continue, 10) catch continue;
                const name_raw = parts.rest();
                _ = store.course_board.insert(.{
                    .name = PlayerName.fromSlice(name_raw),
                    .strokes = strokes,
                    .par = par,
                    .seq = seq,
                });
                max_seq = @max(max_seq, seq);
            } else if (std.mem.startsWith(u8, line, "S|")) {
                var parts = std.mem.splitScalar(u8, line[2..], '|');
                const hole_num = std.fmt.parseInt(usize, parts.next() orelse continue, 10) catch continue;
                if (hole_num < 1 or hole_num > types.COURSE_HOLE_COUNT) continue;
                const strokes = std.fmt.parseInt(u32, parts.next() orelse continue, 10) catch continue;
                const par = std.fmt.parseInt(u32, parts.next() orelse continue, 10) catch continue;
                const seq = std.fmt.parseInt(u64, parts.next() orelse continue, 10) catch continue;
                const name_raw = parts.rest();
                _ = store.stage_boards[hole_num - 1].insert(.{
                    .name = PlayerName.fromSlice(name_raw),
                    .strokes = strokes,
                    .par = par,
                    .seq = seq,
                });
                max_seq = @max(max_seq, seq);
            }
        }

        if (store.next_seq <= max_seq) {
            store.next_seq = max_seq + 1;
        }
        return store;
    }
};

// ====================================================================
// TESTS
// ====================================================================

const testing = std.testing;

test "LeaderboardStore - lowest strokes rank highest, oldest wins ties, overflow evicts 11th" {
    var store = LeaderboardStore.init();

    // Practice Mode must never mutate either Course or Per-Stage boards.
    const prac = store.recordCourseRun(.practice, "PRAC", .{ 1, 1, 1, 1, 1, 1, 1, 1, 1, 1 });
    try testing.expectEqual(@as(?usize, null), prac.course_rank);
    try testing.expectEqual(@as(usize, 0), store.course_board.count);
    try testing.expectEqual(@as(usize, 0), store.stage_boards[0].count);

    // Record 11 Course Mode runs with descending/varied totals.
    var i: u32 = 0;
    while (i < 11) : (i += 1) {
        const base: u32 = 4 - (i % 3); // 4, 3, 2, 4, 3, 2 ...
        var hole_s: [types.COURSE_HOLE_COUNT]u32 = @splat(base);
        hole_s[0] = (i % 5) + 1;
        var name_buf: [8]u8 = undefined;
        const label = std.fmt.bufPrint(&name_buf, "P{d}", .{i}) catch "P";
        _ = store.recordCourseRun(.course, label, hole_s);
    }

    try testing.expectEqual(types.MAX_LEADERBOARD_ENTRIES, store.course_board.count);
    // Strictly ascending strokes, and equal strokes preserve oldest seq first.
    const entries = store.course_board.slice();
    for (1..entries.len) |idx| {
        const prev = entries[idx - 1];
        const curr = entries[idx];
        try testing.expect(prev.strokes < curr.strokes or (prev.strokes == curr.strokes and prev.seq < curr.seq));
    }

    // Per-stage board for Hole 1 also capped at 10 and sorted ascending.
    try testing.expectEqual(types.MAX_LEADERBOARD_ENTRIES, store.stage_boards[0].count);
    try testing.expectEqual(@as(u32, 1), store.stage_boards[0].slice()[0].strokes);
}

test "LeaderboardStore - serialize and deserialize round-trip cleanly and reject corrupt input safely" {
    var store = LeaderboardStore.init();
    _ = store.recordCourseRun(.course, "alice", .{ 2, 2, 3, 3, 2, 3, 3, 3, 4, 3 });
    _ = store.recordCourseRun(.course, "bob", .{ 1, 2, 2, 3, 3, 3, 3, 2, 3, 4 });

    var alloc_writer: std.Io.Writer.Allocating = .init(testing.allocator);
    defer alloc_writer.deinit();
    try store.serialize(&alloc_writer.writer);

    const reloaded = LeaderboardStore.deserialize(alloc_writer.written());
    try testing.expectEqual(@as(usize, 2), reloaded.course_board.count);
    try testing.expectEqualStrings("BOB", reloaded.course_board.slice()[0].name.slice());
    try testing.expectEqual(@as(u32, 26), reloaded.course_board.slice()[0].strokes);
    try testing.expectEqualStrings("ALICE", reloaded.course_board.slice()[1].name.slice());
    try testing.expectEqual(@as(u32, 28), reloaded.course_board.slice()[1].strokes);
    try testing.expectEqual(@as(u32, 1), reloaded.stage_boards[0].slice()[0].strokes);
    try testing.expectEqualStrings("BOB", reloaded.stage_boards[0].slice()[0].name.slice());

    // Corrupt / garbage input produces an empty store without crashing.
    const corrupt = LeaderboardStore.deserialize("NOT A LEADERBOARD\nC|bad|data\n");
    try testing.expectEqual(@as(usize, 0), corrupt.course_board.count);
    try testing.expectEqual(@as(usize, 0), corrupt.stage_boards[0].count);
}
