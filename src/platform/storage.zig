//! Local persistent leaderboard and user settings I/O at the platform boundary.
//!
//! Bridges `gravity_sniper.LeaderboardStore`, `ui/display.DisplayConfig`,
//! `ui/audio.AudioConfig`, and `KeyBindings` to atomic local disk storage via `zstorage`
//! with graceful fallback when files are missing or malformed.
//! Level and pack content discovery/authoring lives in `content_storage.zig`.
const std = @import("std");
const gravity_sniper = @import("gravity_sniper");
const controls = @import("controls.zig");
const z = @import("zstorage");
const shipped = @import("assets");
const render = @import("../game_render/root.zig");
const content_storage = @import("content_storage.zig");
const ui_audio = @import("../ui/audio.zig");
const ui_display = @import("../ui/display.zig");

pub const LeaderboardStore = gravity_sniper.LeaderboardStore;
pub const DisplayConfig = ui_display.DisplayConfig;
pub const AudioConfig = ui_audio.AudioConfig;
pub const KeyBindings = controls.KeyBindings;
pub const LoadedSettings = struct {
    display: DisplayConfig = .{},
    audio: AudioConfig = .{},
    bindings: KeyBindings = KeyBindings.defaults(),
};

pub const GameStorageSchema = z.Schema(.{
    .config = .read_write,
    .save = .read_write,
    .levels = .read_write,
    .assets = .read_only,
});

pub const Options = struct {
    env: ?*const std.process.Environ.Map = null,
    portable: bool = false,
};

pub const AssetStore = struct {
    io: std.Io,
    backend: z.Backend,

    pub const fonts = [_][]const u8{ "fonts/OpenSans-Regular.ttf", "fonts/OpenSans-Semibold.ttf" };

    pub fn shaderKey(id: render.ShaderId) []const u8 {
        return switch (id) {
            inline else => |tag| "shaders/" ++ @tagName(tag) ++ ".fs",
        };
    }

    pub fn shader(self: AssetStore, a: std.mem.Allocator, id: render.ShaderId) ![:0]u8 {
        return self.backend.readAllZ(self.io, a, shaderKey(id), .{});
    }

    /// Sources are only needed until the backend compiles them at pipeline init.
    pub fn shaders(self: AssetStore, arena: std.mem.Allocator) !render.GameRenderSchema.ShadersInit {
        var sources = render.headlessShaders();
        inline for (comptime std.meta.tags(render.ShaderId)) |id| {
            @field(sources, @tagName(id)).fragment_src = try self.shader(arena, id);
        }
        return sources;
    }
};

