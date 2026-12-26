//! Gravity Sniper concrete scene union (`AppScene`), `zscene.Stack` instantiation,
//! audio-directive resolution, and scene dispatch helpers.
const std = @import("std");
const app_build_options = @import("app_build_options");
const gravity_sniper = @import("gravity_sniper");
const zscene = @import("zscene");
const game_audio = @import("../game_audio/root.zig");
const game_render = @import("../game_render/root.zig");
const ui_contract = @import("../ui/contract.zig");
const ui_shell = @import("../ui/shell.zig");

pub const services = @import("services.zig");
pub const title = @import("title.zig");
pub const gameplay = @import("gameplay.zig");
pub const editor = @import("editor.zig");
pub const practice_select = @import("practice_select.zig");
pub const leaderboard = @import("leaderboard.zig");
pub const pause = @import("pause.zig");
pub const settings = @import("settings.zig");

pub const AppServices = services.AppServices;
pub const AppContext = services.AppContext;
pub const FrameInput = services.FrameInput;
pub const NavInputMode = services.NavInputMode;
pub const UiViewContext = services.UiViewContext;
pub const DisplayConfirmState = services.DisplayConfirmState;

pub const TitleScene = title.TitleScene;
pub const GameplayScene = gameplay.GameplayScene;
pub const EditorScene = editor.EditorScene;
pub const PracticeSelectOverlay = practice_select.PracticeSelectOverlay;
pub const LeaderboardOverlay = leaderboard.LeaderboardOverlay;
pub const PauseOverlay = pause.PauseOverlay;
pub const SettingsOverlay = settings.SettingsOverlay;

pub const AppScene = union(enum) {
    title: TitleScene,
    gameplay: GameplayScene,
    editor: EditorScene,
    practice_select: PracticeSelectOverlay,
    leaderboard: LeaderboardOverlay,
    pause: PauseOverlay,
    settings: SettingsOverlay,

    pub fn buildUi(self: *const AppScene, ui: *ui_shell.UiShell, view: ui_contract.UiView, is_top: bool) void {
        switch (self.*) {
            inline else => |*s| s.buildUi(ui, view, is_top),
        }
    }

    pub fn handleUiEvent(
        self: *AppScene,
        ctx: *AppContext,
        cmds: *AppCommandQueue,
        ev: ui_contract.UiEvent,
    ) !bool {
        return switch (self.*) {
            inline else => |*s| try s.handleUiEvent(ctx, cmds, ev),
        };
    }

    pub fn audioDirective(self: *const AppScene) game_audio.AudioSceneDirective {
        return switch (self.*) {
            inline else => |*s| s.audioDirective(),
        };
    }

    /// Computes a stable opaque `u32` focus-scope key for `FocusNavigator`,
    /// combining scene tag and scene-local sub-state (e.g. summary screens or editor menu).
    pub fn focusKey(self: *const AppScene) u32 {
        const base: u32 = @as(u32, @intFromEnum(std.meta.activeTag(self.*))) + 1;
        const sub: u32 = switch (self.*) {
            .gameplay => |*g| g.focusSubKey(),
            .editor => |*e| e.focusSubKey(),
            else => 0,
        };
        return (base << 8) | (sub & 0xFF);
    }

    pub fn hintMode(self: *const AppScene) ui_contract.HintMode {
        return switch (self.*) {
            inline else => |*s| s.hintMode(),
        };
    }

    pub fn navInputMode(self: *const AppScene, svc: *const AppServices) NavInputMode {
        return switch (self.*) {
            inline else => |*s| s.navInputMode(svc),
        };
    }

    pub fn isTypingPlayerName(self: *const AppScene) bool {
        return switch (self.*) {
            .gameplay => |*g| g.isTypingPlayerName(),
            else => false,
        };
    }

    pub fn activeGame(self: *AppScene) ?*gravity_sniper.Game {
        return switch (self.*) {
            .title => |*t| t.game,
            .gameplay => |*g| g.game,
            else => null,
        };
    }

    pub fn activeGameConst(self: *const AppScene) ?*const gravity_sniper.Game {
        return switch (self.*) {
            .title => |*t| t.game,
            .gameplay => |*g| g.game,
            else => null,
        };
    }

    pub fn activeSnapshot(self: *const AppScene) ?*const gravity_sniper.RenderSnapshot {
        return switch (self.*) {
            .title => |*t| t.game.renderSnapshot(),
            .gameplay => |*g| g.game.renderSnapshot(),
            .editor => |*e| if (comptime app_build_options.enable_editor) e.activeSnapshot() else null,
            else => null,
        };
    }

    pub fn buildEditorView(self: *const AppScene) ?ui_contract.EditorView {
        return switch (self.*) {
            .editor => |*e| e.buildEditorView(),
            else => null,
        };
    }

    pub fn buildRenderOverlay(self: *const AppScene) ?game_render.EditorRenderOverlay {
        return switch (self.*) {
            .editor => |*e| e.buildRenderOverlay(),
            else => null,
        };
    }
};

