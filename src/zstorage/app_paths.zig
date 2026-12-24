const std = @import("std");
const Allocator = std.mem.Allocator;
const AppPaths = @This();

config_dir: []u8,
data_dir: []u8,

pub const Options = struct {
    app_id: []const u8,
    portable_root: ?[]const u8 = null,
    os: std.Target.Os.Tag = @import("builtin").os.tag,
    /// Pass process.Init.environ_map at startup or a fixture map in tests.
    env: ?*const std.process.Environ.Map = null,

    fn get(o: Options, key: []const u8) ?[]const u8 {
        const value = (o.env orelse return null).get(key) orelse return null;
        if (value.len == 0) return null;
        if (o.os != .windows and value[0] != '/') return null;
        return value;
    }

    fn directory(o: Options, a: Allocator, kind: enum { config, data }) ![]u8 {
        if (o.portable_root) |root| return a.dupe(u8, root);
        const config = kind == .config;
        var suffix: []const u8 = "";
        const base = switch (o.os) {
            .linux => o.get(if (config) "XDG_CONFIG_HOME" else "XDG_DATA_HOME") orelse blk: {
                suffix = if (config) ".config/" else ".local/share/";
                break :blk o.get("HOME");
            },
            .macos => blk: {
                suffix = "Library/Application Support/";
                break :blk o.get("HOME");
            },
            .windows => if (config) o.get("APPDATA") else o.get("LOCALAPPDATA") orelse o.get("APPDATA"),
            else => null,
        } orelse return a.dupe(u8, ".");
        const sep: u8 = if (o.os == .windows) '\\' else '/';
        return std.fmt.allocPrint(a, "{s}{c}{s}{s}", .{ std.mem.trimEnd(u8, base, "/\\"), sep, suffix, o.app_id });
    }
};

pub fn resolve(a: Allocator, opts: Options) !AppPaths {
    if (opts.app_id.len == 0 or !@import("path.zig").isCanonical(opts.app_id) or std.mem.findScalar(u8, opts.app_id, '/') != null) return error.InvalidAppId;
    const config = try opts.directory(a, .config);
    errdefer a.free(config);
    return .{ .config_dir = config, .data_dir = try opts.directory(a, .data) };
}

pub fn deinit(self: AppPaths, a: Allocator) void {
    a.free(self.config_dir);
    a.free(self.data_dir);
}

fn check(opts: Options, config: []const u8, data: []const u8) !void {
    const t = std.testing;
    const paths = try resolve(t.allocator, opts);
    defer paths.deinit(t.allocator);
    try t.expectEqualStrings(config, paths.config_dir);
    try t.expectEqualStrings(data, paths.data_dir);
}

test "OS app directories, partial environments and portable override" {
    var env = std.process.Environ.Map.init(std.testing.allocator);
    defer env.deinit();
    var opts: Options = .{ .app_id = "game", .os = .linux, .env = &env };
    try check(opts, ".", ".");
    try env.put("HOME", "/me");
    try env.put("XDG_CONFIG_HOME", "relative");
    try check(opts, "/me/.config/game", "/me/.local/share/game");
    try env.put("XDG_CONFIG_HOME", "/cfg/");
    try env.put("XDG_DATA_HOME", "/data");
    try check(opts, "/cfg/game", "/data/game");
    opts.os = .macos;
    try check(opts, "/me/Library/Application Support/game", "/me/Library/Application Support/game");
    opts.os = .windows;
    try env.put("APPDATA", "C:\\Roaming");
    try check(opts, "C:\\Roaming\\game", "C:\\Roaming\\game");
    try env.put("LOCALAPPDATA", "D:\\Local");
    try check(opts, "C:\\Roaming\\game", "D:\\Local\\game");
    opts.portable_root = "usb";
    try check(opts, "usb", "usb");
}
