//! Owned continuations, file clipboard and confirmations. No borrowed UI path
//! survives a generation change. Disk operations run only in event dispatch.
const std = @import("std");
const z = @import("zstorage");
const c = @import("../ui/editor_contract.zig");
const author = @import("content_authoring.zig");
const storage = @import("../platform/content_storage.zig");
const Host = @import("host.zig").EditorHost;
const adapter = @import("gravity_sniper").level_adapter;
const Allocator = std.mem.Allocator;
const Self = @This();

const Pending = union(enum) {
    open: []const u8,
    create: []const u8,
    exit,
    quit,
    fn deinit(self: Pending, a: Allocator) void {
        switch (self) {
            .open, .create => |path| a.free(path),
            else => {},
        }
    }
};
const Clipboard = struct { path: []const u8, cut: bool, folder: bool };
const Deletion = struct {
    view: c.DeletePreview,
    fingerprint: u64,
    fn preview(h: *Host, path: []const u8, folder: bool) !Deletion {
        const a = h.allocator;
        const meta = try h.store.backend.stat(h.store.io, path) orelse return error.FileNotFound;
        if ((meta.kind == .dir) != folder) return error.KindChanged;
        var hash = std.hash.Wyhash.init(0);
        hash.update(std.mem.asBytes(&meta.size));
        if (meta.mtime_ns) |time| hash.update(std.mem.asBytes(&time));
        var count: usize = 0;
        if (folder) {
            const rows = try h.store.inventory(a, path);
            defer z.freeList(a, rows);
            for (rows) |row| {
                if (row.meta.kind == .file) count += 1;
                hash.update(row.key);
                hash.update(&.{ 0, @backingInt(row.meta.kind) });
                hash.update(std.mem.asBytes(&row.meta.size));
                if (row.meta.mtime_ns) |time| hash.update(std.mem.asBytes(&time));
            }
        }
        return .{ .view = .{ .path = try a.dupe(u8, path), .folder = folder, .count = count, .dirty = affected(h, path) and h.editor.isDirty() }, .fingerprint = hash.final() };
    }
};

pending: ?Pending = null,
clipboard: ?Clipboard = null,
deletion: ?Deletion = null,
naming_save: bool = false,
field_error: ?[]const u8 = null,
change: c.TreeChange = .{},

pub fn deinit(self: *Self, a: Allocator) void {
    if (self.pending) |p| p.deinit(a);
    if (self.deletion) |d| a.free(d.view.path);
    self.clearClipboard(a);
    a.free(self.change.from);
    a.free(self.change.to);
}
fn clearClipboard(self: *Self, a: Allocator) void {
    if (self.clipboard) |clip| a.free(clip.path);
    self.clipboard = null;
}
fn publish(self: *Self, h: *Host, from: []const u8, to: []const u8, folder: bool) void {
    h.allocator.free(self.change.from);
    h.allocator.free(self.change.to);
    self.change = .{ .serial = self.change.serial +% 1, .from = from, .to = to, .folder = folder };
    refresh(h);
}
fn refresh(h: *Host) void {
    h.catalog_dirty = true;
    h.refreshLibrary() catch |err| h.setStatus(true, "Saved changes, listing stale ({s}). Refresh Explorer.", .{@errorName(err)});
}
fn affected(h: *Host, path: []const u8) bool {
    return author.within(path, h.active_file_path orelse return false);
}

pub fn errorMessage(err: anyerror) []const u8 {
    return switch (err) {
        error.Required => "Value cannot be empty.",
        error.InvalidText => "Invalid UTF-8 or control character.",
        error.InvalidName => "Invalid file or folder name.",
        error.NameTooLong => "Name is too long.",
        error.PathAlreadyExists => "That name already exists.",
        error.DuplicateId => "Level ID is already used.",
        error.IncompleteScan => "Cannot verify IDs: scan incomplete.",
        error.NotDir => "Destination is not a folder.",
        error.IsDir => "Target is a folder.",
        error.FileNotFound => "Target no longer exists.",
        error.StaleListing => "Explorer listing is stale.",
        error.InvalidPath => "Invalid destination path.",
        else => @errorName(err),
    };
}

