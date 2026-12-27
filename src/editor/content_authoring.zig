//! Validation and exclusive publication for the independent levels mount.
const std = @import("std");
const storage = @import("../platform/content_storage.zig");
const z = @import("zstorage");
const Level = @import("zlevel_editor").format.Level;
const adapter = @import("gravity_sniper").level_adapter;
const Store = storage.Store;
const suffix = ".level.json";

pub fn within(root: []const u8, key: []const u8) bool {
    return std.mem.eql(u8, root, key) or (key.len > root.len and key[root.len] == '/' and std.mem.startsWith(u8, key, root));
}

pub fn rebase(a: std.mem.Allocator, path: []const u8, old: []const u8, new: []const u8) !?[]u8 {
    if (!within(old, path)) return null;
    return try std.mem.concat(a, u8, &.{ new, path[old.len..] });
}

pub fn checkedText(value: []const u8) ![]const u8 {
    if (!std.unicode.utf8ValidateSlice(value)) return error.InvalidText;
    for (value) |c| if (std.ascii.isControl(c)) return error.InvalidText;
    const trimmed = std.mem.trim(u8, value, " ");
    if (trimmed.len == 0) return error.Required;
    return trimmed;
}

pub fn segment(value: []const u8, folder: bool) ![]const u8 {
    var name = try checkedText(value);
    if (!folder and std.mem.endsWith(u8, name, suffix)) {
        name = try checkedText(name[0 .. name.len - suffix.len]);
        if (std.mem.endsWith(u8, name, suffix)) return error.InvalidName;
    }
    if (name[0] == '.' or name[name.len - 1] == '.' or std.mem.indexOfAny(u8, name, "/\\:*?\"<>|") != null) return error.InvalidName;
    if (name.len + (if (folder) @as(usize, 0) else suffix.len) > 255) return error.NameTooLong;
    return name;
}

pub fn target(store: Store, parent: []const u8, value: []const u8, folder: bool) ![]u8 {
    const name = try segment(value, folder);
    try store.requireDir(parent);
    const path = try std.mem.concat(store.allocator, u8, &.{ parent, if (parent.len == 0) "" else "/", name, if (folder) "" else suffix });
    errdefer store.allocator.free(path);
    if (try store.backend.exists(store.io, path)) return error.PathAlreadyExists;
    return path;
}

pub fn scan(store: Store) !storage.DiscoveryResult {
    var disc = try store.discoverLevels();
    errdefer disc.deinit();
    if (!disc.complete) return error.IncompleteScan;
    return disc;
}

fn freshId(store: Store, stem: []const u8, active: []const u8) ![]u8 {
    const a = store.allocator;
    var disc = try scan(store);
    defer disc.deinit();
    var buf: [255]u8 = undefined;
    var n: usize = 0;
    var gap = false;
    for (stem) |c| {
        if (!std.ascii.isAlphanumeric(c)) {
            gap = n != 0;
            continue;
        }
        if (gap) {
            buf[n] = '_';
            n += 1;
            gap = false;
        }
        buf[n] = std.ascii.toLower(c);
        n += 1;
    }
    const slug = if (n == 0) "level" else buf[0..n];
    var i: usize = 1;
    while (true) : (i += 1) {
        const id = if (i == 1) try a.dupe(u8, slug) else try std.fmt.allocPrint(a, "{s}_{d}", .{ slug, i });
        if (!std.mem.eql(u8, active, id) and !disc.containsId(id, null)) return id;
        a.free(id);
    }
}

pub fn starter(store: Store, path: []const u8, active: []const u8) !Level {
    const a = store.allocator;
    const name = try segment(z.path.basename(path), false);
    const id = try freshId(store, name, active);
    defer a.free(id);
    var level = try adapter.createStarterLevel(a);
    errdefer level.deinit(a);
    try level.setName(a, name);
    try level.setId(a, id);
    try store.requireDir(z.path.dirname(path) orelse "");
    try store.saveLevelJson(path, &level, .{ .exclusive = true });
    return level;
}

pub fn duplicate(store: Store, source: []const u8, parent: []const u8, active: []const u8) ![]u8 {
    const a = store.allocator;
    var level = try store.loadLevelJson(source);
    defer level.deinit(a);
    const name = try segment(z.path.basename(source), false);
    const same_parent = std.mem.eql(u8, parent, z.path.dirname(source) orelse "");
    var i: usize = if (same_parent) 1 else 0;
    while (true) : (i += 1) {
        const stem = if (i == 0)
            try a.dupe(u8, name)
        else if (i == 1)
            try std.fmt.allocPrint(a, "{s}_copy", .{name})
        else
            try std.fmt.allocPrint(a, "{s}_copy_{d}", .{ name, i });
        defer a.free(stem);
        const path = target(store, parent, stem, false) catch |err| if (err == error.PathAlreadyExists) continue else return err;
        errdefer a.free(path);
        const id = try freshId(store, stem, active);
        defer a.free(id);
        try level.setId(a, id);
        try store.saveLevelJson(path, &level, .{ .exclusive = true });
        return path;
    }
}

test "exclusive starters, safe names, hidden and active fallback IDs and repeated copies" {
    const t = std.testing;
    const a = t.allocator;
    var m = z.MemoryBackend.init(a);
    defer m.deinit();
    const store: Store = .{ .allocator = a, .io = t.io, .backend = z.backend(&m) };
    for ([_][]const u8{ "", ".", "..", "   ", ".secret", "../bad", "a/b", "a\\b", "bad:", "a.level.json.level.json", "\x00" }) |bad| {
        if (segment(bad, false)) |_| return error.Unsafe else |_| {}
    }
    var src = try adapter.createStarterLevel(a);
    defer src.deinit(a);
    try src.setId(a, "level");
    try store.saveLevelJson(".hidden/h.level.json", &src, .{});
    try store.createDir("data");
    const key = try target(store, "data", " 界.level.json ", false);
    defer a.free(key);
    try t.expectEqualStrings("data/界.level.json", key);
    var level = try starter(store, key, "level_2");
    defer level.deinit(a);
    try t.expectEqualStrings("level_3", level.id);
    try t.expectEqualStrings("界", level.name);
    try t.expectError(error.PathAlreadyExists, starter(store, key, ""));
    try t.expectError(error.PathAlreadyExists, target(store, "data", "界", false));
    const first = try duplicate(store, key, "data", level.id);
    defer a.free(first);
    const second = try duplicate(store, key, "data", level.id);
    defer a.free(second);
    try t.expectEqualStrings("data/界_copy.level.json", first);
    try t.expectEqualStrings("data/界_copy_2.level.json", second);
    var copy = try store.loadLevelJson(first);
    defer copy.deinit(a);
    var other = try store.loadLevelJson(second);
    defer other.deinit(a);
    try t.expect(!std.mem.eql(u8, copy.id, other.id) and !std.mem.eql(u8, copy.id, level.id));
    try copy.setId(a, level.id);
    try t.expect(copy.eql(&level));
}