/// All borrowed mount targets live at stable addresses until destroy.
pub const GameStorage = struct {
    allocator: std.mem.Allocator,
    paths: z.AppPaths,
    vfs: z.Vfs,
    config: z.FsBackend,
    save: z.FsBackend,
    levels: z.FsBackend = .{ .root = content_storage.DEFAULT_LEVELS_DIR },
    dev: z.FsBackend = .{ .root = "assets" },
    cwd: z.FsBackend = .{},
    embedded: z.EmbedBackend = embeddedAssets(),
    persistence: Persistence,

    fn embeddedAssets() z.EmbedBackend {
        @setEvalBranchQuota(100000);
        return comptime blk: {
            const ids = std.meta.tags(render.ShaderId);
            const fonts = AssetStore.fonts;
            var files: [fonts.len + ids.len]z.EmbedBackend.File = undefined;
            for (fonts, 0..) |key, i| files[i] = .{ .key = key, .bytes = shipped.bytes(key) };
            for (ids, fonts.len..) |id, i| {
                const key = AssetStore.shaderKey(id);
                files[i] = .{ .key = key, .bytes = shipped.bytes(key) };
            }
            const table = files;
            break :blk z.EmbedBackend.init(&table);
        };
    }

    pub fn assets(self: *GameStorage) AssetStore {
        return .{ .io = self.persistence.io, .backend = self.mount(.assets) };
    }

    pub fn create(a: std.mem.Allocator, io: std.Io, opts: Options) !*GameStorage {
        const self = try a.create(GameStorage);
        errdefer a.destroy(self);
        const paths = try z.AppPaths.resolve(a, .{ .app_id = "gravity_sniper", .env = opts.env, .portable_root = if (opts.portable) "." else null });
        self.* = .{
            .allocator = a,
            .paths = paths,
            .vfs = z.Vfs.init(a),
            .config = .{ .root = paths.config_dir },
            .save = .{ .root = paths.data_dir },
            .persistence = .{
                .io = io,
                .allocator = a,
                .mounts = .{ .vfs = &self.vfs },
                .legacy = if (opts.portable) null else z.backend(&self.cwd),
            },
        };
        errdefer paths.deinit(a);
        errdefer self.vfs.deinit();
        const mounts = self.persistence.mounts;
        try mounts.mount(.config, z.backend(&self.config), .read_write);
        try mounts.mount(.save, z.backend(&self.save), .read_write);
        try mounts.mount(.levels, z.backend(&self.levels), .read_write);
        try mounts.mount(.assets, z.backend(&self.embedded), .read_only);
        if (@import("app_build_options").enable_debug_io) try mounts.mount(.assets, z.backend(&self.dev), .read_only);
        return self;
    }

    pub fn destroy(self: *GameStorage) void {
        self.vfs.deinit();
        self.paths.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    pub fn content(self: *GameStorage) content_storage.Store {
        return .{ .io = self.persistence.io, .allocator = self.allocator, .backend = self.mount(.levels) };
    }

    pub fn mount(self: *GameStorage, comptime tag: GameStorageSchema.Mount) z.Backend {
        return self.persistence.mounts.mountBackend(tag) catch unreachable;
    }
};

pub const Persistence = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    mounts: GameStorageSchema,
    legacy: ?z.Backend = null,

    // Only a missing modern file permits migration. Keep the original untouched.
    fn load(self: Persistence, comptime tag: GameStorageSchema.Mount, comptime key: []const u8) ?[]u8 {
        return self.mounts.readAll(self.io, self.allocator, tag, key, .{}) catch |err| {
            if (err != error.FileNotFound) return null;
            const legacy = self.legacy orelse return null;
            return legacy.readAll(self.io, self.allocator, "gravity_sniper_" ++ key, .{}) catch null;
        };
    }

    pub fn loadLeaderboard(self: Persistence) LeaderboardStore {
        const bytes = self.load(.save, "leaderboard.txt") orelse return LeaderboardStore.init();
        defer self.allocator.free(bytes);
        return LeaderboardStore.deserialize(self.allocator, bytes) catch LeaderboardStore.init();
    }

    pub fn saveLeaderboard(self: Persistence, store: *const LeaderboardStore) !void {
        var out: std.Io.Writer.Allocating = .init(self.allocator);
        defer out.deinit();
        try store.serialize(&out.writer);
        try self.mounts.writeAtomic(self.io, self.allocator, .save, "leaderboard.txt", out.written());
    }

    pub fn loadSettings(self: Persistence) LoadedSettings {
        const bytes = self.load(.config, "settings.txt") orelse return .{};
        defer self.allocator.free(bytes);
        return deserializeSettings(bytes);
    }

    pub fn saveSettings(self: Persistence, display: DisplayConfig, audio: AudioConfig, bindings: *const KeyBindings) !void {
        var out: std.Io.Writer.Allocating = .init(self.allocator);
        defer out.deinit();
        try serializeSettings(display, audio, bindings, &out.writer);
        try self.mounts.writeAtomic(self.io, self.allocator, .config, "settings.txt", out.written());
    }
};

pub fn serializeSettings(
    display_cfg: DisplayConfig,
    audio_cfg: AudioConfig,
    bindings: *const KeyBindings,
    writer: anytype,
) !void {
    try writer.writeAll("# Gravity Sniper settings\n");
    try ui_display.serializeDisplayConfig(display_cfg, writer);
    try ui_audio.serializeAudioConfig(audio_cfg, writer);
    for (controls.GameAction.all) |action| {
        try writer.print("bind.{s}={d}\n", .{ @tagName(action), bindings.get(action) });
    }
}

pub fn deserializeSettings(bytes: []const u8) LoadedSettings {
    var out: LoadedSettings = .{};
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..eq], " \t");
        const val = std.mem.trim(u8, line[eq + 1 ..], " \t");

        if (ui_display.parseDisplayLine(&out.display, key, val)) continue;
        if (ui_audio.parseAudioLine(&out.audio, key, val)) continue;

        if (std.mem.startsWith(u8, key, "bind.")) {
            const action_name = key["bind.".len..];
            if (std.meta.stringToEnum(controls.GameAction, action_name)) |action| {
                if (std.fmt.parseInt(c_int, val, 10)) |keycode| {
                    _ = out.bindings.rebind(action, keycode);
                } else |_| {}
            }
        }
    }
    return out;
}