pub fn metadata(h: *Host, edit: c.Metadata) !void {
    const value = try author.checkedText(edit.value);
    const current = switch (edit.field) {
        .name => h.editor.level.name,
        .id => h.editor.level.id,
    };
    if (std.mem.eql(u8, current, value)) return;
    if (edit.field == .id) {
        var disc = try author.scan(h.store);
        defer disc.deinit();
        if (disc.containsId(value, h.active_file_path)) return error.DuplicateId;
    }
    try h.commitInspectorDragIfOpen();
    _ = try @import("inspector_events.zig").applyInspectorEvent(&h.editor, .{ .metadata = .{ .field = edit.field, .value = value } });
    h.setStatus(false, "{s}", .{if (edit.field == .id) "ID updated. Existing clears remain under their previous ID." else "Level name updated."});
}

fn move(self: *Self, h: *Host, source: c.ExplorerItem, dest: []const u8, consume: bool) !void {
    const a = h.allocator;
    const old = try a.dupe(u8, source.path);
    errdefer a.free(old);
    const active = try author.rebase(a, h.active_file_path orelse "", old, dest);
    errdefer if (active) |p| a.free(p);
    const clip = if (self.clipboard) |cl| try author.rebase(a, cl.path, old, dest) else null;
    defer if (consume) {
        if (clip) |p| a.free(p);
    };
    errdefer if (!consume) {
        if (clip) |p| a.free(p);
    };
    try h.store.move(old, dest);
    if (active) |p| {
        a.free(h.active_file_path.?);
        h.active_file_path = p;
    }
    if (consume) self.clearClipboard(a) else if (clip) |p| {
        a.free(self.clipboard.?.path);
        self.clipboard.?.path = p;
    }
    h.setStatus(false, "Moved. Update campaign paths manually if published.", .{});
    self.publish(h, old, dest, source.folder);
}

fn resolve(h: *Host, generation: u64, path: []const u8) !c.ExplorerItem {
    const item = try h.library.resolve(generation, path);
    const meta = try h.store.backend.stat(h.store.io, path) orelse return error.FileNotFound;
    if ((meta.kind == .dir) != item.folder) return error.KindChanged;
    return item;
}
pub fn file(self: *Self, h: *Host, cmd: c.FileCommand) !void {
    const a = h.allocator;
    const item = try resolve(h, cmd.generation, cmd.path);
    const path = item.path;
    if (path.len == 0) switch (cmd.action) {
        .paste, .new_level, .new_folder, .save_as => {},
        else => return error.InvalidPath,
    };
    const parent = z.path.dirname(path) orelse "";
    switch (cmd.action) {
        .open => {
            if (item.folder) return error.IsDir;
            if (!item.valid) {
                h.setStatus(true, "Cannot open: {s}", .{item.diagnostic});
                return;
            }
            if (std.mem.eql(u8, path, h.active_file_path orelse "")) return;
            try self.request(h, .{ .open = try a.dupe(u8, path) });
        },
        .new_folder, .new_level, .save_as => {
            if (!item.folder) return error.NotDir;
            const dest = try author.target(h.store, path, cmd.value, cmd.action == .new_folder);
            if (cmd.action == .new_level) return self.request(h, .{ .create = dest });
            if (cmd.action == .save_as) {
                defer a.free(dest);
                if (!self.naming_save or h.active_file_path != null) return error.NoPendingSave;
                try self.save(h, dest);
                return;
            }
            errdefer a.free(dest);
            try h.store.createDir(dest);
            h.setStatus(false, "Created {s}", .{dest});
            self.publish(h, "", dest, true);
        },
        .rename => {
            const name = try author.segment(cmd.value, item.folder);
            const candidate = try std.mem.concat(a, u8, &.{ parent, if (parent.len == 0) "" else "/", name, if (item.folder) "" else ".level.json" });
            if (std.mem.eql(u8, candidate, path)) {
                a.free(candidate);
                return;
            }
            a.free(candidate);
            const dest = try author.target(h.store, parent, cmd.value, item.folder);
            errdefer a.free(dest);
            try self.move(h, item, dest, false);
        },
        .cut, .copy => {
            if (item.folder and cmd.action == .copy) return error.IsDir;
            const owned = try a.dupe(u8, path);
            self.clearClipboard(a);
            self.clipboard = .{ .path = owned, .cut = cmd.action == .cut, .folder = item.folder };
            h.setStatus(false, "File clipboard: {s}", .{path});
        },
        .duplicate, .paste, .move => {
            const clip = if (cmd.action == .paste) self.clipboard orelse return error.EmptyClipboard else Clipboard{ .path = path, .folder = item.folder, .cut = cmd.action == .move };
            const source = resolve(h, cmd.generation, clip.path) catch |err| {
                if (cmd.action == .paste and err == error.FileNotFound) self.clearClipboard(a);
                return err;
            };
            if (clip.folder != source.folder) return error.KindChanged;
            const dir = switch (cmd.action) {
                .duplicate => parent,
                .paste => path,
                .move => cmd.value,
                else => unreachable,
            };
            if (!(try resolve(h, cmd.generation, dir)).folder) return error.NotDir;
            if (clip.cut) {
                const dest = try z.path.joinKey(a, dir, z.path.basename(source.path));
                errdefer a.free(dest);
                try self.move(h, source, dest, cmd.action == .paste);
            } else {
                if (source.folder or !source.valid) return error.InvalidLevel;
                const dest = try author.duplicate(h.store, source.path, dir, h.editor.level.id);
                h.setStatus(false, "Copied saved file to {s}", .{dest});
                self.publish(h, "", dest, false);
            }
        },
        .delete => {
            try h.commitInspectorDragIfOpen();
            const next_del = try Deletion.preview(h, path, item.folder);
            if (self.deletion) |old_del| a.free(old_del.view.path);
            self.deletion = next_del;
            h.overlay = .deletion;
        },
    }
}

