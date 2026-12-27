//! Platform-agnostic UI input contracts: action identifiers, formatted key-name view,
//! menu navigation state, and per-frame pointer input.
//!
//! Strictly free of `src/platform/` and Raylib dependencies so `src/ui/` and headless
//! `src/game_render/` tests never depend on platform input libraries.
const std = @import("std");
const clay = @import("clay");

pub const GameAction = enum {
    aim_ccw,
    aim_cw,
    power_down,
    power_up,
    fire,
    abort_shot,
    pause,
    confirm,

    pub const all = std.enums.values(GameAction);

    pub fn label(self: GameAction) []const u8 {
        return switch (self) {
            .aim_ccw => "Aim Up / CCW",
            .aim_cw => "Aim Down / CW",
            .power_down => "Power Down",
            .power_up => "Power Up",
            .fire => "Fire Shot",
            .abort_shot => "Abort Shot",
            .pause => "Pause / Back",
            .confirm => "Confirm",
        };
    }

    pub fn defaultKeyName(self: GameAction) []const u8 {
        return switch (self) {
            .aim_ccw => "A",
            .aim_cw => "D",
            .power_down => "Q",
            .power_up => "E",
            .fire => "SPACE",
            .abort_shot => "R",
            .pause => "ESC",
            .confirm => "ENTER",
        };
    }
};

/// Read-only display mapping from `GameAction` to human-readable key-cap labels
/// consumed by HUD hint bars and the Controls screen.
pub const ActionKeyNames = struct {
    names: std.EnumArray(GameAction, []const u8),

    pub fn defaults() ActionKeyNames {
        var out: ActionKeyNames = .{
            .names = std.EnumArray(GameAction, []const u8).initUndefined(),
        };
        for (GameAction.all) |action| {
            out.names.set(action, action.defaultKeyName());
        }
        return out;
    }

    pub fn keyName(self: *const ActionKeyNames, action: GameAction) []const u8 {
        return self.names.get(action);
    }

    pub fn set(self: *ActionKeyNames, action: GameAction, name: []const u8) void {
        self.names.set(action, name);
    }
};

/// Platform-agnostic menu navigation input for one frame (edge-triggered, with key repeat).
pub const NavInput = struct {
    up: bool = false,
    down: bool = false,
    left: bool = false,
    right: bool = false,
    /// Tab
    next: bool = false,
    /// Shift+Tab
    prev: bool = false,
    /// Enter / Keypad Enter / Space
    activate: bool = false,
    /// Pointer moved since last frame (hover may take focus).
    pointer_moved: bool = false,
};

pub const TextFrame = struct {
    bytes: [128]u8 = undefined,
    len: usize = 0,
    left: bool = false,
    right: bool = false,
    home: bool = false,
    end: bool = false,
    backspace: bool = false,
    delete: bool = false,
    enter: bool = false,
    escape: bool = false,

    pub fn append(self: *TextFrame, scalar: u21) void {
        if (scalar < 32 or scalar == 127) return;
        var buf: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(scalar, &buf) catch return;
        if (self.len + n > self.bytes.len) return;
        @memcpy(self.bytes[self.len..][0..n], buf[0..n]);
        self.len += n;
    }
    pub fn insert(self: *TextFrame, utf8: []const u8) void {
        const view = std.unicode.Utf8View.init(utf8) catch return;
        var it = view.iterator();
        while (it.nextCodepoint()) |cp| self.append(cp);
    }
};

/// All per-frame input consumed by `UiShell.buildFrame`.
pub const UiInput = struct {
    text: TextFrame = .{},
    mouse_pos: clay.Vector2 = .{ .x = 0, .y = 0 },
    mouse_pressed: bool = false,
    mouse_down: bool = false,
    mouse_released: bool = false,
    right_pressed: bool = false,
    wheel_y: f32 = 0,
    nav: NavInput = .{},
};

pub const PlaytestAction = enum { none, replay, exit };

