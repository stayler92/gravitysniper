//! Opaque root Gameplay scene owning an active `*Game`, advancing fixed-timestep
//! physics during `.playing`, clearing transient inputs in `onSuspend`, and
//! rendering HUD plus `.hole_clear`/`.course_complete` summary cards.
const gravity_sniper = @import("gravity_sniper");
const zscene = @import("zscene");
const game_audio = @import("../game_audio/root.zig");
const ui_contract = @import("../ui/contract.zig");
const ui_shell = @import("../ui/shell.zig");
const services_mod = @import("services.zig");

const Game = gravity_sniper.Game;
const AppContext = services_mod.AppContext;
const AppServices = services_mod.AppServices;

pub const GameplayScene = struct {
    pub const policy: zscene.Policy = .opaque_blocking;

    pub const LaunchArgs = union(enum) {
        course,
        practice: u32,
    };

    game: *Game,

    pub fn init(ctx: *AppContext, args: LaunchArgs) !GameplayScene {
        const game = try ctx.services.allocator.create(Game);
        errdefer ctx.services.allocator.destroy(game);
        game.* = try Game.init(ctx.services.allocator, .{});
        errdefer game.deinit();

        if (ctx.services.activePack()) |pack| {
            try game.setCoursePack(pack);
        }

        switch (args) {
            .course => try game.startCourse(),
            .practice => |hole_idx| try game.startPractice(hole_idx),
        }

        return .{ .game = game };
    }

    pub fn deinit(self: *GameplayScene, ctx: *AppContext) void {
        self.game.deinit();
        ctx.services.allocator.destroy(self.game);
    }

    pub fn onSuspend(self: *GameplayScene) void {
        self.game.clearInput();
    }

    pub fn update(self: *GameplayScene, ctx: *AppContext, cmds: anytype, dt: f32) !void {
        const rs = self.game.runState();
        switch (rs.phase) {
            .playing => {
                if (ctx.input.game_input.pause_pressed) {
                    self.game.clearInput();
                    try cmds.push(.{
                        .pause = .{
                            .play_mode = rs.play_mode,
                            .hole_index = rs.hole_index,
                        },
                    });
                    return;
                }
                self.game.setInput(ctx.input.game_input.sim_input);
                const report = try self.game.stepFrame(dt);
                ctx.last_sim_alpha = report.alpha;
            },
            .course_complete => {
                self.game.clearInput();
                if (!rs.score_submitted) {
                    if (ctx.input.game_input.text_input.backspace) {
                        ctx.services.popNameChar();
                    }
                    for (ctx.input.game_input.text_input.chars()) |ch| {
                        ctx.services.pushNameChar(ch);
                    }
                }
            },
            .idle, .hole_clear => {
                self.game.clearInput();
            },
        }
    }

    pub fn buildUi(self: *const GameplayScene, ui: *ui_shell.UiShell, view: ui_contract.UiView, is_top: bool) void {
        ui_shell.screens.hud.build(ui, view);
        if (is_top) {
            const phase = self.game.runState().phase;
            if (phase == .hole_clear or phase == .course_complete) {
                ui_shell.screens.summary.build(ui, view);
            }
        }
    }

    pub fn handleUiEvent(
        self: *GameplayScene,
        ctx: *AppContext,
        cmds: anytype,
        ev: ui_contract.UiEvent,
    ) !bool {
        switch (ev) {
            .toggle_pause => {
                const rs = self.game.runState();
                if (rs.phase == .playing) {
                    try cmds.push(.{
                        .pause = .{
                            .play_mode = rs.play_mode,
                            .hole_index = rs.hole_index,
                        },
                    });
                }
                return true;
            },
            .open_settings => {
                const rs = self.game.runState();
                if (rs.phase == .playing) {
                    try cmds.push(.{
                        .pause = .{
                            .play_mode = rs.play_mode,
                            .hole_index = rs.hole_index,
                        },
                    });
                }
                try cmds.push(.settings);
                return true;
            },
            .continue_summary => {
                try self.game.continueFromSummary();
                return true;
            },
            .replay_hole => {
                _ = try self.game.replayHole();
                return true;
            },
            .restart_course => {
                try self.game.restartCourse();
                return true;
            },
            .start_course => {
                try cmds.reset(.{ .gameplay = .course });
                return true;
            },
            .start_practice => |hole_idx| {
                try cmds.reset(.{ .gameplay = .{ .practice = hole_idx } });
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
            .submit_course_score => {
                const rs = self.game.runState();
                if (rs.phase == .course_complete and rs.play_mode == .course and !rs.score_submitted) {
                    const pack = self.game.activePack();
                    if (!pack.isEmpty()) {
                        _ = try ctx.services.leaderboard.recordCourseRun(
                            ctx.services.allocator,
                            pack,
                            .course,
                            ctx.services.playerName(),
                            rs.hole_strokes[0..pack.holeCount()],
                        );
                        self.game.markScoreSubmitted();
                        ctx.services.leaderboard_dirty = true;
                        try self.game.refreshSnapshot(0.0);
                    }
                }
                return true;
            },
            .return_to_title => {
                ctx.services.capturing_action = null;
                try cmds.reset(.title);
                return true;
            },
            .set_gravity_params => |params| {
                self.game.setGravityParams(params);
                try self.game.refreshSnapshot(0.0);
                return true;
            },
            .step_pack, .select_pack => {
                _ = ctx.services.handleGlobalUiEvent(ev);
                if (ctx.services.activePack()) |pack| {
                    try self.game.setCoursePack(pack);
                } else {
                    try self.game.clearCoursePack();
                }
                return true;
            },
            else => return false,
        }
    }

    pub fn audioDirective(_: *const GameplayScene) game_audio.AudioSceneDirective {
        return .{ .music_mood = .play, .duck_music = false };
    }

    pub fn focusSubKey(self: *const GameplayScene) u32 {
        return @intFromEnum(self.game.runState().phase);
    }

    pub fn hintMode(self: *const GameplayScene) ui_contract.HintMode {
        return switch (self.game.runState().phase) {
            .hole_clear, .course_complete => .summary,
            else => .gameplay,
        };
    }

    pub fn isTypingPlayerName(self: *const GameplayScene) bool {
        const rs = self.game.runState();
        return rs.phase == .course_complete and !rs.score_submitted;
    }

    pub fn navInputMode(self: *const GameplayScene, services: *const AppServices) services_mod.NavInputMode {
        if (self.isTypingPlayerName()) return .text_submit;
        if (self.game.runState().phase != .playing and services.capturing_action == null) return .menu;
        return .none;
    }
};
