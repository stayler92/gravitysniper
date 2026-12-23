//! Binary assets embedded into the Gravity Sniper executable.
//! Open Sans is licensed under Apache-2.0 (see `fonts/LICENSE.txt`).

pub const open_sans_regular = @embedFile("fonts/OpenSans-Regular.ttf");
pub const open_sans_semibold = @embedFile("fonts/OpenSans-Semibold.ttf");
pub const black_hole_fs: [:0]const u8 = @embedFile("shaders/black_hole.fs");
pub const starfield_fs: [:0]const u8 = @embedFile("shaders/starfield.fs");
pub const gravity_lens_fs: [:0]const u8 = @embedFile("shaders/gravity_lens.fs");
pub const bloom_extract_fs: [:0]const u8 = @embedFile("shaders/bloom_extract.fs");
pub const bloom_blur_fs: [:0]const u8 = @embedFile("shaders/bloom_blur.fs");
pub const present_fs: [:0]const u8 = @embedFile("shaders/present.fs");
