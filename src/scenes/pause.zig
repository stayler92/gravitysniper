//! Translucent modal Pause overlay pushed over `GameplayScene`.
//! Ducks background music while inheriting the underlying gameplay track.
const gravity_sniper = @import("gravity_sniper");
const zscene = @import("zscene");
const game_audio = @import("../game_audio/root.zig");
const ui_contract = @import("../ui/contract.zig");
const ui_shell = @import("../ui/shell.zig");
const services_mod = @import("services.zig");

const types = gravity_sniper.types;
const AppContext = services_mod.AppContext;
const AppServices = services_mod.AppServices;

pub const PauseOverlay = struct {
    pub const policy: zscene.Policy = .modal_overlay;

    pub const LaunchArgs = struct {
        play_mode: types.PlayMode = .course,
        hole_index: u32 = 1,
    };

    play_mode: types.PlayMode = .course,
    hole_index: u32 = 1,

    pub fn init(args: LaunchArgs) PauseOverlay {
        return .{
            .play_mode = args.play_mode,
            .hole_index = args.hole_index,
        };
    }

    pub fn update(_: *PauseOverlay, ctx: *AppContext, cmds: anytype, _: f32) !void {
        if (ctx.input.game_input.pause_pressed) {
            try cmds.pop();
        }
    }

    pub fn buildUi(_: *const PauseOverlay, ui: *ui_shell.UiShell, view: ui_contract.UiView, is_top: bool) void {
        if (is_top) {
            ui_shell.screens.pause.build(ui, view);
        }
    }

    pub fn handleUiEvent(
        self: *PauseOverlay,
        _: *AppContext,
        cmds: anytype,
        ev: ui_contract.UiEvent,
    ) !bool {
        switch (ev) {
            .toggle_pause => {
                try cmds.pop();
                return true;
            },
            .replay_hole => {
                if (self.play_mode == .practice) {
                    try cmds.reset(.{ .gameplay = .{ .practice = self.hole_index } });
                }
                return true;
            },
            .restart_course => {
                try cmds.reset(.{ .gameplay = .course });
                return true;
            },
            .open_practice_select => {
                try cmds.push(.practice_select);
                return true;
            },
            .open_settings => {
                try cmds.push(.settings);
                return true;
            },
            .return_to_title => {
                try cmds.reset(.title);
                return true;
            },
            else => return false,
        }
    }

    pub fn audioDirective(_: *const PauseOverlay) game_audio.AudioSceneDirective {
        return .{ .music_mood = null, .duck_music = true };
    }

    pub fn hintMode(_: *const PauseOverlay) ui_contract.HintMode {
        return .pause;
    }

    pub fn navInputMode(_: *const PauseOverlay, services: *const AppServices) services_mod.NavInputMode {
        if (services.capturing_action != null) return .none;
        return .menu;
    }
};
