//! Comptime-strippable, runtime-level-controlled debug logging for Gravity Sniper's
//! simulation systems (modeled directly on `zecs`'s `src/log.zig`).
//!
//! - In Release optimize modes (`ReleaseSafe`, `ReleaseFast`, `ReleaseSmall`),
//!   logging compiles out completely (`compiled_in == false`, zero bytes of
//!   module state, zero format strings or `std.log` references) unless explicitly
//!   opted in via `-Denable_logging=true`.
//! - In `Debug` builds (`compiled_in == true`), logging defaults to `.off`
//!   (opt-in) and can be toggled dynamically at runtime via `setLevel(...)` and
//!   focused on specific simulation systems via `setCategories(...)`, or
//!   pre-enabled at build time via `-Dlog_level=debug|trace`.
//! - Routes through `std.log.scoped(.sim)` so the host application's
//!   `std.options.logFn` controls output formatting and destination (stdout),
//!   with an optional `setSink(...)` callback for unit tests.
const std = @import("std");
const build_options = @import("sim_build_options");

/// Scoped `std.log` namespace used for all default simulation log emission.
pub const scoped_log = std.log.scoped(.sim);

/// Ordered verbosity levels for simulation logging.
pub const Level = enum(u8) {
    off = 0,
    err = 1,
    warn = 2,
    info = 3,
    debug = 4,
    trace = 5,

    pub fn asText(self: Level) []const u8 {
        return switch (self) {
            .off => "off",
            .err => "err",
            .warn => "warn",
            .info => "info",
            .debug => "debug",
            .trace => "trace",
        };
    }

    pub fn parse(text: []const u8) ?Level {
        if (std.ascii.eqlIgnoreCase(text, "off")) return .off;
        if (std.ascii.eqlIgnoreCase(text, "err") or std.ascii.eqlIgnoreCase(text, "error")) return .err;
        if (std.ascii.eqlIgnoreCase(text, "warn") or std.ascii.eqlIgnoreCase(text, "warning")) return .warn;
        if (std.ascii.eqlIgnoreCase(text, "info")) return .info;
        if (std.ascii.eqlIgnoreCase(text, "debug")) return .debug;
        if (std.ascii.eqlIgnoreCase(text, "trace")) return .trace;
        return null;
    }
};

/// Simulation system categories for grep-friendly prefixes and optional filtering.
pub const Category = enum(u4) {
    stage = 0,
    sniper = 1,
    motion = 2,
    physics = 3,
    damage = 4,
    impact = 5,
    objective = 6,
    preview = 7,
    render = 8,

    pub fn parse(text: []const u8) ?Category {
        const enum_info = @typeInfo(Category).@"enum";
        inline for (enum_info.field_names) |name| {
            if (std.ascii.eqlIgnoreCase(text, name)) {
                return @field(Category, name);
            }
        }
        return null;
    }
};

const CategoryMask = u16;

fn categoryBit(comptime cat: Category) CategoryMask {
    return @as(CategoryMask, 1) << @backingInt(cat);
}

fn categoryBitRuntime(cat: Category) CategoryMask {
    return @as(CategoryMask, 1) << @backingInt(cat);
}

/// Set of enabled simulation system categories. Defaults to all disabled when `.{}`
/// is constructed, making selective focus concise:
/// `sim.log.setCategories(.{ .physics = true, .damage = true });`
/// Use `CategorySet.all` (the runtime default) to enable every system.
pub const CategorySet = struct {
    stage: bool = false,
    sniper: bool = false,
    motion: bool = false,
    physics: bool = false,
    damage: bool = false,
    impact: bool = false,
    objective: bool = false,
    preview: bool = false,
    render: bool = false,

    pub const all: CategorySet = .{
        .stage = true,
        .sniper = true,
        .motion = true,
        .physics = true,
        .damage = true,
        .impact = true,
        .objective = true,
        .preview = true,
        .render = true,
    };

    pub const none: CategorySet = .{};

    pub fn toMask(self: CategorySet) CategoryMask {
        const enum_info = @typeInfo(Category).@"enum";
        var mask: CategoryMask = 0;
        inline for (enum_info.field_names, enum_info.field_values) |name, value| {
            if (@field(self, name)) {
                mask |= @as(CategoryMask, 1) << value;
            }
        }
        return mask;
    }

    pub fn fromMask(mask: CategoryMask) CategorySet {
        const enum_info = @typeInfo(Category).@"enum";
        var set: CategorySet = .{};
        inline for (enum_info.field_names, enum_info.field_values) |name, value| {
            @field(set, name) = (mask & (@as(CategoryMask, 1) << value)) != 0;
        }
        return set;
    }

    /// Parse comma-separated category names (e.g. `"physics,damage"`, `"all"`, `"none"`).
    /// Returns `null` if any token is unrecognized or the input is empty.
    pub fn parseCsv(csv: []const u8) ?CategorySet {
        const trimmed_all = std.mem.trim(u8, csv, " \t\r\n");
        if (trimmed_all.len == 0) return null;
        if (std.ascii.eqlIgnoreCase(trimmed_all, "all")) return .all;
        if (std.ascii.eqlIgnoreCase(trimmed_all, "none")) return .none;

        var mask: CategoryMask = 0;
        var it = std.mem.splitScalar(u8, trimmed_all, ',');
        var saw_any = false;
        while (it.next()) |raw| {
            const tok = std.mem.trim(u8, raw, " \t\r\n");
            if (tok.len == 0) return null;
            if (std.ascii.eqlIgnoreCase(tok, "all")) {
                mask = all_categories_mask;
                saw_any = true;
                continue;
            }
            const cat = Category.parse(tok) orelse return null;
            mask |= categoryBitRuntime(cat);
            saw_any = true;
        }
        if (!saw_any) return null;
        return fromMask(mask);
    }
};

