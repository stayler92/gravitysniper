//! Translucent modal overlay for selecting a Practice Mode hole.
//! Pushed onto `TitleScene` or `PauseOverlay`; Escape/Back pops cleanly back
//! to the calling scene, while picking a hole resets to `GameplayScene`.
const zscene = @import("zscene");
const game_audio = @import("../game_audio/root.zig");
const ui_contract = @import("../ui/contract.zig");
const ui_shell = @import("../ui/shell.zig");
const services_mod = @import("services.zig");

const AppContext = services_mod.AppContext;
const AppServices = services_mod.AppServices;

pub const PracticeSelectOverlay = struct {
    pub const policy: zscene.Policy = .modal_overlay;

    pub fn update(_: *PracticeSelectOverlay, ctx: *AppContext, cmds: anytype, _: f32) !void {
        if (ctx.input.game_input.pause_pressed) {
            try cmds.pop();
        }
    }

    pub fn buildUi(_: *const PracticeSelectOverlay, ui: *ui_shell.UiShell, view: ui_contract.UiView, is_top: bool) void {
        if (is_top) {
            ui_shell.screens.practice_select.build(ui, view);
        }
    }

    pub fn handleUiEvent(
        _: *PracticeSelectOverlay,
        _: *AppContext,
        cmds: anytype,
        ev: ui_contract.UiEvent,
    ) !bool {
        switch (ev) {
            .start_practice => |hole_idx| {
                try cmds.reset(.{ .gameplay = .{ .practice = hole_idx } });
                return true;
            },
            .return_to_title => {
                try cmds.pop();
                return true;
            },
            else => return false,
        }
    }

    pub fn audioDirective(_: *const PracticeSelectOverlay) game_audio.AudioSceneDirective {
        return .{ .music_mood = null, .duck_music = false };
    }

    pub fn hintMode(_: *const PracticeSelectOverlay) ui_contract.HintMode {
        return .menu;
    }

    pub fn navInputMode(_: *const PracticeSelectOverlay, services: *const AppServices) services_mod.NavInputMode {
        if (services.capturing_action != null) return .none;
        return .menu;
    }
};
