//! Deterministic JSONL debug command session (`--debug-io`) parameterized over any
//! `zrend` backend (`zrend.NullBackend` for `--headless`, `RaylibBackend` for graphical
//! hidden/visible sessions).
//!
//! Reads one JSON command object per line from `stdin` (or any `*std.Io.Reader`) and
//! writes exactly one JSON response object per line to `stdout` (or any `*std.Io.Writer`),
//! capturing per-command `.sim`/`.zecs` logs into each response's `"logs"` array.
const std = @import("std");
const assets = @import("assets");
const clay = @import("clay");
const ecs = @import("ecs");
const gravity_sniper = @import("gravity_sniper");
const zrend = @import("zrend");

const app_shell = @import("app_shell.zig");
const game_render = @import("game_render/root.zig");
const render_raylib = @import("platform/render_raylib.zig");
const rl = @import("platform/c.zig").rl;
const ui_display = @import("ui/display.zig");
const ui_fonts = @import("ui/fonts.zig");
const ui_hud = @import("ui/screens/hud.zig");
const ui_shell = @import("ui/shell.zig");

const Game = gravity_sniper.Game;
const types = gravity_sniper.types;
const sim_log = gravity_sniper.log;
const components = gravity_sniper.components;
const world_mod = gravity_sniper.world;

pub const DEFAULT_BLACK_HOLE_SHADER_PATH = "assets/shaders/black_hole.fs";

pub const InitOptions = struct {
    width: u32 = 1280,
    height: u32 = 800,
    initial_seed: u64 = 2026_1211,
    visible: bool = false,
};

pub const RunMode = enum {
    headless,
    hidden,
    visible,
};

fn parseEcsLevel(text: []const u8) ?ecs.LogLevel {
    const lvl = sim_log.Level.parse(text) orelse return null;
    return switch (lvl) {
        .off => .off,
        .err => .err,
        .warn => .warn,
        .info => .info,
        .debug => .debug,
        .trace => .trace,
    };
}

fn raylibLogSink(level: []const u8, message: []const u8) void {
    app_shell.emitExternalLog("raylib", level, message);
}

fn structFieldNames(comptime T: type) []const []const u8 {
    return @typeInfo(T).@"struct".field_names;
}

fn enumTagNames(comptime T: type) []const []const u8 {
    return @typeInfo(T).@"enum".field_names;
}

fn unionTagNames(comptime T: type) []const []const u8 {
    return @typeInfo(std.meta.Tag(T)).@"enum".field_names;
}

const gravity_preset_names = [_][]const u8{ "defaults", "classic", "hyper" };
const inspect_target_names = [_][]const u8{ "snapshot", "ui", "render", "world" };
const shader_id_names = [_][]const u8{"black_hole"};

const gravity_obj_fields: []const []const u8 = &(.{"preset"} ++ @typeInfo(types.GravityParams).@"struct".field_names.*);
const sim_input_fields: []const []const u8 = structFieldNames(components.SimInput);
const ui_nav_fields: []const []const u8 = structFieldNames(ui_shell.NavInput);

const schema_fields = [_][]const u8{"cmd"};
const load_stage_fields = [_][]const u8{ "cmd", "hole", "mode", "gravity", "phase" };
const set_sniper_fields = [_][]const u8{ "cmd", "aim_rad", "aim_deg", "power" };
const set_gravity_fields: []const []const u8 = &(.{ "cmd", "preset" } ++ @typeInfo(types.GravityParams).@"struct".field_names.*);
const ui_event_fields = [_][]const u8{ "cmd", "event", "hole", "tab", "settings_tab", "action", "gravity", "window_mode", "width", "height", "render_scale", "ui_scale", "render" };
const ui_input_fields = [_][]const u8{ "cmd", "width", "height", "mouse_x", "mouse_y", "mouse_pressed", "mouse_down", "mouse_released", "nav", "render" };
const set_display_fields = [_][]const u8{ "cmd", "width", "height", "window_mode", "render_scale", "ui_scale", "dpi_scale", "render" };
const step_fields = [_][]const u8{ "cmd", "ticks", "input", "render" };
const step_until_fields = [_][]const u8{ "cmd", "outcome", "phase", "projectile_inactive", "max_ticks", "input", "render" };
const snapshot_save_fields = [_][]const u8{ "cmd", "name" };
const snapshot_restore_fields = [_][]const u8{ "cmd", "name" };
const inspect_fields = [_][]const u8{ "cmd", "target", "refresh", "render" };
const screenshot_fields = [_][]const u8{ "cmd", "path", "width", "height" };
const reload_shader_fields = [_][]const u8{ "cmd", "id", "path", "source" };
const set_log_fields = [_][]const u8{ "cmd", "level", "categories", "ecs_level" };
const quit_fields = [_][]const u8{"cmd"};

/// Runs an interactive or piped JSONL debug session over `stdin`/`stdout` using `mode`.
pub fn runStdio(allocator: std.mem.Allocator, io: std.Io, mode: RunMode, opts: InitOptions) !void {
    app_shell.setDebugIoLogMode(true);
    defer app_shell.setDebugIoLogMode(false);

    switch (mode) {
        .headless => {
            var session = try DebugSession(zrend.NullBackend).init(allocator, io, opts);
            defer session.deinit();
            try session.runStdioLoop();
        },
        .hidden, .visible => {
            var g_opts = opts;
            g_opts.visible = (mode == .visible);
            var session = try DebugSession(render_raylib.RaylibBackend).init(allocator, io, g_opts);
            defer session.deinit();
            try session.runStdioLoop();
        },
    }
}

