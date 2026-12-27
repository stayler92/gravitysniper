//! UI interaction audio cue module (`UiCues`).
//!
//! Routes typed `UiEvent` actions and read-only `UiFeedback` focus/hover edges
//! onto `.ui` bus cues while suppressing hover/focus ticks on frames where an
//! explicit UI action already fired.

const std = @import("std");
const zaudio = @import("zaudio");
const gravity_sniper = @import("gravity_sniper");
const schema_mod = @import("schema.zig");
const context = @import("context.zig");

pub const UiCues = struct {
    pub fn update(_: *UiCues, ctx: anytype) void {
        var played_action = false;
        for (ctx.ui_events) |ev| {
            switch (ev) {
                .close_settings, .revert_display_mode, .return_to_title, .quit_game => {
                    _ = ctx.play(.ui_back, .{});
                    played_action = true;
                },
                .set_gravity_params => {},
                else => {
                    _ = ctx.play(.ui_confirm, .{});
                    played_action = true;
                },
            }
        }
        if (!played_action and (ctx.ui_feedback.focus_changed or ctx.ui_feedback.hover_changed)) {
            _ = ctx.play(.ui_focus, .{});
        }
    }
};

// ====================================================================
// UNIT TESTS
// ====================================================================

const testing = std.testing;

test "UiCues routes confirm/back events and suppresses focus ticks on action frames" {
    var nb = zaudio.NullBackend.init(testing.allocator);
    defer nb.deinit();

    const Engine = zaudio.AudioEngine(schema_mod.GameAudioSchema, zaudio.NullBackend);
    var engine = try Engine.init(&nb, .{
        .sounds = .{
            .ui_focus = .{ .file = "focus.wav" },
            .ui_confirm = .{ .file = "confirm.wav" },
            .ui_back = .{ .file = "back.wav" },
        },
    });
    defer engine.deinit();

    const listener = zaudio.SpatialListener.forArena(gravity_sniper.types.WORLD_WIDTH, gravity_sniper.types.WORLD_HEIGHT);
    const snap: gravity_sniper.RenderSnapshot = .{};
    var ui_cues: UiCues = .{};

    // Focus/hover alone plays ui_focus
    var ctx: context.AudioCtx(zaudio.NullBackend) = .{
        .engine = &engine,
        .listener = &listener,
        .snapshot = &snap,
        .ui_feedback = .{ .focus_changed = true },
    };
    ui_cues.update(&ctx);
    try testing.expectEqual(@as(usize, 1), nb.played_history.items.len);
    try testing.expectEqual(engine.resources.soundHandle(.ui_focus), nb.played_history.items[0].sound);

    // Action event + focus change on same frame plays only ui_confirm (focus suppressed)
    ctx.ui_events = &.{.open_settings};
    ui_cues.update(&ctx);
    try testing.expectEqual(@as(usize, 2), nb.played_history.items.len);
    try testing.expectEqual(engine.resources.soundHandle(.ui_confirm), nb.played_history.items[1].sound);

    // Back event plays ui_back
    ctx.ui_events = &.{.close_settings};
    ctx.ui_feedback = .{};
    ui_cues.update(&ctx);
    try testing.expectEqual(@as(usize, 3), nb.played_history.items.len);
    try testing.expectEqual(engine.resources.soundHandle(.ui_back), nb.played_history.items[2].sound);
}