pub fn request(self: *Self, h: *Host, p: Pending) !void {
    var owned = p;
    defer owned.deinit(h.allocator);
    try h.commitInspectorDragIfOpen();
    if (h.editor.isDirty()) {
        if (self.pending) |old| old.deinit(h.allocator);
        self.pending = owned;
        owned = .exit;
        h.overlay = .unsaved;
        return;
    }
    try self.execute(h, owned);
}
fn execute(self: *Self, h: *Host, p: Pending) !void {
    const a = h.allocator;
    switch (p) {
        .exit, .quit => {
            h.solver.cancel();
            h.overlay = .none;
            h.exit_requested = true;
            h.quit_requested = p == .quit;
        },
        .open => |path| {
            var level = try h.store.loadLevelJson(path);
            defer level.deinit(a);
            var converted = try adapter.levelToHoleSpec(a, &level);
            defer converted.deinit(a);
            if (!converted.isValid()) return error.InvalidLevel;
            try h.applyLoadedLevel(&level, path);
        },
        .create => |path| {
            const key = try a.dupe(u8, path);
            errdefer a.free(key);
            var level = try author.starter(h.store, path, h.editor.level.id);
            defer level.deinit(a);
            try h.applyLoadedLevel(&level, path);
            self.publish(h, "", key, false);
        },
    }
}
fn resumePending(self: *Self, h: *Host) void {
    const p = self.pending orelse return;
    self.pending = null;
    defer p.deinit(h.allocator);
    self.execute(h, p) catch |err| h.setStatus(true, "Pending action failed: {s}", .{@errorName(err)});
}
pub fn save(self: *Self, h: *Host, first: ?[]const u8) !void {
    try h.commitInspectorDragIfOpen();
    h.overlay = .none;
    const path = h.active_file_path orelse first orelse {
        self.naming_save = true;
        return;
    };
    const a = h.allocator;
    if (first != null) {
        var disc = try author.scan(h.store);
        defer disc.deinit();
        if (disc.containsId(h.editor.level.id, null)) return error.DuplicateId;
        const owned = try a.dupe(u8, path);
        errdefer a.free(owned);
        try h.store.saveLevelJson(path, &h.editor.level, .{ .exclusive = true });
        h.active_file_path = owned;
        self.naming_save = false;
    } else {
        h.store.saveLevelJson(path, &h.editor.level, .{}) catch |err| {
            self.cancel(h);
            return err;
        };
    }
    h.editor.markSaved();
    h.setStatus(false, "Saved {s}", .{path});
    refresh(h);
    self.resumePending(h);
}
pub fn cancel(self: *Self, h: *Host) void {
    if (self.pending) |p| p.deinit(h.allocator);
    if (self.deletion) |d| h.allocator.free(d.view.path);
    self.pending = null;
    self.deletion = null;
    self.naming_save = false;
    h.overlay = .none;
}
pub fn respond(self: *Self, h: *Host, response: c.Response) !void {
    if (response == .cancel) return self.cancel(h);
    if (h.overlay == .unsaved) {
        switch (response) {
            .save => try self.save(h, null),
            .discard => {
                h.overlay = .none;
                self.resumePending(h);
            },
            else => {},
        }
    } else if (h.overlay == .deletion and response == .delete) try self.confirmDelete(h);
}

