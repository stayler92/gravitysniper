const std = @import("std");
const types = @import("types.zig");

pub const Color = types.Color;
pub const Rect = types.Rect;
pub const BlendMode = types.BlendMode;
pub const TextureHandle = types.TextureHandle;
pub const TargetHandle = types.TargetHandle;
pub const ShaderHandle = types.ShaderHandle;
pub const Vertex2D = types.Vertex2D;
pub const UniformValue = types.UniformValue;
pub const UniformBinding = types.UniformBinding;

/// Capabilities advertised by a `zrend` backend at compile time.
pub const BackendCapabilities = struct {
    render_targets: bool = false,
    shaders: bool = false,
    /// True for OpenGL-style backends whose offscreen render-target textures have
    /// origin at bottom-left (`v = 0` at bottom), so `ReadTarget.uv` flips vertically.
    target_origin_bottom_left: bool = false,
};

pub const PixelFormat = enum {
    rgba8,
};

pub const TextureFilter = enum {
    nearest,
    linear,
};

pub const TextureDesc = struct {
    width: u32,
    height: u32,
    pixels: []const u8,
    format: PixelFormat = .rgba8,
    filter: TextureFilter = .linear,
};

pub const TargetSizing = enum {
    /// Automatically resizes whenever the frame dimensions change.
    viewport,
    /// Fixed explicit dimensions (`width x height`).
    custom,
    /// Explicitly resized at runtime via `Pipeline.resizeTarget` / `Resources.resizeTarget`.
    /// Initializes to `width x height` when non-zero, otherwise `initial_width x initial_height`.
    dynamic,
};

pub const TargetDesc = struct {
    sizing: TargetSizing = .viewport,
    width: u32 = 0,
    height: u32 = 0,
    filter: TextureFilter = .linear,
};

pub const ShaderSource = struct {
    vertex_src: ?[:0]const u8 = null,
    fragment_src: ?[:0]const u8 = null,
};

pub const MAX_UNIFORM_ARRAY_LEN: usize = 32;

fn isScalarOrVecUniformType(comptime T: type) bool {
    return T == f32 or T == [2]f32 or T == [3]f32 or T == [4]f32 or T == i32 or T == TextureHandle;
}

fn isUniformArrayType(comptime T: type) bool {
    const info = @typeInfo(T);
    if (info != .array) return false;
    const arr = info.array;
    if (arr.len == 0 or arr.len > MAX_UNIFORM_ARRAY_LEN) return false;
    // Fixed-size arrays of scalars or vec2/vec3/vec4 (avoid treating [2]f32/[3]f32/[4]f32 as arrays).
    if (T == [2]f32 or T == [3]f32 or T == [4]f32) return false;
    return arr.child == f32 or
        arr.child == [2]f32 or
        arr.child == [3]f32 or
        arr.child == [4]f32 or
        arr.child == i32;
}

fn toUniformValue(comptime T: type, val: T) UniformValue {
    return switch (T) {
        f32 => .{ .float = val },
        [2]f32 => .{ .vec2 = val },
        [3]f32 => .{ .vec3 = val },
        [4]f32 => .{ .vec4 = val },
        i32 => .{ .int = val },
        TextureHandle => .{ .texture = val },
        else => unreachable,
    };
}

/// Comptime-checks that every field in a shader `Uniforms` struct maps cleanly to `UniformValue`
/// (including fixed-size arrays up to `MAX_UNIFORM_ARRAY_LEN` elements, emitted as `name[i]`).
pub fn validateUniformStruct(comptime T: type) void {
    const info = @typeInfo(T);
    if (info != .@"struct") {
        @compileError("zrend: shader Uniforms type must be a struct, got " ++ @typeName(T));
    }
    inline for (info.@"struct".field_names, info.@"struct".field_types) |fname, ftype| {
        if (comptime !isScalarOrVecUniformType(ftype) and !isUniformArrayType(ftype)) {
            @compileError("zrend: unsupported uniform field '" ++ fname ++ "' of type " ++ @typeName(ftype) ++
                " in " ++ @typeName(T) ++ " (supported: f32, [2]f32, [3]f32, [4]f32, i32, TextureHandle, or fixed arrays thereof)");
        }
    }
}

pub fn uniformFieldCount(comptime T: type) usize {
    validateUniformStruct(T);
    const s = @typeInfo(T).@"struct";
    comptime var total: usize = 0;
    inline for (s.field_types) |ftype| {
        if (comptime isUniformArrayType(ftype)) {
            total += @typeInfo(ftype).array.len;
        } else {
            total += 1;
        }
    }
    return total;
}

/// Encodes a typed Zig `Uniforms` struct into a stack-allocated slice of `UniformBinding`s.
/// Fixed-size array fields are flattened at comptime into indexed GLSL element names (`name[0]`, ...).
pub fn encodeUniforms(
    comptime T: type,
    uniforms: T,
    out: *[uniformFieldCount(T)]UniformBinding,
) []const UniformBinding {
    validateUniformStruct(T);
    const s = @typeInfo(T).@"struct";
    comptime var cursor: usize = 0;
    inline for (s.field_names, s.field_types) |fname, ftype| {
        const val = @field(uniforms, fname);
        if (comptime isUniformArrayType(ftype)) {
            const arr_info = @typeInfo(ftype).array;
            inline for (0..arr_info.len) |elem_idx| {
                const elem_name = std.fmt.comptimePrint("{s}[{d}]", .{ fname, elem_idx });
                out[cursor] = .{
                    .name = elem_name,
                    .value = toUniformValue(arr_info.child, val[elem_idx]),
                };
                cursor += 1;
            }
        } else {
            out[cursor] = .{
                .name = fname,
                .value = toUniformValue(ftype, val),
            };
            cursor += 1;
        }
    }
    return out[0..];
}

