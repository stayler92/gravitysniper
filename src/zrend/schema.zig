const std = @import("std");
const types = @import("types.zig");
const clip_mod = @import("clip.zig");
const font_mod = @import("font.zig");
const backend_mod = @import("backend.zig");

pub const TextureHandle = types.TextureHandle;
pub const TargetHandle = types.TargetHandle;
pub const ShaderHandle = types.ShaderHandle;
pub const ClipDesc = clip_mod.ClipDesc;
pub const FontAtlas = font_mod.FontAtlas;
pub const TextureDesc = backend_mod.TextureDesc;
pub const TextureFilter = backend_mod.TextureFilter;
pub const TargetDesc = backend_mod.TargetDesc;
pub const ShaderSource = backend_mod.ShaderSource;

pub const AtlasDesc = struct {
    filter: TextureFilter = .linear,
};

pub const FontDesc = struct {
    owns_texture: bool = true,
};

fn getFieldNames(comptime container: anytype) []const [:0]const u8 {
    const T = @TypeOf(container);
    const info = @typeInfo(T);
    if (info != .@"struct") {
        @compileError("zrend.Schema: section must be a struct literal, got " ++ @typeName(T));
    }
    return info.@"struct".field_names;
}

fn makeEnum(comptime names: []const [:0]const u8) type {
    if (names.len == 0) {
        return @Enum(u0, .exhaustive, &.{}, &.{});
    }
    const TagInt = std.math.IntFittingRange(0, names.len - 1);
    var values: [names.len]TagInt = undefined;
    for (0..names.len) |i| {
        values[i] = @intCast(i);
    }
    const const_values = values;
    return @Enum(TagInt, .exhaustive, names, &const_values);
}

fn makeTargetEnum(comptime offscreen_names: []const [:0]const u8) type {
    var names: [offscreen_names.len + 1][:0]const u8 = undefined;
    names[0] = "swapchain";
    for (offscreen_names, 0..) |name, i| {
        if (std.mem.eql(u8, name, "swapchain")) {
            @compileError("zrend.Schema: 'swapchain' is a reserved target name and is always implicitly present");
        }
        names[i + 1] = name;
    }
    const const_names = names;
    return makeEnum(&const_names);
}

fn makeUniformStructMap(comptime names: []const [:0]const u8, comptime ValType: type) type {
    if (names.len == 0) return struct {};
    const types_arr: [names.len]type = @splat(ValType);
    const attrs_arr: [names.len]std.builtin.Type.Struct.FieldAttributes = @splat(.{});
    return @Struct(.auto, null, names, &types_arr, &attrs_arr);
}

fn enumTagName(comptime val: anytype) []const u8 {
    const T = @TypeOf(val);
    return switch (@typeInfo(T)) {
        .enum_literal, .@"enum" => @tagName(val),
        else => @compileError("zrend.Schema: expected an enum literal (e.g. `.atlas_name`), got " ++ @typeName(T)),
    };
}

fn findNameIndex(comptime names: []const [:0]const u8, comptime needle: []const u8) ?usize {
    for (names, 0..) |n, i| {
        if (std.mem.eql(u8, n, needle)) return i;
    }
    return null;
}

