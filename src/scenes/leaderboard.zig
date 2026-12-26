//! Translucent modal overlay for viewing per-pack Course & Per-Stage leaderboards.
//! Pushed onto `TitleScene` or `GameplayScene` (`.course_complete`); Escape/Back pops cleanly.
const zscene = @import("zscene");
const game_audio = @import("../game_audio/root.zig");
const ui_contract = @import("../ui/contract.zig");
const ui_shell = @import("../ui/shell.zig");
const services_mod = @import("services.zig");

const AppContext = services_mod.AppContext;
const AppServices = services_mod.AppServices;

pub const LeaderboardOverlay = struct {
    pub const policy: zscene.Policy = .modal_overlay;

    pub fn update(_: *LeaderboardOverlay, ctx: *AppContext, cmds: anytype, _: f32) !void {
        if (ctx.input.game_input.pause_pressed) {
            try cmds.pop();
        }
    }

    pub fn buildUi(_: *const LeaderboardOverlay, ui: *ui_shell.UiShell, view: ui_contract.UiView, is_top: bool) void {
        if (is_top) {
            ui_shell.screens.leaderboard.build(ui, view);
        }
    }

    pub fn handleUiEvent(
        _: *LeaderboardOverlay,
        _: *AppContext,
        cmds: anytype,
        ev: ui_contract.UiEvent,
    ) !bool {
        switch (ev) {
            .return_to_title => {
                try cmds.pop();
                return true;
            },
            else => return false,
        }
    }

    pub fn audioDirective(_: *const LeaderboardOverlay) game_audio.AudioSceneDirective {
        return .{ .music_mood = null, .duck_music = false };
    }

    pub fn hintMode(_: *const LeaderboardOverlay) ui_contract.HintMode {
        return .menu;
    }

    pub fn navInputMode(_: *const LeaderboardOverlay, services: *const AppServices) services_mod.NavInputMode {
        if (services.capturing_action != null) return .none;
        return .menu;
    }
};