/// Transport-agnostic debug session engine generic over `Backend` (`zrend.NullBackend`
/// in `--headless` / unit tests, `RaylibBackend` in graphical hidden/visible sessions).
pub fn DebugSession(comptime Backend: type) type {
    return struct {
        const Self = @This();
        pub const is_headless = (Backend == zrend.NullBackend);
        pub const is_graphical = (Backend == render_raylib.RaylibBackend);
        pub const PipelineType = game_render.GamePipeline(Backend);

        allocator: std.mem.Allocator,
        io: std.Io,
        backend: Backend,
        fonts: ui_fonts.FontSet,
        headless_font_tex: zrend.TextureHandle = .invalid,
        proc_atlas: game_render.ProceduralAtlas,
        pipeline: PipelineType,
        ui: ui_shell.UiShell,
        app: app_shell.AppState = .{},
        game: Game,
        vfx_state: game_render.VfxState,
        snapshots: std.StringHashMapUnmanaged(Game.Snapshot) = .empty,

        width: u32,
        height: u32,
        dpi_scale: f32 = 1.0,
        visible: bool,
        last_ui_input: ui_shell.UiInput = .{},
        ui_built: bool = false,
        frames_rendered: u64 = 0,
        should_exit: bool = false,

        pub fn init(allocator: std.mem.Allocator, io: std.Io, opts: InitOptions) !Self {
            const w = @max(opts.width, 1);
            const h = @max(opts.height, 1);

            if (comptime is_graphical) {
                render_raylib.setTraceLogSink(raylibLogSink);
            }
            errdefer if (comptime is_graphical) render_raylib.setTraceLogSink(null);

            if (comptime is_graphical) {
                var flags: c_uint = rl.FLAG_MSAA_4X_HINT;
                if (opts.visible) {
                    flags |= rl.FLAG_WINDOW_RESIZABLE;
                } else {
                    flags |= rl.FLAG_WINDOW_HIDDEN;
                }
                rl.SetConfigFlags(flags);
                rl.InitWindow(@intCast(w), @intCast(h), "Gravity Sniper [debug-io]");
                if (!rl.IsWindowReady()) {
                    return error.WindowInitFailed;
                }
                rl.SetExitKey(rl.KEY_NULL);
            }
            errdefer if (comptime is_graphical) {
                if (rl.IsWindowReady()) rl.CloseWindow();
            };

            var backend = Backend.init(allocator);
            errdefer backend.deinit();

            var headless_font_tex: zrend.TextureHandle = .invalid;
            var fonts: ui_fonts.FontSet = undefined;
            if (comptime is_graphical) {
                fonts = try render_raylib.loadFontSet(allocator, &backend, 1.0);
            } else {
                headless_font_tex = try backend.createTexture(.{ .width = 64, .height = 64, .pixels = &.{} });
                errdefer backend.destroyTexture(headless_font_tex);
                fonts = try ui_fonts.FontSet.initMonospace(allocator, headless_font_tex);
            }
            errdefer {
                if (comptime is_graphical) {
                    fonts.deinit(allocator, &backend);
                } else {
                    fonts.deinit(allocator, null);
                    if (headless_font_tex.isValid()) backend.destroyTexture(headless_font_tex);
                }
            }

            var proc_atlas = try game_render.ProceduralAtlas.init(allocator);
            errdefer proc_atlas.deinit(allocator);

            const shader_src: zrend.ShaderSource = if (comptime is_graphical)
                .{ .fragment_src = assets.black_hole_fs }
            else
                .{};

            var pipeline = try PipelineType.init(allocator, &backend, .{
                .initial_width = w,
                .initial_height = h,
                .atlases = .{ .vfx = proc_atlas.textureDesc() },
                .shaders = .{ .black_hole = shader_src },
            }, .{
                .sorted = .{ .initial_verts = 16384, .initial_indices = 32768, .initial_items = 4096 },
                .ordered = .{ .initial_verts = 4096, .initial_indices = 8192, .initial_runs = 512 },
            });
            errdefer pipeline.deinit(&backend);

            var ui = try ui_shell.UiShell.init(
                allocator,
                .{ .width = @floatFromInt(w), .height = @floatFromInt(h) },
                ui_fonts.clayMeasureText,
            );
            errdefer ui.deinit();

            var game = try Game.init(allocator, .{});
            errdefer game.deinit();

            return .{
                .allocator = allocator,
                .io = io,
                .backend = backend,
                .fonts = fonts,
                .headless_font_tex = headless_font_tex,
                .proc_atlas = proc_atlas,
                .pipeline = pipeline,
                .ui = ui,
                .app = .{},
                .game = game,
                .vfx_state = game_render.VfxState.init(),
                .width = w,
                .height = h,
                .visible = opts.visible,
            };
        }

        pub fn deinit(self: *Self) void {
            var it = self.snapshots.iterator();
            while (it.next()) |entry| {
                self.allocator.free(entry.key_ptr.*);
                entry.value_ptr.deinit(self.allocator);
            }
            self.snapshots.deinit(self.allocator);

            self.game.deinit();
            self.ui.deinit();
            self.pipeline.deinit(&self.backend);
            self.proc_atlas.deinit(self.allocator);
            ui_fonts.setActiveFonts(null);
            if (comptime is_graphical) {
                self.fonts.deinit(self.allocator, &self.backend);
            } else {
                self.fonts.deinit(self.allocator, null);
                if (self.headless_font_tex.isValid()) {
                    self.backend.destroyTexture(self.headless_font_tex);
                    self.headless_font_tex = .invalid;
                }
            }
            self.backend.deinit();
            if (comptime is_graphical) {
                if (rl.IsWindowReady()) rl.CloseWindow();
                render_raylib.setTraceLogSink(null);
            }
        }

        /// Reads JSONL commands from `stdin` and writes single-line JSON responses to `stdout`
        /// until `quit`, EOF, or `BrokenPipe`.
        pub fn runStdioLoop(self: *Self) !void {
            var in_buf: [16 * 1024]u8 = undefined;
            var out_buf: [16 * 1024]u8 = undefined;
            var stdin_reader = std.Io.File.stdin().reader(self.io, &in_buf);
            var stdout_writer = std.Io.File.stdout().writer(self.io, &out_buf);
            self.runLoop(&stdin_reader.interface, &stdout_writer.interface) catch |err| switch (err) {
                error.WriteFailed => {
                    if (stdout_writer.err) |io_err| {
                        if (io_err == error.BrokenPipe) return;
                    }
                    return err;
                },
                else => return err,
            };
        }

        /// Generic reader/writer loop so callers and tests can feed scripts from any stream.
        pub fn runLoop(self: *Self, reader: *std.Io.Reader, writer: *std.Io.Writer) !void {
            while (!self.should_exit) {
                const raw_line = reader.takeDelimiter('\n') catch |err| switch (err) {
                    error.StreamTooLong => {
                        try writer.writeAll("{\"ok\":false,\"error\":\"command line exceeds reader buffer limit\",\"logs\":[]}\n");
                        try writer.flush();
                        return;
                    },
                    error.ReadFailed => return err,
                };
                const line = raw_line orelse break;
                const trimmed = std.mem.trim(u8, line, " \t\r\n");
                if (trimmed.len == 0) continue;

                try self.executeLine(trimmed, writer);
                try writer.flush();
            }
        }

        /// Executes one JSON command line and writes exactly one JSON response line to `writer`.
        pub fn executeLine(self: *Self, line: []const u8, writer: *std.Io.Writer) !void {
            var arena_state = std.heap.ArenaAllocator.init(self.allocator);
            defer arena_state.deinit();
            const arena = arena_state.allocator();

            var log_cap: app_shell.LogCapture = .{};
            app_shell.beginLogCapture(&log_cap);
            defer app_shell.endLogCapture();

            var body_alloc: std.Io.Writer.Allocating = .init(arena);
            const exec_res = self.dispatchLine(arena, line, &body_alloc.writer);

            // Stop capturing before serializing logs so log_cap is immutable.
            app_shell.endLogCapture();

            var out_alloc: std.Io.Writer.Allocating = .init(arena);
            var jw: std.json.Stringify = .{ .writer = &out_alloc.writer, .options = .{} };

            switch (exec_res) {
                .ok => {
                    // `body_alloc` contains JSON object fields (without enclosing braces) or empty.
                    const fields_json = body_alloc.written();
                    try out_alloc.writer.writeAll("{\"ok\":true");
                    if (fields_json.len > 0) {
                        try out_alloc.writer.writeByte(',');
                        try out_alloc.writer.writeAll(fields_json);
                    }
                    try appendLogsFields(&out_alloc.writer, &log_cap);
                    try out_alloc.writer.writeAll("}\n");
                },
                .err => |msg| {
                    try jw.beginObject();
                    try jw.objectField("ok");
                    try jw.write(false);
                    try jw.objectField("error");
                    try jw.write(msg);
                    try writeLogsToStringify(&jw, &log_cap);
                    try jw.endObject();
                    try out_alloc.writer.writeByte('\n');
                },
            }

            try writer.writeAll(out_alloc.written());
        }

        const DispatchOutcome = union(enum) {
            ok,
            err: []const u8,
        };

        fn dispatchLine(
            self: *Self,
            arena: std.mem.Allocator,
            line: []const u8,
            fields_writer: *std.Io.Writer,
        ) DispatchOutcome {
            const parsed = std.json.parseFromSlice(std.json.Value, arena, line, .{}) catch {
                return .{ .err = "malformed JSON command" };
            };
            const root = switch (parsed.value) {
                .object => |obj| obj,
                else => return .{ .err = "command must be a JSON object" },
            };

            const cmd_val = root.get("cmd") orelse return .{ .err = "missing required 'cmd' string field" };
            const cmd = switch (cmd_val) {
                .string => |s| s,
                else => return .{ .err = "'cmd' field must be a string" },
            };

            var jw: std.json.Stringify = .{ .writer = fields_writer, .options = .{} };
            // Emit raw object fields by wrapping in an inner builder and stripping outer `{}`
            var obj_alloc: std.Io.Writer.Allocating = .init(arena);
            jw = .{ .writer = &obj_alloc.writer, .options = .{} };
            jw.beginObject() catch return .{ .err = "out of memory formatting response" };
            jw.objectField("cmd") catch return .{ .err = "out of memory formatting response" };
            jw.write(cmd) catch return .{ .err = "out of memory formatting response" };

            const outcome: DispatchOutcome = blk: {
                if (std.mem.eql(u8, cmd, "schema")) {
                    break :blk self.cmdSchema(arena, root, &jw);
                } else if (std.mem.eql(u8, cmd, "load_stage")) {
                    break :blk self.cmdLoadStage(arena, root, &jw);
                } else if (std.mem.eql(u8, cmd, "set_sniper")) {
                    break :blk self.cmdSetSniper(arena, root, &jw);
                } else if (std.mem.eql(u8, cmd, "set_gravity")) {
                    break :blk self.cmdSetGravity(arena, root, &jw);
                } else if (std.mem.eql(u8, cmd, "set_display")) {
                    break :blk self.cmdSetDisplay(arena, root, &jw);
                } else if (std.mem.eql(u8, cmd, "ui_event")) {
                    break :blk self.cmdUiEvent(arena, root, &jw);
                } else if (std.mem.eql(u8, cmd, "ui_input")) {
                    break :blk self.cmdUiInput(arena, root, &jw);
                } else if (std.mem.eql(u8, cmd, "step")) {
                    break :blk self.cmdStep(arena, root, &jw);
                } else if (std.mem.eql(u8, cmd, "step_until")) {
                    break :blk self.cmdStepUntil(arena, root, &jw);
                } else if (std.mem.eql(u8, cmd, "snapshot_save")) {
                    break :blk self.cmdSnapshotSave(arena, root, &jw);
                } else if (std.mem.eql(u8, cmd, "snapshot_restore")) {
                    break :blk self.cmdSnapshotRestore(arena, root, &jw);
                } else if (std.mem.eql(u8, cmd, "inspect")) {
                    break :blk self.cmdInspect(arena, root, &jw);
                } else if (std.mem.eql(u8, cmd, "screenshot")) {
                    break :blk self.cmdScreenshot(arena, root, &jw);
                } else if (std.mem.eql(u8, cmd, "reload_shader")) {
                    break :blk self.cmdReloadShader(arena, root, &jw);
                } else if (std.mem.eql(u8, cmd, "set_log")) {
                    break :blk self.cmdSetLog(arena, root, &jw);
                } else if (std.mem.eql(u8, cmd, "quit")) {
                    if (validateAllowedKeys(arena, root, null, &quit_fields)) |msg| break :blk .{ .err = msg };
                    self.should_exit = true;
                    break :blk .ok;
                } else {
                    const msg = std.fmt.allocPrint(arena, "unknown command '{s}'", .{cmd}) catch "unknown command";
                    break :blk .{ .err = msg };
                }
            };

            switch (outcome) {
                .ok => {
                    jw.endObject() catch return .{ .err = "out of memory closing response" };
                    const full = obj_alloc.written();
                    if (full.len >= 2 and full[0] == '{' and full[full.len - 1] == '}') {
                        fields_writer.writeAll(full[1 .. full.len - 1]) catch return .{ .err = "out of memory" };
                    }
                    return .ok;
                },
                .err => |e| return .{ .err = e },
            }
        }

        // ------------------------------------------------------------
        // Internal UI / Render helpers
        // ------------------------------------------------------------

        fn currentDisplayMetrics(self: *const Self) ui_display.DisplayMetrics {
            return ui_display.resolveDisplayMetrics(self.width, self.height, self.dpi_scale, self.app.display);
        }

        fn syncFontsForScale(self: *Self, scale: f32) !void {
            if (@abs(scale - self.fonts.raster_scale) <= 1e-3) return;
            if (comptime is_graphical) {
                const new_fonts = try render_raylib.loadFontSet(self.allocator, &self.backend, scale);
                ui_fonts.setActiveFonts(null);
                self.fonts.deinit(self.allocator, &self.backend);
                self.fonts = new_fonts;
            } else {
                const new_fonts = try ui_fonts.FontSet.initMonospaceScaled(self.allocator, self.headless_font_tex, scale);
                ui_fonts.setActiveFonts(null);
                self.fonts.deinit(self.allocator, null);
                self.fonts = new_fonts;
            }
            ui_fonts.setActiveFonts(&self.fonts);
            clay.setCurrentContext(self.ui.ctx);
            clay.resetMeasureTextCache();
        }

        fn buildUiFrame(self: *Self, input: ui_shell.UiInput) !void {
            const metrics = self.currentDisplayMetrics();
            try self.syncFontsForScale(metrics.effective_ui_scale);
            ui_fonts.setActiveFonts(&self.fonts);
            const key_names = self.app.bindings.keyNames();
            self.ui.buildFrameScaled(
                .{ .width = @floatFromInt(self.width), .height = @floatFromInt(self.height) },
                metrics.effective_ui_scale,
                input,
                .{
                    .snapshot = self.game.renderSnapshot(),
                    .bindings = &key_names,
                    .leaderboard = &self.app.leaderboard,
                    .leaderboard_tab = self.app.leaderboard_tab,
                    .player_name = self.app.playerName(),
                    .capturing_action = self.app.capturing_action,
                    .settings_tab = self.app.settings_tab,
                    .display_config = self.app.display,
                    .display_draft = self.app.display_draft,
                    .display_metrics = metrics,
                    .display_confirm = self.app.confirmView(),
                    .fps = 60,
                    .ui_time = self.vfx_state.elapsed_time,
                    .perf_metrics = if (self.app.show_perf) &self.app.perf_metrics else null,
                    .show_gravity_window = self.app.show_gravity,
                },
            );
            self.ui_built = true;
        }

        fn renderCurrentFrame(self: *Self, render_w: u32, render_h: u32) !void {
            const prev_w = self.width;
            const prev_h = self.height;
            self.width = @max(render_w, 1);
            self.height = @max(render_h, 1);
            defer {
                self.width = prev_w;
                self.height = prev_h;
            }

            try self.buildUiFrame(self.last_ui_input);

            const metrics = self.currentDisplayMetrics();
            const ui_scale = metrics.effective_ui_scale;
            const screen_w: f32 = @floatFromInt(self.width);
            const screen_h: f32 = @floatFromInt(self.height);
            const playfield_slot = game_render.toZrendRect(self.ui.playfieldBoxPhysical()) orelse zrend.Rect{
                .x = 0,
                .y = ui_hud.TOP_BAR_HEIGHT * ui_scale,
                .width = screen_w,
                .height = @max(@as(f32, 1.0), screen_h - (ui_hud.TOP_BAR_HEIGHT + ui_hud.BOTTOM_BAR_HEIGHT) * ui_scale),
            };
            const scene_res = self.app.display.render_scale.resolve(
                @intFromFloat(@max(1.0, @round(playfield_slot.width))),
                @intFromFloat(@max(1.0, @round(playfield_slot.height))),
            );
            try self.pipeline.resizeTarget(&self.backend, .scene, scene_res.width, scene_res.height);

            const frame_ctx: game_render.FrameCtx = .{
                .snapshot = self.game.renderSnapshot(),
                .playfield_slot = playfield_slot,
                .ui_scale = ui_scale,
                .shake_offset = self.vfx_state.shakeOffset(),
                .display_time = self.vfx_state.elapsed_time,
                .clay_commands = self.ui.renderCommands(),
                .fonts = &self.fonts,
                .vfx = &self.vfx_state,
            };
            try self.pipeline.renderFrame(&self.backend, self.width, self.height, &frame_ctx);
            self.frames_rendered += 1;
        }

        // ------------------------------------------------------------
        // Command Implementations
        // ------------------------------------------------------------

        fn cmdSchema(self: *Self, arena: std.mem.Allocator, root: std.json.ObjectMap, jw: *std.json.Stringify) DispatchOutcome {
            if (validateAllowedKeys(arena, root, null, &schema_fields)) |msg| return .{ .err = msg };
            const backend_name: []const u8 = if (comptime is_headless) "headless" else "graphical";
            const CommandMeta = struct {
                name: []const u8,
                params: []const u8,
                fields: []const []const u8,
                description: []const u8,
            };
            const commands_meta = [_]CommandMeta{
                .{ .name = "schema", .params = "{}", .fields = &schema_fields, .description = "Describe active backend mode, all supported commands, and reflected field/enum types" },
                .{ .name = "load_stage", .params = "{ hole?, mode?, gravity?, phase? }", .fields = &load_stage_fields, .description = "Jump directly to a shipped Cosmic Golf hole (1..10) with optional mode/gravity/phase" },
                .{ .name = "set_sniper", .params = "{ aim_rad? | aim_deg?, power? }", .fields = &set_sniper_fields, .description = "Clamp and set aim angle / power on the fixed tee and refresh aim ray" },
                .{ .name = "set_gravity", .params = "{ preset? | gravity_g?, softening_radius?, min_accel?, max_accel?, mass_scale? }", .fields = set_gravity_fields, .description = "Update runtime GravityParams for physics testing" },
                .{ .name = "set_display", .params = "{ width?, height?, window_mode?, render_scale?, ui_scale?, dpi_scale?, render? }", .fields = &set_display_fields, .description = "Update display surface size, window mode, internal .scene render scale, and UI scale" },
                .{ .name = "ui_event", .params = "{ event, hole?, tab?, settings_tab?, action?, gravity?, window_mode?, width?, height?, render_scale?, ui_scale?, render? }", .fields = &ui_event_fields, .description = "Dispatch a typed UiEvent through the shared app handler" },
                .{ .name = "ui_input", .params = "{ width?, height?, mouse_x?, mouse_y?, mouse_pressed?, mouse_down?, mouse_released?, nav?, render? }", .fields = &ui_input_fields, .description = "Inject synthetic pointer/navigation input into UiShell" },
                .{ .name = "step", .params = "{ ticks?, input?, render? }", .fields = &step_fields, .description = "Advance fixed simulation ticks with optional SimInput" },
                .{ .name = "step_until", .params = "{ outcome?, phase?, projectile_inactive?, max_ticks?, input?, render? }", .fields = &step_until_fields, .description = "Step fixed ticks until stop condition or bounded max_ticks" },
                .{ .name = "snapshot_save", .params = "{ name }", .fields = &snapshot_save_fields, .description = "Capture a named in-session Game.Snapshot (zecs World.Snapshot)" },
                .{ .name = "snapshot_restore", .params = "{ name }", .fields = &snapshot_restore_fields, .description = "Restore a previously saved named Game.Snapshot" },
                .{ .name = "inspect", .params = "{ target: 'snapshot'|'ui'|'render'|'world', refresh?, render? }", .fields = &inspect_fields, .description = "Return structured simulation, UI, render telemetry, or raw ECS state" },
                .{ .name = "screenshot", .params = "{ path, width?, height? }", .fields = &screenshot_fields, .description = "Render frame to offscreen target and export PNG (graphical mode)" },
                .{ .name = "reload_shader", .params = "{ id?, path? | source? }", .fields = &reload_shader_fields, .description = "Atomically recompile and swap a schema shader (default: black_hole)" },
                .{ .name = "set_log", .params = "{ level?, categories?, ecs_level? }", .fields = &set_log_fields, .description = "Update runtime .sim and .zecs log filters" },
                .{ .name = "quit", .params = "{}", .fields = &quit_fields, .description = "Cleanly shut down the debug session with exit code 0" },
            };

            const types_meta = .{
                .sim_input = sim_input_fields,
                .ui_nav = ui_nav_fields,
                .gravity_params = .{
                    .fields = gravity_obj_fields,
                    .presets = &gravity_preset_names,
                },
                .ui_events = unionTagNames(ui_shell.UiEvent),
                .play_modes = enumTagNames(types.PlayMode),
                .phases = enumTagNames(types.RunPhase),
                .window_modes = enumTagNames(ui_display.WindowMode),
                .render_scales = enumTagNames(ui_display.RenderScale),
                .ui_scales = enumTagNames(ui_display.UiScalePreset),
                .settings_tabs = enumTagNames(ui_shell.SettingsTab),
                .shot_outcomes = enumTagNames(types.ShotOutcome),
                .game_actions = enumTagNames(app_shell.GameAction),
                .inspect_targets = &inspect_target_names,
                .shader_ids = &shader_id_names,
                .sim_log_levels = enumTagNames(sim_log.Level),
                .sim_log_categories = enumTagNames(sim_log.Category),
                .ecs_log_levels = enumTagNames(ecs.LogLevel),
            };

            jw.objectField("backend") catch return .{ .err = "write failed" };
            jw.write(backend_name) catch return .{ .err = "write failed" };
            jw.objectField("visible") catch return .{ .err = "write failed" };
            jw.write(self.visible) catch return .{ .err = "write failed" };
            jw.objectField("width") catch return .{ .err = "write failed" };
            jw.write(self.width) catch return .{ .err = "write failed" };
            jw.objectField("height") catch return .{ .err = "write failed" };
            jw.write(self.height) catch return .{ .err = "write failed" };
            jw.objectField("commands") catch return .{ .err = "write failed" };
            jw.write(commands_meta) catch return .{ .err = "write failed" };
            jw.objectField("types") catch return .{ .err = "write failed" };
            jw.write(types_meta) catch return .{ .err = "write failed" };
            return .ok;
        }

        fn cmdLoadStage(self: *Self, arena: std.mem.Allocator, root: std.json.ObjectMap, jw: *std.json.Stringify) DispatchOutcome {
            if (validateAllowedKeys(arena, root, null, &load_stage_fields)) |msg| return .{ .err = msg };
            var ferr: []const u8 = "invalid field";

            const maybe_gravity: ?types.GravityParams = if (root.get("gravity")) |gval|
                if (gval == .null) null else parseGravityParams(arena, gval, self.game.gravityParams(), false, &ferr) catch return .{ .err = ferr }
            else
                null;

            const hole_index: u32 = (optU32(arena, root, "hole", &ferr) catch return .{ .err = ferr }) orelse 1;
            const mode: types.PlayMode = if (optString(arena, root, "mode", &ferr) catch return .{ .err = ferr }) |ms|
                std.meta.stringToEnum(types.PlayMode, ms) orelse return .{ .err = "invalid mode (expected course|practice)" }
            else
                .practice;
            const maybe_phase: ?types.RunPhase = if (optString(arena, root, "phase", &ferr) catch return .{ .err = ferr }) |ps|
                std.meta.stringToEnum(types.RunPhase, ps) orelse
                    return .{ .err = "invalid phase" }
            else
                null;

            if (mode == .course and hole_index == 1) {
                self.game.startCourse() catch return .{ .err = "failed to start course" };
            } else {
                self.game.startPractice(hole_index) catch return .{ .err = "failed to load hole" };
                if (mode == .course) {
                    self.game.world.stores.run.getMut().play_mode = .course;
                }
            }
            if (maybe_gravity) |g| self.game.setGravityParams(g);

            if (maybe_phase) |target_phase| {
                self.game.world.stores.run.getMut().phase = target_phase;
                self.game.refreshSnapshot(0.0) catch return .{ .err = "failed to refresh snapshot" };
            }

            self.vfx_state.update(self.game.renderSnapshot(), 0.0);
            const snap = self.game.renderSnapshot();

            jw.objectField("hole") catch return .{ .err = "write failed" };
            jw.write(snap.hole_index) catch return .{ .err = "write failed" };
            jw.objectField("name") catch return .{ .err = "write failed" };
            jw.write(snap.hole_name) catch return .{ .err = "write failed" };
            jw.objectField("par") catch return .{ .err = "write failed" };
            jw.write(snap.hole_par) catch return .{ .err = "write failed" };
            jw.objectField("mode") catch return .{ .err = "write failed" };
            jw.write(@tagName(snap.play_mode)) catch return .{ .err = "write failed" };
            jw.objectField("phase") catch return .{ .err = "write failed" };
            jw.write(@tagName(snap.phase)) catch return .{ .err = "write failed" };
            jw.objectField("wells") catch return .{ .err = "write failed" };
            jw.write(snap.well_count) catch return .{ .err = "write failed" };
            jw.objectField("reflectors") catch return .{ .err = "write failed" };
            jw.write(snap.reflector_count) catch return .{ .err = "write failed" };
            jw.objectField("speed_zones") catch return .{ .err = "write failed" };
            jw.write(snap.speed_zone_count) catch return .{ .err = "write failed" };
            jw.objectField("wormholes") catch return .{ .err = "write failed" };
            jw.write(snap.wormhole_count) catch return .{ .err = "write failed" };
            jw.objectField("targets") catch return .{ .err = "write failed" };
            jw.write(snap.target_count) catch return .{ .err = "write failed" };
            jw.objectField("tick") catch return .{ .err = "write failed" };
            jw.write(snap.tick) catch return .{ .err = "write failed" };
            return .ok;
        }

        fn cmdSetSniper(self: *Self, arena: std.mem.Allocator, root: std.json.ObjectMap, jw: *std.json.Stringify) DispatchOutcome {
            if (validateAllowedKeys(arena, root, null, &set_sniper_fields)) |msg| return .{ .err = msg };
            var ferr: []const u8 = "invalid field";

            const maybe_rad = optF32(arena, root, "aim_rad", &ferr) catch return .{ .err = ferr };
            const maybe_deg = optF32(arena, root, "aim_deg", &ferr) catch return .{ .err = ferr };
            if (maybe_rad != null and maybe_deg != null) {
                return .{ .err = "cannot specify both 'aim_rad' and 'aim_deg'" };
            }
            const aim_rad: ?f32 = maybe_rad orelse if (maybe_deg) |deg| std.math.degreesToRadians(deg) else null;

            const pose: gravity_sniper.SniperPose = .{
                .aim_angle = aim_rad,
                .power = optF32(arena, root, "power", &ferr) catch return .{ .err = ferr },
            };
            self.game.setSniperPose(pose) catch return .{ .err = "failed to update sniper pose" };
            const snap = self.game.renderSnapshot();

            jw.objectField("y") catch return .{ .err = "write failed" };
            jw.write(snap.sniper.pos.y) catch return .{ .err = "write failed" };
            jw.objectField("aim_rad") catch return .{ .err = "write failed" };
            jw.write(snap.sniper.aim_angle) catch return .{ .err = "write failed" };
            jw.objectField("power") catch return .{ .err = "write failed" };
            jw.write(snap.sniper.power) catch return .{ .err = "write failed" };
            jw.objectField("preview_outcome") catch return .{ .err = "write failed" };
            jw.write(@tagName(snap.preview_outcome)) catch return .{ .err = "write failed" };
            jw.objectField("preview_count") catch return .{ .err = "write failed" };
            jw.write(snap.preview_count) catch return .{ .err = "write failed" };
            return .ok;
        }

        fn cmdSetGravity(self: *Self, arena: std.mem.Allocator, root: std.json.ObjectMap, jw: *std.json.Stringify) DispatchOutcome {
            if (validateAllowedKeys(arena, root, null, set_gravity_fields)) |msg| return .{ .err = msg };
            var ferr: []const u8 = "invalid field";
            const params = parseGravityParams(arena, .{ .object = root }, self.game.gravityParams(), true, &ferr) catch
                return .{ .err = ferr };
            self.game.setGravityParams(params);
            self.game.refreshSnapshot(0.0) catch return .{ .err = "failed to refresh snapshot" };
            const snap = self.game.renderSnapshot();

            jw.objectField("gravity") catch return .{ .err = "write failed" };
            jw.write(snap.gravity) catch return .{ .err = "write failed" };
            jw.objectField("preview_outcome") catch return .{ .err = "write failed" };
            jw.write(@tagName(snap.preview_outcome)) catch return .{ .err = "write failed" };
            jw.objectField("preview_count") catch return .{ .err = "write failed" };
            jw.write(snap.preview_count) catch return .{ .err = "write failed" };
            return .ok;
        }

        fn cmdSetDisplay(self: *Self, arena: std.mem.Allocator, root: std.json.ObjectMap, jw: *std.json.Stringify) DispatchOutcome {
            if (validateAllowedKeys(arena, root, null, &set_display_fields)) |msg| return .{ .err = msg };
            var ferr: []const u8 = "invalid field";

            const maybe_w = optU32(arena, root, "width", &ferr) catch return .{ .err = ferr };
            const maybe_h = optU32(arena, root, "height", &ferr) catch return .{ .err = ferr };
            const maybe_mode = optString(arena, root, "window_mode", &ferr) catch return .{ .err = ferr };
            const maybe_rs = optString(arena, root, "render_scale", &ferr) catch return .{ .err = ferr };
            const maybe_sc = optString(arena, root, "ui_scale", &ferr) catch return .{ .err = ferr };
            const maybe_dpi = optF32(arena, root, "dpi_scale", &ferr) catch return .{ .err = ferr };
            const do_render = (optBool(arena, root, "render", &ferr) catch return .{ .err = ferr }) orelse false;

            if (maybe_w) |w| {
                self.width = @max(w, 1);
                self.app.display.window_resolution.width = self.width;
                self.app.display_draft.window_resolution.width = self.width;
            }
            if (maybe_h) |h| {
                self.height = @max(h, 1);
                self.app.display.window_resolution.height = self.height;
                self.app.display_draft.window_resolution.height = self.height;
            }
            if (maybe_mode) |ms| {
                const m = ui_display.WindowMode.parse(ms) orelse return .{ .err = "invalid window_mode" };
                self.app.display.window_mode = m;
                self.app.display_draft.window_mode = m;
            }
            if (maybe_rs) |rss| {
                const rs = ui_display.RenderScale.parse(rss) orelse return .{ .err = "invalid render_scale" };
                self.app.display.render_scale = rs;
                self.app.display_draft.render_scale = rs;
            }
            if (maybe_sc) |scs| {
                const sc = ui_display.UiScalePreset.parse(scs) orelse return .{ .err = "invalid ui_scale" };
                self.app.display.ui_scale = sc;
                self.app.display_draft.ui_scale = sc;
            }
            if (maybe_dpi) |dpi| {
                self.dpi_scale = std.math.clamp(dpi, 0.5, 6.0);
            }

            if (do_render) {
                self.renderCurrentFrame(self.width, self.height) catch return .{ .err = "renderFrame failed" };
            } else {
                self.buildUiFrame(self.last_ui_input) catch return .{ .err = "buildUiFrame failed" };
            }

            const m = self.currentDisplayMetrics();
            const scene_sz = self.pipeline.targetSize(.scene);
            jw.objectField("width") catch return .{ .err = "write failed" };
            jw.write(self.width) catch return .{ .err = "write failed" };
            jw.objectField("height") catch return .{ .err = "write failed" };
            jw.write(self.height) catch return .{ .err = "write failed" };
            jw.objectField("effective_ui_scale") catch return .{ .err = "write failed" };
            jw.write(m.effective_ui_scale) catch return .{ .err = "write failed" };
            jw.objectField("was_clamped") catch return .{ .err = "write failed" };
            jw.write(m.was_clamped) catch return .{ .err = "write failed" };
            jw.objectField("scene_width") catch return .{ .err = "write failed" };
            jw.write(scene_sz[0]) catch return .{ .err = "write failed" };
            jw.objectField("scene_height") catch return .{ .err = "write failed" };
            jw.write(scene_sz[1]) catch return .{ .err = "write failed" };
            return .ok;
        }

        fn cmdUiEvent(self: *Self, arena: std.mem.Allocator, root: std.json.ObjectMap, jw: *std.json.Stringify) DispatchOutcome {
            if (validateAllowedKeys(arena, root, null, &ui_event_fields)) |msg| return .{ .err = msg };
            var ferr: []const u8 = "invalid field";

            const ev_name = reqString(arena, root, "event", &ferr) catch return .{ .err = ferr };
            const do_render = (optBool(arena, root, "render", &ferr) catch return .{ .err = ferr }) orelse false;
            const ev: ui_shell.UiEvent = blk: {
                if (std.mem.eql(u8, ev_name, "start_course")) {
                    break :blk .start_course;
                } else if (std.mem.eql(u8, ev_name, "open_practice_select")) {
                    break :blk .open_practice_select;
                } else if (std.mem.eql(u8, ev_name, "start_practice")) {
                    const hole = (optU32(arena, root, "hole", &ferr) catch return .{ .err = ferr }) orelse 1;
                    break :blk .{ .start_practice = hole };
                } else if (std.mem.eql(u8, ev_name, "open_leaderboard")) {
                    break :blk .open_leaderboard;
                } else if (std.mem.eql(u8, ev_name, "select_leaderboard_tab")) {
                    const tab = (optU32(arena, root, "tab", &ferr) catch return .{ .err = ferr }) orelse 0;
                    break :blk .{ .select_leaderboard_tab = tab };
                } else if (std.mem.eql(u8, ev_name, "restart_course")) {
                    break :blk .restart_course;
                } else if (std.mem.eql(u8, ev_name, "replay_hole")) {
                    break :blk .replay_hole;
                } else if (std.mem.eql(u8, ev_name, "toggle_pause")) {
                    break :blk .toggle_pause;
                } else if (std.mem.eql(u8, ev_name, "open_settings")) {
                    break :blk .open_settings;
                } else if (std.mem.eql(u8, ev_name, "close_settings")) {
                    break :blk .close_settings;
                } else if (std.mem.eql(u8, ev_name, "select_settings_tab")) {
                    const ts = reqString(arena, root, "settings_tab", &ferr) catch return .{ .err = "select_settings_tab requires string 'settings_tab'" };
                    const tab = std.meta.stringToEnum(ui_shell.SettingsTab, ts) orelse return .{ .err = "invalid settings_tab" };
                    break :blk .{ .select_settings_tab = tab };
                } else if (std.mem.eql(u8, ev_name, "set_draft_window_mode")) {
                    const ms = reqString(arena, root, "window_mode", &ferr) catch return .{ .err = "set_draft_window_mode requires string 'window_mode'" };
                    const m = ui_display.WindowMode.parse(ms) orelse return .{ .err = "invalid window_mode" };
                    break :blk .{ .set_draft_window_mode = m };
                } else if (std.mem.eql(u8, ev_name, "set_draft_resolution")) {
                    const w = (optU32(arena, root, "width", &ferr) catch return .{ .err = ferr }) orelse return .{ .err = "set_draft_resolution requires 'width'" };
                    const h = (optU32(arena, root, "height", &ferr) catch return .{ .err = ferr }) orelse return .{ .err = "set_draft_resolution requires 'height'" };
                    break :blk .{ .set_draft_resolution = .{ .width = @max(w, 640), .height = @max(h, 480) } };
                } else if (std.mem.eql(u8, ev_name, "apply_display_mode")) {
                    break :blk .apply_display_mode;
                } else if (std.mem.eql(u8, ev_name, "confirm_display_mode")) {
                    break :blk .confirm_display_mode;
                } else if (std.mem.eql(u8, ev_name, "revert_display_mode")) {
                    break :blk .revert_display_mode;
                } else if (std.mem.eql(u8, ev_name, "set_render_scale")) {
                    const rss = reqString(arena, root, "render_scale", &ferr) catch return .{ .err = "set_render_scale requires string 'render_scale'" };
                    const rs = ui_display.RenderScale.parse(rss) orelse return .{ .err = "invalid render_scale" };
                    break :blk .{ .set_render_scale = rs };
                } else if (std.mem.eql(u8, ev_name, "set_ui_scale")) {
                    const scs = reqString(arena, root, "ui_scale", &ferr) catch return .{ .err = "set_ui_scale requires string 'ui_scale'" };
                    const sc = ui_display.UiScalePreset.parse(scs) orelse return .{ .err = "invalid ui_scale" };
                    break :blk .{ .set_ui_scale = sc };
                } else if (std.mem.eql(u8, ev_name, "begin_rebind")) {
                    const as = reqString(arena, root, "action", &ferr) catch return .{ .err = "begin_rebind requires string 'action'" };
                    const act = std.meta.stringToEnum(app_shell.GameAction, as) orelse return .{ .err = "invalid action" };
                    break :blk .{ .begin_rebind = act };
                } else if (std.mem.eql(u8, ev_name, "reset_bindings")) {
                    break :blk .reset_bindings;
                } else if (std.mem.eql(u8, ev_name, "continue_summary")) {
                    break :blk .continue_summary;
                } else if (std.mem.eql(u8, ev_name, "submit_course_score")) {
                    break :blk .submit_course_score;
                } else if (std.mem.eql(u8, ev_name, "return_to_title")) {
                    break :blk .return_to_title;
                } else if (std.mem.eql(u8, ev_name, "toggle_perf")) {
                    break :blk .toggle_perf;
                } else if (std.mem.eql(u8, ev_name, "toggle_gravity")) {
                    break :blk .toggle_gravity;
                } else if (std.mem.eql(u8, ev_name, "set_gravity_params")) {
                    const gval = root.get("gravity") orelse return .{ .err = "set_gravity_params requires 'gravity' object" };
                    const g = parseGravityParams(arena, gval, self.game.gravityParams(), false, &ferr) catch return .{ .err = ferr };
                    break :blk .{ .set_gravity_params = g };
                } else if (std.mem.eql(u8, ev_name, "quit_game")) {
                    break :blk .quit_game;
                } else {
                    return .{ .err = "unknown ui_event name" };
                }
            };

            app_shell.handleUiEvent(&self.app, &self.game, ev) catch return .{ .err = "failed to handle ui_event" };
            self.game.refreshSnapshot(0.0) catch return .{ .err = "failed to refresh snapshot" };
            self.vfx_state.update(self.game.renderSnapshot(), 0.0);

            if (do_render) {
                self.renderCurrentFrame(self.width, self.height) catch return .{ .err = "renderFrame failed" };
            }

            const snap = self.game.renderSnapshot();
            jw.objectField("phase") catch return .{ .err = "write failed" };
            jw.write(@tagName(snap.phase)) catch return .{ .err = "write failed" };
            jw.objectField("show_perf") catch return .{ .err = "write failed" };
            jw.write(self.app.show_perf) catch return .{ .err = "write failed" };
            jw.objectField("show_gravity") catch return .{ .err = "write failed" };
            jw.write(self.app.show_gravity) catch return .{ .err = "write failed" };
            jw.objectField("should_quit") catch return .{ .err = "write failed" };
            jw.write(self.game.shouldQuit()) catch return .{ .err = "write failed" };
            return .ok;
        }

        fn cmdUiInput(self: *Self, arena: std.mem.Allocator, root: std.json.ObjectMap, jw: *std.json.Stringify) DispatchOutcome {
            if (validateAllowedKeys(arena, root, null, &ui_input_fields)) |msg| return .{ .err = msg };
            var ferr: []const u8 = "invalid field";

            const maybe_w = optU32(arena, root, "width", &ferr) catch return .{ .err = ferr };
            const maybe_h = optU32(arena, root, "height", &ferr) catch return .{ .err = ferr };
            const do_render = (optBool(arena, root, "render", &ferr) catch return .{ .err = ferr }) orelse false;

            var inp: ui_shell.UiInput = .{
                .mouse_pos = .{
                    .x = (optF32(arena, root, "mouse_x", &ferr) catch return .{ .err = ferr }) orelse self.last_ui_input.mouse_pos.x,
                    .y = (optF32(arena, root, "mouse_y", &ferr) catch return .{ .err = ferr }) orelse self.last_ui_input.mouse_pos.y,
                },
                .mouse_pressed = (optBool(arena, root, "mouse_pressed", &ferr) catch return .{ .err = ferr }) orelse false,
                .mouse_down = (optBool(arena, root, "mouse_down", &ferr) catch return .{ .err = ferr }) orelse false,
                .mouse_released = (optBool(arena, root, "mouse_released", &ferr) catch return .{ .err = ferr }) orelse false,
            };
            if (root.get("nav")) |nval| {
                if (nval != .null) {
                    const nobj = switch (nval) {
                        .object => |o| o,
                        else => return .{ .err = "field 'nav' must be a JSON object" },
                    };
                    if (validateAllowedKeys(arena, nobj, "nav", ui_nav_fields)) |msg| return .{ .err = msg };
                    inp.nav = .{
                        .up = (optBool(arena, nobj, "up", &ferr) catch return .{ .err = ferr }) orelse false,
                        .down = (optBool(arena, nobj, "down", &ferr) catch return .{ .err = ferr }) orelse false,
                        .left = (optBool(arena, nobj, "left", &ferr) catch return .{ .err = ferr }) orelse false,
                        .right = (optBool(arena, nobj, "right", &ferr) catch return .{ .err = ferr }) orelse false,
                        .next = (optBool(arena, nobj, "next", &ferr) catch return .{ .err = ferr }) orelse false,
                        .prev = (optBool(arena, nobj, "prev", &ferr) catch return .{ .err = ferr }) orelse false,
                        .activate = (optBool(arena, nobj, "activate", &ferr) catch return .{ .err = ferr }) orelse false,
                        .pointer_moved = (optBool(arena, nobj, "pointer_moved", &ferr) catch return .{ .err = ferr }) orelse false,
                    };
                }
            }

            if (maybe_w) |w| self.width = @max(w, 1);
            if (maybe_h) |h| self.height = @max(h, 1);

            self.last_ui_input = inp;
            self.buildUiFrame(inp) catch return .{ .err = "buildUiFrame failed" };

            const events = self.ui.eventsSlice();
            const dispatched_count = events.len;
            if (dispatched_count > 0) {
                app_shell.handleUiEvents(&self.app, &self.game, events) catch return .{ .err = "handleUiEvents failed" };
                self.game.refreshSnapshot(0.0) catch return .{ .err = "refreshSnapshot failed" };
                self.vfx_state.update(self.game.renderSnapshot(), 0.0);
            }

            if (do_render) {
                self.renderCurrentFrame(self.width, self.height) catch return .{ .err = "renderFrame failed" };
            }

            jw.objectField("dispatched_events") catch return .{ .err = "write failed" };
            jw.write(dispatched_count) catch return .{ .err = "write failed" };
            jw.objectField("phase") catch return .{ .err = "write failed" };
            jw.write(@tagName(self.game.runState().phase)) catch return .{ .err = "write failed" };
            jw.objectField("focused_id") catch return .{ .err = "write failed" };
            jw.write(self.ui.focused_id) catch return .{ .err = "write failed" };
            jw.objectField("clay_error_count") catch return .{ .err = "write failed" };
            jw.write(self.ui.error_stats.count) catch return .{ .err = "write failed" };
            return .ok;
        }

        fn cmdStep(self: *Self, arena: std.mem.Allocator, root: std.json.ObjectMap, jw: *std.json.Stringify) DispatchOutcome {
            if (validateAllowedKeys(arena, root, null, &step_fields)) |msg| return .{ .err = msg };
            var ferr: []const u8 = "invalid field";

            const ticks: u32 = @min((optU32(arena, root, "ticks", &ferr) catch return .{ .err = ferr }) orelse 1, 20000);
            const inp = parseSimInput(arena, root.get("input"), &ferr) catch return .{ .err = ferr };
            const do_render = (optBool(arena, root, "render", &ferr) catch return .{ .err = ferr }) orelse false;

            var held_inp = inp;
            held_inp.fire = false;
            held_inp.abort_shot = false;

            var i: u32 = 0;
            while (i < ticks) : (i += 1) {
                self.game.setInput(if (i == 0) inp else held_inp);
                _ = self.game.stepTick() catch return .{ .err = "stepTick failed" };
                self.vfx_state.update(self.game.renderSnapshot(), types.FIXED_DT);
            }
            self.game.setInput(.{});

            if (do_render) {
                self.renderCurrentFrame(self.width, self.height) catch return .{ .err = "renderFrame failed" };
            }

            const snap = self.game.renderSnapshot();
            jw.objectField("ticks_elapsed") catch return .{ .err = "write failed" };
            jw.write(ticks) catch return .{ .err = "write failed" };
            jw.objectField("tick") catch return .{ .err = "write failed" };
            jw.write(snap.tick) catch return .{ .err = "write failed" };
            jw.objectField("stage_time") catch return .{ .err = "write failed" };
            jw.write(snap.stage_time) catch return .{ .err = "write failed" };
            jw.objectField("phase") catch return .{ .err = "write failed" };
            jw.write(@tagName(snap.phase)) catch return .{ .err = "write failed" };
            jw.objectField("last_outcome") catch return .{ .err = "write failed" };
            jw.write(@tagName(snap.last_outcome)) catch return .{ .err = "write failed" };
            jw.objectField("projectile_active") catch return .{ .err = "write failed" };
            jw.write(snap.projectile.active) catch return .{ .err = "write failed" };
            jw.objectField("remaining_objectives") catch return .{ .err = "write failed" };
            jw.write(snap.remaining_objectives) catch return .{ .err = "write failed" };
            return .ok;
        }

        fn cmdStepUntil(self: *Self, arena: std.mem.Allocator, root: std.json.ObjectMap, jw: *std.json.Stringify) DispatchOutcome {
            if (validateAllowedKeys(arena, root, null, &step_until_fields)) |msg| return .{ .err = msg };
            var ferr: []const u8 = "invalid field";

            const max_ticks: u32 = @min((optU32(arena, root, "max_ticks", &ferr) catch return .{ .err = ferr }) orelse 600, 20000);
            const target_outcome: ?types.ShotOutcome = if (optString(arena, root, "outcome", &ferr) catch return .{ .err = ferr }) |os|
                std.meta.stringToEnum(types.ShotOutcome, os) orelse return .{ .err = "invalid outcome value" }
            else
                null;
            const target_phase: ?types.RunPhase = if (optString(arena, root, "phase", &ferr) catch return .{ .err = ferr }) |ps|
                std.meta.stringToEnum(types.RunPhase, ps) orelse return .{ .err = "invalid phase value" }
            else
                null;
            const wait_inactive: bool = (optBool(arena, root, "projectile_inactive", &ferr) catch return .{ .err = ferr }) orelse
                (target_outcome == null and target_phase == null);

            const inp = parseSimInput(arena, root.get("input"), &ferr) catch return .{ .err = ferr };
            const do_render = (optBool(arena, root, "render", &ferr) catch return .{ .err = ferr }) orelse false;
            var held_inp = inp;
            held_inp.fire = false;
            held_inp.abort_shot = false;

            const start_shots = self.game.runState().strokes_this_hole;
            var elapsed: u32 = 0;
            var reached = false;

            while (elapsed < max_ticks) {
                self.game.setInput(if (elapsed == 0) inp else held_inp);
                _ = self.game.stepTick() catch return .{ .err = "stepTick failed" };
                self.vfx_state.update(self.game.renderSnapshot(), types.FIXED_DT);
                elapsed += 1;

                const snap = self.game.renderSnapshot();
                const outcome_hit = if (target_outcome) |want| blk: {
                    if (want == .in_flight) break :blk snap.projectile.active;
                    const shot_finished = !snap.projectile.active and
                        (snap.strokes_this_hole > start_shots or !inp.fire);
                    break :blk shot_finished and snap.last_outcome == want;
                } else false;

                const phase_hit = if (target_phase) |want| snap.phase == want else false;
                const inactive_hit = wait_inactive and !snap.projectile.active;

                if (outcome_hit or phase_hit or inactive_hit) {
                    reached = true;
                    break;
                }
            }
            self.game.setInput(.{});

            if (do_render) {
                self.renderCurrentFrame(self.width, self.height) catch return .{ .err = "renderFrame failed" };
            }

            const snap = self.game.renderSnapshot();
            jw.objectField("reached") catch return .{ .err = "write failed" };
            jw.write(reached) catch return .{ .err = "write failed" };
            jw.objectField("ticks_elapsed") catch return .{ .err = "write failed" };
            jw.write(elapsed) catch return .{ .err = "write failed" };
            jw.objectField("tick") catch return .{ .err = "write failed" };
            jw.write(snap.tick) catch return .{ .err = "write failed" };
            jw.objectField("phase") catch return .{ .err = "write failed" };
            jw.write(@tagName(snap.phase)) catch return .{ .err = "write failed" };
            jw.objectField("last_outcome") catch return .{ .err = "write failed" };
            jw.write(@tagName(snap.last_outcome)) catch return .{ .err = "write failed" };
            jw.objectField("projectile_active") catch return .{ .err = "write failed" };
            jw.write(snap.projectile.active) catch return .{ .err = "write failed" };
            jw.objectField("remaining_objectives") catch return .{ .err = "write failed" };
            jw.write(snap.remaining_objectives) catch return .{ .err = "write failed" };
            return .ok;
        }

        fn cmdSnapshotSave(self: *Self, arena: std.mem.Allocator, root: std.json.ObjectMap, jw: *std.json.Stringify) DispatchOutcome {
            if (validateAllowedKeys(arena, root, null, &snapshot_save_fields)) |msg| return .{ .err = msg };
            var ferr: []const u8 = "invalid field";
            const name = reqString(arena, root, "name", &ferr) catch return .{ .err = ferr };
            if (name.len == 0) return .{ .err = "snapshot name cannot be empty" };

            if (self.snapshots.getPtr(name)) |existing| {
                existing.capture(self.allocator, &self.game) catch return .{ .err = "failed to capture snapshot" };
            } else {
                const owned_name = self.allocator.dupe(u8, name) catch return .{ .err = "out of memory" };
                errdefer self.allocator.free(owned_name);

                var snap: Game.Snapshot = .empty;
                errdefer snap.deinit(self.allocator);
                snap.capture(self.allocator, &self.game) catch return .{ .err = "failed to capture snapshot" };

                self.snapshots.put(self.allocator, owned_name, snap) catch return .{ .err = "out of memory" };
            }

            jw.objectField("name") catch return .{ .err = "write failed" };
            jw.write(name) catch return .{ .err = "write failed" };
            jw.objectField("tick") catch return .{ .err = "write failed" };
            jw.write(self.game.stageClock().tick) catch return .{ .err = "write failed" };
            jw.objectField("snapshot_count") catch return .{ .err = "write failed" };
            jw.write(self.snapshots.count()) catch return .{ .err = "write failed" };
            return .ok;
        }

        fn cmdSnapshotRestore(self: *Self, arena: std.mem.Allocator, root: std.json.ObjectMap, jw: *std.json.Stringify) DispatchOutcome {
            if (validateAllowedKeys(arena, root, null, &snapshot_restore_fields)) |msg| return .{ .err = msg };
            var ferr: []const u8 = "invalid field";
            const name = reqString(arena, root, "name", &ferr) catch return .{ .err = ferr };
            const snap = self.snapshots.getPtr(name) orelse return .{ .err = "unknown snapshot name" };

            snap.restore(&self.game) catch return .{ .err = "failed to restore snapshot" };
            self.vfx_state.update(self.game.renderSnapshot(), 0.0);

            const rs = self.game.renderSnapshot();
            jw.objectField("name") catch return .{ .err = "write failed" };
            jw.write(name) catch return .{ .err = "write failed" };
            jw.objectField("tick") catch return .{ .err = "write failed" };
            jw.write(rs.tick) catch return .{ .err = "write failed" };
            jw.objectField("phase") catch return .{ .err = "write failed" };
            jw.write(@tagName(rs.phase)) catch return .{ .err = "write failed" };
            jw.objectField("hole") catch return .{ .err = "write failed" };
            jw.write(rs.hole_index) catch return .{ .err = "write failed" };
            return .ok;
        }

        fn cmdInspect(self: *Self, arena: std.mem.Allocator, root: std.json.ObjectMap, jw: *std.json.Stringify) DispatchOutcome {
            if (validateAllowedKeys(arena, root, null, &inspect_fields)) |msg| return .{ .err = msg };
            var ferr: []const u8 = "invalid field";
            const target = reqString(arena, root, "target", &ferr) catch return .{ .err = "missing required 'target' field (snapshot|ui|render|world)" };
            const do_refresh = (optBool(arena, root, "refresh", &ferr) catch return .{ .err = ferr }) orelse false;
            const do_render = (optBool(arena, root, "render", &ferr) catch return .{ .err = ferr }) orelse false;

            jw.objectField("target") catch return .{ .err = "write failed" };
            jw.write(target) catch return .{ .err = "write failed" };

            if (std.mem.eql(u8, target, "snapshot")) {
                self.writeSnapshotJson(jw) catch return .{ .err = "write failed" };
                return .ok;
            } else if (std.mem.eql(u8, target, "ui")) {
                if (!self.ui_built or do_refresh) {
                    self.buildUiFrame(self.last_ui_input) catch return .{ .err = "buildUiFrame failed" };
                }
                self.writeUiJson(jw) catch return .{ .err = "write failed" };
                return .ok;
            } else if (std.mem.eql(u8, target, "render")) {
                if (self.frames_rendered == 0 or do_render) {
                    self.renderCurrentFrame(self.width, self.height) catch return .{ .err = "renderFrame failed" };
                }
                self.writeRenderJson(jw) catch return .{ .err = "write failed" };
                return .ok;
            } else if (std.mem.eql(u8, target, "world")) {
                self.writeWorldJson(jw) catch return .{ .err = "write failed" };
                return .ok;
            } else {
                return .{ .err = "invalid inspect target (expected snapshot|ui|render|world)" };
            }
        }

        fn cmdScreenshot(
            self: *Self,
            arena: std.mem.Allocator,
            root: std.json.ObjectMap,
            jw: *std.json.Stringify,
        ) DispatchOutcome {
            if (validateAllowedKeys(arena, root, null, &screenshot_fields)) |msg| return .{ .err = msg };
            if (comptime is_headless) {
                return .{ .err = "screenshot capture requires graphical mode (omit --headless)" };
            }
            var ferr: []const u8 = "invalid field";
            const path = reqString(arena, root, "path", &ferr) catch return .{ .err = ferr };
            if (path.len == 0) return .{ .err = "screenshot path cannot be empty" };
            const w = @max((optU32(arena, root, "width", &ferr) catch return .{ .err = ferr }) orelse self.width, 1);
            const h = @max((optU32(arena, root, "height", &ferr) catch return .{ .err = ferr }) orelse self.height, 1);
            const path_z = dupeZ(arena, path) catch return .{ .err = "out of memory" };

            self.backend.beginCapture(w, h) catch return .{ .err = "failed to create offscreen capture target" };
            errdefer self.backend.cancelCapture();

            self.renderCurrentFrame(w, h) catch return .{ .err = "failed to render capture frame" };
            self.backend.endCaptureAndExportPng(path_z) catch return .{ .err = "failed to export PNG screenshot" };

            jw.objectField("path") catch return .{ .err = "write failed" };
            jw.write(path) catch return .{ .err = "write failed" };
            jw.objectField("width") catch return .{ .err = "write failed" };
            jw.write(w) catch return .{ .err = "write failed" };
            jw.objectField("height") catch return .{ .err = "write failed" };
            jw.write(h) catch return .{ .err = "write failed" };
            return .ok;
        }

        fn cmdReloadShader(
            self: *Self,
            arena: std.mem.Allocator,
            root: std.json.ObjectMap,
            jw: *std.json.Stringify,
        ) DispatchOutcome {
            if (validateAllowedKeys(arena, root, null, &reload_shader_fields)) |msg| return .{ .err = msg };
            var ferr: []const u8 = "invalid field";

            const shader_id = (optString(arena, root, "id", &ferr) catch return .{ .err = ferr }) orelse "black_hole";
            if (!std.mem.eql(u8, shader_id, "black_hole")) {
                return .{ .err = "unknown shader id (expected 'black_hole')" };
            }
            const maybe_source = optString(arena, root, "source", &ferr) catch return .{ .err = ferr };
            const maybe_path = optString(arena, root, "path", &ferr) catch return .{ .err = ferr };
            if (maybe_source != null and maybe_path != null) {
                return .{ .err = "cannot specify both 'path' and 'source'" };
            }

            var origin: []const u8 = "inline";
            const src_z: [:0]const u8 = if (maybe_source) |inline_src|
                dupeZ(arena, inline_src) catch return .{ .err = "out of memory" }
            else blk: {
                const file_path = maybe_path orelse DEFAULT_BLACK_HOLE_SHADER_PATH;
                origin = file_path;
                break :blk readFileZ(self.io, arena, file_path) catch
                    return .{ .err = "failed to read shader source file" };
            };

            self.pipeline.reloadShader(&self.backend, .black_hole, .{ .fragment_src = src_z }) catch {
                return .{ .err = "shader compilation failed; previous shader preserved" };
            };

            jw.objectField("id") catch return .{ .err = "write failed" };
            jw.write(shader_id) catch return .{ .err = "write failed" };
            jw.objectField("source_origin") catch return .{ .err = "write failed" };
            jw.write(origin) catch return .{ .err = "write failed" };
            return .ok;
        }

        fn cmdSetLog(_: *Self, arena: std.mem.Allocator, root: std.json.ObjectMap, jw: *std.json.Stringify) DispatchOutcome {
            if (validateAllowedKeys(arena, root, null, &set_log_fields)) |msg| return .{ .err = msg };
            var ferr: []const u8 = "invalid field";

            const maybe_level: ?sim_log.Level = if (optString(arena, root, "level", &ferr) catch return .{ .err = ferr }) |lvl_s|
                sim_log.Level.parse(lvl_s) orelse return .{ .err = "invalid sim log level" }
            else
                null;
            const maybe_cats: ?sim_log.CategorySet = if (optString(arena, root, "categories", &ferr) catch return .{ .err = ferr }) |cat_s|
                sim_log.CategorySet.parseCsv(cat_s) orelse return .{ .err = "invalid sim log categories" }
            else
                null;
            const maybe_ecs: ?ecs.LogLevel = if (optString(arena, root, "ecs_level", &ferr) catch return .{ .err = ferr }) |ecs_s|
                parseEcsLevel(ecs_s) orelse return .{ .err = "invalid ecs log level" }
            else
                null;

            if (maybe_level) |lvl| sim_log.setLevel(lvl);
            if (maybe_cats) |cats| sim_log.setCategories(cats);
            if (maybe_ecs) |lvl| ecs.log.setLevel(lvl);

            jw.objectField("compiled_in") catch return .{ .err = "write failed" };
            jw.write(sim_log.compiled_in) catch return .{ .err = "write failed" };
            jw.objectField("level") catch return .{ .err = "write failed" };
            jw.write(sim_log.getLevel().asText()) catch return .{ .err = "write failed" };
            jw.objectField("ecs_level") catch return .{ .err = "write failed" };
            jw.write(@tagName(ecs.log.getLevel())) catch return .{ .err = "write failed" };
            return .ok;
        }

        // ------------------------------------------------------------
        // Inspect Serializers
        // ------------------------------------------------------------

        fn writeSnapshotJson(self: *const Self, jw: *std.json.Stringify) !void {
            const s = self.game.renderSnapshot();
            try jw.objectField("snapshot");
            try jw.beginObject();
            try jw.objectField("tick");
            try jw.write(s.tick);
            try jw.objectField("stage_time");
            try jw.write(s.stage_time);
            try jw.objectField("phase");
            try jw.write(@tagName(s.phase));
            try jw.objectField("play_mode");
            try jw.write(@tagName(s.play_mode));
            try jw.objectField("hole_index");
            try jw.write(s.hole_index);
            try jw.objectField("hole_name");
            try jw.write(s.hole_name);
            try jw.objectField("hole_par");
            try jw.write(s.hole_par);
            try jw.objectField("strokes_this_hole");
            try jw.write(s.strokes_this_hole);
            try jw.objectField("total_strokes");
            try jw.write(s.total_strokes);
            try jw.objectField("holes_completed");
            try jw.write(s.holes_completed);
            try jw.objectField("remaining_objectives");
            try jw.write(s.remaining_objectives);
            try jw.objectField("last_outcome");
            try jw.write(@tagName(s.last_outcome));
            try jw.objectField("gravity");
            try jw.write(s.gravity);
            try jw.objectField("sniper");
            try jw.write(s.sniper);
            try jw.objectField("projectile");
            try jw.write(s.projectile);
            try jw.objectField("wells");
            try jw.write(s.wellSlice());
            try jw.objectField("reflectors");
            try jw.write(s.reflectorSlice());
            try jw.objectField("speed_zones");
            try jw.write(s.speedZoneSlice());
            try jw.objectField("wormholes");
            try jw.write(s.wormholeSlice());
            try jw.objectField("blocks");
            try jw.write(s.blockSlice());
            try jw.objectField("targets");
            try jw.write(s.targetSlice());
            try jw.objectField("preview_count");
            try jw.write(s.preview_count);
            try jw.objectField("preview_outcome");
            try jw.write(@tagName(s.preview_outcome));
            try jw.objectField("active_trail_count");
            try jw.write(s.active_trail.count);
            try jw.objectField("ghost_count");
            try jw.write(s.ghost_count);
            try jw.objectField("events");
            try jw.beginArray();
            for (s.eventSlice()) |ev| {
                try jw.beginObject();
                try jw.objectField("seq");
                try jw.write(ev.seq);
                try jw.objectField("kind");
                try jw.write(@tagName(ev.payload));
                switch (ev.payload) {
                    .shot_fired => |sf| {
                        try jw.objectField("pos");
                        try jw.write(sf.pos);
                        try jw.objectField("aim_angle");
                        try jw.write(sf.aim_angle);
                        try jw.objectField("power");
                        try jw.write(sf.power);
                    },
                    .reflected => |rf| {
                        try jw.objectField("pos");
                        try jw.write(rf.pos);
                        try jw.objectField("normal");
                        try jw.write(rf.normal);
                    },
                    .warped => |wp| {
                        try jw.objectField("from_pos");
                        try jw.write(wp.from_pos);
                        try jw.objectField("to_pos");
                        try jw.write(wp.to_pos);
                        try jw.objectField("pair_id");
                        try jw.write(wp.pair_id);
                    },
                    .impact => |imp| {
                        try jw.objectField("pos");
                        try jw.write(imp.pos);
                        try jw.objectField("outcome");
                        try jw.write(@tagName(imp.outcome));
                    },
                    .stage_loaded => |sl| {
                        try jw.objectField("stage_index");
                        try jw.write(sl.stage_index);
                    },
                }
                try jw.endObject();
            }
            try jw.endArray();
            try jw.endObject();
        }

        fn writeUiJson(self: *const Self, jw: *std.json.Stringify) !void {
            const m = self.currentDisplayMetrics();
            try jw.objectField("ui");
            try jw.beginObject();
            try jw.objectField("screen_width");
            try jw.write(self.width);
            try jw.objectField("screen_height");
            try jw.write(self.height);
            try jw.objectField("ui_scale");
            try jw.write(m.effective_ui_scale);
            try jw.objectField("ui_scale_clamped");
            try jw.write(m.was_clamped);
            try jw.objectField("logical_width");
            try jw.write(m.logical_width);
            try jw.objectField("logical_height");
            try jw.write(m.logical_height);
            try jw.objectField("window_mode");
            try jw.write(self.app.display.window_mode.asKey());
            try jw.objectField("render_scale");
            try jw.write(self.app.display.render_scale.asKey());
            try jw.objectField("playfield_found");
            try jw.write(self.ui.playfield_found);
            try jw.objectField("playfield_box");
            try jw.write(self.ui.playfield_box);
            try jw.objectField("playfield_box_physical");
            try jw.write(self.ui.playfieldBoxPhysical());
            try jw.objectField("clay_error_count");
            try jw.write(self.ui.error_stats.count);
            try jw.objectField("clay_last_error");
            if (self.ui.error_stats.last_type) |et| {
                try jw.write(@tagName(et));
            } else {
                try jw.write(null);
            }
            try jw.objectField("focused_id");
            try jw.write(self.ui.focused_id);
            try jw.objectField("focusable_count");
            try jw.write(self.ui.focus_count);
            try jw.objectField("render_command_count");
            try jw.write(self.ui.last_commands.len);
            try jw.objectField("show_perf");
            try jw.write(self.app.show_perf);
            try jw.objectField("show_gravity");
            try jw.write(self.app.show_gravity);
            try jw.objectField("perf_window");
            try jw.write(self.ui.perf_window);
            try jw.objectField("gravity_window");
            try jw.write(self.ui.gravity_window);
            try jw.endObject();
        }

        fn writeRenderJson(self: *const Self, jw: *std.json.Stringify) !void {
            try jw.objectField("render");
            try jw.beginObject();
            try jw.objectField("backend");
            try jw.write(if (comptime is_headless) "headless" else "graphical");
            try jw.objectField("frames_rendered");
            try jw.write(self.frames_rendered);
            const scene_sz = self.pipeline.targetSize(.scene);
            try jw.objectField("width");
            try jw.write(self.width);
            try jw.objectField("height");
            try jw.write(self.height);
            try jw.objectField("scene_width");
            try jw.write(scene_sz[0]);
            try jw.objectField("scene_height");
            try jw.write(scene_sz[1]);
            if (comptime is_headless) {
                try jw.objectField("stats");
                try jw.write(self.backend.stats);
                try jw.objectField("invalid_handle_uses");
                try jw.write(self.backend.invalid_handle_uses);
                try jw.objectField("unbalanced_scissor_passes");
                try jw.write(self.backend.unbalanced_scissor_passes);
                try jw.objectField("live_resources");
                try jw.write(self.backend.liveResourceCount());
            } else {
                try jw.objectField("last_render_ms");
                try jw.write(self.backend.last_render_ms);
                try jw.objectField("live_textures");
                try jw.write(self.backend.textures.count());
                try jw.objectField("live_targets");
                try jw.write(self.backend.targets.count());
                try jw.objectField("live_shaders");
                try jw.write(self.backend.shaders.count());
            }
            try jw.endObject();
        }

        fn writeWorldJson(self: *const Self, jw: *std.json.Stringify) !void {
            try jw.objectField("world");
            try jw.beginObject();

            const stores_info = @typeInfo(world_mod.Stores).@"struct";
            try jw.objectField("entity_stores");
            try jw.beginObject();
            inline for (stores_info.field_names, stores_info.field_types) |fname, FType| {
                if (comptime FType.store_kind == .entity_store) {
                    const store = &@field(self.game.world.stores, fname);
                    try jw.objectField(fname);
                    try jw.beginObject();
                    try jw.objectField("count");
                    try jw.write(store.entities().len);
                    try jw.objectField("entities");
                    try jw.beginArray();
                    if (comptime @sizeOf(FType.Elem) == 0) {
                        for (store.entities()) |eid| {
                            try jw.beginObject();
                            try jw.objectField("id");
                            try jw.write(eid);
                            try jw.endObject();
                        }
                    } else {
                        for (store.entities(), store.values()) |eid, val| {
                            try jw.beginObject();
                            try jw.objectField("id");
                            try jw.write(eid);
                            try jw.objectField("value");
                            try writeComponentValue(jw, val);
                            try jw.endObject();
                        }
                    }
                    try jw.endArray();
                    try jw.endObject();
                }
            }
            try jw.endObject();

            try jw.objectField("singletons");
            try jw.beginObject();
            try jw.objectField("sim_config");
            try jw.write(self.game.world.stores.sim_config.get().*);
            try jw.objectField("clock");
            try jw.write(self.game.world.stores.clock.get().*);
            const rs = self.game.world.stores.run.get();
            try jw.objectField("run");
            try jw.beginObject();
            try jw.objectField("phase");
            try jw.write(@tagName(rs.phase));
            try jw.objectField("play_mode");
            try jw.write(@tagName(rs.play_mode));
            try jw.objectField("hole_index");
            try jw.write(rs.hole_index);
            try jw.objectField("strokes_this_hole");
            try jw.write(rs.strokes_this_hole);
            try jw.objectField("total_strokes");
            try jw.write(rs.total_strokes);
            try jw.objectField("holes_completed");
            try jw.write(rs.holes_completed);
            try jw.objectField("last_outcome");
            try jw.write(@tagName(rs.last_outcome));
            try jw.endObject();
            try jw.objectField("input");
            try jw.write(self.game.world.stores.input.get().*);
            try jw.objectField("preview_count");
            try jw.write(self.game.world.stores.preview.get().count);
            try jw.objectField("active_trail_count");
            try jw.write(self.game.world.stores.active_trail.get().count);
            try jw.objectField("ghost_count");
            try jw.write(self.game.world.stores.ghost_trails.get().count);
            try jw.objectField("render_event_count");
            try jw.write(self.game.world.stores.render_events.get().count);
            try jw.objectField("hit_event_count");
            try jw.write(self.game.world.stores.hits.get().len());
            try jw.endObject();

            try jw.endObject();
        }
    };
}

