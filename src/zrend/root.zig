//! Pure-Zig (`std`-only) rendering engine core for Gravity Sniper.
//!
//! Designed with a `comptime`-verified declarative `Schema` and self-announcing
//! `Pipeline` pass interface, pure-Zig 2D tessellation and arena batching,
//! pure-Zig `FontAtlas` glyph rendering, and a minimal backend GPU contract.

const std = @import("std");

pub const types = @import("types.zig");
pub const viewport = @import("viewport.zig");
pub const clip = @import("clip.zig");
pub const tess = @import("tess.zig");
pub const font = @import("font.zig");
pub const batch = @import("batch.zig");
pub const backend = @import("backend.zig");
pub const null_backend = @import("null_backend.zig");
pub const schema = @import("schema.zig");
pub const pipeline = @import("pipeline.zig");

pub const Color = types.Color;
pub const Rect = types.Rect;
pub const UvRect = types.UvRect;
pub const WorldPos = types.WorldPos;
pub const ScreenPos = types.ScreenPos;
pub const Dimensions = types.Dimensions;
pub const CornerRadius = types.CornerRadius;
pub const BorderWidth = types.BorderWidth;
pub const BlendMode = types.BlendMode;
pub const TextureHandle = types.TextureHandle;
pub const TargetHandle = types.TargetHandle;
pub const ShaderHandle = types.ShaderHandle;
pub const Vertex2D = types.Vertex2D;
pub const UniformValue = types.UniformValue;
pub const UniformBinding = types.UniformBinding;
pub const ViewportTransform = viewport.ViewportTransform;
pub const LoopMode = clip.LoopMode;
pub const GridLayout = clip.GridLayout;
pub const FrameLayout = clip.FrameLayout;
pub const ClipDesc = clip.ClipDesc;
pub const ClipPlayer = clip.ClipPlayer;
pub const GlyphMetric = font.GlyphMetric;
pub const FontAtlas = font.FontAtlas;
pub const SortedBatch = batch.SortedBatch;
pub const OrderedBatch = batch.OrderedBatch;
pub const FlushStats = batch.FlushStats;
pub const BackendCapabilities = backend.BackendCapabilities;
pub const PixelFormat = backend.PixelFormat;
pub const TextureFilter = backend.TextureFilter;
pub const TextureDesc = backend.TextureDesc;
pub const TargetSizing = backend.TargetSizing;
pub const TargetDesc = backend.TargetDesc;
pub const ShaderSource = backend.ShaderSource;
pub const verifyBackend = backend.verifyBackend;
pub const encodeUniforms = backend.encodeUniforms;
pub const NullBackend = null_backend.NullBackend;
pub const FrameStats = null_backend.FrameStats;
pub const AtlasDesc = schema.AtlasDesc;
pub const FontDesc = schema.FontDesc;
pub const Schema = schema.Schema;
pub const LoadOp = pipeline.LoadOp;
pub const WriteTargetOpts = pipeline.WriteTargetOpts;
pub const WriteTarget = pipeline.WriteTarget;
pub const ReadTarget = pipeline.ReadTarget;
pub const UseAtlas = pipeline.UseAtlas;
pub const UseFont = pipeline.UseFont;
pub const UseShader = pipeline.UseShader;
pub const PassMetrics = pipeline.PassMetrics;
pub const FrameMetrics = pipeline.FrameMetrics;
pub const Pipeline = pipeline.Pipeline;

test {
    std.testing.refAllDecls(@This());
}