/// Declarative compile-time render schema generating strongly typed resource IDs,
/// validating cross-references (e.g., clip -> atlas) and shader uniform structs,
/// and synthesizing total `Resources.init` / `Resources.deinit` lifecycle management.
pub fn Schema(comptime desc: anytype) type {
    const desc_type = @TypeOf(desc);
    if (@typeInfo(desc_type) != .@"struct") {
        @compileError("zrend.Schema expects a struct literal description");
    }

    const targets_spec = if (@hasField(desc_type, "targets")) desc.targets else .{};
    const atlases_spec = if (@hasField(desc_type, "atlases")) desc.atlases else .{};
    const fonts_spec = if (@hasField(desc_type, "fonts")) desc.fonts else .{};
    const clips_spec = if (@hasField(desc_type, "clips")) desc.clips else .{};
    const shaders_spec = if (@hasField(desc_type, "shaders")) desc.shaders else .{};

    const t_names = getFieldNames(targets_spec);
    const a_names = getFieldNames(atlases_spec);
    const f_names = getFieldNames(fonts_spec);
    const c_names = getFieldNames(clips_spec);
    const s_names = getFieldNames(shaders_spec);

    // Comptime-validate targets
    inline for (t_names) |tname| {
        const td: TargetDesc = @field(targets_spec, tname);
        if (td.sizing == .custom and (td.width == 0 or td.height == 0)) {
            @compileError("zrend.Schema: custom target '" ++ tname ++ "' must declare non-zero width and height");
        }
    }

    // Comptime-validate atlases
    inline for (a_names) |aname| {
        const ad: AtlasDesc = @field(atlases_spec, aname);
        _ = ad;
    }

    // Comptime-validate fonts
    inline for (f_names) |fname| {
        const fd: FontDesc = @field(fonts_spec, fname);
        _ = fd;
    }

    // Comptime-validate clips & clip -> atlas cross-references
    inline for (c_names) |cname| {
        const cspec = @field(clips_spec, cname);
        const CSpecType = @TypeOf(cspec);
        if (!@hasField(CSpecType, "atlas") or !@hasField(CSpecType, "desc")) {
            @compileError("zrend.Schema: clip '" ++ cname ++ "' must define `.atlas` and `.desc` fields");
        }
        const atlas_name = enumTagName(cspec.atlas);
        if (findNameIndex(a_names, atlas_name) == null) {
            @compileError("zrend.Schema: clip '" ++ cname ++ "' references unknown atlas '." ++ atlas_name ++ "'");
        }
        const cd: ClipDesc = cspec.desc;
        cd.validateComptime();
    }

    // Comptime-validate shaders & Uniforms struct fields
    inline for (s_names) |sname| {
        const sspec = @field(shaders_spec, sname);
        const SSpecType = @TypeOf(sspec);
        if (!@hasField(SSpecType, "Uniforms")) {
            @compileError("zrend.Schema: shader '" ++ sname ++ "' must declare `.Uniforms = SomeStruct`");
        }
        backend_mod.validateUniformStruct(sspec.Uniforms);
    }

    const GenTargetId = makeTargetEnum(t_names);
    const GenAtlasId = makeEnum(a_names);
    const GenFontId = makeEnum(f_names);
    const GenClipId = makeEnum(c_names);
    const GenShaderId = makeEnum(s_names);

    return struct {
        pub const is_zrend_schema = true;

        pub const TargetId = GenTargetId;
        pub const AtlasId = GenAtlasId;
        pub const FontId = GenFontId;
        pub const ClipId = GenClipId;
        pub const ShaderId = GenShaderId;

        pub const offscreen_target_names = t_names;
        pub const atlas_names = a_names;
        pub const font_names = f_names;
        pub const clip_names = c_names;
        pub const shader_names = s_names;

        pub const offscreen_target_count: usize = t_names.len;
        pub const atlas_count: usize = a_names.len;
        pub const font_count: usize = f_names.len;
        pub const clip_count: usize = c_names.len;
        pub const shader_count: usize = s_names.len;

        pub const AtlasesInit = makeUniformStructMap(a_names, TextureDesc);
        pub const FontsInit = makeUniformStructMap(f_names, FontAtlas);
        pub const ShadersInit = makeUniformStructMap(s_names, ShaderSource);

        pub const InitDesc = blk: {
            const default_w: u32 = 1280;
            const default_h: u32 = 720;
            const empty_a: AtlasesInit = if (a_names.len == 0) .{} else undefined;
            const empty_f: FontsInit = if (f_names.len == 0) .{} else undefined;
            const empty_s: ShadersInit = if (s_names.len == 0) .{} else undefined;

            const fnames = [_][:0]const u8{ "initial_width", "initial_height", "atlases", "fonts", "shaders" };
            const ftypes = [_]type{ u32, u32, AtlasesInit, FontsInit, ShadersInit };
            const fattrs = [_]std.builtin.Type.Struct.FieldAttributes{
                .{ .default_value_ptr = @ptrCast(&default_w) },
                .{ .default_value_ptr = @ptrCast(&default_h) },
                .{ .default_value_ptr = if (a_names.len == 0) @ptrCast(&empty_a) else null },
                .{ .default_value_ptr = if (f_names.len == 0) @ptrCast(&empty_f) else null },
                .{ .default_value_ptr = if (s_names.len == 0) @ptrCast(&empty_s) else null },
            };
            break :blk @Struct(.auto, null, &fnames, &ftypes, &fattrs);
        };

        pub fn targetDesc(comptime id: TargetId) TargetDesc {
            if (id == .swapchain) {
                @compileError("zrend.Schema.targetDesc: .swapchain has no offscreen TargetDesc");
            }
            return @field(targets_spec, @tagName(id));
        }

        pub fn atlasDesc(comptime id: AtlasId) AtlasDesc {
            return @field(atlases_spec, @tagName(id));
        }

        pub fn fontDesc(comptime id: FontId) FontDesc {
            return @field(fonts_spec, @tagName(id));
        }

        pub fn clipDesc(comptime id: ClipId) ClipDesc {
            return @field(clips_spec, @tagName(id)).desc;
        }

        pub fn clipAtlas(comptime id: ClipId) AtlasId {
            const atlas_name = comptime enumTagName(@field(clips_spec, @tagName(id)).atlas);
            return @field(AtlasId, atlas_name);
        }

        pub fn getClipDesc(id: ClipId) ClipDesc {
            if (clip_count == 0) unreachable;
            inline for (c_names) |cname| {
                if (id == @field(ClipId, cname)) {
                    return @field(clips_spec, cname).desc;
                }
            }
            unreachable;
        }

        pub fn getClipAtlas(id: ClipId) AtlasId {
            if (clip_count == 0) unreachable;
            inline for (c_names) |cname| {
                if (id == @field(ClipId, cname)) {
                    return clipAtlas(@field(ClipId, cname));
                }
            }
            unreachable;
        }

        pub fn ShaderUniforms(comptime id: ShaderId) type {
            return @field(shaders_spec, @tagName(id)).Uniforms;
        }

        pub fn offscreenTargetIndex(id: TargetId) usize {
            std.debug.assert(id != .swapchain);
            return @backingInt(id) - 1;
        }

        /// Owns all GPU handles and font atlases declared by this schema with total init/deinit.
        pub const Resources = struct {
            targets: [offscreen_target_count]TargetHandle = @splat(.invalid),
            target_sizes: [offscreen_target_count][2]u32 = @splat(.{ 0, 0 }),
            atlases: [atlas_count]TextureHandle = @splat(.invalid),
            fonts: [font_count]FontAtlas = @splat(FontAtlas{}),
            shaders: [shader_count]ShaderHandle = @splat(.invalid),

            pub fn init(allocator: std.mem.Allocator, backend: anytype, init_desc: InitDesc) !Resources {
                var self: Resources = .{};
                errdefer self.deinit(allocator, backend);

                // 1. Offscreen render targets
                inline for (t_names, 0..) |tname, i| {
                    const td: TargetDesc = @field(targets_spec, tname);
                    const w = switch (td.sizing) {
                        .viewport => @max(init_desc.initial_width, 1),
                        .custom => td.width,
                        .dynamic => if (td.width > 0) td.width else @max(init_desc.initial_width, 1),
                    };
                    const h = switch (td.sizing) {
                        .viewport => @max(init_desc.initial_height, 1),
                        .custom => td.height,
                        .dynamic => if (td.height > 0) td.height else @max(init_desc.initial_height, 1),
                    };
                    self.targets[i] = try backend.createTarget(td, w, h);
                    self.target_sizes[i] = .{ w, h };
                }

                // 2. Texture atlases
                inline for (a_names, 0..) |aname, i| {
                    var tex_desc: TextureDesc = @field(init_desc.atlases, aname);
                    const ad: AtlasDesc = @field(atlases_spec, aname);
                    tex_desc.filter = ad.filter;
                    self.atlases[i] = try backend.createTexture(tex_desc);
                }

                // 3. Fonts
                inline for (f_names, 0..) |fname, i| {
                    self.fonts[i] = @field(init_desc.fonts, fname);
                }

                // 4. Shaders
                inline for (s_names, 0..) |sname, i| {
                    const src: ShaderSource = @field(init_desc.shaders, sname);
                    self.shaders[i] = try backend.createShader(src);
                }

                return self;
            }

            pub fn deinit(self: *Resources, allocator: std.mem.Allocator, backend: anytype) void {
                for (&self.shaders) |*sh| {
                    if (sh.isValid()) {
                        backend.destroyShader(sh.*);
                        sh.* = .invalid;
                    }
                }
                inline for (f_names, 0..) |fname, i| {
                    const fd: FontDesc = @field(fonts_spec, fname);
                    if (fd.owns_texture and self.fonts[i].texture.isValid()) {
                        backend.destroyTexture(self.fonts[i].texture);
                        self.fonts[i].texture = .invalid;
                    }
                    self.fonts[i].deinit(allocator);
                }
                for (&self.atlases) |*tex| {
                    if (tex.isValid()) {
                        backend.destroyTexture(tex.*);
                        tex.* = .invalid;
                    }
                }
                for (&self.targets) |*t| {
                    if (t.isValid()) {
                        backend.destroyTarget(t.*);
                        t.* = .invalid;
                    }
                }
            }

            /// Resize all `.viewport`-sized offscreen targets when frame dimensions change.
            pub fn resizeViewportTargets(self: *Resources, backend: anytype, width: u32, height: u32) !void {
                const w = @max(width, 1);
                const h = @max(height, 1);
                inline for (t_names, 0..) |tname, i| {
                    const td: TargetDesc = @field(targets_spec, tname);
                    if (td.sizing == .viewport) {
                        if (self.target_sizes[i][0] != w or self.target_sizes[i][1] != h) {
                            try backend.resizeTarget(self.targets[i], w, h);
                            self.target_sizes[i] = .{ w, h };
                        }
                    }
                }
            }

            /// Explicitly resizes a `.dynamic` offscreen target at runtime.
            /// Performs no GPU work when the target already matches `(width, height)`.
            pub fn resizeTarget(
                self: *Resources,
                backend: anytype,
                comptime id: TargetId,
                width: u32,
                height: u32,
            ) !void {
                if (comptime id == .swapchain) {
                    @compileError("zrend.Schema.Resources.resizeTarget: cannot resize .swapchain");
                }
                const td = comptime targetDesc(id);
                if (comptime td.sizing != .dynamic) {
                    @compileError("zrend.Schema.Resources.resizeTarget: target '." ++ @tagName(id) ++ "' must declare `.sizing = .dynamic`");
                }
                const w = @max(width, 1);
                const h = @max(height, 1);
                const idx = comptime offscreenTargetIndex(id);
                if (self.target_sizes[idx][0] == w and self.target_sizes[idx][1] == h) return;
                try backend.resizeTarget(self.targets[idx], w, h);
                self.target_sizes[idx] = .{ w, h };
            }

            pub fn targetSize(self: *const Resources, comptime id: TargetId) [2]u32 {
                if (comptime id == .swapchain) {
                    @compileError("zrend.Schema.Resources.targetSize: .swapchain has no fixed offscreen target size");
                }
                return self.target_sizes[comptime offscreenTargetIndex(id)];
            }

            pub fn target(self: *const Resources, id: TargetId) ?TargetHandle {
                if (id == .swapchain) return null;
                return self.targets[offscreenTargetIndex(id)];
            }

            pub fn atlas(self: *const Resources, id: AtlasId) TextureHandle {
                if (atlas_count == 0) unreachable;
                return self.atlases[@backingInt(id)];
            }

            pub fn font(self: *const Resources, id: FontId) *const FontAtlas {
                if (font_count == 0) unreachable;
                return &self.fonts[@backingInt(id)];
            }

            pub fn shader(self: *const Resources, id: ShaderId) ShaderHandle {
                if (shader_count == 0) unreachable;
                return self.shaders[@backingInt(id)];
            }

            /// Atomically recompiles schema shader `id` from `src`. Compiles the replacement
            /// before touching existing state; only destroys and swaps on success so compile
            /// failures keep the previously active shader intact.
            pub fn reloadShader(
                self: *Resources,
                backend: anytype,
                comptime id: ShaderId,
                src: ShaderSource,
            ) !void {
                if (comptime shader_count == 0) {
                    @compileError("zrend.Schema.Resources.reloadShader: schema declares no shaders");
                }
                const new_handle = try backend.createShader(src);
                const idx = @backingInt(id);
                const old_handle = self.shaders[idx];
                self.shaders[idx] = new_handle;
                if (old_handle.isValid()) {
                    backend.destroyShader(old_handle);
                }
            }
        };
    };
}