fn writeComponentValue(jw: *std.json.Stringify, val: anytype) !void {
    const T = @TypeOf(val);
    if (T == components.SpeedZone) {
        try jw.beginObject();
        try jw.objectField("kind");
        try jw.write(@tagName(val.kind));
        try jw.objectField("rate");
        try jw.write(val.rate);
        try jw.endObject();
        return;
    }
    if (T == components.Collider) {
        try jw.beginObject();
        switch (val.shape) {
            .circle => |r| {
                try jw.objectField("shape");
                try jw.write("circle");
                try jw.objectField("radius");
                try jw.write(r);
            },
            .rect => |he| {
                try jw.objectField("shape");
                try jw.write("rect");
                try jw.objectField("half_extents");
                try jw.write(he);
            },
        }
        try jw.endObject();
        return;
    }
    if (T == components.Motion) {
        try jw.beginObject();
        try jw.objectField("kind");
        try jw.write(@tagName(val.path));
        switch (val.path) {
            .static => |p| {
                try jw.objectField("pos");
                try jw.write(p);
            },
            .patrol => |pat| {
                try jw.objectField("origin");
                try jw.write(pat.origin);
                try jw.objectField("delta");
                try jw.write(pat.delta);
                try jw.objectField("freq_hz");
                try jw.write(pat.freq_hz);
                try jw.objectField("phase");
                try jw.write(pat.phase);
            },
            .orbit => |orb| {
                try jw.objectField("center");
                try jw.write(orb.center);
                try jw.objectField("radius");
                try jw.write(orb.radius);
                try jw.objectField("angular_vel");
                try jw.write(orb.angular_vel);
                try jw.objectField("phase");
                try jw.write(orb.phase);
            },
        }
        try jw.endObject();
        return;
    }
    try jw.write(val);
}

