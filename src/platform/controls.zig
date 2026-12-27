//! Rebindable keyboard control table bridging physical Raylib keys to platform-agnostic
//! Gravity Sniper Cosmic Golf actions. Supports conflict-swapping rebinds, reset-to-defaults,
//! and interactive key capture for the Controls screen.
const clay = @import("clay");
const std = @import("std");
const gravity_sniper = @import("gravity_sniper");
const rl = @import("c.zig").rl;
const ui_input = @import("../ui/input.zig");

const SimInput = gravity_sniper.components.SimInput;

pub const GameAction = ui_input.GameAction;
pub const ActionKeyNames = ui_input.ActionKeyNames;
pub const NavInput = ui_input.NavInput;
pub const EditorInput = ui_input.EditorInput;

pub fn defaultKey(action: GameAction) c_int {
    return switch (action) {
        .aim_ccw => rl.KEY_A,
        .aim_cw => rl.KEY_D,
        .power_down => rl.KEY_Q,
        .power_up => rl.KEY_E,
        .fire => rl.KEY_SPACE,
        .abort_shot => rl.KEY_R,
        .pause => rl.KEY_ESCAPE,
        .confirm => rl.KEY_ENTER,
    };
}

pub const CaptureResult = union(enum) {
    none,
    cancel,
    key: c_int,
};

pub const GlobalShortcuts = struct {
    toggle_fullscreen: bool = false,
    toggle_perf: bool = false,
    reload_shaders: bool = false,
};

pub const TextInput = struct {
    backspace: bool = false,
    submit: bool = false,
    chars_buf: [16]u8 = @splat(0),
    chars_len: usize = 0,

    pub fn chars(self: *const TextInput) []const u8 {
        return self.chars_buf[0..self.chars_len];
    }
};

/// Platform-agnostic snapshot of per-frame gameplay/shell keyboard input routed by `app_shell`.
pub const GameInputSnapshot = struct {
    capture: CaptureResult = .none,
    pause_pressed: bool = false,
    sim_input: SimInput = .{},
    text_input: TextInput = .{},
};

