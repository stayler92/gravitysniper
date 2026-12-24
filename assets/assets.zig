//! Binary assets embedded into the Gravity Sniper executable.
//! Open Sans is licensed under Apache-2.0 (see `fonts/LICENSE.txt`).

pub fn bytes(comptime key: []const u8) [:0]const u8 {
    return @embedFile(key);
}
