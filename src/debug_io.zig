//! Deterministic JSONL debug command session (`--debug-io`) parameterized over any
//! `zrend` backend (`zrend.NullBackend` for `--headless`, `RaylibBackend` for graphical
//! hidden/visible sessions).
//!
//! Reads one JSON command object per line from `stdin` (or any `*std.Io.Reader`) and
//! writes exactly one JSON response object per line to `stdout` (or any `*std.Io.Writer`),
//! capturing per-command `.sim`/`.zecs` logs into each response's `"logs"` array.
const std = @import("std");
const builtin = @import("builtin");
const app_build_options = @import("app_build_options");
const ecs = @import("ecs");
const gravity_sniper = @import("gravity_sniper");
const zaudio = @import("zaudio");
const zrend = @import("zrend");

const app_shell = @import("app_shell.zig");
const debug_inspect = @import("debug_io/inspect.zig");
const debug_json = @import("debug_io/json.zig");
const game_audio = @import("game_audio/root.zig");
const game_render = @import("game_render/root.zig");
const log_router = @import("log_router.zig");
const storage = @import("platform/storage.zig");
const zstorage = @import("zstorage");
const display_raylib = @import("platform/display_raylib.zig");
const font_raylib = @import("platform/font_raylib.zig");
const log_raylib = @import("platform/log_raylib.zig");
const render_raylib = @import("platform/render_raylib.zig");
const ui_display = @import("ui/display.zig");
const ui_fonts = @import("ui/fonts.zig");
const ui_input = @import("ui/input.zig");
const ui_shell = @import("ui/shell.zig");

const Game = gravity_sniper.Game;
const types = gravity_sniper.types;
const sim_log = gravity_sniper.log;