pub const KeyBindings = struct {
    keys: std.EnumArray(GameAction, c_int),

    pub fn defaults() KeyBindings {
        var bindings: KeyBindings = .{
            .keys = std.EnumArray(GameAction, c_int).initUndefined(),
        };
        bindings.resetDefaults();
        return bindings;
    }

    pub fn resetDefaults(self: *KeyBindings) void {
        for (GameAction.all) |action| {
            self.keys.set(action, defaultKey(action));
        }
    }

    pub fn get(self: *const KeyBindings, action: GameAction) c_int {
        return self.keys.get(action);
    }

    pub fn keyName(self: *const KeyBindings, action: GameAction) []const u8 {
        return formatKeyName(self.get(action));
    }

    /// Formats all currently bound keys into a platform-agnostic `ActionKeyNames` view for `src/ui/`.
    pub fn keyNames(self: *const KeyBindings) ActionKeyNames {
        var names = ActionKeyNames.defaults();
        for (GameAction.all) |action| {
            names.set(action, self.keyName(action));
        }
        return names;
    }

    /// Rebinds `action` to `new_key`. Rejects invalid keys (`KEY_NULL`).
    /// If another action already holds `new_key`, the two actions swap keys cleanly
    /// so no action is ever left unbound.
    pub fn rebind(self: *KeyBindings, action: GameAction, new_key: c_int) bool {
        if (!isBindableKey(new_key)) return false;

        const old_key = self.keys.get(action);
        if (old_key == new_key) return true;

        for (GameAction.all) |other| {
            if (other != action and self.keys.get(other) == new_key) {
                self.keys.set(other, old_key);
                break;
            }
        }
        self.keys.set(action, new_key);
        return true;
    }

    pub fn isDown(self: *const KeyBindings, action: GameAction) bool {
        return rl.IsKeyDown(self.keys.get(action));
    }

    pub fn isPressed(self: *const KeyBindings, action: GameAction) bool {
        return rl.IsKeyPressed(self.keys.get(action));
    }

    /// Reads current Raylib keyboard state into platform-agnostic `SimInput`.
    pub fn pollSimInput(self: *const KeyBindings) SimInput {
        return .{
            .aim_ccw = self.isDown(.aim_ccw),
            .aim_cw = self.isDown(.aim_cw),
            .power_down = self.isDown(.power_down),
            .power_up = self.isDown(.power_up),
            .fire = self.isPressed(.fire),
            .abort_shot = self.isPressed(.abort_shot),
        };
    }

    /// Polls menu navigation keys (arrow keys + W/S + bound aim keys, Tab/Shift+Tab,
    /// Enter/KP-Enter/Space) with hold-to-repeat, plus mouse movement detection.
    pub fn pollNavInput(self: *const KeyBindings) NavInput {
        const shift = rl.IsKeyDown(rl.KEY_LEFT_SHIFT) or rl.IsKeyDown(rl.KEY_RIGHT_SHIFT);
        const alt = rl.IsKeyDown(rl.KEY_LEFT_ALT) or rl.IsKeyDown(rl.KEY_RIGHT_ALT);
        const delta = rl.GetMouseDelta();
        return .{
            .up = navKey(rl.KEY_UP) or navKey(rl.KEY_W),
            .down = navKey(rl.KEY_DOWN) or navKey(rl.KEY_S),
            .left = navKey(rl.KEY_LEFT) or navKey(self.get(.aim_ccw)),
            .right = navKey(rl.KEY_RIGHT) or navKey(self.get(.aim_cw)),
            .next = navKey(rl.KEY_TAB) and !shift,
            .prev = navKey(rl.KEY_TAB) and shift,
            .activate = !alt and (self.isPressed(.confirm) or rl.IsKeyPressed(rl.KEY_ENTER) or rl.IsKeyPressed(rl.KEY_KP_ENTER) or rl.IsKeyPressed(rl.KEY_SPACE)),
            .pointer_moved = delta.x != 0.0 or delta.y != 0.0,
        };
    }

    /// Polls Raylib's key press queue while waiting for the user to bind a new key.
    /// Pressing Escape cancels capture without modifying bindings.
    pub fn pollCaptureKey() CaptureResult {
        const key = rl.GetKeyPressed();
        if (key == rl.KEY_NULL) return .none;
        if (key == rl.KEY_ESCAPE) return .cancel;
        if (isBindableKey(key)) return .{ .key = key };
        return .none;
    }

    /// Polls the relevant keyboard input for the current desktop game frame into a
    /// platform-agnostic `GameInputSnapshot` consumed by `app_shell.handleGameInput`.
    pub fn pollGameInput(self: *const KeyBindings, capturing: bool, text: TextInput) GameInputSnapshot {
        if (capturing) {
            return .{ .capture = pollCaptureKey() };
        }
        return .{
            .pause_pressed = self.isPressed(.pause) or rl.IsKeyPressed(rl.KEY_ESCAPE),
            .sim_input = self.pollSimInput(),
            .text_input = text,
        };
    }
};

/// Polls global desktop shell shortcuts (`F11` / `Alt+Enter`, `F3`, `F5`).
pub fn pollGlobalShortcuts() GlobalShortcuts {
    const alt_held = rl.IsKeyDown(rl.KEY_LEFT_ALT) or rl.IsKeyDown(rl.KEY_RIGHT_ALT);
    return .{
        .toggle_fullscreen = rl.IsKeyPressed(rl.KEY_F11) or
            (alt_held and (rl.IsKeyPressed(rl.KEY_ENTER) or rl.IsKeyPressed(rl.KEY_KP_ENTER))),
        .toggle_perf = rl.IsKeyPressed(rl.KEY_F3),
        .reload_shaders = rl.IsKeyPressed(rl.KEY_F5),
    };
}

