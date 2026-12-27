//! First save for both an edited draft and a new browser document.
const std = @import("std");
const zlevel = @import("zlevel_editor");
const content_storage = @import("../platform/content_storage.zig");

/// Publish once at an unused path. Commit the generated ID to the editor only
/// after the exclusive write succeeds, leaving the draft intact on failure.
pub fn saveNewLevel(store: content_storage.Store, level: *zlevel.format.Level) ![]u8 {
    const a = store.allocator;
    var num: usize = 1;
    while (true) : (num += 1) {
        const path = try std.fmt.allocPrint(a, "custom_{d:0>2}.level.json", .{num});
        errdefer a.free(path);
        if (try store.backend.exists(store.io, path)) {
            a.free(path);
            continue;
        }
        var doc = level.*;
        doc.id = try a.dupe(u8, path[0 .. path.len - ".level.json".len]);
        errdefer a.free(doc.id);
        try store.saveLevelJson(path, &doc, .{ .exclusive = true });
        a.free(level.id);
        level.id = doc.id;
        return path;
    }
}

test "first save skips existing paths and persists the draft with its new ID" {
    const t = std.testing;
    const z = @import("zstorage");
    const a = t.allocator;
    var mem = z.MemoryBackend.init(a);
    defer mem.deinit();
    const store: content_storage.Store = .{ .io = t.io, .allocator = a, .backend = z.backend(&mem) };
    try store.backend.writeAtomic(t.io, a, "custom_01.level.json", "reserved");
    var draft = try @import("gravity_sniper").level_adapter.createStarterLevel(a);
    defer draft.deinit(a);
    try draft.setMeta(a, "par", .{ .int = 7 });
    const path = try saveNewLevel(store, &draft);
    defer a.free(path);
    try t.expectEqualStrings("custom_02.level.json", path);
    try t.expectEqualStrings("custom_02", draft.id);
    var loaded = try store.loadLevelJson(path);
    defer loaded.deinit(a);
    try t.expect(draft.eql(&loaded));
    try t.expectError(error.PathAlreadyExists, store.saveLevelJson(path, &draft, .{ .exclusive = true }));
    const original = try store.backend.readAll(t.io, a, "custom_01.level.json", .{});
    defer a.free(original);
    try t.expectEqualStrings("reserved", original);
}