fn confirmDelete(self: *Self, h: *Host) !void {
    const d = self.deletion orelse return;
    const a = h.allocator;
    const path = d.view.path;
    const reset = affected(h, path);
    var starter = if (reset) try adapter.createStarterLevel(a) else null;
    defer if (starter) |*l| l.deinit(a);
    const current = Deletion.preview(h, path, d.view.folder) catch |err| {
        self.deletion = null;
        h.overlay = .none;
        defer a.free(path);
        self.recover(h, path);
        return err;
    };
    if (current.fingerprint != d.fingerprint or current.view.dirty != d.view.dirty) {
        a.free(path);
        self.deletion = current;
        h.setStatus(true, "Folder contents changed. Review and confirm again.", .{});
        return;
    }
    a.free(current.view.path);
    self.deletion = null;
    h.overlay = .none;
    h.store.remove(path, d.view.folder) catch |err| {
        defer a.free(path);
        self.recover(h, path);
        return err;
    };
    if (self.clipboard) |clip| if (author.within(path, clip.path)) self.clearClipboard(a);
    defer self.publish(h, path, "", d.view.folder);
    if (starter) |*l| try h.applyLoadedLevel(l, null);
    h.setStatus(false, "Deleted. Repair any published campaign paths manually.", .{});
}

fn recover(self: *Self, h: *Host, path: []const u8) void {
    if (affected(h, path) and !(h.store.backend.exists(h.store.io, h.active_file_path.?) catch false)) {
        h.allocator.free(h.active_file_path.?);
        h.active_file_path = null;
        h.editor.history.saved_state_id = null;
    }
    if (self.clipboard) |clip| if (!(h.store.backend.exists(h.store.io, clip.path) catch false)) self.clearClipboard(h.allocator);
    refresh(h);
}

const t = std.testing;

/// Wrapper backend that simulates a partial recursive delete failure or write failure.
const FaultBackend = struct {
    inner: *z.MemoryBackend,
    fail_write: bool = false,
    partial_delete_prefix: ?[]const u8 = null,
    partial_delete_keep: ?[]const u8 = null,

    pub const capabilities: z.BackendCapabilities = z.MemoryBackend.capabilities;
    pub fn stat(self: *FaultBackend, io: std.Io, k: []const u8) anyerror!?z.EntryMeta {
        return self.inner.stat(io, k);
    }
    pub fn openRead(self: *FaultBackend, io: std.Io, a: Allocator, k: []const u8) anyerror!z.ReadStream {
        return self.inner.openRead(io, a, k);
    }
    pub fn openWrite(self: *FaultBackend, io: std.Io, a: Allocator, k: []const u8, o: z.WriteOptions) anyerror!z.WriteStream {
        if (self.fail_write) return error.AccessDenied;
        return self.inner.openWrite(io, a, k, o);
    }
    pub fn createDir(self: *FaultBackend, io: std.Io, k: []const u8) anyerror!void {
        return self.inner.createDir(io, k);
    }
    pub fn rename(self: *FaultBackend, io: std.Io, k: []const u8, d: []const u8) anyerror!void {
        return self.inner.rename(io, k, d);
    }
    pub fn delete(self: *FaultBackend, io: std.Io, k: []const u8) anyerror!void {
        return self.inner.delete(io, k);
    }
    pub fn list(self: *FaultBackend, io: std.Io, a: Allocator, prefix: []const u8, o: z.ListOptions) anyerror![]z.ListEntry {
        return self.inner.list(io, a, prefix, o);
    }
    pub fn deleteDir(self: *FaultBackend, io: std.Io, k: []const u8, mode: z.Removal) anyerror!void {
        if (self.partial_delete_prefix) |pref| {
            if (std.mem.eql(u8, pref, k) and mode == .recursive) {
                const rows = try self.inner.list(io, self.inner.a, k, .{ .recursive = true });
                defer z.freeList(self.inner.a, rows);
                for (rows) |row| {
                    if (row.meta.kind != .file) continue;
                    if (self.partial_delete_keep) |keep| if (std.mem.eql(u8, row.key, keep)) continue;
                    try self.inner.delete(io, row.key);
                }
                return error.AccessDenied;
            }
        }
        return self.inner.deleteDir(io, k, mode);
    }
};