/// Combine the frame pointer with the primary mouse button state.
pub fn pollUiInput(nav: NavInput, mouse: clay.Vector2, text: ui_input.TextFrame) ui_input.UiInput {
    return .{
        .text = text,
        .mouse_pos = mouse,
        .mouse_pressed = rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_LEFT),
        .mouse_down = rl.IsMouseButtonDown(rl.MOUSE_BUTTON_LEFT),
        .mouse_released = rl.IsMouseButtonReleased(rl.MOUSE_BUTTON_LEFT),
        .right_pressed = rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_RIGHT),
        .wheel_y = rl.GetMouseWheelMove(),
        .nav = nav,
    };
}

pub const Characters = struct {
    player: TextInput = .{},
    ui: ui_input.TextFrame = .{},

    fn push(self: *Characters, player: bool, ch: c_int) void {
        if (player) {
            if (ch < 128 and self.player.chars_len < self.player.chars_buf.len) {
                self.player.chars_buf[self.player.chars_len] = @intCast(ch);
                self.player.chars_len += 1;
            }
        } else if (ch <= 0x10ffff) self.ui.append(@intCast(ch));
    }
};

/// Drain Raylib once, even on frames without a focused consumer.
pub fn pollCharacters(player: bool) Characters {
    var out: Characters = .{};
    if (player) {
        out.player.backspace = rl.IsKeyPressed(rl.KEY_BACKSPACE);
        out.player.submit = isEnterPressed();
    } else {
        out.ui = .{ .left = navKey(rl.KEY_LEFT), .right = navKey(rl.KEY_RIGHT), .home = navKey(rl.KEY_HOME), .end = navKey(rl.KEY_END), .backspace = navKey(rl.KEY_BACKSPACE), .delete = navKey(rl.KEY_DELETE), .enter = isEnterPressed(), .escape = rl.IsKeyPressed(rl.KEY_ESCAPE) };
    }
    while (true) {
        const ch = rl.GetCharPressed();
        if (ch <= 0) break;
        out.push(player, ch);
    }
    return out;
}

test "character queue routes ASCII player names separately and never splits scalars" {
    var frame: Characters = .{};
    frame.push(true, 'A');
    frame.push(true, 'é');
    try std.testing.expectEqualStrings("A", frame.player.chars());
    try std.testing.expectEqual(0, frame.ui.len);
    for (0..127) |_| frame.push(false, 'x');
    frame.push(false, 'é');
    try std.testing.expectEqual(127, frame.ui.len);
    try std.testing.expectEqualStrings("A", frame.player.chars());
}

/// Polls whether Enter / KP-Enter was pressed (used to submit text input).
pub fn isEnterPressed() bool {
    return rl.IsKeyPressed(rl.KEY_ENTER) or rl.IsKeyPressed(rl.KEY_KP_ENTER);
}

/// Polls Raylib mouse, wheel, modifier, and shortcut state into platform-agnostic `EditorInput`.
pub fn pollEditorInput(mouse: clay.Vector2) EditorInput {
    var out = mapEditorKeys(struct {
        fn down(key: c_int) bool {
            return rl.IsKeyDown(key);
        }
        fn pressed(key: c_int) bool {
            return rl.IsKeyPressed(key);
        }
    });
    out.mouse_pos = mouse;
    out.left_down = rl.IsMouseButtonDown(rl.MOUSE_BUTTON_LEFT);
    out.left_pressed = rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_LEFT);
    out.left_released = rl.IsMouseButtonReleased(rl.MOUSE_BUTTON_LEFT);
    out.right_down = rl.IsMouseButtonDown(rl.MOUSE_BUTTON_RIGHT);
    out.right_pressed = rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_RIGHT);
    out.right_released = rl.IsMouseButtonReleased(rl.MOUSE_BUTTON_RIGHT);
    out.middle_down = rl.IsMouseButtonDown(rl.MOUSE_BUTTON_MIDDLE);
    out.middle_pressed = rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_MIDDLE);
    out.middle_released = rl.IsMouseButtonReleased(rl.MOUSE_BUTTON_MIDDLE);
    out.wheel_y = rl.GetMouseWheelMove();
    return out;
}

