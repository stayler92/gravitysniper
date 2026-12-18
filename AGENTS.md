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

## 2. Iterative Refactoring & API Evolution

- **Tidy first — make the change easy, then make the easy change.** When a new feature fights the current structure or encourages hacks, refactor the structure first (with tests passing) so the feature fits cleanly, then add the behavior.
- **Evolve primary APIs directly.** Do not leave parallel wrappers, compatibility shims, or suffixed clones to avoid updating internal call sites. Reshape the primary interface, migrate all callers in the same change, and delete the obsolete path.
- **Reshape broken abstractions instead of patching them.** If an existing abstraction starts accumulating flags, conditional branches, or awkward overrides to support new cases, redesign or inline it around the real domain shape.
- **Search before adding; compress from real use.** Reuse and extend existing helpers/systems rather than duplicating orchestration across layers. Let concrete code reveal genuine patterns (Semantic Compression / Rule of Three) instead of guessing abstractions upfront.

## 3. Deep Modules & Clean State Ownership

- **Prefer deep modules over shallow wrappers.** Keep interfaces small and expressive while pulling complexity, defaults, and internal plumbing down inside the module. Replace growing positional argument lists with cohesive Zig structs (using sensible default field values) or lightweight value contexts.
- **Separate state by responsibility and lifecycle.** Keep distinct concerns in separate data structures/singletons (e.g., run progression vs. tunable configuration vs. input vs. transient caches/events) so unrelated systems do not couple through a catch-all state bag.
- **One source of truth for shared logic.** When multiple consumers depend on the same calculation or world view, share a single code path so behavior cannot drift.

## 4. Layer Boundaries & ECS Discipline

- `src/sim/` — Strictly headless, deterministic, and renderer/platform-agnostic. Never import Raylib, Clay, `zrend`, or platform code here.
- `src/zrend/` — Generic, game-agnostic rendering primitives, batching, and backend abstraction. Never import `src/sim/` or game types here.
- `src/game_render/` — Game-specific render passes reading `RenderSnapshot` and submitting draw commands to `zrend`.
- `src/ui/` — UI layout, screens, and widgets returning typed intents/actions; never mutate simulation stores directly from UI code.
- `src/platform/` — Isolated Raylib/C interop, windowing, audio, and input polling.
- **ECS & hot-path discipline:** Keep systems small and single-responsibility (communicating via components, singletons, and event queues), keep `RenderSystem` strictly read-only against the ECS world, and keep per-tick simulation and snapshot hot paths allocation-free using bounded fixed-capacity buffers.

## 5. Verification

- Run `zig build test` after changes and verify all test suites pass.
- Cover both default and varied configurations in tests whenever a design introduces or generalizes a runtime axis of variation, and verify parity across any consumers that share simulation logic.