test "metadata edits validate, reject duplicates, undo cleanly and round-trip on save" {
    const a = t.allocator;
    var mem = z.MemoryBackend.init(a);
    defer mem.deinit();
    const store: storage.Store = .{ .allocator = a, .io = t.io, .backend = z.backend(&mem) };

    var other = try adapter.createStarterLevel(a);
    defer other.deinit(a);
    try other.setId(a, "taken_id");
    try store.saveLevelJson(".hidden/other.level.json", &other, .{});
    try other.setId(a, "main_id");
    try other.setName(a, "Original Name");
    try store.saveLevelJson("main.level.json", &other, .{});

    var h = try Host.init(store);
    defer h.deinit();
    try h.handleEvents(&.{.{ .file = .{ .action = .open, .generation = h.library.generation, .path = "main.level.json" } }});
    try t.expect(!h.editor.isDirty());

    // Blank and control characters rejected without dirtying.
    try h.handleEvents(&.{.{ .metadata = .{ .field = .name, .value = "   " } }});
    try t.expect(h.files.field_error != null and !h.editor.isDirty());
    try h.handleEvents(&.{.{ .metadata = .{ .field = .id, .value = "bad\x01id" } }});
    try t.expect(h.files.field_error != null and !h.editor.isDirty());

    // Duplicate ID against a hidden level rejected.
    try h.handleEvents(&.{.{ .metadata = .{ .field = .id, .value = "taken_id" } }});
    try t.expect(h.files.field_error != null and !h.editor.isDirty());
    try t.expectEqualStrings("main_id", h.editor.level.id);

    // Same value is a clean no-op.
    try h.handleEvents(&.{.{ .metadata = .{ .field = .name, .value = " Original Name " } }});
    try t.expect(h.files.field_error == null and !h.editor.isDirty() and !h.editor.canUndo());

    // Valid name and ID edits are undoable and mark dirty without renaming the file.
    try h.handleEvents(&.{.{ .metadata = .{ .field = .name, .value = "Renamed Level" } }});
    try t.expect(h.files.field_error == null and h.editor.isDirty());
    try t.expectEqualStrings("Renamed Level", h.editor.level.name);

    try h.handleEvents(&.{.{ .metadata = .{ .field = .id, .value = "fresh_id" } }});
    try t.expect(h.files.field_error == null and h.editor.isDirty());
    try t.expectEqualStrings("fresh_id", h.editor.level.id);
    try t.expectEqualStrings("main.level.json", h.active_file_path.?);

    // Undo restores ID, second undo restores Name and clears dirty.
    try h.handleEvents(&.{.undo});
    try t.expectEqualStrings("main_id", h.editor.level.id);
    try t.expect(h.editor.isDirty());
    try h.handleEvents(&.{.undo});
    try t.expectEqualStrings("Original Name", h.editor.level.name);
    try t.expect(!h.editor.isDirty());

    // Redo both, save, and verify round trip on disk.
    try h.handleEvents(&.{ .redo, .redo, .save_level });
    try t.expect(!h.editor.isDirty());
    var reloaded = try store.loadLevelJson("main.level.json");
    defer reloaded.deinit(a);
    try t.expectEqualStrings("Renamed Level", reloaded.name);
    try t.expectEqualStrings("fresh_id", reloaded.id);
}