fn writeLogsToStringify(jw: *std.json.Stringify, cap: *const app_shell.LogCapture) !void {
    try jw.objectField("logs");
    try jw.beginArray();
    for (0..cap.line_count) |i| {
        try jw.write(cap.lineAt(i));
    }
    try jw.endArray();
    if (cap.truncated_count > 0) {
        try jw.objectField("logs_truncated");
        try jw.write(cap.truncated_count);
    }
}

fn appendLogsFields(writer: *std.Io.Writer, cap: *const app_shell.LogCapture) !void {
    try writer.writeAll(",\"logs\":[");
    for (0..cap.line_count) |i| {
        if (i > 0) try writer.writeByte(',');
        try std.json.Stringify.value(cap.lineAt(i), .{}, writer);
    }
    try writer.writeByte(']');
    if (cap.truncated_count > 0) {
        try writer.print(",\"logs_truncated\":{d}", .{cap.truncated_count});
    }
}

fn dupeZ(allocator: std.mem.Allocator, s: []const u8) ![:0]u8 {
    const out = try allocator.allocSentinel(u8, s.len, 0);
    @memcpy(out, s);
    return out;
}

/// Reads a file from `cwd` (or absolute path) into a null-terminated slice allocated on `arena`.
pub fn readFileZ(io: std.Io, allocator: std.mem.Allocator, path: []const u8) ![:0]u8 {
    if (std.fs.path.isAbsolute(path)) {
        var file = try std.Io.Dir.openFileAbsolute(io, path, .{});
        defer file.close(io);
        var buf: [4096]u8 = undefined;
        var reader = file.reader(io, &buf);
        const bytes = try reader.interface.allocRemaining(allocator, .limited(256 * 1024));
        defer allocator.free(bytes);
        return try dupeZ(allocator, bytes);
    }
    return try std.Io.Dir.cwd().readFileAllocOptions(
        io,
        path,
        allocator,
        .limited(256 * 1024),
        .of(u8),
        0,
    );
}

