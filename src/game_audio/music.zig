//! Scene-driven background music controller (`MusicController`).
//!
//! Owns the heap-pinned procedural `MusicSynthPair` fallback, resolves disk
//! `.ogg` tracks vs. procedural synth streams during initialization, and drives
//! mood crossfades and modal `.music` bus ducking from `AudioSceneDirective`.

const std = @import("std");
const zaudio = @import("zaudio");
const schema_mod = @import("schema.zig");
const music_synth = @import("music_synth.zig");
const context = @import("context.zig");

pub const GameAudioSchema = schema_mod.GameAudioSchema;
pub const StreamId = GameAudioSchema.StreamId;
pub const MusicMood = context.MusicMood;

/// Disk file paths for streamed music tracks (`null` uses the procedural `TronMusicSynth`).
pub const MusicTrackPaths = struct {
    bgm_title: ?[:0]const u8 = null,
    bgm_play: ?[:0]const u8 = null,

    pub const shipped_files: MusicTrackPaths = .{
        .bgm_title = "assets/music/menu_of_the_void.ogg",
        .bgm_play = "assets/music/orbital_mechanics.ogg",
    };
};

/// Active backing source resolved for a music stream slot.
pub const ActiveStreamSource = enum {
    procedural,
    file,
};

pub const MusicController = struct {
    music_synths: *music_synth.MusicSynthPair,
    active_music: ?StreamId = null,
    music_ducked: bool = false,
    stream_sources: [GameAudioSchema.stream_count]ActiveStreamSource = @splat(.procedural),

    pub fn init(allocator: std.mem.Allocator, engine: anytype, paths: MusicTrackPaths) !MusicController {
        const music_synths = try allocator.create(music_synth.MusicSynthPair);
        errdefer allocator.destroy(music_synths);
        music_synths.* = music_synth.MusicSynthPair.init();

        var stream_sources: [GameAudioSchema.stream_count]ActiveStreamSource = @splat(.procedural);
        stream_sources[GameAudioSchema.streamIndex(.bgm_title)] = try loadMusicTrack(
            engine,
            .bgm_title,
            paths.bgm_title,
            .{ .procedural = music_synths.title.streamDesc() },
        );
        errdefer engine.unloadStream(.bgm_title);

        stream_sources[GameAudioSchema.streamIndex(.bgm_play)] = try loadMusicTrack(
            engine,
            .bgm_play,
            paths.bgm_play,
            .{ .procedural = music_synths.play.streamDesc() },
        );

        return .{
            .music_synths = music_synths,
            .stream_sources = stream_sources,
        };
    }

    /// Must be called after `AudioEngine.deinit()` so no active stream callback
    /// references `music_synths`.
    pub fn deinit(self: *MusicController, allocator: std.mem.Allocator) void {
        allocator.destroy(self.music_synths);
    }

    pub fn activeStream(self: *const MusicController) ?StreamId {
        return self.active_music;
    }

    pub fn streamSourceKind(self: *const MusicController, id: StreamId) ActiveStreamSource {
        return self.stream_sources[GameAudioSchema.streamIndex(id)];
    }

    pub fn update(self: *MusicController, ctx: anytype) void {
        const directive = ctx.directive;
        const desired_stream: StreamId = if (directive.music_mood) |mood| switch (mood) {
            .title => .bgm_title,
            .play => .bgm_play,
        } else self.active_music orelse .bgm_title;

        if (self.active_music == null) {
            ctx.engine.playStream(desired_stream, .{ .fade_in_sec = 0.5 });
            self.active_music = desired_stream;
        } else if (self.active_music.? != desired_stream) {
            ctx.engine.crossfadeStreams(self.active_music.?, desired_stream, 0.75);
            self.active_music = desired_stream;
        }

        if (directive.duck_music != self.music_ducked) {
            ctx.engine.duckBus(.music, if (directive.duck_music) 0.35 else 1.0, 0.25);
            self.music_ducked = directive.duck_music;
        }
    }

    fn loadMusicTrack(
        engine: anytype,
        id: StreamId,
        opt_path: ?[:0]const u8,
        fallback: zaudio.StreamSource,
    ) !ActiveStreamSource {
        if (opt_path) |path| {
            if (engine.loadStream(id, .{ .file = path })) {
                return .file;
            } else |_| {}
        }
        try engine.loadStream(id, fallback);
        return .procedural;
    }
};

// ====================================================================
// UNIT TESTS
// ====================================================================

const testing = std.testing;
const gravity_sniper = @import("gravity_sniper");

test "MusicController resolves file vs procedural streams, crossfades moods, and ducks music" {
    var nb = zaudio.NullBackend.init(testing.allocator);
    defer nb.deinit();

    const Engine = zaudio.AudioEngine(GameAudioSchema, zaudio.NullBackend);
    var engine = try Engine.init(&nb, .{});
    var music = MusicController.init(testing.allocator, &engine, .{
        .bgm_title = "",
        .bgm_play = MusicTrackPaths.shipped_files.bgm_play,
    }) catch |err| {
        engine.deinit();
        return err;
    };
    defer {
        engine.deinit();
        music.deinit(testing.allocator);
    }

    try testing.expectEqual(ActiveStreamSource.procedural, music.streamSourceKind(.bgm_title));
    try testing.expectEqual(ActiveStreamSource.file, music.streamSourceKind(.bgm_play));

    const listener = zaudio.SpatialListener.forArena(gravity_sniper.types.WORLD_WIDTH, gravity_sniper.types.WORLD_HEIGHT);
    const snap: gravity_sniper.RenderSnapshot = .{};

    // Start title mood
    var ctx: context.AudioCtx(zaudio.NullBackend) = .{
        .engine = &engine,
        .listener = &listener,
        .snapshot = &snap,
        .directive = .{ .music_mood = .title, .duck_music = false },
        .dt = 0.05,
    };
    music.update(&ctx);
    engine.update(ctx.dt);
    try testing.expectEqual(@as(?StreamId, .bgm_title), music.activeStream());
    try testing.expect(engine.isStreamPlaying(.bgm_title));

    // Crossfade to play mood and duck
    ctx.directive = .{ .music_mood = .play, .duck_music = true };
    ctx.dt = 0.25;
    music.update(&ctx);
    engine.update(ctx.dt);
    try testing.expectEqual(@as(?StreamId, .bgm_play), music.activeStream());
    try testing.expectApproxEqAbs(@as(f32, 0.35), engine.busDuckGain(.music), 1e-4);

    // Inherit mood when music_mood is null and unduck
    ctx.directive = .{ .music_mood = null, .duck_music = false };
    music.update(&ctx);
    engine.update(ctx.dt);
    try testing.expectEqual(@as(?StreamId, .bgm_play), music.activeStream());
    try testing.expectApproxEqAbs(@as(f32, 1.0), engine.busDuckGain(.music), 1e-4);
}