test "clipboard copy/cut/paste, rename, ancestor rebasing, sibling isolation and stale targets" {
    const a = t.allocator;
    var mem = z.MemoryBackend.init(a);
    defer mem.deinit();
    const store: storage.Store = .{ .allocator = a, .io = t.io, .backend = z.backend(&mem) };

    var lvl = try adapter.createStarterLevel(a);
    defer lvl.deinit(a);
    try lvl.setId(a, "alpha_id");
    try store.saveLevelJson("a/sub/one.level.json", &lvl, .{});
    try lvl.setId(a, "sibling_id");
    try store.saveLevelJson("ab/sib.level.json", &lvl, .{});
    try store.createDir("dest");

    var h = try Host.init(store);
    defer h.deinit();

    // Open a/sub/one.level.json and dirty it.
    try h.handleEvents(&.{.{ .file = .{ .action = .open, .generation = h.library.generation, .path = "a/sub/one.level.json" } }});
    try h.handleEvents(&.{.{ .set_par = 7 }});
    try t.expect(h.editor.isDirty());

    // Copy reads saved source (par=3, not unsaved par=7) and pastes twice with distinct IDs.
    try h.handleEvents(&.{.{ .file = .{ .action = .copy, .generation = h.library.generation, .path = "a/sub/one.level.json" } }});
    try t.expect(h.files.clipboard != null);
    try h.handleEvents(&.{.{ .file = .{ .action = .paste, .generation = h.library.generation, .path = "a/sub" } }});
    try h.handleEvents(&.{.{ .file = .{ .action = .paste, .generation = h.library.generation, .path = "a/sub" } }});
    try t.expect(h.files.clipboard != null); // copy retains clipboard
    var c1 = try store.loadLevelJson("a/sub/one_copy.level.json");
    defer c1.deinit(a);
    var c2 = try store.loadLevelJson("a/sub/one_copy_2.level.json");
    defer c2.deinit(a);
    try t.expectEqual(@as(i64, 3), c1.getIntMeta("par", 0));
    try t.expect(!std.mem.eql(u8, c1.id, "alpha_id") and !std.mem.eql(u8, c1.id, c2.id));

    // Rename ancestor folder "a" -> "x": active path & clipboard rebase; "ab/sib.level.json" untouched.
    const stale_gen = h.library.generation;
    try h.handleEvents(&.{.{ .file = .{ .action = .rename, .generation = h.library.generation, .path = "a", .value = "x" } }});
    try t.expectEqualStrings("x/sub/one.level.json", h.active_file_path.?);
    try t.expectEqualStrings("x/sub/one.level.json", h.files.clipboard.?.path);
    try t.expectEqualStrings("alpha_id", h.editor.level.id);
    try t.expectEqual(@as(i64, 7), h.editor.level.getIntMeta("par", 0));
    try t.expect(h.editor.isDirty() and h.editor.canUndo());
    try t.expect(try store.backend.exists(t.io, "ab/sib.level.json"));

    // Stale generation is rejected without mutation.
    try h.handleEvents(&.{.{ .file = .{ .action = .rename, .generation = stale_gen, .path = "x", .value = "y" } }});
    try t.expect(h.status_is_error);
    try t.expectEqualStrings("x/sub/one.level.json", h.active_file_path.?);

    // Cycle move ("x" into "x/sub") rejected without mutation.
    try h.handleEvents(&.{.{ .file = .{ .action = .move, .generation = h.library.generation, .path = "x", .value = "x/sub" } }});
    try t.expect(h.status_is_error);
    try t.expectEqualStrings("x/sub/one.level.json", h.active_file_path.?);

    // Cut & Paste ancestor "x" into "dest" rebases active path and clears clipboard.
    try h.handleEvents(&.{.{ .file = .{ .action = .cut, .generation = h.library.generation, .path = "x" } }});
    try h.handleEvents(&.{.{ .file = .{ .action = .paste, .generation = h.library.generation, .path = "dest" } }});
    try t.expectEqualStrings("dest/x/sub/one.level.json", h.active_file_path.?);
    try t.expect(h.files.clipboard == null);
    try t.expect(h.editor.isDirty() and h.editor.canUndo());
    try t.expectEqualStrings("alpha_id", h.editor.level.id);

    // Saving after move writes to the rebased path.
    try h.handleEvents(&.{.save_level});
    try t.expect(!h.editor.isDirty());
    var moved_saved = try store.loadLevelJson("dest/x/sub/one.level.json");
    defer moved_saved.deinit(a);
    try t.expectEqual(@as(i64, 7), moved_saved.getIntMeta("par", 0));
}

