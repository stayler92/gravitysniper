//! Opaque root Level Editor scene comptime-gated on `-Denable_editor`.
//!
//! When enabled, owns a heap-allocated `*EditorHost`, cancels transient drag/hover
//! interactions in `onSuspend`, and continues polling the asynchronous solvability
//! worker in `backgroundUpdate` while a modal overlay (e.g. `SettingsOverlay`) is open.
//! When disabled (`-Denable_editor=false`), compiles to a zero-size stub without
//! importing `EditorHost` or `zlevel_editor.core`.
const app_build_options = @import("app_build_options");
const gravity_sniper = @import("gravity_sniper");
const zscene = @import("zscene");
const game_audio = @import("../game_audio/root.zig");
const game_render = @import("../game_render/root.zig");
const ui_contract = @import("../ui/contract.zig");
const ui_shell = @import("../ui/shell.zig");
const services_mod = @import("services.zig");

const AppContext = services_mod.AppContext;
const AppServices = services_mod.AppServices;

pub const EditorScene = if (!app_build_options.enable_editor) struct {
    pub const policy: zscene.Policy = .opaque_blocking;

    pub fn init(_: *AppContext) error{EditorDisabled}!EditorScene {
        return error.EditorDisabled;
    }

    pub fn deinit(_: *EditorScene, _: *AppContext) void {}
    pub fn onSuspend(_: *EditorScene) void {}
    pub fn update(_: *EditorScene, _: *AppContext, _: anytype, _: f32) !void {}
    pub fn backgroundUpdate(_: *EditorScene, _: *AppContext, _: anytype, _: f32) !void {}
    pub fn buildUi(_: *const EditorScene, _: *ui_shell.UiShell, _: ui_contract.UiView, _: bool) void {}
    pub fn handleUiEvent(_: *EditorScene, _: *AppContext, _: anytype, _: ui_contract.UiEvent) !bool {
        return false;
    }
    pub fn handleEditorEvents(_: *EditorScene, _: *AppContext, _: anytype, _: []const ui_contract.EditorEvent) !void {}
    pub fn audioDirective(_: *const EditorScene) game_audio.AudioSceneDirective {
        return .{ .music_mood = .title, .duck_music = false };
    }
    pub fn focusSubKey(_: *const EditorScene) u32 {
        return 0;
    }
    pub fn hintMode(_: *const EditorScene) ui_contract.HintMode {
        return .menu;
    }
    pub fn navInputMode(_: *const EditorScene, _: *const AppServices) services_mod.NavInputMode {
        return .none;
    }
    pub fn buildEditorView(_: *const EditorScene) ?ui_contract.EditorView {
        return null;
    }
    pub fn buildRenderOverlay(_: *const EditorScene) ?game_render.EditorRenderOverlay {
        return null;
    }
    pub fn activeSnapshot(_: *const EditorScene) *const gravity_sniper.RenderSnapshot {
        unreachable;
    }
} else struct {
    const editor_host_mod = @import("../editor/host.zig");
    pub const EditorHost = editor_host_mod.EditorHost;
    pub const policy: zscene.Policy = .opaque_blocking;

    host: *EditorHost,

    pub fn init(ctx: *AppContext) !EditorScene {
        const store = ctx.services.content_store orelse return error.MissingContentStore;
        const host = try ctx.services.allocator.create(EditorHost);
        errdefer ctx.services.allocator.destroy(host);
        host.* = try EditorHost.init(store);
        return .{ .host = host };
    }

    pub fn deinit(self: *EditorScene, ctx: *AppContext) void {
        self.host.deinit();
        ctx.services.allocator.destroy(self.host);
    }

    pub fn onSuspend(self: *EditorScene) void {
        self.host.cancelTransientInteraction();
    }

    pub fn update(self: *EditorScene, ctx: *AppContext, _: anytype, dt: f32) !void {
        if (self.host.submode == .edit) {
            if (ctx.input.editor_input) |ed_in| {
                try self.host.updateEditRect(
                    ed_in,
                    ctx.input.editor_playfield_phys,
                    ctx.input.editor_ui_blocked,
                    dt,
                );
            } else {
                self.host.pollSolver();
            }
        } else {
            try self.host.updatePlaytest(
                ctx.input.game_input.sim_input,
                ctx.input.playtest_action,
                dt,
            );
        }
    }

    pub fn backgroundUpdate(self: *EditorScene, _: *AppContext, _: anytype, _: f32) !void {
        self.host.pollSolver();
    }

    pub fn buildUi(self: *const EditorScene, ui: *ui_shell.UiShell, _: ui_contract.UiView, _: bool) void {
        ui_shell.screens.editor.build(ui, self.host.buildUiView());
    }

    pub fn handleUiEvent(
        self: *EditorScene,
        _: *AppContext,
        cmds: anytype,
        ev: ui_contract.UiEvent,
    ) !bool {
        switch (ev) {
            .open_settings => {
                try cmds.push(.settings);
                return true;
            },
            .return_to_title => {
                try self.host.handleEvent(.exit_editor);
                return true;
            },
            else => return false,
        }
    }

    pub fn handleEditorEvents(
        self: *EditorScene,
        ctx: *AppContext,
        cmds: anytype,
        events: []const ui_contract.EditorEvent,
    ) !void {
        if (events.len > 0) {
            try self.host.handleEvents(events);
        }
        if (try self.host.consumeExit()) |reload_catalog| {
            if (self.host.quit_requested) return cmds.quit();
            if (reload_catalog) {
                try ctx.services.reloadCatalogFromStore();
            }
            ctx.services.capturing_action = null;
            try cmds.reset(.title);
        }
    }

    pub fn audioDirective(self: *const EditorScene) game_audio.AudioSceneDirective {
        return .{
            .music_mood = if (self.host.submode == .playtest) .play else .title,
            .duck_music = false,
        };
    }

    pub fn focusSubKey(self: *const EditorScene) u32 {
        return if (self.host.submode == .edit and self.host.overlay != .none) @backingInt(self.host.overlay) else 0;
    }

    pub fn hintMode(_: *const EditorScene) ui_contract.HintMode {
        return .menu;
    }

    pub fn navInputMode(self: *const EditorScene, services: *const AppServices) services_mod.NavInputMode {
        if (services.capturing_action != null) return .none;
        if (self.host.submode == .edit and self.host.overlay != .none) return .menu;
        return .none;
    }

    pub fn buildEditorView(self: *const EditorScene) ?ui_contract.EditorView {
        return self.host.buildUiView();
    }

    pub fn buildRenderOverlay(self: *const EditorScene) ?game_render.EditorRenderOverlay {
        return self.host.buildRenderOverlay();
    }

    pub fn activeSnapshot(self: *const EditorScene) *const gravity_sniper.RenderSnapshot {
        return self.host.activeSnapshot();
    }
};
