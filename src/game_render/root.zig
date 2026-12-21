//! Gravity Sniper's `zrend` rendering integration: `GameRenderSchema`, `FrameCtx`,
//! and `GamePipeline(Backend)` composing `WorldPass`, `VfxPass`, and `ClayUiPass`.
const std = @import("std");
const clay = @import("clay");
const gravity_sniper = @import("gravity_sniper");
const zrend = @import("zrend");
const ui_fonts = @import("../ui/fonts.zig");

pub const grid = @import("grid.zig");
pub const world_pass = @import("world_pass.zig");
pub const vfx = @import("vfx.zig");
pub const clay_pass = @import("clay_pass.zig");

pub const VfxState = vfx.VfxState;
pub const ProceduralAtlas = vfx.ProceduralAtlas;

/// Read-only per-frame context passed to `WorldPass`, `VfxPass`, and `ClayUiPass`.
pub const FrameCtx = struct {
    snapshot: *const gravity_sniper.RenderSnapshot,
    playfield_slot: ?zrend.Rect,
    shake_offset: [2]f32 = .{ 0.0, 0.0 },
    display_time: f32 = 0.0,
    clay_commands: []const clay.RenderCommand,
    fonts: *const ui_fonts.FontSet,
    vfx: *const VfxState,
};

/// Declarative compile-time render schema for Gravity Sniper.
pub const GameRenderSchema = zrend.Schema(.{
    .atlases = .{
        .vfx = zrend.AtlasDesc{ .filter = .linear },
    },
    .clips = .{
        .muzzle_flash = .{
            .atlas = .vfx,
            .desc = vfx.muzzle_flash_clip,
        },
        .impact_burst = .{
            .atlas = .vfx,
            .desc = vfx.impact_burst_clip,
        },
        .ui_badge = .{
            .atlas = .vfx,
            .desc = vfx.ui_badge_clip,
        },
    },
    .shaders = .{
        .black_hole = .{ .Uniforms = world_pass.BlackHoleUniforms },
    },
});

/// Comptime-verified Gravity Sniper render pipeline generic over any `zrend` backend
/// (`RaylibBackend` in production, `zrend.NullBackend` in headless tests).
pub fn GamePipeline(comptime Backend: type) type {
    return zrend.Pipeline(
        GameRenderSchema,
        Backend,
        FrameCtx,
        .{
            world_pass.WorldPass(FrameCtx, GameRenderSchema),
            vfx.VfxPass(FrameCtx),
            clay_pass.ClayUiPass(FrameCtx, GameRenderSchema),
        },
    );
}

pub fn toZrendRect(opt_box: ?clay.BoundingBox) ?zrend.Rect {
    const bb = opt_box orelse return null;
    return .{
        .x = bb.x,
        .y = bb.y,
        .width = bb.width,
        .height = bb.height,
    };
}

// ====================================================================
// HEADLESS FULL-PIPELINE RENDER TESTS
// ====================================================================

const testing = std.testing;

