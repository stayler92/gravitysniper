# Proposal

## Why

Gravity Sniper currently hardcodes all 10 Cosmic Golf holes as Zig structs in `src/sim/course.zig`, making level authoring, tuning, and iteration slow because every layout tweak requires editing source code and recompiling. Creating a standalone, game-agnostic Zig level format and interactive editor library (`zlevel-editor`) — hosted directly inside `gravitysniper` behind a compile-time switch — unlocks rapid visual authoring, live physics feedback, and a reusable 2D level format for future Zig games.

## What Changes

- Create a game-agnostic 2D level and course-pack JSON format (`.level.json` and `.pack.json`) in `zlevel-editor` using an **Entity + Geometry + Typed Props** model (with first-class shapes, entity-to-entity links, and analytical motion paths) driven by a host-supplied Zig `Schema`.
- Build a headless, backend-agnostic 2D editor core in `zlevel-editor` supporting document editing, coalesced undo/redo, Smart Select with direct manipulation handles (move, resize, rotate, link, motion path), camera pan/zoom, grid snapping, motion time scrubbing (`t`), generic gizmo emission, and a host preview-overlay hook.
- Integrate `zlevel-editor` into sibling repo `gravitysniper` (via `.path = "../zlevel-editor"`) behind a compile-time `-Denable_editor` build option:
  - Keep the lightweight JSON level/pack loader available in all builds so Gravity Sniper can load custom and migrated levels even when the editor is compiled out.
  - When `-Denable_editor=true`, expose an in-game Level Editor mode using Clay panels around `playfield_slot` and `zrend` live rendering (warped grid, shaders, bloom) underneath editor gizmos.
  - Support three playtest/feedback tiers in the host: 1-click Edit <-> Playtest toggle (Tier 1), live pinned test-shot trajectory preview while dragging entities (Tier 2), and on-demand solvability checking (Tier 3).
  - Support atomic save/load of `.level.json` files and importing existing shipped holes into the editor for immediate prototyping.

## Capabilities

### New Capabilities
- `level-format`: Game-agnostic 2D level (`.level.json`) and ordered pack (`.pack.json`) data model, host-supplied Zig entity/property schema registry, JSON parsing/serialization, and structural/schema validation.
- `editor-core`: Headless, renderer-agnostic 2D editor state machine covering document mutation, coalesced undo/redo, Smart Select and direct geometry/motion/link handles, camera pan/zoom and grid snapping, motion time scrubbing, generic gizmo draw lists, and host preview-overlay hooks.
- `gravity-sniper-host`: Compile-time-gated (`-Denable_editor`) hosting of `zlevel-editor` inside `gravitysniper`, including Gravity Sniper schema registration, `Level <-> HoleSpec` bidirectional conversion, Clay editor workspace UI, `zrend` gizmo/trajectory rendering, Edit <-> Playtest switching, live pinned trajectory preview, on-demand solvability verification, and local JSON level persistence.

### Modified Capabilities
<!-- None — this repository has no existing capabilities yet. -->

## Impact

- **`/home/stayler/git/zlevel-editor`**:
  - Replaces the starter `zig init` placeholders in `src/root.zig` with public `format` and `core` modules exported by `build.zig` (`zlevel_editor`).
  - Zero external runtime dependencies (pure Zig `0.17.0` `std`, keeping `zlevel-editor` strictly decoupled from `gravitysniper`, Raylib, `zrend`, and Clay).
- **`/home/stayler/git/gravitysniper`** (sibling host repository):
  - `build.zig.zon` & `build.zig`: Adds `.zlevel_editor = .{ .path = "../zlevel-editor" }` and `-Denable_editor` compile-time build option.
  - `src/sim/` & `src/app_shell.zig`: Adds bidirectional `Level <-> HoleSpec` adapter and optional editor run/app state without violating `src/sim/`'s headless/platform-agnostic invariants.
  - `src/ui/` & `src/platform/`: Extends `UiInput` for editor gestures (right/middle click, wheel, modifiers), adds Clay editor workspace panels, and adds atomic JSON level file I/O.
  - `src/game_render/`: Adds gizmo and live pinned-trajectory overlay drawing on top of `WorldPass` inside `playfield_slot`.
- **Out of Scope for Prototype v1**: Multi-select/marquee box selection, full custom text-input widgets in Clay (start with sliders, steppers, enum pickers, and structured file naming), full multi-hole course-pack authoring UI, and replacing `COURSE_HOLES` with external-only disk files before the prototype feel is validated.