/// Maps editor modifiers and shortcut chords from any keyboard exposing `down(key)` and
/// `pressed(key)`, so chord disambiguation is testable without a window.
fn mapEditorKeys(keyboard: anytype) EditorInput {
    const shift = keyboard.down(rl.KEY_LEFT_SHIFT) or keyboard.down(rl.KEY_RIGHT_SHIFT);
    const ctrl = keyboard.down(rl.KEY_LEFT_CONTROL) or keyboard.down(rl.KEY_RIGHT_CONTROL);
    const alt = keyboard.down(rl.KEY_LEFT_ALT) or keyboard.down(rl.KEY_RIGHT_ALT);
    // Chords match their exact modifiers so none of them also triggers a bare key.
    const ctrl_only = ctrl and !shift and !alt;
    const bare = !ctrl and !shift and !alt;

    const b_pressed = keyboard.pressed(rl.KEY_B);
    const x_pressed = keyboard.pressed(rl.KEY_X);
    const v_pressed = keyboard.pressed(rl.KEY_V);
    const z_pressed = keyboard.pressed(rl.KEY_Z);
    const y_pressed = keyboard.pressed(rl.KEY_Y);

    var palette_digit: ?u8 = null;
    if (!ctrl and !alt) {
        for (1..10) |digit| {
            if (keyboard.pressed(rl.KEY_ZERO + @as(c_int, @intCast(digit)))) {
                palette_digit = @intCast(digit);
                break;
            }
        }
    }

    return .{
        .shift_down = shift,
        .ctrl_down = ctrl,
        .alt_down = alt,
        .space_down = keyboard.down(rl.KEY_SPACE),

        .key_rename = bare and keyboard.pressed(rl.KEY_F2),
        .key_escape = keyboard.pressed(rl.KEY_ESCAPE),
        .key_delete = bare and (keyboard.pressed(rl.KEY_DELETE) or keyboard.pressed(rl.KEY_BACKSPACE)),
        .key_undo = ctrl_only and z_pressed,
        .key_redo = (ctrl and shift and !alt and z_pressed) or (ctrl_only and y_pressed),
        .key_duplicate = ctrl_only and keyboard.pressed(rl.KEY_D),
        .key_save = ctrl_only and keyboard.pressed(rl.KEY_S),
        .key_select_all = ctrl_only and keyboard.pressed(rl.KEY_A),
        .key_copy = ctrl_only and keyboard.pressed(rl.KEY_C),
        .key_cut = ctrl_only and x_pressed,
        .key_paste = ctrl_only and v_pressed,
        .key_new_level = ctrl_only and keyboard.pressed(rl.KEY_N),
        .key_open_explorer = ctrl_only and keyboard.pressed(rl.KEY_O),
        .key_toggle_left_sidebar = ctrl_only and b_pressed,
        .key_toggle_right_sidebar = ctrl and alt and !shift and b_pressed,
        .key_reset_view = bare and (keyboard.pressed(rl.KEY_ZERO) or keyboard.pressed(rl.KEY_F)),
        .key_toggle_grid = bare and keyboard.pressed(rl.KEY_G),
        .key_toggle_snap = bare and x_pressed,
        .key_select_tool = bare and v_pressed,
        .key_toggle_playtest = bare and keyboard.pressed(rl.KEY_TAB),
        .key_replay = bare and keyboard.pressed(rl.KEY_R),
        .palette_digit = palette_digit,
        .nudge = .{
            .x = pressedAxis(keyboard, rl.KEY_LEFT, rl.KEY_RIGHT),
            .y = pressedAxis(keyboard, rl.KEY_UP, rl.KEY_DOWN),
        },
    };
}