test "GamePipeline renders full .title, .playing, and .hole_clear frames headlessly on NullBackend" {
    const ui_shell = @import("../ui/shell.zig");
    const types = gravity_sniper.types;

    const allocator = testing.allocator;

    var nb = zrend.NullBackend.init(allocator);
    defer nb.deinit();

    var proc_atlas = try ProceduralAtlas.init(allocator);
    defer proc_atlas.deinit(allocator);

    const font_tex = try nb.createTexture(.{ .width = 64, .height = 64, .pixels = &.{} });
    defer nb.destroyTexture(font_tex);

    var font_set = try ui_fonts.FontSet.initMonospace(allocator, font_tex);
    defer font_set.deinit(allocator, null);
    ui_fonts.setActiveFonts(&font_set);
    defer ui_fonts.setActiveFonts(null);

    const HeadlessPipeline = GamePipeline(zrend.NullBackend);
    var pipe = try HeadlessPipeline.init(allocator, &nb, .{
        .initial_width = 1280,
        .initial_height = 800,
        .atlases = .{ .vfx = proc_atlas.textureDesc() },
        .shaders = .{ .black_hole = .{} },
    }, .{
        .sorted = .{ .initial_verts = 16384, .initial_indices = 32768, .initial_items = 4096 },
        .ordered = .{ .initial_verts = 4096, .initial_indices = 8192, .initial_runs = 512 },
    });
    defer pipe.deinit(&nb);

    var ui = try ui_shell.UiShell.init(allocator, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    var game = try gravity_sniper.Game.init(allocator, .{});
    defer game.deinit();

    var vfx_state = VfxState.init();
    const kb = ui_shell.ActionKeyNames.defaults();

    // 1. Render `.title` frame (Hole 1 backdrop + Cosmic Golf title modal).
    vfx_state.update(game.renderSnapshot(), types.FIXED_DT);
    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{}, .{
        .snapshot = game.renderSnapshot(),
        .bindings = &kb,
        .ui_time = vfx_state.elapsed_time,
    });
    const title_ctx: FrameCtx = .{
        .snapshot = game.renderSnapshot(),
        .playfield_slot = toZrendRect(ui.playfieldBox()),
        .shake_offset = vfx_state.shakeOffset(),
        .display_time = vfx_state.elapsed_time,
        .clay_commands = ui.renderCommands(),
        .fonts = &font_set,
        .vfx = &vfx_state,
    };
    const title_bh_wells: u32 = blk: {
        var c: u32 = 0;
        for (game.renderSnapshot().wellSlice()) |w| {
            if (!w.isWhiteHole()) c += 1;
        }
        break :blk c;
    };
    try pipe.renderFrame(&nb, 1280, 800, &title_ctx);
    try testing.expectEqual(@as(u32, 3), nb.stats.pass_count);
    try testing.expect(nb.stats.triangle_count > 4000);
    try testing.expectEqual(@as(u32, 4 * title_bh_wells), nb.stats.uniform_uploads);
    try testing.expect(nb.stats.batch_count > 0 and nb.stats.batch_count < 64);
    try testing.expectEqual(@as(u32, 0), nb.stats.current_scissor_depth);
    try testing.expectEqual(@as(u32, 0), nb.unbalanced_scissor_passes);
    try testing.expectEqual(@as(u32, 0), nb.invalid_handle_uses);

    // 2. Start Course Mode `.playing` with a clear shot at goal, fire immediately -> muzzle VFX + projectile!
    try game.startCourse();
    var hole: types.HoleSpec = .{
        .hole_index = 1,
        .name = "Pipeline Test",
        .par = 2,
        .tee_y = 360.0,
        .target_count = 1,
    };
    hole.targets[0] = .{ .radius = 28.0, .motion = .{ .static = .{ .x = 900.0, .y = 360.0 } } };
    try game.loadHoleSpec(hole);
    vfx_state.update(game.renderSnapshot(), types.FIXED_DT);

    game.setInput(.{ .fire = true });
    _ = try game.stepFrame(types.FIXED_DT);
    game.setInput(.{});
    vfx_state.update(game.renderSnapshot(), types.FIXED_DT);
    try testing.expect(vfx_state.activeEffectCount() > 0);

    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{}, .{
        .snapshot = game.renderSnapshot(),
        .bindings = &kb,
        .ui_time = vfx_state.elapsed_time,
    });
    const play_ctx: FrameCtx = .{
        .snapshot = game.renderSnapshot(),
        .playfield_slot = toZrendRect(ui.playfieldBox()),
        .shake_offset = vfx_state.shakeOffset(),
        .display_time = vfx_state.elapsed_time,
        .clay_commands = ui.renderCommands(),
        .fonts = &font_set,
        .vfx = &vfx_state,
    };
    try pipe.renderFrame(&nb, 1280, 800, &play_ctx);
    try testing.expectEqual(@as(u32, 3), nb.stats.pass_count);
    try testing.expect(nb.stats.batch_count > 1 and nb.stats.batch_count < 64);
    try testing.expect(nb.stats.triangle_count > 4200);
    try testing.expectEqual(@as(u32, 0), nb.unbalanced_scissor_passes);

    // 3. Advance until goal is sunk -> `.hole_clear` with live impact VFX + scorecard modal.
    for (0..180) |_| {
        _ = try game.stepFrame(types.FIXED_DT);
        vfx_state.update(game.renderSnapshot(), types.FIXED_DT);
        if (game.runState().phase == .hole_clear) break;
    }
    try testing.expectEqual(types.RunPhase.hole_clear, game.runState().phase);
    try testing.expect(vfx_state.activeEffectCount() > 10);

    ui.buildFrame(.{ .width = 1280, .height = 800 }, .{}, .{
        .snapshot = game.renderSnapshot(),
        .bindings = &kb,
        .ui_time = vfx_state.elapsed_time,
    });
    const clear_ctx: FrameCtx = .{
        .snapshot = game.renderSnapshot(),
        .playfield_slot = toZrendRect(ui.playfieldBox()),
        .shake_offset = vfx_state.shakeOffset(),
        .display_time = vfx_state.elapsed_time,
        .clay_commands = ui.renderCommands(),
        .fonts = &font_set,
        .vfx = &vfx_state,
    };
    try pipe.renderFrame(&nb, 1280, 800, &clear_ctx);
    try testing.expectEqual(@as(u32, 3), nb.stats.pass_count);
    try testing.expect(nb.stats.triangle_count > 4500);
    try testing.expect(nb.stats.batch_count < 64);
    try testing.expectEqual(@as(u32, 0), nb.stats.current_scissor_depth);
    try testing.expectEqual(@as(u32, 0), nb.unbalanced_scissor_passes);
    try testing.expectEqual(@as(u32, 0), nb.invalid_handle_uses);
}

