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

test "GamePipeline renders full .title, .playing, and .stage_clear frames headlessly on NullBackend" {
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

    var game = try gravity_sniper.Game.init(allocator, .{ .initial_seed = 2026 });
    defer game.deinit();

    var vfx_state = VfxState.init();
    const kb = ui_shell.ActionKeyNames.defaults();

    // 1. Render `.title` frame (world backdrop + title modal + animated custom sprite emblem).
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
    const title_wells: u32 = @intCast(game.renderSnapshot().wellSlice().len);
    try pipe.renderFrame(&nb, 1280, 800, &title_ctx);
    try testing.expectEqual(@as(u32, 3), nb.stats.pass_count);
    try testing.expect(nb.stats.triangle_count > 4000);
    // Title backdrop stage has gravity wells rendered via typed `.black_hole` shader uniforms.
    try testing.expectEqual(@as(u32, 4 * title_wells), nb.stats.uniform_uploads);
    // Drastic batch collapse vs ~2,100+ legacy immediate-mode draw calls!
    try testing.expect(nb.stats.batch_count > 0 and nb.stats.batch_count < 64);
    try testing.expectEqual(@as(u32, 0), nb.stats.current_scissor_depth);
    try testing.expectEqual(@as(u32, 0), nb.unbalanced_scissor_passes);
    try testing.expectEqual(@as(u32, 0), nb.invalid_handle_uses);

    // 2. Start `.playing` with a clear shot at target, fire immediately -> muzzle VFX + projectile!
    try game.startRun(.cadet, 2026);
    var stage: types.StageSpec = .{
        .seed = 2026,
        .stage_index = 1,
        .attempt_used = 0,
        .used_fallback = false,
        .template_kind = .front_wall,
        .sniper_start_y = 360.0,
        .well_count = 0,
        .block_count = 0,
        .target_count = 1,
    };
    stage.targets[0] = .{ .radius = 28.0, .motion = .{ .static = .{ .x = 900.0, .y = 360.0 } } };
    try game.loadStageSpec(stage);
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

    // 3. Advance until impact hits target -> `.stage_clear` with live impact VFX + summary modal.
    for (0..180) |_| {
        _ = try game.stepFrame(types.FIXED_DT);
        vfx_state.update(game.renderSnapshot(), types.FIXED_DT);
        if (game.runState().phase == .stage_clear) break;
    }
    try testing.expectEqual(types.RunPhase.stage_clear, game.runState().phase);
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

test {
    std.testing.refAllDecls(@This());
}