// ------------------------------------------------------------
// JSON Field Validation & Parsing Helpers
// ------------------------------------------------------------

const FieldError = error{InvalidField};

fn formatAllowedList(arena: std.mem.Allocator, allowed: []const []const u8) []const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    for (allowed, 0..) |k, idx| {
        if (idx > 0) out.writer.writeAll(", ") catch return "";
        out.writer.writeAll(k) catch return "";
    }
    return out.written();
}

/// Validates that every key present in `obj` appears in `allowed`.
/// Returns a descriptive arena-allocated error string on the first unrecognized key, or `null`.
fn validateAllowedKeys(
    arena: std.mem.Allocator,
    obj: std.json.ObjectMap,
    context: ?[]const u8,
    allowed: []const []const u8,
) ?[]const u8 {
    for (obj.keys()) |key| {
        var found = false;
        for (allowed) |ok_key| {
            if (std.mem.eql(u8, key, ok_key)) {
                found = true;
                break;
            }
        }
        if (!found) {
            const list = formatAllowedList(arena, allowed);
            if (context) |ctx| {
                return std.fmt.allocPrint(arena, "unknown field '{s}' in '{s}' (allowed: {s})", .{ key, ctx, list }) catch
                    "unknown field in nested object";
            }
            return std.fmt.allocPrint(arena, "unknown field '{s}' (allowed: {s})", .{ key, list }) catch
                "unknown field";
        }
    }
    return null;
}