pub const AppStack = zscene.Stack(AppScene, AppContext, .{
    .max_depth = 8,
    .max_commands = 16,
});
pub const AppCommandQueue = AppStack.CommandQueue;
pub const SceneId = AppStack.SceneId;

/// Resolves the effective presentation `AudioSceneDirective` by walking the active
/// visible scene stack top-down: the topmost scene declaring a non-null `music_mood`
/// selects the music track, and `duck_music` is `true` if any visible scene requests ducking.
pub fn resolveAudioDirective(stack: *const AppStack) game_audio.AudioSceneDirective {
    var out: game_audio.AudioSceneDirective = .{};
    const vis_start = stack.visibleStartIndex();
    var it = stack.topDownIndices();
    while (it.next()) |idx| {
        const d = stack.at(idx).audioDirective();
        if (out.music_mood == null and d.music_mood != null) {
            out.music_mood = d.music_mood;
        }
        if (d.duck_music) {
            out.duck_music = true;
        }
        if (idx == vis_start) break;
    }
    return out;
}

// ====================================================================
// TESTS
// ====================================================================

const testing = std.testing;

test "Root scenes isolate world state across Title -> Gameplay -> Title and clear input on suspend" {
    const fixtures = gravity_sniper.test_fixtures;
    var svc = AppServices.init(testing.allocator, null);
    defer svc.deinit();
    try svc.catalog.addPack(testing.allocator, try fixtures.createTestPack(testing.allocator));
    try svc.catalog.addPack(testing.allocator, try fixtures.createMiniPack(testing.allocator, "mini_3", "Mini 3", 2));
    svc.selectPack(0);

    var ctx: AppContext = .{ .services = &svc };
    var stack: AppStack = .{};
    defer stack.deinit(&ctx);
    var cmds: AppCommandQueue = .{};

    // Start at TitleScene -> preview Game synced to Hole 1 of pack 0 in .idle phase.
    try cmds.push(.title);
    try stack.applyCommands(&ctx, &cmds);
    try testing.expectEqual(@as(?SceneId, .title), stack.topId());
    const title_game = stack.top().?.title.game;
    try testing.expectEqual(gravity_sniper.types.RunPhase.idle, title_game.runState().phase);
    try testing.expectEqualStrings(fixtures.TEST_PACK_ID, title_game.activePack().idSlice());

    // Switching pack updates TitleScene preview world automatically.
    try testing.expect(try stack.topMut().?.handleUiEvent(&ctx, &cmds, .{ .step_pack = 1 }));
    try testing.expectEqualStrings("mini_3", stack.top().?.title.game.activePack().idSlice());

    // Launch Course -> GameplayScene owns a fresh isolated Game in .playing phase.
    try testing.expect(try stack.topMut().?.handleUiEvent(&ctx, &cmds, .start_course));
    try stack.applyCommands(&ctx, &cmds);
    try testing.expectEqual(@as(?SceneId, .gameplay), stack.topId());
    const gp_game = stack.top().?.gameplay.game;
    try testing.expectEqual(gravity_sniper.types.RunPhase.playing, gp_game.runState().phase);
    try testing.expectEqualStrings("mini_3", gp_game.activePack().idSlice());

    // Hold aim/fire input and push PauseOverlay -> onSuspend clears held & latched input.
    gp_game.setInput(.{ .aim_ccw = true, .fire = true });
    try cmds.push(.{ .pause = .{ .play_mode = .course, .hole_index = 1 } });
    try stack.applyCommands(&ctx, &cmds);
    try testing.expectEqual(@as(?SceneId, .pause), stack.topId());
    const stored_in = stack.at(0).gameplay.game.world.stores.input.get();
    try testing.expect(!stored_in.aim_ccw and !stored_in.fire);

    // Return to Title -> GameplayScene destroyed cleanly and fresh TitleScene initialized.
    try testing.expect(try stack.topMut().?.handleUiEvent(&ctx, &cmds, .return_to_title));
    try stack.applyCommands(&ctx, &cmds);
    try testing.expectEqual(@as(usize, 1), stack.depth());
    try testing.expectEqual(@as(?SceneId, .title), stack.topId());
    try testing.expectEqual(gravity_sniper.types.RunPhase.idle, stack.top().?.title.game.runState().phase);
}