pub const InitOptions = struct {
    storage_options: storage.Options = .{},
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

fn raylibLogSink(level: []const u8, message: []const u8) void {
    log_router.emitExternalLog("raylib", level, message);
}

/// Runs an interactive or piped JSONL debug session over `stdin`/`stdout` using `mode`.
pub fn runStdio(allocator: std.mem.Allocator, io: std.Io, mode: RunMode, opts: InitOptions) !void {
    log_router.setDebugIoLogMode(true);
    defer log_router.setDebugIoLogMode(false);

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
        files: *storage.GameStorage,
        backend: Backend,
        fonts: ui_fonts.FontSet,
        headless_font_tex: zrend.TextureHandle = .invalid,
        proc_atlas: game_render.ProceduralAtlas,
        pipeline: PipelineType,
        ui: ui_shell.UiShell,
        host: app_shell.AppHost,
        vfx_state: game_render.VfxState,
        audio_backend: *zaudio.NullBackend,
        audio: game_audio.GameAudio(zaudio.NullBackend),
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
            const files = try storage.GameStorage.create(allocator, io, opts.storage_options);
            errdefer files.destroy();
            const w = @max(opts.width, 1);
            const h = @max(opts.height, 1);

            if (comptime is_graphical) {
                log_raylib.setTraceLogSink(raylibLogSink);
            }
            errdefer if (comptime is_graphical) log_raylib.setTraceLogSink(null);

            if (comptime is_graphical) {
                try display_raylib.openWindow(.{
                    .width = w,
                    .height = h,
                    .title = "Gravity Sniper [debug-io]",
                    .target_fps = null,
                    .resizable = opts.visible,
                    .hidden = !opts.visible,
                });
            }
            errdefer if (comptime is_graphical) display_raylib.closeWindow();

            var backend = Backend.init(allocator);
            errdefer backend.deinit();

            var headless_font_tex: zrend.TextureHandle = .invalid;
            var fonts: ui_fonts.FontSet = undefined;
            if (comptime is_graphical) {
                fonts = try font_raylib.loadFontSet(allocator, &backend, files.assets(), 1.0);
            } else {
                headless_font_tex = try backend.createTexture(.{ .width = 64, .height = 64, .pixels = &.{} });
                errdefer backend.destroyTexture(headless_font_tex);
                fonts = try ui_fonts.FontSet.initMonospace(allocator, headless_font_tex, 1.0);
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

            var shader_arena = std.heap.ArenaAllocator.init(allocator);
            defer shader_arena.deinit();
            const shaders_init = if (comptime is_graphical)
                try files.assets().shaders(shader_arena.allocator())
            else
                game_render.headlessShaders();

            var pipeline = try game_render.initGamePipeline(Backend, allocator, &backend, &proc_atlas, w, h, shaders_init);
            errdefer pipeline.deinit(&backend);

            var ui = try ui_shell.UiShell.init(
                allocator,
                .{ .width = @floatFromInt(w), .height = @floatFromInt(h) },
                ui_fonts.clayMeasureText,
            );
            errdefer ui.deinit();

            var host = try app_shell.AppHost.init(allocator, .{
                .content_store = files.content(),
            });
            errdefer host.deinit();

            if (comptime builtin.is_test) {
                var cat: gravity_sniper.CourseCatalog = .empty;
                errdefer cat.deinit(allocator);
                try cat.addPack(allocator, try gravity_sniper.test_fixtures.createTestPack(allocator));
                try cat.addPack(allocator, try gravity_sniper.test_fixtures.createMiniPack(allocator, "mini_3", "Mini 3-Hole Pack", 2));
                try host.replaceCatalog(cat);
            } else {
                const cat = try files.content().loadCatalog();
                try host.replaceCatalog(cat);
            }

            const audio_backend = try allocator.create(zaudio.NullBackend);
            errdefer allocator.destroy(audio_backend);
            audio_backend.* = zaudio.NullBackend.init(allocator);
            errdefer audio_backend.deinit();

            var audio = try game_audio.GameAudio(zaudio.NullBackend).init(allocator, audio_backend, .{});
            errdefer audio.deinit();

            return .{
                .allocator = allocator,
                .io = io,
                .files = files,
                .backend = backend,
                .fonts = fonts,
                .headless_font_tex = headless_font_tex,
                .proc_atlas = proc_atlas,
                .pipeline = pipeline,
                .ui = ui,
                .host = host,
                .vfx_state = game_render.VfxState.init(),
                .audio_backend = audio_backend,
                .audio = audio,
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

            self.audio.deinit();
            self.audio_backend.deinit();
            self.allocator.destroy(self.audio_backend);
            self.host.deinit();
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
            self.files.destroy();
            if (comptime is_graphical) {
                display_raylib.closeWindow();
                log_raylib.setTraceLogSink(null);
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

            var log_cap: log_router.LogCapture = .{};
            log_router.beginLogCapture(&log_cap);
            defer log_router.endLogCapture();

            var body_alloc: std.Io.Writer.Allocating = .init(arena);
            const exec_res = self.dispatchLine(arena, line, &body_alloc.writer);

            // Stop capturing before serializing logs so log_cap is immutable.
            log_router.endLogCapture();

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
                    try debug_json.appendLogsFields(&out_alloc.writer, &log_cap);
                    try out_alloc.writer.writeAll("}\n");
                },
                .err => |msg| {
                    try jw.beginObject();
                    try jw.objectField("ok");
                    try jw.write(false);
                    try jw.objectField("error");
                    try jw.write(msg);
                    try debug_json.writeLogsToStringify(&jw, &log_cap);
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

            // Emit raw object fields by wrapping in an inner builder and stripping outer `{}`.
            var obj_alloc: std.Io.Writer.Allocating = .init(arena);
            var jw: std.json.Stringify = .{ .writer = &obj_alloc.writer, .options = .{} };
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
                    if (debug_json.validateAllowedKeys(arena, root, null, &debug_json.quit_fields)) |msg| break :blk .{ .err = msg };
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
        // Internal UI / Render helpers (sharing app_shell & game_render)
        // ------------------------------------------------------------

        pub fn currentDisplayMetrics(self: *const Self) ui_display.DisplayMetrics {
            return ui_display.resolveDisplayMetrics(self.width, self.height, self.dpi_scale, self.host.services.display);
        }

        fn syncFontsForScale(self: *Self, scale: f32) !void {
            if (comptime is_graphical) {
                if (try font_raylib.syncFontSetForScale(self.allocator, &self.backend, self.files.assets(), &self.fonts, scale)) {
                    self.ui.invalidateTextCache();
                }
            } else {
                if (@abs(scale - self.fonts.raster_scale) <= 1e-3) return;
                const new_fonts = try ui_fonts.FontSet.initMonospace(self.allocator, self.headless_font_tex, scale);
                ui_fonts.setActiveFonts(null);
                self.fonts.deinit(self.allocator, null);
                self.fonts = new_fonts;
                ui_fonts.setActiveFonts(&self.fonts);
                self.ui.invalidateTextCache();
            }
        }

        fn buildUiFrame(self: *Self, input: ui_shell.UiInput) !void {
            const metrics = self.currentDisplayMetrics();
            try self.syncFontsForScale(metrics.effective_ui_scale);
            ui_fonts.setActiveFonts(&self.fonts);
            var avail_res_buf: [ui_display.STANDARD_RESOLUTIONS.len]ui_display.Resolution = undefined;
            const avail_res = ui_display.filterResolutionsForMonitor(self.width, self.height, &avail_res_buf);
            const key_names = self.host.services.bindings.keyNames();
            self.host.buildUi(
                &self.ui,
                self.layoutSurface(),
                input,
                .{
                    .snapshot = self.host.activeSnapshot(),
                    .bindings = &key_names,
                    .display_metrics = metrics,
                    .monitor_resolution = .{ .width = self.width, .height = self.height },
                    .available_resolutions = avail_res,
                    .fps = 60,
                    .ui_time = self.vfx_state.elapsed_time,
                    .allow_gravity_window = true,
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
            const overlay = self.host.activeEditorOverlay();
            try game_render.renderGameFrame(&self.pipeline, &self.backend, .{
                .surface_width = self.width,
                .surface_height = self.height,
                .ui_scale = metrics.effective_ui_scale,
                .render_scale = self.host.services.display.render_scale,
                .playfield_box_physical = self.ui.playfieldBoxPhysical(),
                .snapshot = self.host.activeSnapshot(),
                .clay_commands = self.ui.renderCommands(),
                .fonts = &self.fonts,
                .vfx = &self.vfx_state,
                .editor_overlay = if (overlay) |*ov| ov else null,
            });
            self.frames_rendered += 1;
        }

        // ------------------------------------------------------------
        // Command Implementations
        // ------------------------------------------------------------

        fn cmdSchema(self: *Self, arena: std.mem.Allocator, root: std.json.ObjectMap, jw: *std.json.Stringify) DispatchOutcome {
            if (debug_json.validateAllowedKeys(arena, root, null, &debug_json.schema_fields)) |msg| return .{ .err = msg };
            const backend_name: []const u8 = if (comptime is_headless) "headless" else "graphical";
            const CommandMeta = struct {
                name: []const u8,
                params: []const u8,
                fields: []const []const u8,
                description: []const u8,
            };
            const commands_meta = [_]CommandMeta{
                .{ .name = "schema", .params = "{}", .fields = &debug_json.schema_fields, .description = "Describe active backend mode, all supported commands, and reflected field/enum types" },
                .{ .name = "load_stage", .params = "{ pack?, hole?, mode?, gravity?, phase? }", .fields = &debug_json.load_stage_fields, .description = "Jump directly to a course pack hole with optional pack/mode/gravity/phase" },
                .{ .name = "set_sniper", .params = "{ aim_rad? | aim_deg?, power? }", .fields = &debug_json.set_sniper_fields, .description = "Clamp and set aim angle / power on the fixed tee and refresh aim ray" },
                .{ .name = "set_gravity", .params = "{ preset? | gravity_g?, softening_radius?, min_accel?, max_accel?, mass_scale? }", .fields = debug_json.set_gravity_fields, .description = "Update runtime GravityParams for physics testing" },
                .{ .name = "set_display", .params = "{ width?, height?, window_mode?, render_scale?, ui_scale?, dpi_scale?, render? }", .fields = &debug_json.set_display_fields, .description = "Update display surface size, window mode, internal .scene render scale, and UI scale" },
                .{ .name = "ui_event", .params = "{ event, pack?, pack_delta?, hole?, tab?, settings_tab?, action?, gravity?, window_mode?, width?, height?, render_scale?, ui_scale?, audio_channel?, volume?, render? }", .fields = &debug_json.ui_event_fields, .description = "Dispatch a typed UiEvent through the shared app handler" },
                .{ .name = "ui_input", .params = "{ width?, height?, mouse_x?, mouse_y?, mouse_pressed?, mouse_down?, mouse_released?, wheel_y?, nav?, editor_keys?, text?, editing?, right_pressed?, render? }", .fields = &debug_json.ui_input_fields, .description = "Inject synthetic pointer/navigation input into UiShell, stepping the Level Editor one frame when it is active" },
                .{ .name = "step", .params = "{ ticks?, input?, render? }", .fields = &debug_json.step_fields, .description = "Advance fixed simulation ticks with optional SimInput" },
                .{ .name = "step_until", .params = "{ outcome?, phase?, projectile_inactive?, max_ticks?, input?, render? }", .fields = &debug_json.step_until_fields, .description = "Step fixed ticks until stop condition or bounded max_ticks" },
                .{ .name = "snapshot_save", .params = "{ name }", .fields = &debug_json.snapshot_save_fields, .description = "Capture a named in-session Game.Snapshot (zecs World.Snapshot)" },
                .{ .name = "snapshot_restore", .params = "{ name }", .fields = &debug_json.snapshot_restore_fields, .description = "Restore a previously saved named Game.Snapshot" },
                .{ .name = "inspect", .params = "{ target: 'snapshot'|'ui'|'render'|'world', refresh?, render? }", .fields = &debug_json.inspect_fields, .description = "Return structured simulation, UI, render telemetry, or raw ECS state" },
                .{ .name = "screenshot", .params = "{ path, width?, height? }", .fields = &debug_json.screenshot_fields, .description = "Render frame to offscreen target and export PNG (graphical mode)" },
                .{ .name = "reload_shader", .params = "{ id?, path? | source? }", .fields = &debug_json.reload_shader_fields, .description = "Atomically recompile and swap a schema shader (default: black_hole)" },
                .{ .name = "set_log", .params = "{ level?, categories?, ecs_level? }", .fields = &debug_json.set_log_fields, .description = "Update runtime .sim and .zecs log filters" },
                .{ .name = "quit", .params = "{}", .fields = &debug_json.quit_fields, .description = "Cleanly shut down the debug session with exit code 0" },
            };

            const types_meta = .{
                .sim_input = debug_json.sim_input_fields,
                .ui_nav = debug_json.ui_nav_fields,
                .editor_keys = debug_json.editor_key_fields,
                .gravity_params = .{
                    .fields = debug_json.gravity_obj_fields,
                    .presets = &debug_json.gravity_preset_names,
                },
                .ui_events = debug_json.unionTagNames(ui_shell.UiEvent),
                .play_modes = debug_json.enumTagNames(types.PlayMode),
                .phases = debug_json.enumTagNames(types.RunPhase),
                .window_modes = debug_json.enumTagNames(ui_display.WindowMode),
                .render_scales = debug_json.enumTagNames(ui_display.RenderScale),
                .ui_scales = debug_json.enumTagNames(ui_display.UiScalePreset),
                .settings_tabs = debug_json.enumTagNames(ui_shell.SettingsTab),
                .shot_outcomes = debug_json.enumTagNames(types.ShotOutcome),
                .game_actions = debug_json.enumTagNames(app_shell.GameAction),
                .inspect_targets = &debug_json.inspect_target_names,
                .shader_ids = &debug_json.shader_id_names,
                .sim_log_levels = debug_json.enumTagNames(sim_log.Level),
                .sim_log_categories = debug_json.enumTagNames(sim_log.Category),
                .ecs_log_levels = debug_json.enumTagNames(ecs.LogLevel),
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
            if (debug_json.validateAllowedKeys(arena, root, null, &debug_json.load_stage_fields)) |msg| return .{ .err = msg };
            var ferr: []const u8 = "invalid field";

            const base_gravity = if (self.host.activeGameConst()) |g| g.gravityParams() else types.GravityParams.defaults;
            const maybe_gravity: ?types.GravityParams = if (root.get("gravity")) |gval|
                if (gval == .null) null else debug_json.parseGravityParams(arena, gval, base_gravity, false, &ferr) catch return .{ .err = ferr }
            else
                null;

            const maybe_pack = debug_json.optString(arena, root, "pack", &ferr) catch return .{ .err = ferr };
            if (maybe_pack) |pack_id| {
                const pack_idx = self.host.services.catalog.findById(pack_id) orelse return .{ .err = "unknown pack id" };
                self.host.selectPack(pack_idx) catch return .{ .err = "failed to select pack" };
            }

            if (self.host.services.activePack() == null) {
                return .{ .err = "no playable pack loaded" };
            }

            const hole_index: u32 = (debug_json.optU32(arena, root, "hole", &ferr) catch return .{ .err = ferr }) orelse 1;
            const mode: types.PlayMode = if (debug_json.optString(arena, root, "mode", &ferr) catch return .{ .err = ferr }) |ms|
                std.meta.stringToEnum(types.PlayMode, ms) orelse return .{ .err = "invalid mode (expected course|practice)" }
            else
                .practice;
            const maybe_phase: ?types.RunPhase = if (debug_json.optString(arena, root, "phase", &ferr) catch return .{ .err = ferr }) |ps|
                std.meta.stringToEnum(types.RunPhase, ps) orelse
                    return .{ .err = "invalid phase" }
            else
                null;

            self.host.jumpToStage(hole_index, mode, maybe_gravity, maybe_phase) catch return .{ .err = "failed to load stage" };

            const snap = self.host.activeSnapshot();
            self.vfx_state.update(snap, 0.0);

            jw.objectField("pack") catch return .{ .err = "write failed" };
            jw.write(snap.packIdSlice()) catch return .{ .err = "write failed" };
            jw.objectField("hole_count") catch return .{ .err = "write failed" };
            jw.write(snap.hole_count) catch return .{ .err = "write failed" };
            jw.objectField("hole") catch return .{ .err = "write failed" };
            jw.write(snap.hole_index) catch return .{ .err = "write failed" };
            jw.objectField("name") catch return .{ .err = "write failed" };
            jw.write(snap.holeNameSlice()) catch return .{ .err = "write failed" };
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
            if (debug_json.validateAllowedKeys(arena, root, null, &debug_json.set_sniper_fields)) |msg| return .{ .err = msg };
            var ferr: []const u8 = "invalid field";
            const game = self.host.activeGame() orelse return .{ .err = "active scene has no simulation game" };

            const maybe_rad = debug_json.optF32(arena, root, "aim_rad", &ferr) catch return .{ .err = ferr };
            const maybe_deg = debug_json.optF32(arena, root, "aim_deg", &ferr) catch return .{ .err = ferr };
            if (maybe_rad != null and maybe_deg != null) {
                return .{ .err = "cannot specify both 'aim_rad' and 'aim_deg'" };
            }
            const aim_rad: ?f32 = maybe_rad orelse if (maybe_deg) |deg| std.math.degreesToRadians(deg) else null;

            const pose: gravity_sniper.SniperPose = .{
                .aim_angle = aim_rad,
                .power = debug_json.optF32(arena, root, "power", &ferr) catch return .{ .err = ferr },
            };
            game.setSniperPose(pose) catch return .{ .err = "failed to update sniper pose" };
            const snap = game.renderSnapshot();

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
            if (debug_json.validateAllowedKeys(arena, root, null, debug_json.set_gravity_fields)) |msg| return .{ .err = msg };
            var ferr: []const u8 = "invalid field";
            const game = self.host.activeGame() orelse return .{ .err = "active scene has no simulation game" };
            const params = debug_json.parseGravityParams(arena, .{ .object = root }, game.gravityParams(), true, &ferr) catch
                return .{ .err = ferr };
            game.setGravityParams(params);
            game.refreshSnapshot(0.0) catch return .{ .err = "failed to refresh snapshot" };
            const snap = game.renderSnapshot();

            jw.objectField("gravity") catch return .{ .err = "write failed" };
            jw.write(snap.gravity) catch return .{ .err = "write failed" };
            jw.objectField("preview_outcome") catch return .{ .err = "write failed" };
            jw.write(@tagName(snap.preview_outcome)) catch return .{ .err = "write failed" };
            jw.objectField("preview_count") catch return .{ .err = "write failed" };
            jw.write(snap.preview_count) catch return .{ .err = "write failed" };
            return .ok;
        }

        fn cmdSetDisplay(self: *Self, arena: std.mem.Allocator, root: std.json.ObjectMap, jw: *std.json.Stringify) DispatchOutcome {
            if (debug_json.validateAllowedKeys(arena, root, null, &debug_json.set_display_fields)) |msg| return .{ .err = msg };
            var ferr: []const u8 = "invalid field";

            const maybe_w = debug_json.optU32(arena, root, "width", &ferr) catch return .{ .err = ferr };
            const maybe_h = debug_json.optU32(arena, root, "height", &ferr) catch return .{ .err = ferr };
            const maybe_mode = debug_json.optString(arena, root, "window_mode", &ferr) catch return .{ .err = ferr };
            const maybe_rs = debug_json.optString(arena, root, "render_scale", &ferr) catch return .{ .err = ferr };
            const maybe_sc = debug_json.optString(arena, root, "ui_scale", &ferr) catch return .{ .err = ferr };
            const maybe_dpi = debug_json.optF32(arena, root, "dpi_scale", &ferr) catch return .{ .err = ferr };
            const do_render = (debug_json.optBool(arena, root, "render", &ferr) catch return .{ .err = ferr }) orelse false;

            if (maybe_w) |w| {
                self.width = @max(w, 1);
                self.host.services.display.window_resolution.width = self.width;
                self.host.services.display_draft.window_resolution.width = self.width;
            }
            if (maybe_h) |h| {
                self.height = @max(h, 1);
                self.host.services.display.window_resolution.height = self.height;
                self.host.services.display_draft.window_resolution.height = self.height;
            }
            if (maybe_mode) |ms| {
                const m = ui_display.WindowMode.parse(ms) orelse return .{ .err = "invalid window_mode" };
                self.host.services.display.window_mode = m;
                self.host.services.display_draft.window_mode = m;
            }
            if (maybe_rs) |rss| {
                const rs = ui_display.RenderScale.parse(rss) orelse return .{ .err = "invalid render_scale" };
                self.host.services.display.render_scale = rs;
                self.host.services.display_draft.render_scale = rs;
            }
            if (maybe_sc) |scs| {
                const sc = ui_display.UiScalePreset.parse(scs) orelse return .{ .err = "invalid ui_scale" };
                self.host.services.display.ui_scale = sc;
                self.host.services.display_draft.ui_scale = sc;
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
            if (debug_json.validateAllowedKeys(arena, root, null, &debug_json.ui_event_fields)) |msg| return .{ .err = msg };
            var ferr: []const u8 = "invalid field";

            const do_render = (debug_json.optBool(arena, root, "render", &ferr) catch return .{ .err = ferr }) orelse false;
            const base_gravity = if (self.host.activeGameConst()) |g| g.gravityParams() else types.GravityParams.defaults;
            const ev = debug_json.parseUiEvent(arena, root, base_gravity, &ferr) catch return .{ .err = ferr };
            if (ev == .open_editor and !app_build_options.enable_editor) {
                return .{ .err = "open_editor requires a build with -Denable_editor=true" };
            }

            self.host.dispatchEvents(&.{ev}, &.{}) catch return .{ .err = "failed to handle ui_event" };
            if (self.host.activeGame()) |g| {
                g.refreshSnapshot(0.0) catch return .{ .err = "failed to refresh snapshot" };
            }
            const snap = self.host.activeSnapshot();
            self.vfx_state.update(snap, 0.0);
            self.audio.update(.{
                .snapshot = snap,
                .directive = self.host.resolveAudioDirective(),
                .audio_config = self.host.services.audio,
                .ui_events = &.{ev},
                .dt = 0.0,
            });

            if (do_render) {
                self.renderCurrentFrame(self.width, self.height) catch return .{ .err = "renderFrame failed" };
            }

            jw.objectField("phase") catch return .{ .err = "write failed" };
            jw.write(@tagName(snap.phase)) catch return .{ .err = "write failed" };
            debug_inspect.writeScenesJson(self, jw) catch return .{ .err = "write failed" };
            jw.objectField("show_perf") catch return .{ .err = "write failed" };
            jw.write(self.host.services.show_perf) catch return .{ .err = "write failed" };
            jw.objectField("show_gravity") catch return .{ .err = "write failed" };
            jw.write(self.host.services.show_gravity) catch return .{ .err = "write failed" };
            jw.objectField("should_quit") catch return .{ .err = "write failed" };
            jw.write(self.host.shouldQuit()) catch return .{ .err = "write failed" };
            return .ok;
        }

        fn cmdUiInput(self: *Self, arena: std.mem.Allocator, root: std.json.ObjectMap, jw: *std.json.Stringify) DispatchOutcome {
            if (debug_json.validateAllowedKeys(arena, root, null, &debug_json.ui_input_fields)) |msg| return .{ .err = msg };
            var ferr: []const u8 = "invalid field";

            const maybe_w = debug_json.optU32(arena, root, "width", &ferr) catch return .{ .err = ferr };
            const maybe_h = debug_json.optU32(arena, root, "height", &ferr) catch return .{ .err = ferr };
            const do_render = (debug_json.optBool(arena, root, "render", &ferr) catch return .{ .err = ferr }) orelse false;

            var inp: ui_shell.UiInput = .{
                .mouse_pos = .{
                    .x = (debug_json.optF32(arena, root, "mouse_x", &ferr) catch return .{ .err = ferr }) orelse self.last_ui_input.mouse_pos.x,
                    .y = (debug_json.optF32(arena, root, "mouse_y", &ferr) catch return .{ .err = ferr }) orelse self.last_ui_input.mouse_pos.y,
                },
                .mouse_pressed = (debug_json.optBool(arena, root, "mouse_pressed", &ferr) catch return .{ .err = ferr }) orelse false,
                .mouse_down = (debug_json.optBool(arena, root, "mouse_down", &ferr) catch return .{ .err = ferr }) orelse false,
                .mouse_released = (debug_json.optBool(arena, root, "mouse_released", &ferr) catch return .{ .err = ferr }) orelse false,
                .wheel_y = (debug_json.optF32(arena, root, "wheel_y", &ferr) catch return .{ .err = ferr }) orelse 0.0,
            };
            if (debug_json.optString(arena, root, "text", &ferr) catch return .{ .err = ferr }) |str| inp.text.insert(str);
            if (root.get("editing")) |value| {
                if (value != .object) return .{ .err = "editing must be an object" };
                const fields = &.{ "left", "right", "home", "end", "backspace", "delete", "enter", "escape" };
                if (debug_json.validateAllowedKeys(arena, value.object, "editing", fields)) |msg| return .{ .err = msg };
                inline for (fields) |name| @field(inp.text, name) = (debug_json.optBool(arena, value.object, name, &ferr) catch return .{ .err = ferr }) orelse false;
            }
            var editor_keys = debug_json.parseEditorKeys(arena, root.get("editor_keys"), &ferr) catch return .{ .err = ferr };
            editor_keys.right_pressed = (debug_json.optBool(arena, root, "right_pressed", &ferr) catch return .{ .err = ferr }) orelse false;
            inp.right_pressed = editor_keys.right_pressed;
            inp.text.escape = inp.text.escape or editor_keys.key_escape;
            inp.text.delete = inp.text.delete or editor_keys.key_delete;
            if (root.get("nav")) |nval| {
                if (nval != .null) {
                    const nobj = switch (nval) {
                        .object => |o| o,
                        else => return .{ .err = "field 'nav' must be a JSON object" },
                    };
                    if (debug_json.validateAllowedKeys(arena, nobj, "nav", debug_json.ui_nav_fields)) |msg| return .{ .err = msg };
                    inp.nav = .{
                        .up = (debug_json.optBool(arena, nobj, "up", &ferr) catch return .{ .err = ferr }) orelse false,
                        .down = (debug_json.optBool(arena, nobj, "down", &ferr) catch return .{ .err = ferr }) orelse false,
                        .left = (debug_json.optBool(arena, nobj, "left", &ferr) catch return .{ .err = ferr }) orelse false,
                        .right = (debug_json.optBool(arena, nobj, "right", &ferr) catch return .{ .err = ferr }) orelse false,
                        .next = (debug_json.optBool(arena, nobj, "next", &ferr) catch return .{ .err = ferr }) orelse false,
                        .prev = (debug_json.optBool(arena, nobj, "prev", &ferr) catch return .{ .err = ferr }) orelse false,
                        .activate = (debug_json.optBool(arena, nobj, "activate", &ferr) catch return .{ .err = ferr }) orelse false,
                        .pointer_moved = (debug_json.optBool(arena, nobj, "pointer_moved", &ferr) catch return .{ .err = ferr }) orelse false,
                    };
                }
            }

            if (maybe_w) |w| self.width = @max(w, 1);
            if (maybe_h) |h| self.height = @max(h, 1);

            self.stepEditorFrame(inp, editor_keys) catch return .{ .err = "editor step failed" };
            self.buildUiFrame(inp) catch return .{ .err = "buildUiFrame failed" };
            // Later rebuilds redraw this frame; they must not repeat its clicks or scrolling.
            self.last_ui_input = .{ .mouse_pos = inp.mouse_pos, .mouse_down = inp.mouse_down };

            const events = self.ui.eventsSlice();
            const editor_events = self.ui.editorEventsSlice();
            const dispatched_count = events.len + editor_events.len;
            if (dispatched_count > 0) {
                self.host.dispatchEvents(events, editor_events) catch return .{ .err = "dispatchEvents failed" };
                if (self.host.activeGame()) |g| {
                    g.refreshSnapshot(0.0) catch return .{ .err = "refreshSnapshot failed" };
                }
                self.vfx_state.update(self.host.activeSnapshot(), 0.0);
            }
            self.audio.update(.{
                .snapshot = self.host.activeSnapshot(),
                .directive = self.host.resolveAudioDirective(),
                .audio_config = self.host.services.audio,
                .ui_events = events,
                .ui_feedback = self.ui.feedback(),
                .dt = 0.0,
            });

            if (do_render) {
                self.renderCurrentFrame(self.width, self.height) catch return .{ .err = "renderFrame failed" };
            }

            jw.objectField("dispatched_events") catch return .{ .err = "write failed" };
            jw.write(dispatched_count) catch return .{ .err = "write failed" };
            jw.objectField("phase") catch return .{ .err = "write failed" };
            jw.write(@tagName(self.host.activeSnapshot().phase)) catch return .{ .err = "write failed" };
            debug_inspect.writeScenesJson(self, jw) catch return .{ .err = "write failed" };
            jw.objectField("focused_id") catch return .{ .err = "write failed" };
            jw.write(self.ui.focus.focused_id) catch return .{ .err = "write failed" };
            jw.objectField("clay_error_count") catch return .{ .err = "write failed" };
            jw.write(self.ui.error_stats.count) catch return .{ .err = "write failed" };
            return .ok;
        }

        /// Advances an active editor scene by one desktop frame, under the same input policy.
        fn stepEditorFrame(self: *Self, inp: ui_shell.UiInput, keys: ui_input.EditorInput) !void {
            const frame: app_shell.FrameInput = if (self.host.isEditorEditActive()) blk: {
                var raw = keys;
                raw.mouse_pos = inp.mouse_pos;
                raw.left_pressed = inp.mouse_pressed;
                raw.left_down = inp.mouse_down;
                raw.left_released = inp.mouse_released;
                raw.wheel_y = inp.wheel_y;
                break :blk self.host.editorFrameInput(&self.ui, raw, self.layoutSurface());
            } else if (self.host.isEditorPlaytestActive())
                .{ .playtest_action = keys.playtestAction() }
            else
                return;
            try self.host.stepFrame(frame, types.FIXED_DT);
            self.vfx_state.update(self.host.activeSnapshot(), types.FIXED_DT);
        }

        fn layoutSurface(self: *const Self) ui_shell.LayoutSurface {
            return .{
                .width = @floatFromInt(self.width),
                .height = @floatFromInt(self.height),
                .scale = self.currentDisplayMetrics().effective_ui_scale,
            };
        }

        fn stepOneTick(self: *Self, sim_input: gravity_sniper.components.SimInput) !void {
            _ = try self.host.stepGameplayTick(sim_input);
            const snap = self.host.activeSnapshot();
            self.vfx_state.update(snap, types.FIXED_DT);
            self.audio.update(.{
                .snapshot = snap,
                .directive = self.host.resolveAudioDirective(),
                .audio_config = self.host.services.audio,
                .dt = types.FIXED_DT,
            });
        }

        fn cmdStep(self: *Self, arena: std.mem.Allocator, root: std.json.ObjectMap, jw: *std.json.Stringify) DispatchOutcome {
            if (debug_json.validateAllowedKeys(arena, root, null, &debug_json.step_fields)) |msg| return .{ .err = msg };
            var ferr: []const u8 = "invalid field";

            const ticks: u32 = @min((debug_json.optU32(arena, root, "ticks", &ferr) catch return .{ .err = ferr }) orelse 1, 20000);
            const inp = debug_json.parseSimInput(arena, root.get("input"), &ferr) catch return .{ .err = ferr };
            const do_render = (debug_json.optBool(arena, root, "render", &ferr) catch return .{ .err = ferr }) orelse false;

            var held_inp = inp;
            held_inp.fire = false;
            held_inp.abort_shot = false;

            var i: u32 = 0;
            while (i < ticks) : (i += 1) {
                self.stepOneTick(if (i == 0) inp else held_inp) catch return .{ .err = "stepTick failed" };
            }
            if (self.host.activeGame()) |g| g.setInput(.{});

            if (do_render) {
                self.renderCurrentFrame(self.width, self.height) catch return .{ .err = "renderFrame failed" };
            }

            const snap = self.host.activeSnapshot();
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
            if (debug_json.validateAllowedKeys(arena, root, null, &debug_json.step_until_fields)) |msg| return .{ .err = msg };
            var ferr: []const u8 = "invalid field";

            const max_ticks: u32 = @min((debug_json.optU32(arena, root, "max_ticks", &ferr) catch return .{ .err = ferr }) orelse 600, 20000);
            const target_outcome: ?types.ShotOutcome = if (debug_json.optString(arena, root, "outcome", &ferr) catch return .{ .err = ferr }) |os|
                std.meta.stringToEnum(types.ShotOutcome, os) orelse return .{ .err = "invalid outcome value" }
            else
                null;
            const target_phase: ?types.RunPhase = if (debug_json.optString(arena, root, "phase", &ferr) catch return .{ .err = ferr }) |ps|
                std.meta.stringToEnum(types.RunPhase, ps) orelse return .{ .err = "invalid phase value" }
            else
                null;
            const wait_inactive: bool = (debug_json.optBool(arena, root, "projectile_inactive", &ferr) catch return .{ .err = ferr }) orelse
                (target_outcome == null and target_phase == null);

            const inp = debug_json.parseSimInput(arena, root.get("input"), &ferr) catch return .{ .err = ferr };
            const do_render = (debug_json.optBool(arena, root, "render", &ferr) catch return .{ .err = ferr }) orelse false;
            var held_inp = inp;
            held_inp.fire = false;
            held_inp.abort_shot = false;

            const start_shots = self.host.activeSnapshot().strokes_this_hole;
            var elapsed: u32 = 0;
            var reached = false;

            while (elapsed < max_ticks) {
                self.stepOneTick(if (elapsed == 0) inp else held_inp) catch return .{ .err = "stepTick failed" };
                elapsed += 1;

                const snap = self.host.activeSnapshot();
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
            if (self.host.activeGame()) |g| g.setInput(.{});

            if (do_render) {
                self.renderCurrentFrame(self.width, self.height) catch return .{ .err = "renderFrame failed" };
            }

            const snap = self.host.activeSnapshot();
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
            if (debug_json.validateAllowedKeys(arena, root, null, &debug_json.snapshot_save_fields)) |msg| return .{ .err = msg };
            var ferr: []const u8 = "invalid field";
            const name = debug_json.reqString(arena, root, "name", &ferr) catch return .{ .err = ferr };
            if (name.len == 0) return .{ .err = "snapshot name cannot be empty" };
            const game = self.host.activeGame() orelse return .{ .err = "active scene has no simulation game" };

            if (self.snapshots.getPtr(name)) |existing| {
                existing.capture(self.allocator, game) catch return .{ .err = "failed to capture snapshot" };
            } else {
                const owned_name = self.allocator.dupe(u8, name) catch return .{ .err = "out of memory" };
                errdefer self.allocator.free(owned_name);

                var snap: Game.Snapshot = .empty;
                errdefer snap.deinit(self.allocator);
                snap.capture(self.allocator, game) catch return .{ .err = "failed to capture snapshot" };

                self.snapshots.put(self.allocator, owned_name, snap) catch return .{ .err = "out of memory" };
            }

            jw.objectField("name") catch return .{ .err = "write failed" };
            jw.write(name) catch return .{ .err = "write failed" };
            jw.objectField("tick") catch return .{ .err = "write failed" };
            jw.write(game.stageClock().tick) catch return .{ .err = "write failed" };
            jw.objectField("snapshot_count") catch return .{ .err = "write failed" };
            jw.write(self.snapshots.count()) catch return .{ .err = "write failed" };
            return .ok;
        }

        fn cmdSnapshotRestore(self: *Self, arena: std.mem.Allocator, root: std.json.ObjectMap, jw: *std.json.Stringify) DispatchOutcome {
            if (debug_json.validateAllowedKeys(arena, root, null, &debug_json.snapshot_restore_fields)) |msg| return .{ .err = msg };
            var ferr: []const u8 = "invalid field";
            const name = debug_json.reqString(arena, root, "name", &ferr) catch return .{ .err = ferr };
            const snap = self.snapshots.getPtr(name) orelse return .{ .err = "unknown snapshot name" };
            const game = self.host.activeGame() orelse return .{ .err = "active scene has no simulation game" };

            snap.restore(game) catch return .{ .err = "failed to restore snapshot" };
            if (self.host.services.catalog.findById(game.activePack().idSlice())) |idx| {
                self.host.services.selected_pack_index = idx;
                self.host.services.leaderboard_tab = 0;
            }
            self.vfx_state.update(game.renderSnapshot(), 0.0);

            const rs = game.renderSnapshot();
            jw.objectField("name") catch return .{ .err = "write failed" };
            jw.write(name) catch return .{ .err = "write failed" };
            jw.objectField("pack") catch return .{ .err = "write failed" };
            jw.write(rs.packIdSlice()) catch return .{ .err = "write failed" };
            jw.objectField("tick") catch return .{ .err = "write failed" };
            jw.write(rs.tick) catch return .{ .err = "write failed" };
            jw.objectField("phase") catch return .{ .err = "write failed" };
            jw.write(@tagName(rs.phase)) catch return .{ .err = "write failed" };
            jw.objectField("hole") catch return .{ .err = "write failed" };
            jw.write(rs.hole_index) catch return .{ .err = "write failed" };
            return .ok;
        }

        fn cmdInspect(self: *Self, arena: std.mem.Allocator, root: std.json.ObjectMap, jw: *std.json.Stringify) DispatchOutcome {
            if (debug_json.validateAllowedKeys(arena, root, null, &debug_json.inspect_fields)) |msg| return .{ .err = msg };
            var ferr: []const u8 = "invalid field";
            const target = debug_json.reqString(arena, root, "target", &ferr) catch return .{ .err = "missing required 'target' field (snapshot|ui|render|world)" };
            const do_refresh = (debug_json.optBool(arena, root, "refresh", &ferr) catch return .{ .err = ferr }) orelse false;
            const do_render = (debug_json.optBool(arena, root, "render", &ferr) catch return .{ .err = ferr }) orelse false;

            jw.objectField("target") catch return .{ .err = "write failed" };
            jw.write(target) catch return .{ .err = "write failed" };
            debug_inspect.writeScenesJson(self, jw) catch return .{ .err = "write failed" };

            if (std.mem.eql(u8, target, "snapshot")) {
                debug_inspect.writeSnapshotJson(self, jw) catch return .{ .err = "write failed" };
                return .ok;
            } else if (std.mem.eql(u8, target, "ui")) {
                if (!self.ui_built or do_refresh) {
                    self.buildUiFrame(self.last_ui_input) catch return .{ .err = "buildUiFrame failed" };
                }
                debug_inspect.writeUiJson(self, jw) catch return .{ .err = "write failed" };
                return .ok;
            } else if (std.mem.eql(u8, target, "render")) {
                if (self.frames_rendered == 0 or do_render) {
                    self.renderCurrentFrame(self.width, self.height) catch return .{ .err = "renderFrame failed" };
                }
                debug_inspect.writeRenderJson(self, jw) catch return .{ .err = "write failed" };
                return .ok;
            } else if (std.mem.eql(u8, target, "world")) {
                debug_inspect.writeWorldJson(self, jw) catch |err| switch (err) {
                    error.NoActiveGame => return .{ .err = "active scene has no simulation game" },
                    else => return .{ .err = "write failed" },
                };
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
            if (debug_json.validateAllowedKeys(arena, root, null, &debug_json.screenshot_fields)) |msg| return .{ .err = msg };
            if (comptime is_headless) {
                return .{ .err = "screenshot capture requires graphical mode (omit --headless)" };
            }
            var ferr: []const u8 = "invalid field";
            const path = debug_json.reqString(arena, root, "path", &ferr) catch return .{ .err = ferr };
            if (path.len == 0) return .{ .err = "screenshot path cannot be empty" };
            const w = @max((debug_json.optU32(arena, root, "width", &ferr) catch return .{ .err = ferr }) orelse self.width, 1);
            const h = @max((debug_json.optU32(arena, root, "height", &ferr) catch return .{ .err = ferr }) orelse self.height, 1);
            const path_z = debug_json.dupeZ(arena, path) catch return .{ .err = "out of memory" };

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
            if (debug_json.validateAllowedKeys(arena, root, null, &debug_json.reload_shader_fields)) |msg| return .{ .err = msg };
            var ferr: []const u8 = "invalid field";

            const shader_id_str = (debug_json.optString(arena, root, "id", &ferr) catch return .{ .err = ferr }) orelse "black_hole";
            const shader_id = std.meta.stringToEnum(game_render.ShaderId, shader_id_str) orelse
                return .{ .err = "unknown shader id (expected 'starfield'|'warped_grid'|'gravity_lens'|'black_hole'|'bloom_extract'|'bloom_blur'|'present')" };

            const maybe_source = debug_json.optString(arena, root, "source", &ferr) catch return .{ .err = ferr };
            const maybe_path = debug_json.optString(arena, root, "path", &ferr) catch return .{ .err = ferr };
            if (maybe_source != null and maybe_path != null) {
                return .{ .err = "cannot specify both 'path' and 'source'" };
            }

            var origin: []const u8 = "inline";
            const src_z: [:0]const u8 = if (maybe_source) |inline_src|
                debug_json.dupeZ(arena, inline_src) catch return .{ .err = "out of memory" }
            else blk: {
                if (maybe_path) |file_path| {
                    // Explicit debug paths can point outside the shipped assets.
                    origin = file_path;
                    var disk: zstorage.FsBackend = .{ .root = std.fs.path.dirname(file_path) orelse "." };
                    break :blk zstorage.backend(&disk).readAllZ(self.io, arena, std.fs.path.basename(file_path), .{}) catch
                        return .{ .err = "failed to read shader source file" };
                }
                origin = std.fmt.allocPrint(arena, "assets/{s}", .{storage.AssetStore.shaderKey(shader_id)}) catch return .{ .err = "out of memory" };
                break :blk self.files.assets().shader(arena, shader_id) catch return .{ .err = "failed to read shader source file" };
            };

            game_render.reloadShaderById(&self.pipeline, &self.backend, shader_id, src_z) catch {
                return .{ .err = "shader compilation failed; previous shader preserved" };
            };

            jw.objectField("id") catch return .{ .err = "write failed" };
            jw.write(shader_id_str) catch return .{ .err = "write failed" };
            jw.objectField("source_origin") catch return .{ .err = "write failed" };
            jw.write(origin) catch return .{ .err = "write failed" };
            return .ok;
        }

        fn cmdSetLog(_: *Self, arena: std.mem.Allocator, root: std.json.ObjectMap, jw: *std.json.Stringify) DispatchOutcome {
            if (debug_json.validateAllowedKeys(arena, root, null, &debug_json.set_log_fields)) |msg| return .{ .err = msg };
            var ferr: []const u8 = "invalid field";

            const maybe_level: ?sim_log.Level = if (debug_json.optString(arena, root, "level", &ferr) catch return .{ .err = ferr }) |lvl_s|
                sim_log.Level.parse(lvl_s) orelse return .{ .err = "invalid sim log level" }
            else
                null;
            const maybe_cats: ?sim_log.CategorySet = if (debug_json.optString(arena, root, "categories", &ferr) catch return .{ .err = ferr }) |cat_s|
                sim_log.CategorySet.parseCsv(cat_s) orelse return .{ .err = "invalid sim log categories" }
            else
                null;
            const maybe_ecs: ?ecs.LogLevel = if (debug_json.optString(arena, root, "ecs_level", &ferr) catch return .{ .err = ferr }) |ecs_s|
                log_router.parseEcsLevel(ecs_s) orelse return .{ .err = "invalid ecs log level" }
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

    // Restore "pre_shot", fire and step through windup and 20 flight ticks under default gravity
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"snapshot_restore\",\"name\":\"pre_shot\"}");
        defer p.deinit();
        try testing.expect(p.value.object.get("ok").?.bool);
        try testing.expectEqual(@as(i64, 0), p.value.object.get("tick").?.integer);
    }
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"step\",\"ticks\":44,\"input\":{\"fire\":true}}");
        defer p.deinit();
        try testing.expect(p.value.object.get("ok").?.bool);
        try testing.expectEqual(@as(i64, 44), p.value.object.get("tick").?.integer);
    }
    const default_proj_y = session.host.activeSnapshot().projectile.pos.y;

    // Restore "pre_shot", switch to hyper gravity, fire and step through windup and 20 flight ticks -> trajectory diverges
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
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"step\",\"ticks\":44,\"input\":{\"fire\":true}}");
        defer p.deinit();
        try testing.expect(p.value.object.get("ok").?.bool);
    }
    const hyper_proj_y = session.host.activeSnapshot().projectile.pos.y;
    if (session.host.activeSnapshot().well_count > 0) {
        try testing.expect(@abs(hyper_proj_y - default_proj_y) > 0.01);
    }

    // Missing snapshot returns ok=false without crashing or mutating tick
    const tick_before = session.host.activeSnapshot().tick;
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"snapshot_restore\",\"name\":\"missing_snap\"}");
        defer p.deinit();
        try testing.expect(!p.value.object.get("ok").?.bool);
    }
    try testing.expectEqual(tick_before, session.host.activeSnapshot().tick);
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
        try testing.expectEqual(@as(i64, game_render.PIPELINE_PASS_COUNT), robj.get("stats").?.object.get("pass_count").?.integer);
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

    // Disk reload reads assets/shaders/black_hole.fs, starfield.fs, and gravity_lens.fs cleanly
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"reload_shader\"}");
        defer p.deinit();
        try testing.expect(p.value.object.get("ok").?.bool);
        try testing.expectEqualStrings("assets/shaders/black_hole.fs", p.value.object.get("source_origin").?.string);
    }
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"reload_shader\",\"id\":\"starfield\"}");
        defer p.deinit();
        try testing.expect(p.value.object.get("ok").?.bool);
        try testing.expectEqualStrings("assets/shaders/starfield.fs", p.value.object.get("source_origin").?.string);
    }
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"reload_shader\",\"id\":\"warped_grid\"}");
        defer p.deinit();
        try testing.expect(p.value.object.get("ok").?.bool);
        try testing.expectEqualStrings("assets/shaders/warped_grid.fs", p.value.object.get("source_origin").?.string);
    }
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"reload_shader\",\"id\":\"gravity_lens\"}");
        defer p.deinit();
        try testing.expect(p.value.object.get("ok").?.bool);
        try testing.expectEqualStrings("assets/shaders/gravity_lens.fs", p.value.object.get("source_origin").?.string);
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
        try testing.expect(types_obj.get("sim_input").?.array.items.len == debug_json.sim_input_fields.len);
        try testing.expect(types_obj.get("ui_nav").?.array.items.len == debug_json.ui_nav_fields.len);
        try testing.expect(types_obj.get("ui_events").?.array.items.len == debug_json.unionTagNames(ui_shell.UiEvent).len);
        try testing.expect(types_obj.get("play_modes").?.array.items.len == debug_json.enumTagNames(types.PlayMode).len);
        try testing.expect(types_obj.get("phases").?.array.items.len == debug_json.enumTagNames(types.RunPhase).len);
        try testing.expect(types_obj.get("shot_outcomes").?.array.items.len == debug_json.enumTagNames(types.ShotOutcome).len);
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

