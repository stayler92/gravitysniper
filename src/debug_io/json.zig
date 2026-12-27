//! Pure JSON field validation, parsing, schema reflection catalogs, and exhaustive
//! `UiEvent` decoding for `--debug-io` command sessions.
const std = @import("std");
const gravity_sniper = @import("gravity_sniper");

const log_router = @import("../log_router.zig");
const ui_audio = @import("../ui/audio.zig");
const ui_contract = @import("../ui/contract.zig");
const ui_display = @import("../ui/display.zig");
const ui_input = @import("../ui/input.zig");

const types = gravity_sniper.types;
const components = gravity_sniper.components;

pub const FieldError = error{InvalidField};

pub fn structFieldNames(comptime T: type) []const []const u8 {
    return @typeInfo(T).@"struct".field_names;
}

pub fn enumTagNames(comptime T: type) []const []const u8 {
    return @typeInfo(T).@"enum".field_names;
}

pub fn unionTagNames(comptime T: type) []const []const u8 {
    return @typeInfo(std.meta.Tag(T)).@"enum".field_names;
}

pub const gravity_preset_names = [_][]const u8{ "defaults", "classic", "hyper" };
pub const inspect_target_names = [_][]const u8{ "snapshot", "ui", "render", "world" };
pub const shader_id_names = [_][]const u8{ "starfield", "warped_grid", "gravity_lens", "black_hole", "bloom_extract", "bloom_blur", "present" };

pub const gravity_obj_fields: []const []const u8 = &(.{"preset"} ++ @typeInfo(types.GravityParams).@"struct".field_names.*);
pub const sim_input_fields: []const []const u8 = structFieldNames(components.SimInput);
pub const ui_nav_fields: []const []const u8 = structFieldNames(ui_contract.NavInput);

/// Modifier and shortcut flags of `EditorInput`; pointer state comes from the shared fields.
pub const editor_key_fields: []const []const u8 = blk: {
    var names: []const []const u8 = &.{ "shift_down", "ctrl_down", "alt_down", "space_down" };
    for (structFieldNames(ui_input.EditorInput)) |name| {
        if (std.mem.startsWith(u8, name, "key_")) names = names ++ .{name};
    }
    break :blk names;
};

pub const schema_fields = [_][]const u8{"cmd"};
pub const load_stage_fields = [_][]const u8{ "cmd", "pack", "hole", "mode", "gravity", "phase" };
pub const set_sniper_fields = [_][]const u8{ "cmd", "aim_rad", "aim_deg", "power" };
pub const set_gravity_fields: []const []const u8 = &(.{ "cmd", "preset" } ++ @typeInfo(types.GravityParams).@"struct".field_names.*);
pub const ui_event_fields = [_][]const u8{ "cmd", "event", "pack", "pack_delta", "hole", "tab", "settings_tab", "action", "gravity", "window_mode", "width", "height", "render_scale", "ui_scale", "audio_channel", "volume", "render" };
pub const ui_input_fields = [_][]const u8{ "cmd", "width", "height", "mouse_x", "mouse_y", "mouse_pressed", "mouse_down", "mouse_released", "wheel_y", "nav", "editor_keys", "text", "editing", "right_pressed", "render" };
pub const set_display_fields = [_][]const u8{ "cmd", "width", "height", "window_mode", "render_scale", "ui_scale", "dpi_scale", "render" };
pub const step_fields = [_][]const u8{ "cmd", "ticks", "input", "render" };
pub const step_until_fields = [_][]const u8{ "cmd", "outcome", "phase", "projectile_inactive", "max_ticks", "input", "render" };
pub const snapshot_save_fields = [_][]const u8{ "cmd", "name" };
pub const snapshot_restore_fields = [_][]const u8{ "cmd", "name" };
pub const inspect_fields = [_][]const u8{ "cmd", "target", "refresh", "render" };
pub const screenshot_fields = [_][]const u8{ "cmd", "path", "width", "height" };
pub const reload_shader_fields = [_][]const u8{ "cmd", "id", "path", "source" };
pub const set_log_fields = [_][]const u8{ "cmd", "level", "categories", "ecs_level" };
pub const quit_fields = [_][]const u8{"cmd"};