test "Modal overlays compose cleanly via push/pop/reset across Title, Pause, PracticeSelect, and Settings" {
    const fixtures = gravity_sniper.test_fixtures;
    var svc = AppServices.init(testing.allocator, null);
    defer svc.deinit();
    try svc.catalog.addPack(testing.allocator, try fixtures.createTestPack(testing.allocator));
    svc.selectPack(0);

    var ctx: AppContext = .{ .services = &svc };
    var stack: AppStack = .{};
    defer stack.deinit(&ctx);
    var cmds: AppCommandQueue = .{};

    // Title -> Settings -> Escape -> Title
    try cmds.push(.title);
    try stack.applyCommands(&ctx, &cmds);
    try testing.expect(try stack.topMut().?.handleUiEvent(&ctx, &cmds, .open_settings));
    try stack.applyCommands(&ctx, &cmds);
    try testing.expectEqual(@as(usize, 2), stack.depth());
    try testing.expectEqual(@as(?SceneId, .settings), stack.topId());
    const d_title_settings = resolveAudioDirective(&stack);
    try testing.expectEqual(@as(?game_audio.MusicMood, .title), d_title_settings.music_mood);
    try testing.expect(d_title_settings.duck_music);

    ctx.input = .{ .game_input = .{ .pause_pressed = true } };
    try stack.update(&ctx, &cmds, 1.0 / 60.0);
    try stack.applyCommands(&ctx, &cmds);
    try testing.expectEqual(@as(usize, 1), stack.depth());
    try testing.expectEqual(@as(?SceneId, .title), stack.topId());

    // Practice Gameplay -> Pause -> PracticeSelect -> Esc -> Pause -> Settings -> Close -> Pause -> Resume -> Gameplay
    try cmds.reset(.{ .gameplay = .{ .practice = 3 } });
    try stack.applyCommands(&ctx, &cmds);
    ctx.input = .{ .game_input = .{ .pause_pressed = true } };
    try stack.update(&ctx, &cmds, 1.0 / 60.0);
    try stack.applyCommands(&ctx, &cmds);
    try testing.expectEqual(@as(?SceneId, .pause), stack.topId());

    // Pause -> Choose Hole -> PracticeSelect
    try testing.expect(try stack.topMut().?.handleUiEvent(&ctx, &cmds, .open_practice_select));
    try stack.applyCommands(&ctx, &cmds);
    try testing.expectEqual(@as(usize, 3), stack.depth());
    try testing.expectEqual(@as(?SceneId, .practice_select), stack.topId());

    // Escape in PracticeSelect pops back to Pause (NOT Title!)
    ctx.input = .{ .game_input = .{ .pause_pressed = true } };
    try stack.update(&ctx, &cmds, 1.0 / 60.0);
    try stack.applyCommands(&ctx, &cmds);
    try testing.expectEqual(@as(usize, 2), stack.depth());
    try testing.expectEqual(@as(?SceneId, .pause), stack.topId());

    // Pause -> Settings -> audio directive inherits .play and ducks music
    try testing.expect(try stack.topMut().?.handleUiEvent(&ctx, &cmds, .open_settings));
    try stack.applyCommands(&ctx, &cmds);
    try testing.expectEqual(@as(usize, 3), stack.depth());
    const d_pause_settings = resolveAudioDirective(&stack);
    try testing.expectEqual(@as(?game_audio.MusicMood, .play), d_pause_settings.music_mood);
    try testing.expect(d_pause_settings.duck_music);

    // Close Settings -> Pause -> Resume -> Gameplay
    try testing.expect(try stack.topMut().?.handleUiEvent(&ctx, &cmds, .close_settings));
    try stack.applyCommands(&ctx, &cmds);
    try testing.expectEqual(@as(?SceneId, .pause), stack.topId());
    try testing.expect(try stack.topMut().?.handleUiEvent(&ctx, &cmds, .toggle_pause));
    try stack.applyCommands(&ctx, &cmds);
    try testing.expectEqual(@as(usize, 1), stack.depth());
    try testing.expectEqual(@as(?SceneId, .gameplay), stack.topId());
    const d_play = resolveAudioDirective(&stack);
    try testing.expectEqual(@as(?game_audio.MusicMood, .play), d_play.music_mood);
    try testing.expect(!d_play.duck_music);
}