test "DebugSession(NullBackend) - multi-pack load_stage, ui_event pack switching, and cross-pack snapshot restore" {
    const allocator = testing.allocator;
    var session = try DebugSession(zrend.NullBackend).init(allocator, testing.io, .{});
    defer session.deinit();

    // 1. load_stage with explicit pack switches packs cleanly
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"load_stage\",\"pack\":\"mini_3\",\"hole\":2,\"mode\":\"course\"}");
        defer p.deinit();
        const obj = p.value.object;
        try testing.expect(obj.get("ok").?.bool);
        try testing.expectEqualStrings("mini_3", obj.get("pack").?.string);
        try testing.expectEqual(@as(i64, 3), obj.get("hole_count").?.integer);
        try testing.expectEqual(@as(i64, 2), obj.get("hole").?.integer);
        try testing.expectEqualStrings("course", obj.get("mode").?.string);
    }
    try testing.expectEqual(@as(usize, 1), session.host.services.selected_pack_index);
    try testing.expectEqualStrings("mini_3", session.host.activeGameConst().?.activePack().idSlice());
    try testing.expectEqual(@as(u32, 3), session.host.activeGameConst().?.activePack().holeCount());
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"inspect\",\"target\":\"snapshot\"}");
        defer p.deinit();
        const snap = p.value.object.get("snapshot").?.object;
        try testing.expectEqualStrings("mini_3", snap.get("pack_id").?.string);
        try testing.expectEqual(@as(i64, 3), snap.get("hole_count").?.integer);
        try testing.expectEqual(@as(i64, 2), snap.get("hole_index").?.integer);
    }

    // 2. ui_event step_pack (-1) switches back to test_course and updates inspect snapshot
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"ui_event\",\"event\":\"step_pack\",\"pack_delta\":-1}");
        defer p.deinit();
        try testing.expect(p.value.object.get("ok").?.bool);
    }
    try testing.expectEqual(@as(usize, 0), session.host.services.selected_pack_index);
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"inspect\",\"target\":\"snapshot\"}");
        defer p.deinit();
        const snap = p.value.object.get("snapshot").?.object;
        try testing.expectEqualStrings("test_course", snap.get("pack_id").?.string);
        try testing.expectEqual(@as(i64, 10), snap.get("hole_count").?.integer);
    }

    // 3. ui_event select_pack (1) switches to mini_3 and updates inspect snapshot
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"ui_event\",\"event\":\"select_pack\",\"pack\":1}");
        defer p.deinit();
        try testing.expect(p.value.object.get("ok").?.bool);
    }
    try testing.expectEqual(@as(usize, 1), session.host.services.selected_pack_index);
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"inspect\",\"target\":\"snapshot\"}");
        defer p.deinit();
        const snap = p.value.object.get("snapshot").?.object;
        try testing.expectEqualStrings("mini_3", snap.get("pack_id").?.string);
        try testing.expectEqual(@as(i64, 3), snap.get("hole_count").?.integer);
    }

    // 4. Cross-pack snapshot_save / snapshot_restore: save on test_course (10 holes), switch to mini_3 (3 holes), restore
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"load_stage\",\"pack\":\"test_course\",\"hole\":4,\"mode\":\"practice\"}");
        defer p.deinit();
        const obj = p.value.object;
        try testing.expect(obj.get("ok").?.bool);
        try testing.expectEqualStrings("test_course", obj.get("pack").?.string);
        try testing.expectEqual(@as(i64, 10), obj.get("hole_count").?.integer);
    }
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"snapshot_save\",\"name\":\"test_course_snap\"}");
        defer p.deinit();
        try testing.expect(p.value.object.get("ok").?.bool);
    }
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"load_stage\",\"pack\":\"mini_3\",\"hole\":2,\"mode\":\"course\"}");
        defer p.deinit();
        try testing.expect(p.value.object.get("ok").?.bool);
        try testing.expectEqualStrings("mini_3", p.value.object.get("pack").?.string);
    }
    try testing.expectEqual(@as(usize, 1), session.host.services.selected_pack_index);
    try testing.expectEqual(@as(u32, 3), session.host.activeGameConst().?.activePack().holeCount());

    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"snapshot_restore\",\"name\":\"test_course_snap\"}");
        defer p.deinit();
        const obj = p.value.object;
        try testing.expect(obj.get("ok").?.bool);
        try testing.expectEqualStrings("test_course", obj.get("pack").?.string);
        try testing.expectEqual(@as(i64, 4), obj.get("hole").?.integer);
    }
    try testing.expectEqualStrings("test_course", session.host.activeGameConst().?.activePack().idSlice());
    try testing.expectEqual(@as(u32, 10), session.host.activeGameConst().?.activePack().holeCount());
    try testing.expectEqual(@as(usize, 0), session.host.services.selected_pack_index);
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"inspect\",\"target\":\"snapshot\"}");
        defer p.deinit();
        const snap = p.value.object.get("snapshot").?.object;
        try testing.expectEqualStrings("test_course", snap.get("pack_id").?.string);
        try testing.expectEqual(@as(i64, 10), snap.get("hole_count").?.integer);
        try testing.expectEqual(@as(i64, 4), snap.get("hole_index").?.integer);
    }
}

