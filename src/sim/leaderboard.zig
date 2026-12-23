//! Headless per-pack Cosmic Golf leaderboard model and pure text serialization.
//!
//! Tracks Top `MAX_LEADERBOARD_ENTRIES` (10) scores for each pack's full Course AND
//! Top 10 scores for each individual hole (`1..pack.holeCount()`), scoped by `pack_id`,
//! sorted strictly by lowest stroke count with oldest-first deterministic tie-breaking.
//! Zero platform/OS I/O here.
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

pub const PackLeaderboard = struct {
    pack_id: types.PackId = types.PackId.empty,
    course_board: LeaderboardBoard = .{},
    stage_boards: [types.MAX_COURSE_HOLES]LeaderboardBoard = @splat(.{}),

    pub fn stageBoard(self: *const PackLeaderboard, hole_index_1based: u32) ?*const LeaderboardBoard {
        if (hole_index_1based < 1 or hole_index_1based > types.MAX_COURSE_HOLES) return null;
        return &self.stage_boards[hole_index_1based - 1];
    }
};

pub const RecordOutcome = struct {
    course_rank: ?usize = null,
    stage_ranks: [types.MAX_COURSE_HOLES]?usize = @splat(null),
    hole_count: usize = 0,
};

pub const LeaderboardStore = struct {
    packs: std.ArrayListUnmanaged(PackLeaderboard) = .empty,
    next_seq: u64 = 1,

    pub const empty: LeaderboardStore = .{};

    pub fn init() LeaderboardStore {
        return .empty;
    }

    pub fn deinit(self: *LeaderboardStore, allocator: std.mem.Allocator) void {
        self.packs.deinit(allocator);
        self.* = .empty;
    }

    pub fn findPack(self: *const LeaderboardStore, pack_id: []const u8) ?*const PackLeaderboard {
        const clean_id = types.sanitizePackId(pack_id);
        for (self.packs.items) |*p| {
            if (p.pack_id.eql(&clean_id)) return p;
        }
        return null;
    }

    pub fn getOrCreatePack(
        self: *LeaderboardStore,
        allocator: std.mem.Allocator,
        pack_id: []const u8,
    ) std.mem.Allocator.Error!*PackLeaderboard {
        const clean_id = types.sanitizePackId(pack_id);
        for (self.packs.items) |*p| {
            if (p.pack_id.eql(&clean_id)) return p;
        }
        try self.packs.append(allocator, .{
            .pack_id = clean_id,
        });
        return &self.packs.items[self.packs.items.len - 1];
    }

    /// Records a completed Course Mode run for `pack` into that pack's full-course board
    /// and each individual hole board. Strictly rejects non-`.course` modes, empty packs,
    /// or incomplete stroke arrays.
    pub fn recordCourseRun(
        self: *LeaderboardStore,
        allocator: std.mem.Allocator,
        pack: *const course.CoursePack,
        mode: types.PlayMode,
        player_name: []const u8,
        hole_strokes: []const u32,
    ) std.mem.Allocator.Error!RecordOutcome {
        var out: RecordOutcome = .{};
        if (mode != .course) return out;
        const holes = pack.holeSlice();
        if (holes.len == 0 or pack.id.isEmpty()) return out;
        if (hole_strokes.len < holes.len) return out;

        var total_strokes: u32 = 0;
        for (hole_strokes[0..holes.len]) |s| {
            if (s == 0) return out;
            total_strokes += s;
        }

        const board = try self.getOrCreatePack(allocator, pack.idSlice());
        const name = PlayerName.fromSlice(player_name);
        const seq = self.next_seq;
        self.next_seq += 1;

        out.hole_count = holes.len;
        out.course_rank = board.course_board.insert(.{
            .name = name,
            .strokes = total_strokes,
            .par = pack.totalPar(),
            .seq = seq,
        });

        for (holes, 0..) |h, i| {
            out.stage_ranks[i] = board.stage_boards[i].insert(.{
                .name = name,
                .strokes = hole_strokes[i],
                .par = h.par,
                .seq = seq,
            });
        }
        return out;
    }

    /// Serializes all pack leaderboards to a clean versioned line-based text format (`v2`).
    pub fn serialize(self: *const LeaderboardStore, writer: *std.Io.Writer) !void {
        try writer.print("GRAVITY_SNIPER_LEADERBOARD v2\n", .{});
        try writer.print("NEXT_SEQ {d}\n", .{self.next_seq});
        for (self.packs.items) |*p| {
            const pid = p.pack_id.slice();
            if (pid.len == 0) continue;
            for (p.course_board.slice()) |e| {
                try writer.print("P|{s}|C|{d}|{d}|{d}|{s}\n", .{
                    pid,
                    e.strokes,
                    e.par,
                    e.seq,
                    e.name.slice(),
                });
            }
            for (0..types.MAX_COURSE_HOLES) |idx| {
                for (p.stage_boards[idx].slice()) |e| {
                    try writer.print("P|{s}|S|{d}|{d}|{d}|{d}|{s}\n", .{
                        pid,
                        idx + 1,
                        e.strokes,
                        e.par,
                        e.seq,
                        e.name.slice(),
                    });
                }
            }
        }
    }

    /// Parses a serialized `v2` leaderboard buffer. Silently ignores malformed lines
    /// and returns an empty store if the header is missing or invalid.
    pub fn deserialize(allocator: std.mem.Allocator, data: []const u8) std.mem.Allocator.Error!LeaderboardStore {
        var store = LeaderboardStore.init();
        errdefer store.deinit(allocator);

        var lines = std.mem.splitScalar(u8, data, '\n');
        const header = std.mem.trim(u8, lines.next() orelse return store, " \t\r");
        if (!std.mem.eql(u8, header, "GRAVITY_SNIPER_LEADERBOARD v2")) {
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

            if (std.mem.startsWith(u8, line, "P|")) {
                var parts = std.mem.splitScalar(u8, line[2..], '|');
                const raw_pack_id = parts.next() orelse continue;
                if (raw_pack_id.len == 0) continue;
                const pack_id = types.sanitizePackId(raw_pack_id);
                const kind = parts.next() orelse continue;

                if (std.mem.eql(u8, kind, "C")) {
                    const strokes = std.fmt.parseInt(u32, parts.next() orelse continue, 10) catch continue;
                    const par = std.fmt.parseInt(u32, parts.next() orelse continue, 10) catch continue;
                    const seq = std.fmt.parseInt(u64, parts.next() orelse continue, 10) catch continue;
                    const name_raw = parts.rest();
                    const pb = try store.getOrCreatePack(allocator, pack_id.slice());
                    _ = pb.course_board.insert(.{
                        .name = PlayerName.fromSlice(name_raw),
                        .strokes = strokes,
                        .par = par,
                        .seq = seq,
                    });
                    max_seq = @max(max_seq, seq);
                } else if (std.mem.eql(u8, kind, "S")) {
                    const hole_num = std.fmt.parseInt(usize, parts.next() orelse continue, 10) catch continue;
                    if (hole_num < 1 or hole_num > types.MAX_COURSE_HOLES) continue;
                    const strokes = std.fmt.parseInt(u32, parts.next() orelse continue, 10) catch continue;
                    const par = std.fmt.parseInt(u32, parts.next() orelse continue, 10) catch continue;
                    const seq = std.fmt.parseInt(u64, parts.next() orelse continue, 10) catch continue;
                    const name_raw = parts.rest();
                    const pb = try store.getOrCreatePack(allocator, pack_id.slice());
                    _ = pb.stage_boards[hole_num - 1].insert(.{
                        .name = PlayerName.fromSlice(name_raw),
                        .strokes = strokes,
                        .par = par,
                        .seq = seq,
                    });
                    max_seq = @max(max_seq, seq);
                }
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

test "LeaderboardStore - lowest strokes rank highest, oldest wins ties, overflow evicts 11th, scoped per pack" {
    const fixtures = @import("test_fixtures.zig");
    const alloc = testing.allocator;

    var pack10 = try fixtures.createTestPack(alloc);
    defer pack10.deinit(alloc);
    var pack3 = try fixtures.createMiniPack(alloc, "01_black_hole", "Chapter 1: Black Hole Solo", 1);
    defer pack3.deinit(alloc);

    var store = LeaderboardStore.init();
    defer store.deinit(alloc);

    // Practice Mode must never mutate either Course or Per-Stage boards.
    const prac = try store.recordCourseRun(alloc, &pack10, .practice, "PRAC", &.{ 1, 1, 1, 1, 1, 1, 1, 1, 1, 1 });
    try testing.expectEqual(@as(?usize, null), prac.course_rank);
    try testing.expect(store.findPack(pack10.idSlice()) == null);

    // Record 11 Course Mode runs on pack10.
    var i: u32 = 0;
    while (i < 11) : (i += 1) {
        const base: u32 = 4 - (i % 3);
        var hole_s: [10]u32 = @splat(base);
        hole_s[0] = (i % 5) + 1;
        var name_buf: [8]u8 = undefined;
        const label = std.fmt.bufPrint(&name_buf, "P{d}", .{i}) catch "P";
        _ = try store.recordCourseRun(alloc, &pack10, .course, label, &hole_s);
    }

    // Also record a 3-hole run on pack3 -> strictly isolated from pack10.
    const r3 = try store.recordCourseRun(alloc, &pack3, .course, "SOLO", &.{ 1, 2, 2 });
    try testing.expectEqual(@as(?usize, 0), r3.course_rank);
    try testing.expectEqual(@as(usize, 3), r3.hole_count);

    const b10 = store.findPack(pack10.idSlice()).?;
    try testing.expectEqual(types.MAX_LEADERBOARD_ENTRIES, b10.course_board.count);
    const entries = b10.course_board.slice();
    for (1..entries.len) |idx| {
        const prev = entries[idx - 1];
        const curr = entries[idx];
        try testing.expect(prev.strokes < curr.strokes or (prev.strokes == curr.strokes and prev.seq < curr.seq));
    }
    try testing.expectEqual(types.MAX_LEADERBOARD_ENTRIES, b10.stage_boards[0].count);
    try testing.expectEqual(@as(u32, 1), b10.stage_boards[0].slice()[0].strokes);

    const b3 = store.findPack(pack3.idSlice()).?;
    try testing.expectEqual(@as(usize, 1), b3.course_board.count);
    try testing.expectEqual(@as(u32, 5), b3.course_board.slice()[0].strokes);
    try testing.expectEqual(@as(u32, 7), b3.course_board.slice()[0].par);
}

test "LeaderboardStore - v2 serialize and deserialize round-trip multiple packs and reject corrupt input safely" {
    const fixtures = @import("test_fixtures.zig");
    const alloc = testing.allocator;

    var pack10 = try fixtures.createTestPack(alloc);
    defer pack10.deinit(alloc);
    var pack3 = try fixtures.createMiniPack(alloc, "01_black_hole", "Chapter 1", 1);
    defer pack3.deinit(alloc);

    var store = LeaderboardStore.init();
    defer store.deinit(alloc);
    _ = try store.recordCourseRun(alloc, &pack10, .course, "alice", &.{ 2, 2, 3, 3, 2, 3, 3, 3, 4, 3 });
    _ = try store.recordCourseRun(alloc, &pack10, .course, "bob", &.{ 1, 2, 2, 3, 3, 3, 3, 2, 3, 4 });
    _ = try store.recordCourseRun(alloc, &pack3, .course, "carol", &.{ 2, 1, 2 });

    var alloc_writer: std.Io.Writer.Allocating = .init(alloc);
    defer alloc_writer.deinit();
    try store.serialize(&alloc_writer.writer);

    var reloaded = try LeaderboardStore.deserialize(alloc, alloc_writer.written());
    defer reloaded.deinit(alloc);

    const b10 = reloaded.findPack(pack10.idSlice()).?;
    try testing.expectEqual(@as(usize, 2), b10.course_board.count);
    try testing.expectEqualStrings("BOB", b10.course_board.slice()[0].name.slice());
    try testing.expectEqual(@as(u32, 26), b10.course_board.slice()[0].strokes);
    try testing.expectEqualStrings("ALICE", b10.course_board.slice()[1].name.slice());
    try testing.expectEqual(@as(u32, 28), b10.course_board.slice()[1].strokes);
    try testing.expectEqual(@as(u32, 1), b10.stage_boards[0].slice()[0].strokes);

    const b3 = reloaded.findPack("01_black_hole").?;
    try testing.expectEqual(@as(usize, 1), b3.course_board.count);
    try testing.expectEqualStrings("CAROL", b3.course_board.slice()[0].name.slice());
    try testing.expectEqual(@as(u32, 5), b3.course_board.slice()[0].strokes);

    // Corrupt / garbage input produces an empty store without crashing.
    var corrupt = try LeaderboardStore.deserialize(alloc, "NOT A LEADERBOARD\nP|x|C|bad|data\n");
    defer corrupt.deinit(alloc);
    try testing.expectEqual(@as(usize, 0), corrupt.packs.items.len);
}

test "LeaderboardStore - delimiter characters in pack_id sanitize safely and round-trip cleanly" {
    const fixtures = @import("test_fixtures.zig");
    const alloc = testing.allocator;

    var dirty_pack = try fixtures.createMiniPack(alloc, "bad|pack\nid\r 01", "Dirty Pack", 1);
    defer dirty_pack.deinit(alloc);
    try testing.expectEqualStrings("badpackid01", dirty_pack.idSlice());

    var store = LeaderboardStore.init();
    defer store.deinit(alloc);

    _ = try store.recordCourseRun(alloc, &dirty_pack, .course, "ZOE", &.{ 2, 2, 3 });

    // Direct lookup & getOrCreatePack also sanitize raw delimiter-laden IDs.
    const direct = try store.getOrCreatePack(alloc, "extra|pack\n02");
    try testing.expectEqualStrings("extrapack02", direct.pack_id.slice());
    _ = direct.course_board.insert(.{
        .name = PlayerName.fromSlice("MAX"),
        .strokes = 6,
        .par = 7,
        .seq = 99,
    });
    try testing.expect(store.findPack("extra|pack\n02") != null);
    try testing.expect(store.findPack("extrapack02") != null);

    var alloc_writer: std.Io.Writer.Allocating = .init(alloc);
    defer alloc_writer.deinit();
    try store.serialize(&alloc_writer.writer);

    var reloaded = try LeaderboardStore.deserialize(alloc, alloc_writer.written());
    defer reloaded.deinit(alloc);

    const b1 = reloaded.findPack("bad|pack\nid\r 01").?;
    try testing.expectEqual(@as(usize, 1), b1.course_board.count);
    try testing.expectEqualStrings("ZOE", b1.course_board.slice()[0].name.slice());
    try testing.expectEqual(@as(u32, 7), b1.course_board.slice()[0].strokes);
    try testing.expectEqual(@as(u32, 2), b1.stage_boards[0].slice()[0].strokes);

    const b2 = reloaded.findPack("extrapack02").?;
    try testing.expectEqual(@as(usize, 1), b2.course_board.count);
    try testing.expectEqualStrings("MAX", b2.course_board.slice()[0].name.slice());
    try testing.expectEqual(@as(u32, 6), b2.course_board.slice()[0].strokes);
}