const all_categories_mask: CategoryMask = CategorySet.all.toMask();

/// Whether debug logging is compiled into this build.
pub const compiled_in: bool = build_options.sim_enable_logging;

/// Initial runtime log level configured at build time (`-Dlog_level=...`).
/// Always `.off` when `compiled_in == false`.
pub const default_level: Level = if (compiled_in)
    @field(Level, @tagName(build_options.sim_log_level))
else
    .off;

/// Optional custom log sink for tests or embedding into an in-game console
/// without replacing the process-wide `std.options.logFn`.
pub const SinkFn = *const fn (level: Level, category: Category, message: []const u8) void;

var runtime_level: if (compiled_in) std.atomic.Value(u8) else void =
    if (compiled_in) .init(@backingInt(default_level)) else {};

var enabled_categories: if (compiled_in) std.atomic.Value(CategoryMask) else void =
    if (compiled_in) .init(all_categories_mask) else {};

var custom_sink: if (compiled_in) std.atomic.Value(?SinkFn) else void =
    if (compiled_in) .init(null) else {};

/// Set the active runtime logging level. Compiled out to a no-op when `!compiled_in`.
pub inline fn setLevel(level: Level) void {
    if (comptime !compiled_in) return;
    runtime_level.store(@backingInt(level), .release);
}

/// Return the current active logging level. Always `.off` when `!compiled_in`.
pub inline fn getLevel() Level {
    if (comptime !compiled_in) return .off;
    return @fromBackingInt(@intCast(runtime_level.load(.acquire)));
}

/// Replace the active simulation category filter. No-op when `!compiled_in`.
pub inline fn setCategories(set: CategorySet) void {
    if (comptime !compiled_in) return;
    enabled_categories.store(set.toMask(), .release);
}

/// Read the active simulation category filter. Always `.none` when `!compiled_in`.
pub inline fn getCategories() CategorySet {
    if (comptime !compiled_in) return .none;
    return CategorySet.fromMask(enabled_categories.load(.acquire));
}

/// Enable a single simulation category in the runtime filter.
pub inline fn enableCategory(cat: Category) void {
    if (comptime !compiled_in) return;
    _ = enabled_categories.fetchOr(categoryBitRuntime(cat), .acq_rel);
}

/// Disable a single simulation category in the runtime filter.
pub inline fn disableCategory(cat: Category) void {
    if (comptime !compiled_in) return;
    _ = enabled_categories.fetchAnd(~categoryBitRuntime(cat), .acq_rel);
}

/// Install or clear (`null`) a custom log sink. No-op when `!compiled_in`.
pub inline fn setSink(sink: ?SinkFn) void {
    if (comptime !compiled_in) return;
    custom_sink.store(sink, .release);
}

/// Returns true iff logging is compiled in, `level` is at or below the active
/// runtime level, and `category` is enabled. Folds to `comptime false` when
/// `!compiled_in` or `level == .off`.
pub inline fn isEnabled(comptime level: Level, comptime category: Category) bool {
    if (comptime !compiled_in or level == .off) return false;
    if (@backingInt(level) > runtime_level.load(.monotonic)) return false;
    return (enabled_categories.load(.monotonic) & comptime categoryBit(category)) != 0;
}

