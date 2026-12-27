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

pub fn metadata(h: *Host, edit: c.Metadata) !void {
    const value = try author.checkedText(edit.value);
    if (edit.field == .id and !std.mem.eql(u8, h.editor.level.id, value)) {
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
            const source = try resolve(h, cmd.generation, clip.path);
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
            self.deletion = try Deletion.preview(h, path, item.folder);
            h.overlay = .deletion;
        },
    }
}

pub fn request(self: *Self, h: *Host, p: Pending) !void {
    defer if (self.pending == null) p.deinit(h.allocator);
    try h.commitInspectorDragIfOpen();
    if (h.editor.isDirty()) {
        self.pending = p;
        h.overlay = .unsaved;
        return;
    }
    try self.execute(h, p);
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
    const current = try Deletion.preview(h, path, d.view.folder);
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