pub fn writeLogsToStringify(jw: *std.json.Stringify, cap: *const log_router.LogCapture) !void {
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

pub fn appendLogsFields(writer: *std.Io.Writer, cap: *const log_router.LogCapture) !void {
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

pub fn dupeZ(allocator: std.mem.Allocator, s: []const u8) ![:0]u8 {
    const out = try allocator.allocSentinel(u8, s.len, 0);
    @memcpy(out, s);
    return out;
}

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
pub fn validateAllowedKeys(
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

pub fn optString(arena: std.mem.Allocator, obj: std.json.ObjectMap, key: []const u8, ferr: *[]const u8) FieldError!?[]const u8 {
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

pub fn reqString(arena: std.mem.Allocator, obj: std.json.ObjectMap, key: []const u8, ferr: *[]const u8) FieldError![]const u8 {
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

pub fn optBool(arena: std.mem.Allocator, obj: std.json.ObjectMap, key: []const u8, ferr: *[]const u8) FieldError!?bool {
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

pub fn optU64(arena: std.mem.Allocator, obj: std.json.ObjectMap, key: []const u8, ferr: *[]const u8) FieldError!?u64 {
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

pub fn optU32(arena: std.mem.Allocator, obj: std.json.ObjectMap, key: []const u8, ferr: *[]const u8) FieldError!?u32 {
    const n = (try optU64(arena, obj, key, ferr)) orelse return null;
    if (n > std.math.maxInt(u32)) {
        ferr.* = std.fmt.allocPrint(arena, "field '{s}' exceeds u32 range", .{key}) catch "field exceeds u32 range";
        return error.InvalidField;
    }
    return @intCast(n);
}

pub fn optF32(arena: std.mem.Allocator, obj: std.json.ObjectMap, key: []const u8, ferr: *[]const u8) FieldError!?f32 {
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

pub fn parseGravityParams(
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

pub fn parseSimInput(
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

/// Decodes the optional `editor_keys` object into the keyboard half of an `EditorInput`.
pub fn parseEditorKeys(
    arena: std.mem.Allocator,
    maybe_val: ?std.json.Value,
    ferr: *[]const u8,
) FieldError!ui_input.EditorInput {
    var out: ui_input.EditorInput = .{};
    const val = maybe_val orelse return out;
    if (val == .null) return out;
    const obj = switch (val) {
        .object => |o| o,
        else => {
            ferr.* = "field 'editor_keys' must be a JSON object";
            return error.InvalidField;
        },
    };
    if (validateAllowedKeys(arena, obj, "editor_keys", editor_key_fields)) |msg| {
        ferr.* = msg;
        return error.InvalidField;
    }
    inline for (editor_key_fields) |name| {
        @field(out, name) = (try optBool(arena, obj, name, ferr)) orelse false;
    }
    return out;
}

/// Decodes a `ui_event` command payload into a typed `ui_contract.UiEvent` using an exhaustive
/// switch over `std.meta.Tag(ui_contract.UiEvent)` so new UI events stay compile-time verified.
pub fn parseUiEvent(
    arena: std.mem.Allocator,
    root: std.json.ObjectMap,
    current_gravity: types.GravityParams,
    ferr: *[]const u8,
) FieldError!ui_contract.UiEvent {
    const ev_name = try reqString(arena, root, "event", ferr);
    const tag = std.meta.stringToEnum(std.meta.Tag(ui_contract.UiEvent), ev_name) orelse {
        ferr.* = "unknown ui_event name";
        return error.InvalidField;
    };
    return switch (tag) {
        .step_pack => blk: {
            const raw = root.get("pack_delta") orelse {
                break :blk .{ .step_pack = 1 };
            };
            const d: i32 = switch (raw) {
                .integer => |n| @intCast(std.math.clamp(n, -100, 100)),
                else => {
                    ferr.* = "field 'pack_delta' must be an integer";
                    return error.InvalidField;
                },
            };
            break :blk .{ .step_pack = d };
        },
        .select_pack => .{ .select_pack = @intCast((try optU32(arena, root, "pack", ferr)) orelse 0) },
        .start_course => .start_course,
        .open_practice_select => .open_practice_select,
        .start_practice => .{ .start_practice = (try optU32(arena, root, "hole", ferr)) orelse 1 },
        .open_leaderboard => .open_leaderboard,
        .select_leaderboard_tab => .{ .select_leaderboard_tab = (try optU32(arena, root, "tab", ferr)) orelse 0 },
        .restart_course => .restart_course,
        .replay_hole => .replay_hole,
        .toggle_pause => .toggle_pause,
        .open_settings => .open_settings,
        .close_settings => .close_settings,
        .select_settings_tab => blk: {
            const ts = reqString(arena, root, "settings_tab", ferr) catch {
                ferr.* = "select_settings_tab requires string 'settings_tab'";
                return error.InvalidField;
            };
            const tab = std.meta.stringToEnum(ui_contract.SettingsTab, ts) orelse {
                ferr.* = "invalid settings_tab";
                return error.InvalidField;
            };
            break :blk .{ .select_settings_tab = tab };
        },
        .set_draft_window_mode => blk: {
            const ms = reqString(arena, root, "window_mode", ferr) catch {
                ferr.* = "set_draft_window_mode requires string 'window_mode'";
                return error.InvalidField;
            };
            const m = ui_display.WindowMode.parse(ms) orelse {
                ferr.* = "invalid window_mode";
                return error.InvalidField;
            };
            break :blk .{ .set_draft_window_mode = m };
        },
        .set_draft_resolution => blk: {
            const w = (try optU32(arena, root, "width", ferr)) orelse {
                ferr.* = "set_draft_resolution requires 'width'";
                return error.InvalidField;
            };
            const h = (try optU32(arena, root, "height", ferr)) orelse {
                ferr.* = "set_draft_resolution requires 'height'";
                return error.InvalidField;
            };
            const clamped = (ui_display.Resolution{ .width = w, .height = h }).clamped();
            break :blk .{ .set_draft_resolution = clamped };
        },
        .apply_display_mode => .apply_display_mode,
        .confirm_display_mode => .confirm_display_mode,
        .revert_display_mode => .revert_display_mode,
        .set_render_scale => blk: {
            const rss = reqString(arena, root, "render_scale", ferr) catch {
                ferr.* = "set_render_scale requires string 'render_scale'";
                return error.InvalidField;
            };
            const rs = ui_display.RenderScale.parse(rss) orelse {
                ferr.* = "invalid render_scale";
                return error.InvalidField;
            };
            break :blk .{ .set_render_scale = rs };
        },
        .set_ui_scale => blk: {
            const scs = reqString(arena, root, "ui_scale", ferr) catch {
                ferr.* = "set_ui_scale requires string 'ui_scale'";
                return error.InvalidField;
            };
            const sc = ui_display.UiScalePreset.parse(scs) orelse {
                ferr.* = "invalid ui_scale";
                return error.InvalidField;
            };
            break :blk .{ .set_ui_scale = sc };
        },
        .set_audio_volume => blk: {
            const ch_s = reqString(arena, root, "audio_channel", ferr) catch {
                ferr.* = "set_audio_volume requires string 'audio_channel'";
                return error.InvalidField;
            };
            const ch = ui_audio.AudioChannel.parse(ch_s) orelse {
                ferr.* = "invalid audio_channel";
                return error.InvalidField;
            };
            const vol = (try optU32(arena, root, "volume", ferr)) orelse {
                ferr.* = "set_audio_volume requires integer 'volume'";
                return error.InvalidField;
            };
            break :blk .{ .set_audio_volume = .{ .channel = ch, .percent = @intCast(@min(vol, 100)) } };
        },
        .toggle_audio_mute => blk: {
            const ch_s = reqString(arena, root, "audio_channel", ferr) catch {
                ferr.* = "toggle_audio_mute requires string 'audio_channel'";
                return error.InvalidField;
            };
            const ch = ui_audio.AudioChannel.parse(ch_s) orelse {
                ferr.* = "invalid audio_channel";
                return error.InvalidField;
            };
            break :blk .{ .toggle_audio_mute = ch };
        },
        .begin_rebind => blk: {
            const as = reqString(arena, root, "action", ferr) catch {
                ferr.* = "begin_rebind requires string 'action'";
                return error.InvalidField;
            };
            const act = std.meta.stringToEnum(ui_input.GameAction, as) orelse {
                ferr.* = "invalid action";
                return error.InvalidField;
            };
            break :blk .{ .begin_rebind = act };
        },
        .reset_bindings => .reset_bindings,
        .continue_summary => .continue_summary,
        .submit_course_score => .submit_course_score,
        .return_to_title => .return_to_title,
        .toggle_perf => .toggle_perf,
        .toggle_gravity => .toggle_gravity,
        .set_gravity_params => blk: {
            const gval = root.get("gravity") orelse {
                ferr.* = "set_gravity_params requires 'gravity' object";
                return error.InvalidField;
            };
            const g = try parseGravityParams(arena, gval, current_gravity, false, ferr);
            break :blk .{ .set_gravity_params = g };
        },
        .open_editor => .open_editor,
        .quit_game => .quit_game,
    };
}