test "DebugSession(NullBackend) - drives AppHost scene stack parity and exposes active scenes in inspect" {
    const allocator = testing.allocator;
    var session = try DebugSession(zrend.NullBackend).init(allocator, testing.io, .{});
    defer session.deinit();

    // Initial stack is ["title"].
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"inspect\",\"target\":\"snapshot\"}");
        defer p.deinit();
        const scenes = p.value.object.get("scenes").?.array.items;
        try testing.expectEqual(@as(usize, 1), scenes.len);
        try testing.expectEqualStrings("title", scenes[0].string);
    }

    // Start course -> Pause -> Settings -> inspect reports ["gameplay", "pause", "settings"].
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"ui_event\",\"event\":\"start_course\"}");
        defer p.deinit();
        try testing.expect(p.value.object.get("ok").?.bool);
    }
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"ui_event\",\"event\":\"toggle_pause\"}");
        defer p.deinit();
        try testing.expect(p.value.object.get("ok").?.bool);
    }
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"ui_event\",\"event\":\"open_settings\",\"render\":true}");
        defer p.deinit();
        try testing.expect(p.value.object.get("ok").?.bool);
    }
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"inspect\",\"target\":\"snapshot\"}");
        defer p.deinit();
        const scenes = p.value.object.get("scenes").?.array.items;
        try testing.expectEqual(@as(usize, 3), scenes.len);
        try testing.expectEqualStrings("gameplay", scenes[0].string);
        try testing.expectEqualStrings("pause", scenes[1].string);
        try testing.expectEqualStrings("settings", scenes[2].string);
    }

    // Close settings -> pops cleanly back to ["gameplay", "pause"].
    {
        var p = try execCmdJson(&session, allocator, "{\"cmd\":\"ui_event\",\"event\":\"close_settings\"}");
        defer p.deinit();
        const scenes = p.value.object.get("scenes").?.array.items;
        try testing.expectEqual(@as(usize, 2), scenes.len);
        try testing.expectEqualStrings("gameplay", scenes[0].string);
        try testing.expectEqualStrings("pause", scenes[1].string);
    }
}

