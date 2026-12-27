//! Command-line argument parsing, runtime log-filter configuration, and
//! stderr error reporting for the Gravity Sniper desktop executable.
const std = @import("std");
const ecs = @import("ecs");
const gravity_sniper = @import("gravity_sniper");
const log_router = @import("log_router.zig");

const sim_log = gravity_sniper.log;

pub const CliOptions = struct {
    debug_io: bool = false,
    headless: bool = false,
    visible: bool = false,
    editor: bool = false,
    portable: bool = false,
    log_render_perf: bool = false,
};

const CliParser = struct {
    pending_flag: ?[]const u8 = null,
    opts: CliOptions = .{},

    fn isValueFlag(arg: []const u8) bool {
        return std.mem.eql(u8, arg, "--log-level") or
            std.mem.eql(u8, arg, "--log-categories") or
            std.mem.eql(u8, arg, "--ecs-log-level");
    }

    pub fn feed(self: *CliParser, arg: []const u8) void {
        if (self.pending_flag) |flag| {
            self.pending_flag = null;
            applyCliFlag(flag, arg);
            return;
        }
        if (std.mem.eql(u8, arg, "--debug-io")) {
            self.opts.debug_io = true;
        } else if (std.mem.eql(u8, arg, "--headless")) {
            self.opts.headless = true;
        } else if (std.mem.eql(u8, arg, "--visible")) {
            self.opts.visible = true;
        } else if (std.mem.eql(u8, arg, "--portable")) {
            self.opts.portable = true;
        } else if (std.mem.eql(u8, arg, "--editor")) {
            self.opts.editor = true;
        } else if (std.mem.eql(u8, arg, "--log-render-perf")) {
            self.opts.log_render_perf = true;
        } else if (std.mem.indexOfScalar(u8, arg, '=')) |eq_idx| {
            applyCliFlag(arg[0..eq_idx], arg[eq_idx + 1 ..]);
        } else if (isValueFlag(arg)) {
            self.pending_flag = arg;
        }
    }
};

fn applyCliFlag(flag: []const u8, value: []const u8) void {
    if (std.mem.eql(u8, flag, "--log-level")) {
        if (sim_log.Level.parse(value)) |lvl| {
            sim_log.setLevel(lvl);
        } else {
            sim_log.warn(.stage, "invalid_cli_arg flag=--log-level value={s}", .{value});
        }
    } else if (std.mem.eql(u8, flag, "--log-categories")) {
        if (sim_log.CategorySet.parseCsv(value)) |cats| {
            sim_log.setCategories(cats);
        } else {
            sim_log.warn(.stage, "invalid_cli_arg flag=--log-categories value={s}", .{value});
        }
    } else if (std.mem.eql(u8, flag, "--ecs-log-level")) {
        if (log_router.parseEcsLevel(value)) |lvl| {
            ecs.log.setLevel(lvl);
        } else {
            sim_log.warn(.stage, "invalid_cli_arg flag=--ecs-log-level value={s}", .{value});
        }
    }
}

/// Parses a slice of CLI arguments (without `argv[0]`), applying log filters immediately
/// and returning parsed run-mode options.
pub fn applyCliLogSlice(args: []const []const u8) CliOptions {
    var parser: CliParser = .{};
    for (args) |arg| parser.feed(arg);
    return parser.opts;
}

/// Parses process arguments (skipping `argv[0]`), applying log filters immediately.
pub fn parseArgs(args: std.process.Args, gpa: std.mem.Allocator) CliOptions {
    var it = std.process.Args.Iterator.initAllocator(args, gpa) catch return .{};
    defer it.deinit();

    _ = it.skip(); // skip argv[0]
    var parser: CliParser = .{};
    while (it.next()) |arg| parser.feed(arg);
    return parser.opts;
}

/// Writes an error message to `stderr`, flushes it, and exits the process with code 1.
pub fn exitWithError(io: std.Io, message: []const u8) noreturn {
    var err_buf: [256]u8 = undefined;
    var stderr_writer = std.Io.File.stderr().writer(io, &err_buf);
    stderr_writer.interface.writeAll(message) catch {};
    stderr_writer.interface.flush() catch {};
    std.process.exit(1);
}

// ====================================================================
// TESTS
// ====================================================================

test "CLI log flags configure sim and zecs runtime filters" {
    if (comptime !sim_log.compiled_in) return;

    const prev_sim_lvl = sim_log.getLevel();
    const prev_sim_cats = sim_log.getCategories();
    const prev_ecs_lvl = ecs.log.getLevel();
    defer {
        sim_log.setLevel(prev_sim_lvl);
        sim_log.setCategories(prev_sim_cats);
        ecs.log.setLevel(prev_ecs_lvl);
    }

    _ = applyCliLogSlice(&.{
        "--log-level=debug",
        "--log-categories=physics,damage",
        "--ecs-log-level",
        "info",
    });

    try std.testing.expectEqual(sim_log.Level.debug, sim_log.getLevel());
    const cats = sim_log.getCategories();
    try std.testing.expect(cats.physics);
    try std.testing.expect(cats.damage);
    try std.testing.expect(!cats.render);
    try std.testing.expectEqual(ecs.LogLevel.info, ecs.log.getLevel());

    // Also verify `--flag value` and `--flag=value` alias forms share `sim_log.Level.parse`,
    // and verify `--debug-io` / `--headless` / `--visible` / `--editor` mode flags parse cleanly.
    const opts = applyCliLogSlice(&.{
        "--log-level",
        "warning",
        "--ecs-log-level=error",
        "--debug-io",
        "--headless",
        "--editor",
    });
    try std.testing.expectEqual(sim_log.Level.warn, sim_log.getLevel());
    try std.testing.expectEqual(ecs.LogLevel.err, ecs.log.getLevel());
    try std.testing.expect(opts.debug_io);
    try std.testing.expect(opts.headless);
    try std.testing.expect(!opts.visible);
    try std.testing.expect(opts.editor);
}

test "portable and log_render_perf are opt-in and independent of run mode" {
    try std.testing.expect(!applyCliLogSlice(&.{}).portable);
    try std.testing.expect(!applyCliLogSlice(&.{}).log_render_perf);
    const opts = applyCliLogSlice(&.{ "--debug-io", "--portable", "--headless", "--editor", "--log-render-perf" });
    try std.testing.expect(opts.portable and opts.headless and opts.debug_io and opts.editor and opts.log_render_perf);
}