fn optString(arena: std.mem.Allocator, obj: std.json.ObjectMap, key: []const u8, ferr: *[]const u8) FieldError!?[]const u8 {
    const v = obj.get(key) orelse return null;
    return switch (v) {
        .null => null,
        .string => |s| s,
        else => {
            ferr.* = std.fmt.allocPrint(arena, "field '{s}' must be a string", .{key}) catch "field must be a string";
            return error.InvalidField;
        },
    };
}

fn reqString(arena: std.mem.Allocator, obj: std.json.ObjectMap, key: []const u8, ferr: *[]const u8) FieldError![]const u8 {
    const v = obj.get(key) orelse {
        ferr.* = std.fmt.allocPrint(arena, "missing required '{s}' string field", .{key}) catch "missing required string field";
        return error.InvalidField;
    };
    return switch (v) {
        .string => |s| s,
        else => {
            ferr.* = std.fmt.allocPrint(arena, "field '{s}' must be a string", .{key}) catch "field must be a string";
            return error.InvalidField;
        },
    };
}

fn optBool(arena: std.mem.Allocator, obj: std.json.ObjectMap, key: []const u8, ferr: *[]const u8) FieldError!?bool {
    const v = obj.get(key) orelse return null;
    return switch (v) {
        .null => null,
        .bool => |b| b,
        else => {
            ferr.* = std.fmt.allocPrint(arena, "field '{s}' must be a boolean", .{key}) catch "field must be a boolean";
            return error.InvalidField;
        },
    };
}

