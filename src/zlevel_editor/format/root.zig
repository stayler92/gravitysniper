//! Game-agnostic 2D level and course-pack format module.
pub const document = @import("document.zig");
pub const schema = @import("schema.zig");
pub const pack = @import("pack.zig");
pub const json = @import("json.zig");
pub const validate = @import("validate.zig");

pub const CURRENT_SCHEMA_VERSION = document.CURRENT_SCHEMA_VERSION;
pub const EntityId = document.EntityId;
pub const Vec2 = document.Vec2;
pub const Bounds = document.Bounds;
pub const ShapeKind = document.ShapeKind;
pub const Shape = document.Shape;
pub const PropType = document.PropType;
pub const PropValue = document.PropValue;
pub const PropEntry = document.PropEntry;
pub const LinkEntry = document.LinkEntry;
pub const MotionKind = document.MotionKind;
pub const MotionSpec = document.MotionSpec;
pub const Entity = document.Entity;
pub const Level = document.Level;

pub const ColorRgba = schema.ColorRgba;
pub const AxisLock = schema.AxisLock;
pub const PropDef = schema.PropDef;
pub const LinkRule = schema.LinkRule;
pub const EntityKindDef = schema.EntityKindDef;
pub const Schema = schema.Schema;

pub const PackManifest = pack.PackManifest;

pub const Severity = validate.Severity;
pub const DiagnosticCode = validate.DiagnosticCode;
pub const Diagnostic = validate.Diagnostic;
pub const ValidationReport = validate.ValidationReport;
pub const validateLevel = validate.validateLevel;

test {
    _ = document;
    _ = schema;
    _ = pack;
    _ = json;
    _ = validate;
}