/// Core emission entry point. Compiles to nothing when `!compiled_in` or `level == .off`.
pub inline fn emit(
    comptime level: Level,
    comptime category: Category,
    comptime format: []const u8,
    args: anytype,
) void {
    if (comptime !compiled_in or level == .off) return;
    if (@backingInt(level) > runtime_level.load(.monotonic)) return;
    if ((enabled_categories.load(.monotonic) & comptime categoryBit(category)) == 0) return;
    emitCold(level, category, format, args);
}

pub inline fn err(comptime category: Category, comptime format: []const u8, args: anytype) void {
    emit(.err, category, format, args);
}

pub inline fn warn(comptime category: Category, comptime format: []const u8, args: anytype) void {
    emit(.warn, category, format, args);
}

pub inline fn info(comptime category: Category, comptime format: []const u8, args: anytype) void {
    emit(.info, category, format, args);
}

pub inline fn debug(comptime category: Category, comptime format: []const u8, args: anytype) void {
    emit(.debug, category, format, args);
}

pub inline fn trace(comptime category: Category, comptime format: []const u8, args: anytype) void {
    emit(.trace, category, format, args);
}

fn emitCold(
    comptime level: Level,
    comptime category: Category,
    comptime format: []const u8,
    args: anytype,
) void {
    @branchHint(.cold);
    if (custom_sink.load(.acquire)) |sink| {
        var buf: [512]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, format, args) catch blk: {
            const suffix = "...";
            const usable = buf.len - suffix.len;
            var writer: std.Io.Writer = .fixed(buf[0..usable]);
            writer.print(format, args) catch {};
            const n = writer.end;
            @memcpy(buf[n .. n + suffix.len], suffix);
            break :blk buf[0 .. n + suffix.len];
        };
        sink(level, category, msg);
        return;
    }

    const prefix = comptime "[" ++ @tagName(category) ++ "] ";
    switch (level) {
        .off => unreachable,
        .err => scoped_log.err(prefix ++ format, args),
        .warn => scoped_log.warn(prefix ++ format, args),
        .info => scoped_log.info(prefix ++ format, args),
        .debug => scoped_log.debug(prefix ++ format, args),
        .trace => scoped_log.debug("[trace]" ++ prefix ++ format, args),
    }
}

// ====================================================================
// TESTS
// ====================================================================

const testing = std.testing;

const TestCapture = struct {
    const Entry = struct {
        level: Level,
        category: Category,
        len: usize,
        buf: [512]u8,

        fn slice(self: *const Entry) []const u8 {
            return self.buf[0..self.len];
        }
    };

    var lock_flag: std.atomic.Value(bool) = .init(false);
    var count: usize = 0;
    var entries: [128]Entry = undefined;

    fn lock() void {
        while (lock_flag.swap(true, .acquire)) {
            std.atomic.spinLoopHint();
        }
    }

    fn unlock() void {
        lock_flag.store(false, .release);
    }

    fn reset() void {
        lock();
        defer unlock();
        count = 0;
    }

    fn sink(level: Level, category: Category, message: []const u8) void {
        lock();
        defer unlock();
        if (count < entries.len) {
            var e: Entry = .{
                .level = level,
                .category = category,
                .len = @min(message.len, 512),
                .buf = undefined,
            };
            @memcpy(e.buf[0..e.len], message[0..e.len]);
            entries[count] = e;
        }
        count += 1;
    }

    fn hasMatch(level: ?Level, category: ?Category, needle: []const u8) bool {
        lock();
        defer unlock();
        const n = @min(count, entries.len);
        for (entries[0..n]) |*e| {
            if (level) |lvl| if (e.level != lvl) continue;
            if (category) |cat| if (e.category != cat) continue;
            if (std.mem.indexOf(u8, e.slice(), needle) != null) return true;
        }
        return false;
    }
};