fn optU64(arena: std.mem.Allocator, obj: std.json.ObjectMap, key: []const u8, ferr: *[]const u8) FieldError!?u64 {
    const v = obj.get(key) orelse return null;
    return switch (v) {
        .null => null,
        .integer => |n| if (n >= 0) @intCast(n) else {
            ferr.* = std.fmt.allocPrint(arena, "field '{s}' must be a non-negative integer", .{key}) catch
                "field must be a non-negative integer";
            return error.InvalidField;
        },
        else => {
            ferr.* = std.fmt.allocPrint(arena, "field '{s}' must be a non-negative integer", .{key}) catch
                "field must be a non-negative integer";
            return error.InvalidField;
        },
    };
}

fn optU32(arena: std.mem.Allocator, obj: std.json.ObjectMap, key: []const u8, ferr: *[]const u8) FieldError!?u32 {
    const n = (try optU64(arena, obj, key, ferr)) orelse return null;
    if (n > std.math.maxInt(u32)) {
        ferr.* = std.fmt.allocPrint(arena, "field '{s}' exceeds u32 range", .{key}) catch "field exceeds u32 range";
        return error.InvalidField;
    }
    return @intCast(n);
}

fn optF32(arena: std.mem.Allocator, obj: std.json.ObjectMap, key: []const u8, ferr: *[]const u8) FieldError!?f32 {
    const v = obj.get(key) orelse return null;
    return switch (v) {
        .null => null,
        .float => |f| blk: {
            const f32_val: f32 = @floatCast(f);
            if (!std.math.isFinite(f32_val)) {
                ferr.* = std.fmt.allocPrint(arena, "field '{s}' must be a finite number", .{key}) catch
                    "field must be a finite number";
                return error.InvalidField;
            }
            break :blk f32_val;
        },
        .integer => |n| @floatFromInt(n),
        else => {
            ferr.* = std.fmt.allocPrint(arena, "field '{s}' must be a finite number", .{key}) catch
                "field must be a finite number";
            return error.InvalidField;
        },
    };
}

fn parseGravityParams(
    arena: std.mem.Allocator,
    val: std.json.Value,
    base: types.GravityParams,
    allow_cmd_key: bool,
    ferr: *[]const u8,
) FieldError!types.GravityParams {
    const obj = switch (val) {
        .object => |o| o,
        else => {
            ferr.* = "field 'gravity' must be a JSON object";
            return error.InvalidField;
        },
    };
    const allowed = if (allow_cmd_key) set_gravity_fields else gravity_obj_fields;
    const ctx: ?[]const u8 = if (allow_cmd_key) null else "gravity";
    if (validateAllowedKeys(arena, obj, ctx, allowed)) |msg| {
        ferr.* = msg;
        return error.InvalidField;
    }

    var out = base;
    if (try optString(arena, obj, "preset", ferr)) |preset| {
        if (std.mem.eql(u8, preset, "defaults")) {
            out = types.GravityParams.defaults;
        } else if (std.mem.eql(u8, preset, "classic")) {
            out = types.GravityParams.classic;
        } else if (std.mem.eql(u8, preset, "hyper")) {
            out = types.GravityParams.hyper;
        } else {
            ferr.* = "invalid gravity preset (expected defaults|classic|hyper)";
            return error.InvalidField;
        }
    }
    if (try optF32(arena, obj, "gravity_g", ferr)) |v| out.gravity_g = v;
    if (try optF32(arena, obj, "softening_radius", ferr)) |v| out.softening_radius = v;
    if (try optF32(arena, obj, "min_accel", ferr)) |v| out.min_accel = v;
    if (try optF32(arena, obj, "max_accel", ferr)) |v| out.max_accel = v;
    if (try optF32(arena, obj, "mass_scale", ferr)) |v| out.mass_scale = v;
    return out.clamped();
}

fn parseSimInput(
    arena: std.mem.Allocator,
    maybe_val: ?std.json.Value,
    ferr: *[]const u8,
) FieldError!components.SimInput {
    const val = maybe_val orelse return .{};
    if (val == .null) return .{};
    const obj = switch (val) {
        .object => |o| o,
        else => {
            ferr.* = "field 'input' must be a JSON object";
            return error.InvalidField;
        },
    };
    if (validateAllowedKeys(arena, obj, "input", sim_input_fields)) |msg| {
        ferr.* = msg;
        return error.InvalidField;
    }
    return .{
        .aim_ccw = (try optBool(arena, obj, "aim_ccw", ferr)) orelse false,
        .aim_cw = (try optBool(arena, obj, "aim_cw", ferr)) orelse false,
        .power_down = (try optBool(arena, obj, "power_down", ferr)) orelse false,
        .power_up = (try optBool(arena, obj, "power_up", ferr)) orelse false,
        .fire = (try optBool(arena, obj, "fire", ferr)) orelse false,
        .abort_shot = (try optBool(arena, obj, "abort_shot", ferr)) orelse false,
    };
}

// ====================================================================
// HEADLESS UNIT TESTS (`DebugSession(zrend.NullBackend)`)
// ====================================================================

const testing = std.testing;

fn execCmdJson(
    session: *DebugSession(zrend.NullBackend),
    allocator: std.mem.Allocator,
    cmd_line: []const u8,
) !std.json.Parsed(std.json.Value) {
    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    try session.executeLine(cmd_line, &out.writer);
    const written = out.written();
    try testing.expect(written.len > 0 and written[written.len - 1] == '\n');
    const trimmed = written[0 .. written.len - 1];
    // Strictly single-line JSONL (no embedded newlines).
    try testing.expect(std.mem.indexOfScalar(u8, trimmed, '\n') == null);
    return try std.json.parseFromSlice(std.json.Value, allocator, trimmed, .{});
}

test "DebugSession(NullBackend) - schema, malformed JSON, unknown command, set_log, and quit" {
    const allocator = testing.allocator;
    var session = try DebugSession(zrend.NullBackend).init(allocator, testing.io, .{});
    defer session.deinit();

    // 1. schema
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"schema\"}");
        defer p.deinit();
        const obj = p.value.object;
        try testing.expect(obj.get("ok").?.bool);
        try testing.expectEqualStrings("headless", obj.get("backend").?.string);
        try testing.expect(obj.get("commands").?.array.items.len >= 14);
        try testing.expect(obj.get("logs") != null);
    }

    // 2. malformed JSON
    {
        var p = try execCmdJson(&session, allocator, "{not valid json");
        defer p.deinit();
        const obj = p.value.object;
        try testing.expect(!obj.get("ok").?.bool);
        try testing.expect(obj.get("error").?.string.len > 0);
    }

    // 3. unknown command
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"does_not_exist\"}");
        defer p.deinit();
        const obj = p.value.object;
        try testing.expect(!obj.get("ok").?.bool);
        try testing.expect(std.mem.indexOf(u8, obj.get("error").?.string, "unknown command") != null);
    }

    // 4. set_log
    {
        const prev_lvl = sim_log.getLevel();
        const prev_cats = sim_log.getCategories();
        const prev_ecs = ecs.log.getLevel();
        defer {
            sim_log.setLevel(prev_lvl);
            sim_log.setCategories(prev_cats);
            ecs.log.setLevel(prev_ecs);
        }

        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"set_log\",\"level\":\"debug\",\"categories\":\"stage,physics\",\"ecs_level\":\"warn\"}");
        defer p.deinit();
        try testing.expect(p.value.object.get("ok").?.bool);
        if (comptime sim_log.compiled_in) {
            try testing.expectEqualStrings("debug", p.value.object.get("level").?.string);
            try testing.expectEqualStrings("warn", p.value.object.get("ecs_level").?.string);
        }
    }

    // 5. quit sets should_exit cleanly
    try testing.expect(!session.should_exit);
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"quit\"}");
        defer p.deinit();
        try testing.expect(p.value.object.get("ok").?.bool);
    }
    try testing.expect(session.should_exit);
}

