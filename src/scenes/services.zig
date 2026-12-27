//! Persistent cross-scene application services (`AppServices`) and per-frame
//! scene context (`AppContext`) shared by all concrete Gravity Sniper scenes
//! and `AppHost`.
const std = @import("std");
const gravity_sniper = @import("gravity_sniper");
const zrend = @import("zrend");
const content_storage = @import("../platform/content_storage.zig");
const controls = @import("../platform/controls.zig");
const ui_audio = @import("../ui/audio.zig");
const ui_contract = @import("../ui/contract.zig");
const ui_display = @import("../ui/display.zig");
const ui_input = @import("../ui/input.zig");
const ui_perf = @import("../ui/perf.zig");

const leaderboard_mod = gravity_sniper.leaderboard;

pub const KeyBindings = controls.KeyBindings;
pub const GameAction = controls.GameAction;
pub const AudioConfig = ui_audio.AudioConfig;
pub const DisplayConfig = ui_display.DisplayConfig;
pub const SettingsTab = ui_contract.SettingsTab;

pub const NavInputMode = enum {
    none,
    menu,
    text_submit,
};

pub const DisplayConfirmState = struct {
    previous_mode: ui_display.WindowMode,
    previous_resolution: ui_display.Resolution,
    remaining_sec: f32 = ui_display.CONFIRM_REVERT_SECONDS,

    pub fn toView(self: DisplayConfirmState) ui_contract.DisplayConfirmView {
        return .{
            .remaining_sec = self.remaining_sec,
            .previous_mode = self.previous_mode,
            .previous_resolution = self.previous_resolution,
        };
    }
};

/// Per-frame external presentation context combined with `AppServices` to construct
/// a read-only `ui_contract.UiView`. Shared by `DesktopApp` and `DebugSession`.
pub const UiViewContext = struct {
    snapshot: *const gravity_sniper.RenderSnapshot,
    bindings: *const ui_contract.ActionKeyNames,
    display_metrics: ui_display.DisplayMetrics,
    fullscreen_native: bool = false,
    monitor_resolution: ui_display.Resolution,
    available_resolutions: []const ui_display.Resolution,
    fps: i32 = 60,
    ui_time: f32 = 0.0,
    hint_mode: ui_contract.HintMode = .gameplay,
    allow_gravity_window: bool = false,
    editor: ?ui_contract.EditorView = null,
};

/// Platform-agnostic per-frame input snapshot supplied to active scenes via `AppContext`.
pub const FrameInput = struct {
    game_input: controls.GameInputSnapshot = .{},
    editor_input: ?ui_input.EditorInput = null,
    editor_playfield_phys: zrend.Rect = .{ .x = 0, .y = 0, .width = 1280, .height = 800 },
    editor_ui_blocked: bool = false,
    playtest_action: ui_input.PlaytestAction = .none,
};

