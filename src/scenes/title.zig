//! Opaque root Title scene owning a dedicated preview `*Game` synced to Hole 1
//! of the currently selected course pack.
const app_build_options = @import("app_build_options");
const gravity_sniper = @import("gravity_sniper");
const zscene = @import("zscene");
const game_audio = @import("../game_audio/root.zig");
const ui_contract = @import("../ui/contract.zig");
const ui_shell = @import("../ui/shell.zig");
const services_mod = @import("services.zig");

const Game = gravity_sniper.Game;
const AppContext = services_mod.AppContext;
const AppServices = services_mod.AppServices;

pub const TitleScene = struct {
    pub const policy: zscene.Policy = .opaque_blocking;

    game: *Game,
    synced_catalog_revision: u64 = 0,

    pub fn init(ctx: *AppContext) !TitleScene {
        const game = try ctx.services.allocator.create(Game);
        errdefer ctx.services.allocator.destroy(game);
        game.* = try Game.init(ctx.services.allocator, .{});
        errdefer game.deinit();

        var self: TitleScene = .{ .game = game };
        try self.syncPreviewPack(ctx.services);
        return self;
    }

    pub fn deinit(self: *TitleScene, ctx: *AppContext) void {
        self.game.deinit();
        ctx.services.allocator.destroy(self.game);
    }

    pub fn syncPreviewPack(self: *TitleScene, services: *const AppServices) !void {
        if (self.synced_catalog_revision == services.catalog_revision) return;
        if (services.activePack()) |pack| {
            try self.game.setCoursePack(pack);
        } else {
            try self.game.clearCoursePack();
        }
        self.synced_catalog_revision = services.catalog_revision;
    }

    pub fn onResume(self: *TitleScene, ctx: *AppContext) void {
        self.syncPreviewPack(ctx.services) catch {};
    }

    pub fn update(self: *TitleScene, ctx: *AppContext, _: anytype, _: f32) !void {
        try self.syncPreviewPack(ctx.services);
    }

    pub fn backgroundUpdate(self: *TitleScene, ctx: *AppContext, _: anytype, _: f32) !void {
        // Keep the live Hole 1 backdrop synced when pack selection changes in an overlay
        // (such as PracticeSelectOverlay or LeaderboardOverlay).
        try self.syncPreviewPack(ctx.services);
    }

    pub fn buildUi(_: *const TitleScene, ui: *ui_shell.UiShell, view: ui_contract.UiView, is_top: bool) void {
        ui_shell.screens.hud.build(ui, view);
        if (is_top) {
            ui_shell.screens.title.build(ui, view);
        }
    }

    pub fn handleUiEvent(
        self: *TitleScene,
        ctx: *AppContext,
        cmds: anytype,
        ev: ui_contract.UiEvent,
    ) !bool {
        switch (ev) {
            .start_course => {
                if (ctx.services.activePack() != null) {
                    try cmds.reset(.{ .gameplay = .course });
                }
                return true;
            },
            .start_practice => |hole_idx| {
                if (ctx.services.activePack() != null) {
                    try cmds.reset(.{ .gameplay = .{ .practice = hole_idx } });
                }
                return true;
            },
            .open_practice_select => {
                try cmds.push(.practice_select);
                return true;
            },
            .open_leaderboard => {
                try cmds.push(.leaderboard);
                return true;
            },
            .open_settings => {
                try cmds.push(.settings);
                return true;
            },
            .open_editor => {
                if (comptime app_build_options.enable_editor) {
                    ctx.services.capturing_action = null;
                    try cmds.reset(.editor);
                }
                return true;
            },
            .set_gravity_params => |params| {
                self.game.setGravityParams(params);
                try self.game.refreshSnapshot(0.0);
                return true;
            },
            .step_pack, .select_pack => {
                _ = ctx.services.handleGlobalUiEvent(ev);
                try self.syncPreviewPack(ctx.services);
                return true;
            },
            else => return false,
        }
    }

    pub fn audioDirective(_: *const TitleScene) game_audio.AudioSceneDirective {
        return .{ .music_mood = .title, .duck_music = false };
    }

    pub fn hintMode(_: *const TitleScene) ui_contract.HintMode {
        return .menu;
    }

    pub fn navInputMode(_: *const TitleScene, services: *const AppServices) services_mod.NavInputMode {
        if (services.capturing_action != null) return .none;
        return .menu;
    }
};