test "DebugSession replays menu capture, dismissal, resize and editor shortcuts without repeating input" {
    if (comptime !app_build_options.enable_editor) return;
    var session = try DebugSession(zrend.NullBackend).init(testing.allocator, testing.io, .{});
    defer session.deinit();
    const send = struct {
        fn send(s: *DebugSession(zrend.NullBackend), line: []const u8) !void {
            var response = try execCmdJson(s, testing.allocator, line);
            defer response.deinit();
            try testing.expect(response.value.object.get("ok").?.bool);
            try testing.expectEqual(0, s.ui.errorCount());
        }
    }.send;
    try send(&session,
        \\{"cmd":"ui_event","event":"open_editor","render":true}
    );
    try send(&session,
        \\{"cmd":"ui_input","mouse_x":30,"mouse_y":22,"mouse_released":true,"render":true}
    );
    try testing.expect(session.ui.chrome.open_menu == .file);
    try send(&session,
        \\{"cmd":"ui_input","mouse_x":600,"mouse_y":400,"wheel_y":1,"editor_keys":{"key_toggle_playtest":true,"key_toggle_left_sidebar":true}}
    );
    try testing.expect(session.host.isEditorEditActive() and session.ui.chrome.left_visible);
    try testing.expectEqual(1, session.host.activeEditorView().?.camera.zoom);
    try send(&session,
        \\{"cmd":"ui_input","mouse_pressed":true,"mouse_down":true}
    );
    try send(&session,
        \\{"cmd":"ui_input","mouse_x":1250,"mouse_y":22,"mouse_released":true,"render":true}
    );
    try testing.expect(session.host.isEditorEditActive() and session.ui.chrome.open_menu == null);
    try send(&session,
        \\{"cmd":"ui_input","mouse_x":30,"mouse_y":22,"mouse_released":true}
    );
    try send(&session,
        \\{"cmd":"ui_input","width":640,"height":480,"mouse_x":310,"mouse_y":230,"wheel_y":2}
    );
    try testing.expect(session.ui.chrome.open_menu == null);
    try testing.expectEqual(1, session.host.activeEditorView().?.camera.zoom);
    try send(&session,
        \\{"cmd":"ui_input","editor_keys":{"key_open_explorer":true,"key_toggle_right_sidebar":true}}
    );
    try testing.expect(session.ui.chrome.left_view == .explorer and !session.ui.chrome.right_visible);
    try send(&session,
        \\{"cmd":"ui_input","editor_keys":{"key_toggle_playtest":true}}
    );
    try testing.expect(session.host.isEditorPlaytestActive());
    try send(&session,
        \\{"cmd":"ui_input","editor_keys":{"key_escape":true}}
    );
    try testing.expect(session.host.isEditorEditActive() and !session.ui.chrome.right_visible);
}