test "EditorScene cancels drag on suspend, polls solver in backgroundUpdate, and inherits audio under Settings" {
    if (comptime !app_build_options.enable_editor) return;

    const zstorage = @import("zstorage");
    const zlevel = @import("zlevel_editor");

    var mem = zstorage.MemoryBackend.init(testing.allocator);
    defer mem.deinit();
    var svc = AppServices.init(testing.allocator, .{
        .allocator = testing.allocator,
        .io = testing.io,
        .backend = zstorage.backend(&mem),
    });
    defer svc.deinit();

    var ctx: AppContext = .{ .services = &svc };
    var stack: AppStack = .{};
    defer stack.deinit(&ctx);
    var cmds: AppCommandQueue = .{};

    try cmds.push(.editor);
    try stack.applyCommands(&ctx, &cmds);
    try testing.expectEqual(@as(?SceneId, .editor), stack.topId());

    const eh = stack.topMut().?.editor.host;
    const hole1 = gravity_sniper.test_fixtures.holeByIndex(1);
    try eh.loadHoleSpec(&hole1, "Bg Solve Hole");

    // 1. Start dragging an entity, then push SettingsOverlay -> onSuspend cancels the drag cleanly.
    const vp: zlevel.core.ViewportRect = .{ .x = 0, .y = 0, .w = 1200, .h = 720 };
    const ent = eh.editor.level.entities.items[0];
    eh.editor.selectEntity(ent.id);
    const start_px = eh.editor.camera.worldToScreen(ent.pos, vp, eh.editor.level.bounds);
    const mid_px = eh.editor.camera.worldToScreen(.{ .x = ent.pos.x + 80, .y = ent.pos.y + 40 }, vp, eh.editor.level.bounds);
    try eh.updateEdit(.{ .mouse_pos = .{ .x = start_px.x, .y = start_px.y }, .left_down = true, .left_pressed = true }, vp, false, 1.0 / 60.0);
    try eh.updateEdit(.{ .mouse_pos = .{ .x = mid_px.x, .y = mid_px.y }, .left_down = true }, vp, false, 1.0 / 60.0);
    try testing.expect(eh.editor.drag != .none);

    try cmds.push(.settings);
    try stack.applyCommands(&ctx, &cmds);
    try testing.expectEqual(@as(?SceneId, .settings), stack.topId());
    try testing.expect(eh.editor.drag == .none);

    const d_ed_settings = resolveAudioDirective(&stack);
    try testing.expectEqual(@as(?game_audio.MusicMood, .title), d_ed_settings.music_mood);
    try testing.expect(d_ed_settings.duck_music);

    // Close Settings -> pops back to EditorScene with no music ducking.
    try testing.expect(try stack.topMut().?.handleUiEvent(&ctx, &cmds, .close_settings));
    try stack.applyCommands(&ctx, &cmds);
    try testing.expectEqual(@as(?SceneId, .editor), stack.topId());
    const d_ed = resolveAudioDirective(&stack);
    try testing.expectEqual(@as(?game_audio.MusicMood, .title), d_ed.music_mood);
    try testing.expect(!d_ed.duck_music);

    // 2. Start an async solvability check on the steady level, then open SettingsOverlay:
    //    EditorScene.backgroundUpdate must keep polling the solver while Settings is open.
    try eh.startSolveCheck();
    try cmds.push(.settings);
    try stack.applyCommands(&ctx, &cmds);
    try testing.expectEqual(@as(?SceneId, .settings), stack.topId());

    ctx.input = .{};
    var polls: usize = 0;
    while (eh.solver_status == .unchecked and polls < 500) : (polls += 1) {
        try stack.update(&ctx, &cmds, 1.0 / 60.0);
        if (eh.solver_status != .unchecked) break;
        testing.io.sleep(std.Io.Duration.fromMilliseconds(2), .awake) catch {};
    }
    try testing.expect(eh.solver_status == .solvable);

    try testing.expect(try stack.topMut().?.handleUiEvent(&ctx, &cmds, .close_settings));
    try stack.applyCommands(&ctx, &cmds);
    try testing.expectEqual(@as(?SceneId, .editor), stack.topId());
}