test "DebugSession(NullBackend) - load_stage, set_sniper, step_until cutoff, snapshot rewind, and gravity divergence" {
    const allocator = testing.allocator;
    var session = try DebugSession(zrend.NullBackend).init(allocator, testing.io, .{});
    defer session.deinit();

    // Load Hole 3 ("Mirror Bank")
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"load_stage\",\"hole\":3,\"mode\":\"practice\"}");
        defer p.deinit();
        const obj = p.value.object;
        try testing.expect(obj.get("ok").?.bool);
        try testing.expectEqual(@as(i64, 3), obj.get("hole").?.integer);
        try testing.expectEqualStrings("playing", obj.get("phase").?.string);
    }

    // Pose sniper and save snapshot "pre_shot"
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"set_sniper\",\"aim_deg\":-10,\"power\":0.75}");
        defer p.deinit();
        try testing.expect(p.value.object.get("ok").?.bool);
    }
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"snapshot_save\",\"name\":\"pre_shot\"}");
        defer p.deinit();
        try testing.expect(p.value.object.get("ok").?.bool);
        try testing.expectEqual(@as(i64, 0), p.value.object.get("tick").?.integer);
    }

    // step_until with tiny max_ticks hits cutoff cleanly (reached=false)
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"step_until\",\"phase\":\"hole_clear\",\"max_ticks\":3,\"input\":{\"fire\":true}}");
        defer p.deinit();
        const obj = p.value.object;
        try testing.expect(obj.get("ok").?.bool);
        try testing.expect(!obj.get("reached").?.bool);
        try testing.expectEqual(@as(i64, 3), obj.get("ticks_elapsed").?.integer);
    }

    // Restore "pre_shot", fire and step 20 ticks under default gravity
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"snapshot_restore\",\"name\":\"pre_shot\"}");
        defer p.deinit();
        try testing.expect(p.value.object.get("ok").?.bool);
        try testing.expectEqual(@as(i64, 0), p.value.object.get("tick").?.integer);
    }
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"step\",\"ticks\":20,\"input\":{\"fire\":true}}");
        defer p.deinit();
        try testing.expect(p.value.object.get("ok").?.bool);
        try testing.expectEqual(@as(i64, 20), p.value.object.get("tick").?.integer);
    }
    const default_proj_y = session.game.renderSnapshot().projectile.pos.y;

    // Restore "pre_shot", switch to hyper gravity, fire and step 20 ticks -> trajectory diverges
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"snapshot_restore\",\"name\":\"pre_shot\"}");
        defer p.deinit();
        try testing.expect(p.value.object.get("ok").?.bool);
    }
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"set_gravity\",\"preset\":\"hyper\"}");
        defer p.deinit();
        try testing.expect(p.value.object.get("ok").?.bool);
    }
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"step\",\"ticks\":20,\"input\":{\"fire\":true}}");
        defer p.deinit();
        try testing.expect(p.value.object.get("ok").?.bool);
    }
    const hyper_proj_y = session.game.renderSnapshot().projectile.pos.y;
    if (session.game.renderSnapshot().well_count > 0) {
        try testing.expect(@abs(hyper_proj_y - default_proj_y) > 0.01);
    }

    // Missing snapshot returns ok=false without crashing or mutating tick
    const tick_before = session.game.stageClock().tick;
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"snapshot_restore\",\"name\":\"missing_snap\"}");
        defer p.deinit();
        try testing.expect(!p.value.object.get("ok").?.bool);
    }
    try testing.expectEqual(tick_before, session.game.stageClock().tick);
}

test "DebugSession(NullBackend) - ui_event, ui_input, and inspect(snapshot|ui|render|world)" {
    const allocator = testing.allocator;
    var session = try DebugSession(zrend.NullBackend).init(allocator, testing.io, .{});
    defer session.deinit();

    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"load_stage\",\"hole\":1,\"mode\":\"course\"}");
        defer p.deinit();
        try testing.expect(p.value.object.get("ok").?.bool);
    }

    // Toggle floating perf and gravity windows via ui_event
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"ui_event\",\"event\":\"toggle_perf\"}");
        defer p.deinit();
        try testing.expect(p.value.object.get("show_perf").?.bool);
    }
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"ui_event\",\"event\":\"toggle_gravity\",\"render\":true}");
        defer p.deinit();
        try testing.expect(p.value.object.get("show_gravity").?.bool);
    }

    // Drive ui_input
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"ui_input\",\"mouse_x\":640,\"mouse_y\":400,\"render\":true}");
        defer p.deinit();
        try testing.expect(p.value.object.get("ok").?.bool);
        try testing.expectEqual(@as(i64, 0), p.value.object.get("clay_error_count").?.integer);
    }

    // inspect snapshot
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"inspect\",\"target\":\"snapshot\"}");
        defer p.deinit();
        const snap = p.value.object.get("snapshot").?.object;
        try testing.expectEqual(@as(i64, 1), snap.get("hole_index").?.integer);
        try testing.expect(snap.get("sniper").?.object.get("present").?.bool);
    }

    // inspect ui
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"inspect\",\"target\":\"ui\"}");
        defer p.deinit();
        const ui_obj = p.value.object.get("ui").?.object;
        try testing.expect(ui_obj.get("playfield_found").?.bool);
        try testing.expectEqual(@as(i64, 0), ui_obj.get("clay_error_count").?.integer);
        try testing.expect(ui_obj.get("show_perf").?.bool);
        try testing.expect(ui_obj.get("show_gravity").?.bool);
    }

    // inspect render
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"inspect\",\"target\":\"render\"}");
        defer p.deinit();
        const robj = p.value.object.get("render").?.object;
        try testing.expectEqualStrings("headless", robj.get("backend").?.string);
        try testing.expectEqual(@as(i64, 4), robj.get("stats").?.object.get("pass_count").?.integer);
        try testing.expectEqual(@as(i64, 0), robj.get("invalid_handle_uses").?.integer);
        try testing.expectEqual(@as(i64, 0), robj.get("unbalanced_scissor_passes").?.integer);
    }

    // inspect world (raw ECS stores)
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"inspect\",\"target\":\"world\"}");
        defer p.deinit();
        const wobj = p.value.object.get("world").?.object;
        const stores = wobj.get("entity_stores").?.object;
        try testing.expectEqual(@as(i64, 1), stores.get("sniper").?.object.get("count").?.integer);
        try testing.expect(stores.get("objective").?.object.get("count").?.integer >= 1);
    }
}

test "DebugSession(NullBackend) - reload_shader success/failure and headless screenshot rejection" {
    const allocator = testing.allocator;
    var session = try DebugSession(zrend.NullBackend).init(allocator, testing.io, .{});
    defer session.deinit();

    // Headless screenshot returns structured error
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"screenshot\",\"path\":\"/tmp/out.png\"}");
        defer p.deinit();
        try testing.expect(!p.value.object.get("ok").?.bool);
        try testing.expect(std.mem.indexOf(u8, p.value.object.get("error").?.string, "graphical mode") != null);
    }

    const orig_shader = session.pipeline.resources.shader(.black_hole);

    // Failed reload preserves original shader handle
    session.backend.fail_next_shader_create = true;
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"reload_shader\",\"id\":\"black_hole\",\"source\":\"bad\"}");
        defer p.deinit();
        try testing.expect(!p.value.object.get("ok").?.bool);
    }
    try testing.expectEqual(orig_shader, session.pipeline.resources.shader(.black_hole));

    // Valid inline reload succeeds and swaps handle
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"reload_shader\",\"id\":\"black_hole\",\"source\":\"// ok\"}");
        defer p.deinit();
        try testing.expect(p.value.object.get("ok").?.bool);
        try testing.expectEqualStrings("inline", p.value.object.get("source_origin").?.string);
    }
    try testing.expect(session.pipeline.resources.shader(.black_hole) != orig_shader);

    // Disk reload reads assets/shaders/black_hole.fs cleanly
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"reload_shader\"}");
        defer p.deinit();
        try testing.expect(p.value.object.get("ok").?.bool);
        try testing.expectEqualStrings(DEFAULT_BLACK_HOLE_SHADER_PATH, p.value.object.get("source_origin").?.string);
    }
}

test "DebugSession(NullBackend) - strict key/type validation and reflected schema types" {
    const allocator = testing.allocator;
    var session = try DebugSession(zrend.NullBackend).init(allocator, testing.io, .{});
    defer session.deinit();

    // 1. schema exposes comptime-reflected nested fields and enum tag catalogs
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"schema\"}");
        defer p.deinit();
        const obj = p.value.object;
        try testing.expect(obj.get("ok").?.bool);
        const types_obj = obj.get("types").?.object;
        try testing.expect(types_obj.get("sim_input").?.array.items.len == sim_input_fields.len);
        try testing.expect(types_obj.get("ui_nav").?.array.items.len == ui_nav_fields.len);
        try testing.expect(types_obj.get("ui_events").?.array.items.len == unionTagNames(ui_shell.UiEvent).len);
        try testing.expect(types_obj.get("play_modes").?.array.items.len == enumTagNames(types.PlayMode).len);
        try testing.expect(types_obj.get("phases").?.array.items.len == enumTagNames(types.RunPhase).len);
        try testing.expect(types_obj.get("shot_outcomes").?.array.items.len == enumTagNames(types.ShotOutcome).len);
        try testing.expect(types_obj.get("gravity_params").?.object.get("presets").?.array.items.len == 3);
    }

    // 2. unknown top-level keys are rejected instead of silently ignored
    const unknown_top_cases = [_][]const u8{
        "{\"cmd\":\"set_sniper\",\"angle_rad\":0.25}",
        "{\"cmd\":\"set_gravity\",\"g\":6000}",
        "{\"cmd\":\"quit\",\"extra\":true}",
        "{\"cmd\":\"schema\",\"verbose\":true}",
    };
    for (unknown_top_cases) |line| {
        var p = try execCmdJson(&session, allocator, line);
        defer p.deinit();
        try testing.expect(!p.value.object.get("ok").?.bool);
        try testing.expect(std.mem.indexOf(u8, p.value.object.get("error").?.string, "unknown field") != null);
    }
    try testing.expect(!session.should_exit);

    // 3. unknown nested keys in input, nav, and gravity are rejected
    const unknown_nested_cases = [_][]const u8{
        "{\"cmd\":\"step\",\"input\":{\"fire_pressed\":true}}",
        "{\"cmd\":\"step_until\",\"input\":{\"shoot\":true}}",
        "{\"cmd\":\"ui_input\",\"nav\":{\"jump\":true}}",
        "{\"cmd\":\"load_stage\",\"gravity\":{\"g\":5000}}",
    };
    for (unknown_nested_cases) |line| {
        var p = try execCmdJson(&session, allocator, line);
        defer p.deinit();
        try testing.expect(!p.value.object.get("ok").?.bool);
        try testing.expect(std.mem.indexOf(u8, p.value.object.get("error").?.string, "unknown field") != null);
    }

    // 4. wrong field types and conflicting options are rejected cleanly
    const bad_type_cases = [_][]const u8{
        "{\"cmd\":\"step\",\"ticks\":\"ten\"}",
        "{\"cmd\":\"step\",\"ticks\":-5}",
        "{\"cmd\":\"step\",\"input\":{\"fire\":1}}",
        "{\"cmd\":\"set_sniper\",\"power\":\"high\"}",
        "{\"cmd\":\"set_sniper\",\"aim_rad\":0.1,\"aim_deg\":5}",
        "{\"cmd\":\"reload_shader\",\"path\":\"assets/shaders/black_hole.fs\",\"source\":\"// hi\"}",
        "{\"cmd\":\"ui_input\",\"nav\":\"up\"}",
    };
    for (bad_type_cases) |line| {
        var p = try execCmdJson(&session, allocator, line);
        defer p.deinit();
        try testing.expect(!p.value.object.get("ok").?.bool);
        try testing.expect(p.value.object.get("error").?.string.len > 0);
    }
}

test "DebugSession(NullBackend) - set_display updates UI scale, safety clamp, and .scene resolution" {
    const allocator = testing.allocator;
    var session = try DebugSession(zrend.NullBackend).init(allocator, testing.io, .{});
    defer session.deinit();

    // 1. 4K display at 250% UI scale + 50% internal .scene render scale
    {
        var p = try execCmdJson(
            &session,
            allocator,
            "{\"cmd\":\"set_display\",\"width\":3840,\"height\":2160,\"render_scale\":\"50\",\"ui_scale\":\"250\",\"render\":true}",
        );
        defer p.deinit();
        const obj = p.value.object;
        try testing.expect(obj.get("ok").?.bool);
        try testing.expectApproxEqAbs(@as(f64, 2.5), obj.get("effective_ui_scale").?.float, 1e-4);
        try testing.expect(!obj.get("was_clamped").?.bool);
        try testing.expectEqual(@as(i64, 1920), obj.get("scene_width").?.integer);
        try testing.expect(obj.get("scene_height").?.integer > 800 and obj.get("scene_height").?.integer < 1100);
        try testing.expectApproxEqAbs(@as(f32, 2.5), session.fonts.raster_scale, 1e-4);
    }

    // 2. Small 1280x800 display at 250% clamps safely while 100% render scale tracks playfield slot
    {
        var p = try execCmdJson(
            &session,
            allocator,
            "{\"cmd\":\"set_display\",\"width\":1280,\"height\":800,\"render_scale\":\"100\",\"ui_scale\":\"250\",\"render\":true}",
        );
        defer p.deinit();
        const obj = p.value.object;
        try testing.expect(obj.get("ok").?.bool);
        try testing.expect(obj.get("was_clamped").?.bool);
        try testing.expect(obj.get("effective_ui_scale").?.float < 1.5);
    }

    // 3. inspect ui & render expose display, scale, and .scene dimensions cleanly
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"inspect\",\"target\":\"ui\"}");
        defer p.deinit();
        const ui_obj = p.value.object.get("ui").?.object;
        try testing.expectEqual(@as(i64, 0), ui_obj.get("clay_error_count").?.integer);
        try testing.expect(ui_obj.get("ui_scale_clamped").?.bool);
        try testing.expectEqualStrings("100", ui_obj.get("render_scale").?.string);
    }
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"inspect\",\"target\":\"render\"}");
        defer p.deinit();
        const r_obj = p.value.object.get("render").?.object;
        try testing.expect(r_obj.get("scene_width").?.integer >= 1000);
        try testing.expectEqual(@as(i64, 0), r_obj.get("unbalanced_scissor_passes").?.integer);
        try testing.expectEqual(@as(i64, 0), r_obj.get("invalid_handle_uses").?.integer);
    }
}