fn pressedAxis(keyboard: anytype, negative: c_int, positive: c_int) f32 {
    const neg: f32 = if (keyboard.pressed(negative)) 1.0 else 0.0;
    const pos: f32 = if (keyboard.pressed(positive)) 1.0 else 0.0;
    return pos - neg;
}

fn navKey(key: c_int) bool {
    return rl.IsKeyPressed(key) or rl.IsKeyPressedRepeat(key);
}

pub fn isBindableKey(key: c_int) bool {
    return key != rl.KEY_NULL and key > 0;
}

pub fn formatKeyName(key: c_int) []const u8 {
    return switch (key) {
        rl.KEY_A => "A",
        rl.KEY_B => "B",
        rl.KEY_C => "C",
        rl.KEY_D => "D",
        rl.KEY_E => "E",
        rl.KEY_F => "F",
        rl.KEY_G => "G",
        rl.KEY_H => "H",
        rl.KEY_I => "I",
        rl.KEY_J => "J",
        rl.KEY_K => "K",
        rl.KEY_L => "L",
        rl.KEY_M => "M",
        rl.KEY_N => "N",
        rl.KEY_O => "O",
        rl.KEY_P => "P",
        rl.KEY_Q => "Q",
        rl.KEY_R => "R",
        rl.KEY_S => "S",
        rl.KEY_T => "T",
        rl.KEY_U => "U",
        rl.KEY_V => "V",
        rl.KEY_W => "W",
        rl.KEY_X => "X",
        rl.KEY_Y => "Y",
        rl.KEY_Z => "Z",
        rl.KEY_ZERO => "0",
        rl.KEY_ONE => "1",
        rl.KEY_TWO => "2",
        rl.KEY_THREE => "3",
        rl.KEY_FOUR => "4",
        rl.KEY_FIVE => "5",
        rl.KEY_SIX => "6",
        rl.KEY_SEVEN => "7",
        rl.KEY_EIGHT => "8",
        rl.KEY_NINE => "9",
        rl.KEY_SPACE => "SPACE",
        rl.KEY_ENTER, rl.KEY_KP_ENTER => "ENTER",
        rl.KEY_ESCAPE => "ESC",
        rl.KEY_TAB => "TAB",
        rl.KEY_BACKSPACE => "BKSP",
        rl.KEY_UP => "UP",
        rl.KEY_DOWN => "DOWN",
        rl.KEY_LEFT => "LEFT",
        rl.KEY_RIGHT => "RIGHT",
        rl.KEY_LEFT_SHIFT => "L-SHIFT",
        rl.KEY_RIGHT_SHIFT => "R-SHIFT",
        rl.KEY_LEFT_CONTROL => "L-CTRL",
        rl.KEY_RIGHT_CONTROL => "R-CTRL",
        rl.KEY_LEFT_ALT => "L-ALT",
        rl.KEY_RIGHT_ALT => "R-ALT",
        rl.KEY_COMMA => ",",
        rl.KEY_PERIOD => ".",
        rl.KEY_SLASH => "/",
        rl.KEY_SEMICOLON => ";",
        rl.KEY_APOSTROPHE => "'",
        rl.KEY_LEFT_BRACKET => "[",
        rl.KEY_RIGHT_BRACKET => "]",
        rl.KEY_MINUS => "-",
        rl.KEY_EQUAL => "=",
        rl.KEY_F1 => "F1",
        rl.KEY_F2 => "F2",
        rl.KEY_F3 => "F3",
        rl.KEY_F4 => "F4",
        rl.KEY_F5 => "F5",
        rl.KEY_F6 => "F6",
        rl.KEY_F7 => "F7",
        rl.KEY_F8 => "F8",
        rl.KEY_F9 => "F9",
        rl.KEY_F10 => "F10",
        rl.KEY_F11 => "F11",
        rl.KEY_F12 => "F12",
        else => "KEY",
    };
}

// ====================================================================
// TESTS
// ====================================================================

const testing = std.testing;