test "End-to-end Cosmic Golf: 10-hole Course submission, Practice exclusion, and full-phase pipeline rendering" {
    const ui_shell = @import("../ui/shell.zig");
    const app_shell = @import("../app_shell.zig");
    const types = gravity_sniper.types;

    const allocator = testing.allocator;

    var nb = zrend.NullBackend.init(allocator);
    defer nb.deinit();

    var proc_atlas = try ProceduralAtlas.init(allocator);
    defer proc_atlas.deinit(allocator);

    const font_tex = try nb.createTexture(.{ .width = 64, .height = 64, .pixels = &.{} });
    defer nb.destroyTexture(font_tex);

    var font_set = try ui_fonts.FontSet.initMonospace(allocator, font_tex);
    defer font_set.deinit(allocator, null);
    ui_fonts.setActiveFonts(&font_set);
    defer ui_fonts.setActiveFonts(null);

    const HeadlessPipeline = GamePipeline(zrend.NullBackend);
    var pipe = try HeadlessPipeline.init(allocator, &nb, .{
        .initial_width = 1280,
        .initial_height = 800,
        .atlases = .{ .vfx = proc_atlas.textureDesc() },
        .shaders = .{ .black_hole = .{} },
    }, .{
        .sorted = .{ .initial_verts = 16384, .initial_indices = 32768, .initial_items = 4096 },
        .ordered = .{ .initial_verts = 4096, .initial_indices = 8192, .initial_runs = 512 },
    });
    defer pipe.deinit(&nb);

    var ui = try ui_shell.UiShell.init(allocator, .{ .width = 1280, .height = 800 }, ui_fonts.clayMeasureText);
    defer ui.deinit();

    var app: app_shell.AppState = .{};
    var game = try gravity_sniper.Game.init(allocator, .{});
    defer game.deinit();
    var vfx_state = VfxState.init();
    const kb = ui_shell.ActionKeyNames.defaults();

    // 1. Complete a full 10-hole Course Mode run (verifying each hole advances and locks strokes).
    try app_shell.handleUiEvent(&app, &game, .start_course);
    var h: u32 = 1;
    while (h <= types.COURSE_HOLE_COUNT) : (h += 1) {
        try testing.expectEqual(h, game.runState().hole_index);
        var simple_hole: types.HoleSpec = .{
            .hole_index = h,
            .name = gravity_sniper.course.COURSE_HOLES[h - 1].name,
            .par = gravity_sniper.course.COURSE_HOLES[h - 1].par,
            .tee_y = 360.0,
            .target_count = 1,
        };
        simple_hole.targets[0] = .{ .radius = 30.0, .motion = .{ .static = .{ .x = 800.0, .y = 360.0 } } };
        try game.loadHoleSpec(simple_hole);

        game.setInput(.{ .fire = true });
        _ = try game.stepFrame(types.FIXED_DT);
        game.setInput(.{});
        for (0..180) |_| {
            _ = try game.stepFrame(types.FIXED_DT);
            if (game.runState().phase != .playing) break;
        }
        if (h < types.COURSE_HOLE_COUNT) {
            try testing.expectEqual(types.RunPhase.hole_clear, game.runState().phase);
            try app_shell.handleUiEvent(&app, &game, .continue_summary);
        } else {
            try testing.expectEqual(types.RunPhase.course_complete, game.runState().phase);
        }
    }

    // Submit score -> populates both Course Leaderboard and all 10 Per-Stage Leaderboards.
    try app_shell.handleUiEvent(&app, &game, .submit_course_score);
    try testing.expect(game.runState().score_submitted);
    try testing.expectEqual(@as(usize, 1), app.leaderboard.course_board.count);
    try testing.expectEqual(@as(u32, 10), app.leaderboard.course_board.slice()[0].strokes);
    for (0..types.COURSE_HOLE_COUNT) |idx| {
        try testing.expectEqual(@as(usize, 1), app.leaderboard.stage_boards[idx].count);
        try testing.expectEqual(@as(u32, 1), app.leaderboard.stage_boards[idx].slice()[0].strokes);
    }

    // 2. Practice Mode hole selection, replay, and sink NEVER mutates leaderboards.
    try app_shell.handleUiEvent(&app, &game, .{ .start_practice = 5 });
    try testing.expectEqual(types.PlayMode.practice, game.runState().play_mode);
    try testing.expect(try game.replayHole());
    try app_shell.handleUiEvent(&app, &game, .submit_course_score);
    try testing.expectEqual(@as(usize, 1), app.leaderboard.course_board.count);

    // 3. Render every single Golf UI phase through the full headless pipeline with zero errors/leaks.
    const all_phases = [_]types.RunPhase{
        .title,
        .practice_select,
        .leaderboard,
        .playing,
        .hole_clear,
        .course_complete,
        .paused,
        .controls,
    };
    try game.startPractice(10); // Hole 10 has all 6 obstacle types + moving goal!
    for (all_phases) |p| {
        game.world.stores.run.getMut().phase = p;
        try game.refreshSnapshot(0.0);
        vfx_state.update(game.renderSnapshot(), types.FIXED_DT);
        ui.buildFrame(.{ .width = 1280, .height = 800 }, .{}, .{
            .snapshot = game.renderSnapshot(),
            .bindings = &kb,
            .leaderboard = &app.leaderboard,
            .leaderboard_tab = 0,
            .player_name = app.playerName(),
            .ui_time = vfx_state.elapsed_time,
        });
        const ctx: FrameCtx = .{
            .snapshot = game.renderSnapshot(),
            .playfield_slot = toZrendRect(ui.playfieldBox()),
            .shake_offset = vfx_state.shakeOffset(),
            .display_time = vfx_state.elapsed_time,
            .clay_commands = ui.renderCommands(),
            .fonts = &font_set,
            .vfx = &vfx_state,
        };
        try pipe.renderFrame(&nb, 1280, 800, &ctx);
        try testing.expectEqual(@as(usize, 0), ui.errorCount());
        try testing.expectEqual(@as(u32, 0), nb.unbalanced_scissor_passes);
        try testing.expectEqual(@as(u32, 0), nb.invalid_handle_uses);
    }
}

test {
    std.testing.refAllDecls(@This());
}