// ====================================================================
// TESTS
// ====================================================================

const testing = std.testing;

test "storage - per-pack leaderboard save and load round-trip cleanly and missing file falls back empty" {
    const io = testing.io;
    const alloc = testing.allocator;
    const fixtures = gravity_sniper.test_fixtures;

    var mem = z.MemoryBackend.init(testing.allocator);
    defer mem.deinit();
    var vfs = z.Vfs.init(testing.allocator);
    defer vfs.deinit();
    const db: Persistence = .{ .io = io, .allocator = testing.allocator, .mounts = .{ .vfs = &vfs }, .legacy = z.backend(&mem) };
    try db.mounts.mount(.save, z.backend(&mem), .read_write);
    var missing = db.loadLeaderboard();
    defer missing.deinit(alloc);
    try testing.expectEqual(@as(usize, 0), missing.packs.items.len);

    var pack10 = try fixtures.createTestPack(alloc);
    defer pack10.deinit(alloc);
    var pack3 = try fixtures.createMiniPack(alloc, "01_black_hole", "Chapter 1", 1);
    defer pack3.deinit(alloc);

    var store = LeaderboardStore.init();
    defer store.deinit(alloc);
    _ = try store.recordCourseRun(alloc, &pack10, .course, "ZIG", &.{ 2, 2, 3, 2, 3, 3, 3, 3, 4, 3 });
    _ = try store.recordCourseRun(alloc, &pack10, .course, "ACE", &.{ 1, 2, 2, 3, 3, 3, 2, 3, 3, 4 });
    _ = try store.recordCourseRun(alloc, &pack3, .course, "SOLO", &.{ 2, 2, 2 });

    var legacy: std.Io.Writer.Allocating = .init(alloc);
    defer legacy.deinit();
    try store.serialize(&legacy.writer);
    try z.backend(&mem).writeAtomic(io, alloc, "gravity_sniper_leaderboard.txt", legacy.written());
    var migrated = db.loadLeaderboard();
    defer migrated.deinit(alloc);
    try testing.expectEqual(2, migrated.packs.items.len);
    try db.saveLeaderboard(&migrated);
    try z.backend(&mem).delete(io, "gravity_sniper_leaderboard.txt");
    var loaded = db.loadLeaderboard();
    defer loaded.deinit(alloc);

    const b10 = loaded.findPack(pack10.idSlice()).?;
    try testing.expectEqual(@as(usize, 2), b10.course_board.count);
    try testing.expectEqualStrings("ACE", b10.course_board.slice()[0].name.slice());
    try testing.expectEqual(@as(u32, 26), b10.course_board.slice()[0].strokes);
    try testing.expectEqual(@as(u32, 1), b10.stage_boards[0].slice()[0].strokes);

    const b3 = loaded.findPack("01_black_hole").?;
    try testing.expectEqual(@as(usize, 1), b3.course_board.count);
    try testing.expectEqual(@as(u32, 6), b3.course_board.slice()[0].strokes);
}