test "KeyBindings - defaults match A/D angle, Q/E power, Space fire, R abort" {
    const kb = KeyBindings.defaults();
    try testing.expectEqual(@as(c_int, rl.KEY_A), kb.get(.aim_ccw));
    try testing.expectEqual(@as(c_int, rl.KEY_D), kb.get(.aim_cw));
    try testing.expectEqual(@as(c_int, rl.KEY_Q), kb.get(.power_down));
    try testing.expectEqual(@as(c_int, rl.KEY_E), kb.get(.power_up));
    try testing.expectEqual(@as(c_int, rl.KEY_SPACE), kb.get(.fire));
    try testing.expectEqual(@as(c_int, rl.KEY_R), kb.get(.abort_shot));

    const names = kb.keyNames();
    const default_names = ActionKeyNames.defaults();
    for (GameAction.all) |action| {
        try testing.expectEqualStrings(default_names.keyName(action), names.keyName(action));
    }
}

test "KeyBindings - rebind swaps conflicts cleanly and reset restores defaults" {
    var kb = KeyBindings.defaults();

    try testing.expect(!kb.rebind(.aim_ccw, rl.KEY_NULL));
    try testing.expectEqual(@as(c_int, rl.KEY_A), kb.get(.aim_ccw));

    try testing.expect(kb.rebind(.aim_ccw, rl.KEY_UP));
    try testing.expectEqual(@as(c_int, rl.KEY_UP), kb.get(.aim_ccw));

    try testing.expect(kb.rebind(.power_up, rl.KEY_Q));
    try testing.expectEqual(@as(c_int, rl.KEY_Q), kb.get(.power_up));
    try testing.expectEqual(@as(c_int, rl.KEY_E), kb.get(.power_down));

    kb.resetDefaults();
    try testing.expectEqual(@as(c_int, rl.KEY_A), kb.get(.aim_ccw));
    try testing.expectEqual(@as(c_int, rl.KEY_Q), kb.get(.power_down));
    try testing.expectEqual(@as(c_int, rl.KEY_E), kb.get(.power_up));
}

/// Keyboard with up to two held modifiers and one key pressed this frame.
const FakeKeyboard = struct {
    held: c_int = 0,
    held2: c_int = 0,
    key: c_int = 0,

    fn down(self: FakeKeyboard, key: c_int) bool {
        return key == self.held or key == self.held2 or key == self.key;
    }
    fn pressed(self: FakeKeyboard, key: c_int) bool {
        return key == self.key;
    }
};

test "editor key mapping separates chords from plain tools, digits and arrows" {
    const ctrl = rl.KEY_LEFT_CONTROL;

    const cut = mapEditorKeys(FakeKeyboard{ .held = ctrl, .key = rl.KEY_X });
    try testing.expect(cut.key_cut and !cut.key_toggle_snap);
    const snap = mapEditorKeys(FakeKeyboard{ .key = rl.KEY_X });
    try testing.expect(snap.key_toggle_snap and !snap.key_cut);

    const paste = mapEditorKeys(FakeKeyboard{ .held = ctrl, .key = rl.KEY_V });
    try testing.expect(paste.key_paste and !paste.key_select_tool);
    const select = mapEditorKeys(FakeKeyboard{ .key = rl.KEY_V });
    try testing.expect(select.key_select_tool and !select.key_paste);

    try testing.expect(mapEditorKeys(FakeKeyboard{ .held = ctrl, .key = rl.KEY_A }).key_select_all);
    try testing.expect(mapEditorKeys(FakeKeyboard{ .held = ctrl, .key = rl.KEY_C }).key_copy);
    try testing.expect(mapEditorKeys(FakeKeyboard{ .held = ctrl, .key = rl.KEY_D }).key_duplicate);
    try testing.expect(mapEditorKeys(FakeKeyboard{ .key = rl.KEY_DELETE }).key_delete);
    try testing.expect(!mapEditorKeys(FakeKeyboard{ .key = rl.KEY_A }).key_select_all);

    try testing.expectEqual(@as(?u8, 1), mapEditorKeys(FakeKeyboard{ .key = rl.KEY_ONE }).palette_digit);
    try testing.expectEqual(@as(?u8, 9), mapEditorKeys(FakeKeyboard{ .key = rl.KEY_NINE }).palette_digit);
    try testing.expectEqual(@as(?u8, null), mapEditorKeys(FakeKeyboard{ .held = ctrl, .key = rl.KEY_ONE }).palette_digit);
    const zero = mapEditorKeys(FakeKeyboard{ .key = rl.KEY_ZERO });
    try testing.expect(zero.key_reset_view and zero.palette_digit == null);

    const nudge = mapEditorKeys(FakeKeyboard{ .held = rl.KEY_LEFT_ALT, .key = rl.KEY_UP });
    try testing.expect(nudge.alt_down);
    try testing.expectEqual(@as(f32, -1.0), nudge.nudge.y);
    try testing.expectEqual(@as(f32, 0.0), nudge.nudge.x);
}