test "unsaved changes guard: cancel, discard, save, pathless save_as, failure and exactly-once continuation" {
    const a = t.allocator;
    var mem = z.MemoryBackend.init(a);
    defer mem.deinit();
    var fault: FaultBackend = .{ .inner = &mem };
    const store: storage.Store = .{ .allocator = a, .io = t.io, .backend = z.backend(&fault) };

    var lvl = try adapter.createStarterLevel(a);
    defer lvl.deinit(a);
    try lvl.setId(a, "second_id");
    try store.saveLevelJson("second.level.json", &lvl, .{});

    var h = try Host.init(store);
    defer h.deinit();

    // Dirty pathless draft -> exit_editor prompts unsaved -> cancel keeps draft.
    try h.handleEvents(&.{.{ .set_par = 6 }});
    try h.handleEvents(&.{.exit_editor});
    try t.expectEqual(c.EditorOverlay.unsaved, h.overlay);
    try t.expect(!h.exit_requested);
    try h.handleEvents(&.{.{ .respond = .cancel }});
    try t.expectEqual(c.EditorOverlay.none, h.overlay);
    try t.expect(!h.exit_requested and h.editor.isDirty());

    // Open second.level.json while dirty -> Save triggers pathless naming_save -> cancel naming cancels continuation!
    try h.handleEvents(&.{.{ .file = .{ .action = .open, .generation = h.library.generation, .path = "second.level.json" } }});
    try t.expectEqual(c.EditorOverlay.unsaved, h.overlay);
    try h.handleEvents(&.{.{ .respond = .save }});
    try t.expect(h.files.naming_save);
    try h.handleEvents(&.{.{ .respond = .cancel }});
    try t.expect(!h.files.naming_save and h.files.pending == null);
    try t.expect(h.active_file_path == null and h.editor.isDirty());

    // Open second.level.json -> Save -> complete save_as -> saves draft AND opens second.level.json once!
    try h.handleEvents(&.{.{ .file = .{ .action = .open, .generation = h.library.generation, .path = "second.level.json" } }});
    try h.handleEvents(&.{.{ .respond = .save }});
    try h.handleEvents(&.{.{ .file = .{ .action = .save_as, .generation = h.library.generation, .value = "first" } }});
    try t.expect(!h.files.naming_save and h.files.pending == null);
    try t.expectEqualStrings("second.level.json", h.active_file_path.?);
    try t.expect(!h.editor.isDirty());
    var persisted = try store.loadLevelJson("first.level.json");
    defer persisted.deinit(a);
    try t.expectEqual(@as(i64, 6), persisted.getIntMeta("par", 0));

    // Failed save cancels continuation and preserves dirty draft.
    try h.handleEvents(&.{.{ .set_par = 8 }});
    try h.handleEvents(&.{.exit_editor});
    try t.expectEqual(c.EditorOverlay.unsaved, h.overlay);
    fault.fail_write = true;
    try h.handleEvents(&.{.{ .respond = .save }});
    fault.fail_write = false;
    try t.expect(!h.exit_requested and h.editor.isDirty() and h.files.pending == null);
    try t.expect(h.status_is_error);

    // Don't Save with a vanished target preserves the current draft.
    try h.handleEvents(&.{.{ .file = .{ .action = .open, .generation = h.library.generation, .path = "first.level.json" } }});
    try t.expectEqual(c.EditorOverlay.unsaved, h.overlay);
    try store.backend.delete(t.io, "first.level.json");
    try h.handleEvents(&.{.{ .respond = .discard }});
    try t.expectEqualStrings("second.level.json", h.active_file_path.?);
    try t.expectEqual(@as(i64, 8), h.editor.level.getIntMeta("par", 0));
    try t.expect(h.files.pending == null and h.status_is_error);

    // Don't Save with valid exit proceeds.
    try h.handleEvents(&.{.exit_editor});
    try h.handleEvents(&.{.{ .respond = .discard }});
    try t.expect(h.exit_requested);
}