/// Platform-agnostic per-frame canvas gestures and shortcuts for the Level Editor.
/// Kept Raylib-free so `src/ui/` and headless editor tests run without a GPU or window.
pub const EditorInput = struct {
    mouse_pos: clay.Vector2 = .{ .x = 0, .y = 0 },
    left_down: bool = false,
    left_pressed: bool = false,
    left_released: bool = false,
    right_down: bool = false,
    right_pressed: bool = false,
    right_released: bool = false,
    middle_down: bool = false,
    middle_pressed: bool = false,
    middle_released: bool = false,
    wheel_y: f32 = 0.0,

    shift_down: bool = false,
    ctrl_down: bool = false,
    alt_down: bool = false,
    space_down: bool = false,

    key_rename: bool = false,
    key_escape: bool = false,
    key_delete: bool = false,
    key_undo: bool = false,
    key_redo: bool = false,
    key_duplicate: bool = false,
    key_save: bool = false,
    key_reset_view: bool = false,
    key_toggle_grid: bool = false,
    key_toggle_snap: bool = false,
    key_toggle_playtest: bool = false,
    key_replay: bool = false,
    key_select_all: bool = false,
    key_copy: bool = false,
    key_cut: bool = false,
    key_paste: bool = false,
    key_select_tool: bool = false,
    key_new_level: bool = false,
    /// Workspace layout keys, resolved by the UI session before the host sees the frame.
    key_open_explorer: bool = false,
    key_toggle_left_sidebar: bool = false,
    key_toggle_right_sidebar: bool = false,
    /// One-based palette position (1-9) pressed this frame.
    palette_digit: ?u8 = null,
    /// Arrow-key press direction per axis: -1, 0 or +1 (`+y` is down).
    nudge: clay.Vector2 = .{ .x = 0, .y = 0 },

    pub fn playtestAction(self: EditorInput) PlaytestAction {
        if (self.key_toggle_playtest or self.key_escape) return .exit;
        return if (self.key_replay) .replay else .none;
    }

    pub fn hasActiveMouseButton(self: EditorInput) bool {
        return self.left_down or self.right_down or self.middle_down;
    }

    pub fn pressedMouseButton(self: EditorInput) bool {
        return self.left_pressed or self.right_pressed or self.middle_pressed;
    }

    /// True until the frame after the last button went up, so a release still counts.
    pub fn usesMouseButton(self: EditorInput) bool {
        return self.hasActiveMouseButton() or self.pressedMouseButton() or
            self.left_released or self.right_released or self.middle_released;
    }
};

// ====================================================================
// TESTS
// ====================================================================

const testing = std.testing;

test "ActionKeyNames.defaults matches default Cosmic Golf action labels and key names" {
    const names = ActionKeyNames.defaults();
    try testing.expectEqualStrings("A", names.keyName(.aim_ccw));
    try testing.expectEqualStrings("D", names.keyName(.aim_cw));
    try testing.expectEqualStrings("Q", names.keyName(.power_down));
    try testing.expectEqualStrings("E", names.keyName(.power_up));
    try testing.expectEqualStrings("SPACE", names.keyName(.fire));
    try testing.expectEqualStrings("R", names.keyName(.abort_shot));
    try testing.expectEqualStrings("ESC", names.keyName(.pause));
    try testing.expectEqualStrings("ENTER", names.keyName(.confirm));

    for (GameAction.all) |action| {
        try testing.expect(action.label().len > 0);
        try testing.expectEqualStrings(action.defaultKeyName(), names.keyName(action));
    }
}

test "EditorInput defaults are clean and track active mouse button state" {
    var ei: EditorInput = .{};
    try testing.expect(!ei.hasActiveMouseButton());
    try testing.expectEqual(@as(f32, 0.0), ei.wheel_y);
    try testing.expect(!ei.usesMouseButton());
    ei.middle_down = true;
    try testing.expect(ei.hasActiveMouseButton());
    const released: EditorInput = .{ .right_released = true };
    try testing.expect(released.usesMouseButton() and !released.hasActiveMouseButton());
}