test "workspace chords require their exact modifiers" {
    const ctrl = rl.KEY_LEFT_CONTROL;
    const alt = rl.KEY_LEFT_ALT;
    const shift = rl.KEY_LEFT_SHIFT;

    const left = mapEditorKeys(FakeKeyboard{ .held = ctrl, .key = rl.KEY_B });
    try testing.expect(left.key_toggle_left_sidebar and !left.key_toggle_right_sidebar);
    const right = mapEditorKeys(FakeKeyboard{ .held = ctrl, .held2 = alt, .key = rl.KEY_B });
    try testing.expect(right.key_toggle_right_sidebar and !right.key_toggle_left_sidebar);
    const neither = mapEditorKeys(FakeKeyboard{ .key = rl.KEY_B });
    try testing.expect(!neither.key_toggle_left_sidebar and !neither.key_toggle_right_sidebar);

    try testing.expect(mapEditorKeys(FakeKeyboard{ .held = ctrl, .key = rl.KEY_N }).key_new_level);
    try testing.expect(mapEditorKeys(FakeKeyboard{ .held = ctrl, .key = rl.KEY_O }).key_open_explorer);
    try testing.expect(mapEditorKeys(FakeKeyboard{ .held = ctrl, .key = rl.KEY_S }).key_save);
    try testing.expect(mapEditorKeys(FakeKeyboard{ .held = ctrl, .key = rl.KEY_Y }).key_redo);
    try testing.expect(!mapEditorKeys(FakeKeyboard{ .key = rl.KEY_N }).key_new_level);

    // Ctrl+Shift+Z stays a redo alias and never undoes.
    const redo = mapEditorKeys(FakeKeyboard{ .held = ctrl, .held2 = shift, .key = rl.KEY_Z });
    try testing.expect(redo.key_redo and !redo.key_undo);
    const undo = mapEditorKeys(FakeKeyboard{ .held = ctrl, .key = rl.KEY_Z });
    try testing.expect(undo.key_undo and !undo.key_redo);

    // Extra modifiers fall through to nothing, and window switching never playtests.
    const extra = mapEditorKeys(FakeKeyboard{ .held = ctrl, .held2 = alt, .key = rl.KEY_X });
    try testing.expect(!extra.key_cut and !extra.key_toggle_snap);
    try testing.expect(!mapEditorKeys(FakeKeyboard{ .held = alt, .key = rl.KEY_TAB }).key_toggle_playtest);
    try testing.expect(mapEditorKeys(FakeKeyboard{ .key = rl.KEY_TAB }).playtestAction() == .exit);
    try testing.expect(mapEditorKeys(FakeKeyboard{ .key = rl.KEY_R }).playtestAction() == .replay);
    try testing.expect(mapEditorKeys(FakeKeyboard{ .held = ctrl, .key = rl.KEY_R }).playtestAction() == .none);
}