/// Shared cross-scene services: settings, bindings, display confirm timer, audio mix,
/// course catalog, leaderboard, storage handle, performance metrics, and allocator.
pub const AppServices = struct {
    allocator: std.mem.Allocator,
    content_store: ?content_storage.Store = null,

    bindings: KeyBindings = KeyBindings.defaults(),
    capturing_action: ?GameAction = null,
    settings_tab: SettingsTab = .display,
    perf_metrics: ui_perf.PerfMetrics = ui_perf.PerfMetrics.init(),
    show_perf: bool = false,
    show_gravity: bool = false,

    /// Committed audio mix configuration (live immediate apply, persisted to disk).
    audio: AudioConfig = .{},
    /// Committed display configuration (persisted to disk).
    display: DisplayConfig = .{},
    /// Working draft edited in the Settings -> Display tab before clicking `Apply`.
    display_draft: DisplayConfig = .{},
    /// Non-null during the 10-second Keep/Revert confirmation after applying window mode/resolution.
    display_confirm: ?DisplayConfirmState = null,
    /// Signals the platform shell to apply `display` window mode & resolution on the next frame.
    display_apply_requested: bool = false,
    /// Signals the platform shell to persist `display`, `audio`, and `bindings`.
    settings_dirty: bool = false,

    catalog: gravity_sniper.CourseCatalog = .empty,
    catalog_revision: u64 = 1,
    selected_pack_index: usize = 0,

    leaderboard: leaderboard_mod.LeaderboardStore = leaderboard_mod.LeaderboardStore.init(),
    leaderboard_tab: u32 = 0,
    leaderboard_dirty: bool = false,
    player_name_buf: [leaderboard_mod.MAX_NAME_LEN]u8 = initDefaultName(),
    player_name_len: usize = 3,

    pub fn init(allocator: std.mem.Allocator, content_store: ?content_storage.Store) AppServices {
        return .{
            .allocator = allocator,
            .content_store = content_store,
        };
    }

    pub fn deinit(self: *AppServices) void {
        self.catalog.deinit(self.allocator);
        self.leaderboard.deinit(self.allocator);
    }

    pub fn activePack(self: *const AppServices) ?*const gravity_sniper.CoursePack {
        if (self.catalog.isEmpty()) return null;
        const idx = @min(self.selected_pack_index, self.catalog.len() - 1);
        return self.catalog.get(idx);
    }

    /// Selects pack `index` (clamped) and bumps `catalog_revision` so observing scenes sync.
    pub fn selectPack(self: *AppServices, index: usize) void {
        if (self.catalog.isEmpty()) {
            self.selected_pack_index = 0;
            self.leaderboard_tab = 0;
            self.catalog_revision += 1;
            return;
        }
        self.selected_pack_index = @min(index, self.catalog.len() - 1);
        self.leaderboard_tab = 0;
        self.catalog_revision += 1;
    }

    /// Steps across loaded packs cyclically by `delta`.
    pub fn stepPack(self: *AppServices, delta: i32) void {
        if (self.catalog.len() <= 1 or delta == 0) return;
        const n: i64 = @intCast(self.catalog.len());
        const cur: i64 = @intCast(@min(self.selected_pack_index, self.catalog.len() - 1));
        const next: usize = @intCast(@mod(cur + delta, n));
        self.selectPack(next);
    }

    /// Replaces the loaded `CourseCatalog` (taking ownership), preserving the previously
    /// selected pack by `pack_id` when still present.
    pub fn replaceCatalog(self: *AppServices, new_catalog: gravity_sniper.CourseCatalog) void {
        const prev_id: gravity_sniper.types.PackId = if (self.activePack()) |p| p.id else .empty;
        self.catalog.deinit(self.allocator);
        self.catalog = new_catalog;

        const target_idx: usize = if (!prev_id.isEmpty())
            self.catalog.findById(prev_id.slice()) orelse 0
        else
            0;
        self.selectPack(target_idx);
    }

    /// Reloads the course catalog from `content_store` when available.
    pub fn reloadCatalogFromStore(self: *AppServices) !void {
        const store = self.content_store orelse return;
        const new_catalog = try store.loadCatalog();
        self.replaceCatalog(new_catalog);
    }

    pub fn syncDisplayDraft(self: *AppServices) void {
        self.display_draft = self.display;
    }

    pub fn confirmView(self: *const AppServices) ?ui_contract.DisplayConfirmView {
        const c = self.display_confirm orelse return null;
        return c.toView();
    }

    /// Assembles a read-only `ui_contract.UiView` from `AppServices` and per-frame shell context.
    pub fn buildUiView(self: *const AppServices, ctx: UiViewContext) ui_contract.UiView {
        return .{
            .snapshot = ctx.snapshot,
            .bindings = ctx.bindings,
            .packs = self.catalog.slice(),
            .selected_pack_index = self.selected_pack_index,
            .leaderboard = &self.leaderboard,
            .leaderboard_tab = self.leaderboard_tab,
            .player_name = self.playerName(),
            .capturing_action = self.capturing_action,
            .settings_tab = self.settings_tab,
            .audio_config = self.audio,
            .display_config = self.display,
            .display_draft = self.display_draft,
            .display_metrics = ctx.display_metrics,
            .fullscreen_native = ctx.fullscreen_native,
            .monitor_resolution = ctx.monitor_resolution,
            .available_resolutions = ctx.available_resolutions,
            .display_confirm = self.confirmView(),
            .fps = ctx.fps,
            .ui_time = ctx.ui_time,
            .hint_mode = ctx.hint_mode,
            .perf_metrics = if (self.show_perf) &self.perf_metrics else null,
            .show_gravity_window = ctx.allow_gravity_window and self.show_gravity,
            .editor = ctx.editor,
        };
    }

    /// Advances the 10-second Keep/Revert timer. Automatically reverts window mode and
    /// display resolution when the countdown reaches zero.
    pub fn tickDisplayConfirm(self: *AppServices, dt: f32) bool {
        if (self.display_confirm) |*confirm| {
            confirm.remaining_sec -= @max(0.0, dt);
            if (confirm.remaining_sec <= 0.0) {
                self.revertPendingDisplay();
                return true;
            }
        }
        return false;
    }

    pub fn revertPendingDisplay(self: *AppServices) void {
        if (self.display_confirm) |confirm| {
            self.display.window_mode = confirm.previous_mode;
            self.display.window_resolution = confirm.previous_resolution;
            self.display_draft.window_mode = confirm.previous_mode;
            self.display_draft.window_resolution = confirm.previous_resolution;
            self.display_confirm = null;
            self.display_apply_requested = true;
        }
    }

    pub fn handleCaptureInput(self: *AppServices, capture: controls.CaptureResult) bool {
        const target_action = self.capturing_action orelse return false;
        switch (capture) {
            .none => {},
            .cancel => self.capturing_action = null,
            .key => |new_key| {
                if (self.bindings.rebind(target_action, new_key)) {
                    self.settings_dirty = true;
                }
                self.capturing_action = null;
            },
        }
        return true;
    }

    /// Handles service-level settings, audio, display, pack-selection, and tool-window
    /// UI events that apply uniformly regardless of the active scene.
    /// Returns `true` if handled.
    pub fn handleGlobalUiEvent(self: *AppServices, ev: ui_contract.UiEvent) bool {
        switch (ev) {
            .step_pack => |delta| self.stepPack(delta),
            .select_pack => |idx| self.selectPack(idx),
            .select_leaderboard_tab => |tab| {
                const max_tab: u32 = if (self.activePack()) |p| p.holeCount() else 0;
                self.leaderboard_tab = @min(tab, max_tab);
            },
            .select_settings_tab => |tab| {
                self.capturing_action = null;
                self.settings_tab = tab;
            },
            .set_draft_window_mode => |mode| {
                self.display_draft.window_mode = mode;
            },
            .set_draft_resolution => |res| {
                self.display_draft.window_resolution = res;
            },
            .apply_display_mode => {
                if (!self.display_draft.modeOrResolutionEql(self.display)) {
                    self.display_confirm = .{
                        .previous_mode = self.display.window_mode,
                        .previous_resolution = self.display.window_resolution,
                        .remaining_sec = ui_display.CONFIRM_REVERT_SECONDS,
                    };
                    self.display.window_mode = self.display_draft.window_mode;
                    self.display.window_resolution = self.display_draft.window_resolution;
                    self.display_apply_requested = true;
                }
            },
            .confirm_display_mode => {
                if (self.display_confirm != null) {
                    self.display_confirm = null;
                    self.syncDisplayDraft();
                    self.settings_dirty = true;
                }
            },
            .revert_display_mode => {
                self.revertPendingDisplay();
            },
            .set_render_scale => |rs| {
                self.display.render_scale = rs;
                self.display_draft.render_scale = rs;
                self.settings_dirty = true;
            },
            .set_ui_scale => |sc| {
                self.display.ui_scale = sc;
                self.display_draft.ui_scale = sc;
                self.settings_dirty = true;
            },
            .set_audio_volume => |change| {
                self.audio.setVolume(change.channel, change.percent);
                self.settings_dirty = true;
            },
            .toggle_audio_mute => |channel| {
                self.audio.toggleMuted(channel);
                self.settings_dirty = true;
            },
            .begin_rebind => |action| {
                self.capturing_action = action;
            },
            .reset_bindings => {
                self.capturing_action = null;
                self.bindings.resetDefaults();
                self.settings_dirty = true;
            },
            .toggle_perf => {
                self.show_perf = !self.show_perf;
            },
            .toggle_gravity => {
                self.show_gravity = !self.show_gravity;
            },
            else => return false,
        }
        return true;
    }

    fn initDefaultName() [leaderboard_mod.MAX_NAME_LEN]u8 {
        var b: [leaderboard_mod.MAX_NAME_LEN]u8 = @splat(0);
        b[0] = 'A';
        b[1] = 'C';
        b[2] = 'E';
        return b;
    }

    pub fn playerName(self: *const AppServices) []const u8 {
        return self.player_name_buf[0..self.player_name_len];
    }

    pub fn pushNameChar(self: *AppServices, ch: u8) void {
        if (self.player_name_len >= leaderboard_mod.MAX_NAME_LEN) return;
        if (!leaderboard_mod.PlayerName.isAllowedChar(ch)) return;
        self.player_name_buf[self.player_name_len] = std.ascii.toUpper(ch);
        self.player_name_len += 1;
    }

    pub fn popNameChar(self: *AppServices) void {
        if (self.player_name_len > 0) {
            self.player_name_len -= 1;
        }
    }
};

/// Context passed into `zscene.Stack(AppScene, AppContext, .{})` hooks.
pub const AppContext = struct {
    services: *AppServices,
    input: FrameInput = .{},
    last_sim_alpha: f32 = 0.0,
};