test "recursive deletion preview, hidden count, changed inventory, cancel, active reset and partial failure recovery" {
    const a = t.allocator;
    var mem = z.MemoryBackend.init(a);
    defer mem.deinit();
    var fault: FaultBackend = .{ .inner = &mem };
    const store: storage.Store = .{ .allocator = a, .io = t.io, .backend = z.backend(&fault) };

    var lvl = try adapter.createStarterLevel(a);
    defer lvl.deinit(a);
    try lvl.setId(a, "in_pack");
    try store.saveLevelJson("pack/a.level.json", &lvl, .{});
    try store.backend.writeAtomic(t.io, a, "pack/.secret.txt", "hidden");
    try lvl.setId(a, "other_id");
    try store.saveLevelJson("other.level.json", &lvl, .{});

    var h = try Host.init(store);
    defer h.deinit();
    try h.handleEvents(&.{.{ .file = .{ .action = .open, .generation = h.library.generation, .path = "pack/a.level.json" } }});
    try h.handleEvents(&.{.{ .set_par = 5 }});
    try t.expect(h.editor.isDirty());

    // Delete preview counts both visible and hidden files (2) and flags dirty active draft.
    try h.handleEvents(&.{.{ .file = .{ .action = .delete, .generation = h.library.generation, .path = "pack" } }});
    try t.expectEqual(c.EditorOverlay.deletion, h.overlay);
    const del_view = h.buildUiView().deletion.?;
    try t.expect(del_view.folder and del_view.count == 2 and del_view.dirty);

    // Cancel keeps folder and active draft intact.
    try h.handleEvents(&.{.{ .respond = .cancel }});
    try t.expectEqual(c.EditorOverlay.none, h.overlay);
    try t.expect(try store.backend.exists(t.io, "pack/a.level.json"));

    // Deleting unrelated file preserves active dirty draft.
    try h.handleEvents(&.{.{ .file = .{ .action = .delete, .generation = h.library.generation, .path = "other.level.json" } }});
    try t.expect(!h.buildUiView().deletion.?.dirty);
    try h.handleEvents(&.{.{ .respond = .delete }});
    try t.expect(!try store.backend.exists(t.io, "other.level.json"));
    try t.expectEqualStrings("pack/a.level.json", h.active_file_path.?);
    try t.expect(h.editor.isDirty());

    // Changed inventory between preview and confirm forces re-confirmation!
    try h.handleEvents(&.{.{ .file = .{ .action = .delete, .generation = h.library.generation, .path = "pack" } }});
    try store.backend.writeAtomic(t.io, a, "pack/extra.txt", "new");
    try h.handleEvents(&.{.{ .respond = .delete }});
    try t.expectEqual(c.EditorOverlay.deletion, h.overlay);
    try t.expectEqual(@as(usize, 3), h.buildUiView().deletion.?.count);
    try t.expect(try store.backend.exists(t.io, "pack/a.level.json"));

    // Partial recursive failure removes pack/a.level.json, fails on remaining file -> preserves edits as pathless dirty draft!
    fault.partial_delete_prefix = "pack";
    fault.partial_delete_keep = "pack/.secret.txt";
    try h.handleEvents(&.{.{ .respond = .delete }});
    fault.partial_delete_prefix = null;
    try t.expect(h.status_is_error);
    try t.expect(h.active_file_path == null);
    try t.expect(h.editor.isDirty());
    try t.expectEqual(@as(i64, 5), h.editor.level.getIntMeta("par", 0));

    // Re-save inside pack, discard dirty draft to open it, then confirm full deletion -> resets to clean pathless starter with no undo history.
    try store.saveLevelJson("pack/reborn.level.json", &h.editor.level, .{});
    try h.refreshLibrary();
    try h.handleEvents(&.{.{ .file = .{ .action = .open, .generation = h.library.generation, .path = "pack/reborn.level.json" } }});
    try t.expectEqual(c.EditorOverlay.unsaved, h.overlay);
    try h.handleEvents(&.{.{ .respond = .discard }});
    try t.expectEqualStrings("pack/reborn.level.json", h.active_file_path.?);
    try h.handleEvents(&.{.{ .set_par = 7 }});
    try h.handleEvents(&.{.{ .file = .{ .action = .delete, .generation = h.library.generation, .path = "pack" } }});
    try h.handleEvents(&.{.{ .respond = .delete }});
    try t.expect(!try store.backend.exists(t.io, "pack"));
    try t.expect(h.active_file_path == null);
    try t.expect(!h.editor.isDirty() and !h.editor.canUndo());
}