fn requireMethod(comptime Backend: type, comptime name: []const u8, comptime expected_params: usize) void {
    if (!@hasDecl(Backend, name)) {
        @compileError("zrend.verifyBackend(" ++ @typeName(Backend) ++ "): missing required declaration '" ++ name ++ "'");
    }
    const decl = @field(Backend, name);
    const info = @typeInfo(@TypeOf(decl));
    if (info != .@"fn") {
        @compileError("zrend.verifyBackend(" ++ @typeName(Backend) ++ "): '" ++ name ++ "' must be a function");
    }
    if (info.@"fn".param_types.len != expected_params) {
        @compileError("zrend.verifyBackend(" ++ @typeName(Backend) ++ "): '" ++ name ++ "' has wrong parameter count");
    }
}

/// Validates at compile time that `Backend` satisfies the minimal `zrend` GPU execution contract.
pub fn verifyBackend(comptime Backend: type) void {
    if (!@hasDecl(Backend, "capabilities")) {
        @compileError("zrend.verifyBackend(" ++ @typeName(Backend) ++ "): missing `pub const capabilities: zrend.BackendCapabilities`");
    }
    if (@TypeOf(Backend.capabilities) != BackendCapabilities) {
        @compileError("zrend.verifyBackend(" ++ @typeName(Backend) ++ "): `capabilities` must have type `zrend.BackendCapabilities`");
    }

    requireMethod(Backend, "whiteTexture", 1);
    requireMethod(Backend, "createTexture", 2);
    requireMethod(Backend, "destroyTexture", 2);
    requireMethod(Backend, "createTarget", 4);
    requireMethod(Backend, "resizeTarget", 4);
    requireMethod(Backend, "destroyTarget", 2);
    requireMethod(Backend, "targetTexture", 2);
    requireMethod(Backend, "createShader", 2);
    requireMethod(Backend, "destroyShader", 2);
    requireMethod(Backend, "beginFrame", 3);
    requireMethod(Backend, "endFrame", 1);
    requireMethod(Backend, "beginPass", 3);
    requireMethod(Backend, "endPass", 1);
    requireMethod(Backend, "setScissor", 2);
    requireMethod(Backend, "setBlendMode", 2);
    requireMethod(Backend, "setShader", 3);
    requireMethod(Backend, "submitMesh", 4);
}

test "encodeUniforms encodes all supported uniform field types" {
    const TestUniforms = struct {
        u_time: f32,
        u_res: [2]f32,
        u_tint: [4]f32,
        u_mode: i32,
        u_tex: TextureHandle,
    };
    var buf: [uniformFieldCount(TestUniforms)]UniformBinding = undefined;
    const bindings = encodeUniforms(TestUniforms, .{
        .u_time = 1.5,
        .u_res = .{ 1200, 720 },
        .u_tint = .{ 1, 0.5, 0.25, 1 },
        .u_mode = 2,
        .u_tex = @fromBackingInt(@intCast(9)),
    }, &buf);

    try std.testing.expectEqual(@as(usize, 5), bindings.len);
    try std.testing.expectEqualStrings("u_time", bindings[0].name);
    try std.testing.expectApproxEqAbs(@as(f32, 1.5), bindings[0].value.float, 1e-6);
    try std.testing.expectEqual(@as(i32, 2), bindings[3].value.int);
    try std.testing.expectEqual(@as(TextureHandle, @fromBackingInt(@intCast(9))), bindings[4].value.texture);
}

test "encodeUniforms flattens fixed-size uniform arrays into indexed GLSL element names" {
    const ArrayUniforms = struct {
        u_count: i32,
        u_wells: [3][4]f32,
        u_weights: [5]f32,
    };
    try std.testing.expectEqual(@as(usize, 1 + 3 + 5), uniformFieldCount(ArrayUniforms));

    var buf: [uniformFieldCount(ArrayUniforms)]UniformBinding = undefined;
    const bindings = encodeUniforms(ArrayUniforms, .{
        .u_count = 2,
        .u_wells = .{
            .{ 0.25, 0.5, 0.03, 1.0 },
            .{ 0.75, 0.4, 0.04, -0.8 },
            .{ 0.0, 0.0, 0.0, 0.0 },
        },
        .u_weights = .{ 0.5, 1.0, 1.5, 2.0, 2.5 },
    }, &buf);

    try std.testing.expectEqual(@as(usize, 9), bindings.len);
    try std.testing.expectEqualStrings("u_count", bindings[0].name);
    try std.testing.expectEqualStrings("u_wells[0]", bindings[1].name);
    try std.testing.expectEqualStrings("u_wells[1]", bindings[2].name);
    try std.testing.expectEqualStrings("u_wells[2]", bindings[3].name);
    try std.testing.expectEqualStrings("u_weights[0]", bindings[4].name);
    try std.testing.expectEqualStrings("u_weights[4]", bindings[8].name);
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), bindings[1].value.vec4[0], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, -0.8), bindings[2].value.vec4[3], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 2.5), bindings[8].value.float, 1e-6);
}
