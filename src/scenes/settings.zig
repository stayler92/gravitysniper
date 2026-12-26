//! Reusable translucent Settings modal overlay pushed identically over
//! `TitleScene`, `PauseOverlay`, or `EditorScene`.
const zscene = @import("zscene");
const game_audio = @import("../game_audio/root.zig");
const ui_contract = @import("../ui/contract.zig");
const ui_shell = @import("../ui/shell.zig");
const services_mod = @import("services.zig");

const AppContext = services_mod.AppContext;
const AppServices = services_mod.AppServices;

pub const SettingsOverlay = struct {
    pub const policy: zscene.Policy = .modal_overlay;

    pub fn onEnter(_: *SettingsOverlay, ctx: *AppContext) void {
        ctx.services.capturing_action = null;
        ctx.services.syncDisplayDraft();
    }

    pub fn onExit(_: *SettingsOverlay, ctx: *AppContext) void {
        ctx.services.capturing_action = null;
        if (ctx.services.display_confirm != null) {
            ctx.services.revertPendingDisplay();
        } else {
            ctx.services.syncDisplayDraft();
        }
    }

    pub fn update(_: *SettingsOverlay, ctx: *AppContext, cmds: anytype, _: f32) !void {
        if (ctx.services.handleCaptureInput(ctx.input.game_input.capture)) return;
        if (ctx.input.game_input.pause_pressed) {
            if (ctx.services.display_confirm != null) {
                ctx.services.revertPendingDisplay();
            } else {
                ctx.services.syncDisplayDraft();
                try cmds.pop();
            }
        }
    }

    pub fn buildUi(_: *const SettingsOverlay, ui: *ui_shell.UiShell, view: ui_contract.UiView, is_top: bool) void {
        if (is_top) {
            ui_shell.screens.settings.build(ui, view);
        }
    }

    pub fn handleUiEvent(
        _: *SettingsOverlay,
        ctx: *AppContext,
        cmds: anytype,
        ev: ui_contract.UiEvent,
    ) !bool {
        switch (ev) {
            .close_settings => {
                ctx.services.capturing_action = null;
                if (ctx.services.display_confirm != null) {
                    ctx.services.revertPendingDisplay();
                } else {
                    ctx.services.syncDisplayDraft();
                    try cmds.pop();
                }
                return true;
            },
            .return_to_title => {
                ctx.services.capturing_action = null;
                try cmds.reset(.title);
                return true;
            },
            else => return false,
        }
    }

    pub fn audioDirective(_: *const SettingsOverlay) game_audio.AudioSceneDirective {
        return .{ .music_mood = null, .duck_music = true };
    }

    pub fn hintMode(_: *const SettingsOverlay) ui_contract.HintMode {
        return .settings;
    }

    pub fn navInputMode(_: *const SettingsOverlay, services: *const AppServices) services_mod.NavInputMode {
        if (services.capturing_action != null) return .none;
        return .menu;
    }
};