test "storage - settings save and load round-trip display, audio, and keybindings, and fall back safely" {
    const io = testing.io;
    var mem = z.MemoryBackend.init(testing.allocator);
    defer mem.deinit();
    var vfs = z.Vfs.init(testing.allocator);
    defer vfs.deinit();
    const db: Persistence = .{ .io = io, .allocator = testing.allocator, .mounts = .{ .vfs = &vfs }, .legacy = z.backend(&mem) };
    try db.mounts.mount(.config, z.backend(&mem), .read_write);
    const missing = db.loadSettings();
    try testing.expect(missing.display.eql(.{}));
    try testing.expect(missing.audio.eql(.{}));
    try testing.expectEqual(controls.defaultKey(.fire), missing.bindings.get(.fire));

    var kb = KeyBindings.defaults();
    try testing.expect(kb.rebind(.fire, @import("c.zig").rl.KEY_F));
    try testing.expect(kb.rebind(.aim_ccw, @import("c.zig").rl.KEY_LEFT));

    const cfg: DisplayConfig = .{
        .window_mode = .borderless,
        .window_resolution = .{ .width = 2560, .height = 1440 },
        .render_scale = .p150,
        .ui_scale = .p175,
    };
    const audio_cfg: AudioConfig = .{
        .master_volume = 65,
        .music_volume = 40,
        .sfx_volume = 95,
        .master_muted = false,
        .music_muted = true,
        .sfx_muted = false,
    };

    try z.backend(&mem).writeAtomic(io, testing.allocator, "gravity_sniper_settings.txt", "ui_scale=125\n");
    try testing.expectEqual(ui_display.UiScalePreset.p125, db.loadSettings().display.ui_scale);
    try db.saveSettings(cfg, audio_cfg, &kb);
    const loaded = db.loadSettings();
    try testing.expect(loaded.display.eql(cfg));
    try testing.expect(loaded.audio.eql(audio_cfg));
    try testing.expectEqual(@as(c_int, @import("c.zig").rl.KEY_F), loaded.bindings.get(.fire));
    try testing.expectEqual(@as(c_int, @import("c.zig").rl.KEY_LEFT), loaded.bindings.get(.aim_ccw));

    const legacy = deserializeSettings("window_mode=windowed\nui_scale=125\n");
    try testing.expect(legacy.audio.eql(.{}));
    try testing.expectEqual(ui_display.UiScalePreset.p125, legacy.display.ui_scale);

    try z.backend(&mem).writeAtomic(
        io,
        testing.allocator,
        "settings.txt",
        "not valid\nwindow_mode=bogus\naudio.master_volume=999\naudio.music_muted=wat\nbind.fire=xyz\n",
    );
    const corrupt = db.loadSettings();
    try testing.expect(corrupt.display.eql(.{}));
    try testing.expect(corrupt.audio.eql(.{}));
    try testing.expectEqual(controls.defaultKey(.fire), corrupt.bindings.get(.fire));
}

test "portable mounts use cwd and dev assets fall back to the embedded table" {
    const a = testing.allocator;
    const game = try GameStorage.create(a, testing.io, .{ .portable = true });
    defer game.destroy();
    try testing.expectEqualStrings(".", game.paths.config_dir);
    try testing.expectEqualStrings(".", game.paths.data_dir);
    try testing.expect(game.persistence.legacy == null);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    game.dev.dir = tmp.dir;
    const key = "shaders/bloom_extract.fs";
    try z.backend(&game.dev).writeAtomic(testing.io, a, key, "edited");
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const init_sources = try game.assets().shaders(arena.allocator());
    for (AssetStore.fonts) |font| try testing.expect(try game.mount(.assets).exists(testing.io, font));
    const b = game.mount(.assets);
    const bytes = try b.readAll(testing.io, a, key, .{});
    defer a.free(bytes);
    try testing.expectEqualStrings(bytes, init_sources.bloom_extract.fragment_src.?);
    try testing.expectEqualStrings(if (@import("app_build_options").enable_debug_io) "edited" else shipped.bytes(key), bytes);
    try z.backend(&game.dev).delete(testing.io, key);
    const fallback = try b.readAllZ(testing.io, a, key, .{});
    defer a.free(fallback);
    try testing.expectEqualStrings(shipped.bytes(key), fallback);
    try testing.expectError(error.ReadOnly, b.delete(testing.io, key));
}

test "Linux user roots persist to separate config and data directories" {
    if (@import("builtin").os.tag != .linux) return;
    const a = testing.allocator;
    const io = testing.io;
    var temp = testing.tmpDir(.{});
    defer temp.cleanup();
    const root = try temp.dir.realPathFileAlloc(io, ".", a);
    defer a.free(root);
    var env = std.process.Environ.Map.init(a);
    defer env.deinit();
    try env.put("HOME", root);
    const game = try GameStorage.create(a, io, .{ .env = &env });
    defer game.destroy();
    game.cwd.dir = temp.dir;
    try z.backend(&game.cwd).writeAtomic(io, a, "gravity_sniper_settings.txt", "ui_scale=125\n");
    const config = game.persistence.loadSettings();
    try testing.expectEqual(ui_display.UiScalePreset.p125, config.display.ui_scale);
    try game.persistence.saveSettings(config.display, config.audio, &config.bindings);
    var scores = game.persistence.loadLeaderboard();
    defer scores.deinit(a);
    try game.persistence.saveLeaderboard(&scores);
    const cwd = z.backend(&game.cwd);
    try testing.expect(try cwd.exists(io, ".config/gravity_sniper/settings.txt"));
    try testing.expect(try cwd.exists(io, ".local/share/gravity_sniper/leaderboard.txt"));
    try testing.expect(!try cwd.exists(io, "settings.txt"));
    try testing.expect(try cwd.exists(io, "gravity_sniper_settings.txt"));
}