test "DebugSession replays inline text capture, shortcut suppression on acquisition/release, and context menus" {
    if (comptime !app_build_options.enable_editor) return;
    var mem = zstorage.MemoryBackend.init(testing.allocator);
    defer mem.deinit();

    var session = try DebugSession(zrend.NullBackend).init(testing.allocator, testing.io, .{});
    defer session.deinit();
    session.host.services.content_store = .{
        .allocator = testing.allocator,
        .io = testing.io,
        .backend = zstorage.backend(&mem),
    };

    const send = struct {
        fn send(s: *DebugSession(zrend.NullBackend), line: []const u8) !void {
            var response = try execCmdJson(s, testing.allocator, line);
            defer response.deinit();
            try testing.expect(response.value.object.get("ok").?.bool);
            try testing.expectEqual(0, s.ui.errorCount());
        }
    }.send;

    try send(&session,
        \\{"cmd":"ui_event","event":"open_editor","render":true}
    );
    // Ctrl+N opens inline New Level field in Explorer and immediately claims keyboard.
    try send(&session,
        \\{"cmd":"ui_input","editor_keys":{"key_new_level":true,"key_toggle_playtest":true}}
    );
    try testing.expect(session.host.isEditorEditActive());
    try testing.expect(session.ui.capturesKeyboard());
    try testing.expect(session.ui.chrome.left_view == .explorer);

    // Typing + canvas shortcuts while focused: only text field consumes input!
    try send(&session,
        \\{"cmd":"ui_input","text":"replay_lvl","editor_keys":{"key_toggle_playtest":true,"key_delete":false}}
    );
    try testing.expect(session.host.isEditorEditActive());
    try testing.expect(session.ui.capturesKeyboard());

    // Enter commits inline level creation; Escape/Playtest on the commit frame stay suppressed.
    try send(&session,
        \\{"cmd":"ui_input","editing":{"enter":true},"editor_keys":{"key_toggle_playtest":true}}
    );
    try testing.expect(session.host.isEditorEditActive());
    const ed_view = session.host.activeEditorView().?;
    try testing.expectEqualStrings("replay_lvl.level.json", ed_view.active_file_path.?);

    // Next frame resumes normal routing (Playtest works again!).
    try send(&session,
        \\{"cmd":"ui_input","editor_keys":{"key_toggle_playtest":true}}
    );
    try testing.expect(session.host.isEditorPlaytestActive());
}