test "sim log - compile-time stripping guarantees zero state and no-op behavior when disabled" {
    try testing.expectEqual(build_options.sim_enable_logging, compiled_in);

    if (comptime !compiled_in) {
        try testing.expectEqual(void, @TypeOf(runtime_level));
        try testing.expectEqual(void, @TypeOf(enabled_categories));
        try testing.expectEqual(void, @TypeOf(custom_sink));
        try testing.expectEqual(@as(usize, 0), @sizeOf(@TypeOf(runtime_level)));
        try testing.expectEqual(@as(usize, 0), @sizeOf(@TypeOf(enabled_categories)));
        try testing.expectEqual(@as(usize, 0), @sizeOf(@TypeOf(custom_sink)));
        try testing.expectEqual(Level.off, default_level);
        try testing.expectEqual(Level.off, getLevel());
        try testing.expectEqual(CategorySet.none, getCategories());

        TestCapture.reset();
        setSink(TestCapture.sink);
        setLevel(.trace);
        setCategories(.all);
        try testing.expectEqual(Level.off, getLevel());
        try testing.expect(!isEnabled(.err, .stage));
        try testing.expect(!isEnabled(.trace, .physics));

        err(.stage, "should compile out {d}", .{1});
        warn(.sniper, "should compile out {d}", .{2});
        info(.physics, "should compile out {d}", .{3});
        debug(.damage, "should compile out {d}", .{4});
        trace(.render, "should compile out {d}", .{5});
        try testing.expectEqual(@as(usize, 0), TestCapture.count);
    } else {
        try testing.expectEqual(default_level, getLevel());
        try testing.expectEqual(CategorySet.all, getCategories());
    }
}

test "sim log - runtime level filtering across off/err/warn/info/debug/trace" {
    if (comptime !compiled_in) return;

    const prev_level = getLevel();
    const prev_cats = getCategories();
    defer {
        setSink(null);
        setCategories(prev_cats);
        setLevel(prev_level);
    }

    setCategories(.all);
    setSink(TestCapture.sink);

    const levels = [_]Level{ .off, .err, .warn, .info, .debug, .trace };
    for (levels) |active| {
        TestCapture.reset();
        setLevel(active);
        try testing.expectEqual(active, getLevel());

        err(.physics, "m_err", .{});
        warn(.physics, "m_warn", .{});
        info(.physics, "m_info", .{});
        debug(.physics, "m_debug", .{});
        trace(.physics, "m_trace", .{});

        try testing.expectEqual(@as(usize, @backingInt(active)), TestCapture.count);
    }
}

test "sim log - category bitmask filtering, parsing, and truncation" {
    try testing.expectEqual(Level.debug, Level.parse("debug").?);
    try testing.expectEqual(Level.err, Level.parse("ERROR").?);
    try testing.expectEqual(@as(?Level, null), Level.parse("bogus"));

    const parsed = CategorySet.parseCsv("physics, damage").?;
    try testing.expect(parsed.physics);
    try testing.expect(parsed.damage);
    try testing.expect(!parsed.sniper);
    try testing.expectEqual(CategorySet.all, CategorySet.parseCsv("all").?);
    try testing.expectEqual(CategorySet.none, CategorySet.parseCsv("none").?);
    try testing.expectEqual(@as(?CategorySet, null), CategorySet.parseCsv("physics,nope"));

    if (comptime !compiled_in) return;

    const prev_level = getLevel();
    const prev_cats = getCategories();
    defer {
        setSink(null);
        setCategories(prev_cats);
        setLevel(prev_level);
    }

    setSink(TestCapture.sink);
    setLevel(.trace);

    setCategories(.{ .physics = true, .damage = true });
    TestCapture.reset();

    debug(.stage, "stage_msg", .{});
    debug(.physics, "physics_msg", .{});
    trace(.damage, "damage_msg", .{});
    trace(.objective, "objective_msg", .{});

    try testing.expectEqual(@as(usize, 2), TestCapture.count);
    try testing.expect(TestCapture.hasMatch(.debug, .physics, "physics_msg"));
    try testing.expect(TestCapture.hasMatch(.trace, .damage, "damage_msg"));
    try testing.expect(!TestCapture.hasMatch(null, .stage, "stage_msg"));
    try testing.expect(!TestCapture.hasMatch(null, .objective, "objective_msg"));

    enableCategory(.objective);
    disableCategory(.physics);
    TestCapture.reset();

    debug(.physics, "physics_off", .{});
    debug(.objective, "objective_on", .{});
    try testing.expectEqual(@as(usize, 1), TestCapture.count);
    try testing.expect(TestCapture.hasMatch(.debug, .objective, "objective_on"));

    // Long message truncation (> 512 bytes) ends with "..."
    setCategories(.all);
    TestCapture.reset();
    const long_str: [600]u8 = @splat('x');
    info(.stage, "{s}", .{&long_str});
    try testing.expectEqual(@as(usize, 1), TestCapture.count);
    const recorded = TestCapture.entries[0].slice();
    try testing.expectEqual(@as(usize, 512), recorded.len);
    try testing.expect(std.mem.endsWith(u8, recorded, "..."));
}