test "Schema generates strongly typed IDs and manages full resource lifecycle on NullBackend" {
    const NullBackend = @import("null_backend.zig").NullBackend;
    const allocator = std.testing.allocator;

    const TestUniforms = struct {
        u_time: f32,
        u_strength: f32,
    };

    const TestSchema = Schema(.{
        .targets = .{
            .scene = TargetDesc{ .sizing = .viewport },
            .mini = TargetDesc{ .sizing = .custom, .width = 256, .height = 128 },
        },
        .atlases = .{
            .sprites = AtlasDesc{ .filter = .nearest },
        },
        .fonts = .{
            .ui = FontDesc{ .owns_texture = true },
        },
        .clips = .{
            .boom = .{
                .atlas = .sprites,
                .desc = ClipDesc{
                    .layout = .{ .grid = .{ .cols = 4, .rows = 1, .frame_count = 4 } },
                    .fps = 16.0,
                    .loop = .once,
                },
            },
        },
        .shaders = .{
            .warp = .{ .Uniforms = TestUniforms },
        },
    });

    try std.testing.expectEqual(@as(usize, 2), TestSchema.offscreen_target_count);
    try std.testing.expectEqual(TestSchema.AtlasId.sprites, TestSchema.clipAtlas(.boom));
    try std.testing.expectEqual(TestUniforms, TestSchema.ShaderUniforms(.warp));

    var nb = NullBackend.init(allocator);
    defer nb.deinit();

    const font_tex = try nb.createTexture(.{ .width = 64, .height = 64, .pixels = &.{} });
    const font_atlas = try FontAtlas.initMonospace(allocator, font_tex, 16.0, 8.0);

    var res = try TestSchema.Resources.init(allocator, &nb, .{
        .initial_width = 800,
        .initial_height = 600,
        .atlases = .{
            .sprites = .{ .width = 32, .height = 32, .pixels = &.{} },
        },
        .fonts = .{
            .ui = font_atlas,
        },
        .shaders = .{
            .warp = .{},
        },
    });

    // 2 targets + 1 atlas + 1 font texture + 1 shader = 5 live resources
    try std.testing.expectEqual(@as(usize, 5), nb.liveResourceCount());
    try std.testing.expect(res.target(.swapchain) == null);
    try std.testing.expect(res.target(.scene) != null);
    try std.testing.expect(res.atlas(.sprites).isValid());
    try std.testing.expect(res.shader(.warp).isValid());

    // Viewport target resizes automatically, custom target stays fixed at 256x128
    try res.resizeViewportTargets(&nb, 1280, 720);
    try std.testing.expectEqual(@as([2]u32, .{ 1280, 720 }), nb.targetDimensions(res.target(.scene).?).?);
    try std.testing.expectEqual(@as([2]u32, .{ 256, 128 }), nb.targetDimensions(res.target(.mini).?).?);
    try std.testing.expectEqual(@as(u32, 1), nb.total_resizes);

    res.deinit(allocator, &nb);
    try std.testing.expect(!nb.hasLeaks());
}
