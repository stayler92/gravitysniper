---
description: Iterative software design principles, architectural boundaries, and verification rules for Gravity Sniper.
---

# Gravity Sniper Project Rules

## 1. Design for the Trajectory (1–3 Iterations Ahead)

- **Look at where the system is heading, not just the current ticket.** Before implementing a change, consider the next 1–3 likely iterations along the same axis of variation (e.g., new entity behaviors, tunable parameters, render passes, UI controls, or game modes) and design interfaces slightly general-purpose so those near-term iterations slot in naturally.
- **Avoid both extremes:**
  - *Zero-horizon tactical patching:* bolting on one-off special cases, extra arguments, or parallel code paths that break as soon as the second variation arrives.
  - *Five-year speculation:* building heavy frameworks, plugin systems, or generic indirection for hypothetical futures with no clear trajectory.
- **Model axes of variation natively.** When a formerly fixed assumption becomes variable, composable, or multi-instance, elevate it into a first-class data/config/component concept rather than threading special-case overrides through existing code.

## 2. Engine Direction & Subsystem Radar

Gravity Sniper is both a game and the proving ground for a reusable suite of pure-Zig, backend-agnostic `z*` engine packages (`zecs`, `zrend`, `zaudio`, `zscene`, `zstorage`, `zlevel_editor`, and future subsystems).

- **Check for cross-cutting engine seams before implementing.** During planning, exploration, or before editing code, check whether a feature introduces, duplicates, or strains a classic game-engine subsystem (e.g., scene/mode & modal-overlay flow, input action mapping & rebinding, asset/resource management, UI chrome/focus/windows, camera/viewport, serialization/saves, transitions/tweens, or shared app/debug host loops).
- **Surface the crossroads instead of silently rewriting the engine.** When a change hits a genuine engine seam, **do not unilaterally build the subsystem or refactor the engine in the moment.** Pause and briefly call out:
  1. **Trajectory:** What cross-cutting pressure this feature introduces (e.g., another mode flag, modal special case, or duplicated host wiring).
  2. **Modern Engine Pattern:** How modern game engines typically structure this concern and what clean boundary it creates.
  3. **Candidate Subsystem Scope:** What a reusable `z*` module (or engine boundary) would own vs. leave in game code.
  4. **The Choice:** Let the user decide whether to:
     - **Continue the current feature** using a clean local boundary and record the scoped subsystem in `TODOS.md` (under *Engine Subsystems*), or
     - **Divert now** to explore/scope the `z*` subsystem first.
- **Keep signal-to-noise high.** Only trigger this check when a change introduces a new cross-cutting concern or hits a real seam (a 2nd/3rd mode, consumer, or parallel flag)—not for routine gameplay tuning, isolated bugfixes, or single-screen polish.

## 3. Iterative Refactoring & API Evolution

- **Tidy first — make the change easy, then make the easy change.** When a new feature fights the current structure or encourages hacks, refactor the structure first (with tests passing) so the feature fits cleanly, then add the behavior.
- **Evolve primary APIs directly.** Do not leave parallel wrappers, compatibility shims, or suffixed clones to avoid updating internal call sites. Reshape the primary interface, migrate all callers in the same change, and delete the obsolete path.
- **Reshape broken abstractions instead of patching them.** If an existing abstraction starts accumulating flags, conditional branches, or awkward overrides to support new cases, redesign or inline it around the real domain shape.
- **Search before adding; compress from real use.** Reuse and extend existing helpers/systems rather than duplicating orchestration across layers. Let concrete code reveal genuine patterns (Semantic Compression / Rule of Three) instead of guessing abstractions upfront.

## 4. Deep Modules & Clean State Ownership

- **Prefer deep modules over shallow wrappers.** Keep interfaces small and expressive while pulling complexity, defaults, and internal plumbing down inside the module. Replace growing positional argument lists with cohesive Zig structs (using sensible default field values) or lightweight value contexts.
- **Separate state by responsibility and lifecycle.** Keep distinct concerns in separate data structures/singletons (e.g., run progression vs. tunable configuration vs. input vs. transient caches/events) so unrelated systems do not couple through a catch-all state bag.
- **One source of truth for shared logic.** When multiple consumers depend on the same calculation or world view, share a single code path so behavior cannot drift.

## 5. Layer Boundaries & ECS Discipline

- `src/sim/` — Strictly headless, deterministic, and renderer/platform-agnostic. Never import Raylib, Clay, `zrend`, `zaudio`, `zscene`, or platform code here.
- `src/z*/` (`src/zrend/`, `src/zaudio/`, `src/zscene/`, `src/zstorage/`, `src/zlevel_editor/`, and future `z*` engine packages) — Generic, game-agnostic, backend-agnostic pure-Zig packages designed for standalone reuse. Never import `src/sim/`, `src/platform/`, Raylib, Clay, or game-specific types here.
- `src/scenes/` — Concrete Gravity Sniper scenes and modal overlays built on `zscene.Stack`, owning isolated scene worlds and mapping UI intents onto deferred stack commands.
- `src/game_render/` — Game-specific render passes reading `RenderSnapshot` and submitting draw commands to `zrend`.
- `src/game_audio/` — Game-specific audio director mapping `RenderSnapshot` and UI feedback onto `zaudio`.
- `src/editor/` — Game-specific level editor host bridging `zlevel_editor` with `src/sim/` and `src/ui/`.
- `src/ui/` — UI layout, screens, and widgets returning typed intents/actions; never mutate simulation stores directly from UI code.
- `src/platform/` — Isolated Raylib/C interop, windowing, audio/render/storage backends, and input polling.
- **ECS & hot-path discipline:** Keep systems small and single-responsibility (communicating via components, singletons, and event queues), keep `RenderSystem` strictly read-only against the ECS world, and keep per-tick simulation and snapshot hot paths allocation-free using bounded fixed-capacity buffers.

## 6. Verification

- Run `zig build test` after changes and verify all test suites pass.
- Cover both default and varied configurations in tests whenever a design introduces or generalizes a runtime axis of variation, and verify parity across any consumers that share simulation logic.
