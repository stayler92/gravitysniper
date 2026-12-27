# Gravity Sniper

**Gravity Sniper** is a 2D precision physics "Cosmic Golf" game built in **Zig**, featuring a deterministic headless ECS simulation ([`zecs`](https://github.com/stayler92/zecs)), a pure-Zig `comptime`-verified 2D rendering engine (`zrend`), a pure-Zig scene stack (`zscene`), a declarative UI shell ([`clay.zig`](https://github.com/nicbarker/clay)), and a thin [Raylib 6.2](https://github.com/raysan5/raylib) platform backend.

Aim from a fixed tee, dial in launch power, and bend shots through a neon playfield with a warped spacetime grid and multi-pass GPU bloom.

---

## Gameplay Overview

- **Two Play Modes**
  - **Course Mode (Ranked):** Play the selected chapter in order and submit your score to its local leaderboard.
  - **Practice Mode (Unranked):** Jump directly to any hole in the selected chapter and replay it freely.
- **Six Interactive Space Hazards & Mechanics**
  - **Black Holes** (`mass > 0`): Two orange arcs spiral toward a dark core that pulls shots inward.
  - **White Holes** (`mass < 0`): Pale blue arcs spiral away from a core that pushes shots outward. Contact with either kind of core ends the shot.
  - **Reflectors:** Flat angled mirrors that elastically bounce projectiles.
  - **Speed Zones:** Accelerator boost fields and decelerator drag nebulae.
  - **Wormholes:** Bidirectional paired portals with seamless trail discontinuity tracking.
  - **Monolith Blocks & Objectives:** Static or moving solid/destructible barriers and target goals.

### Chapter progression

Choose from **24 chapters and 74 holes** on the title screen. Start with [Black Hole Solo](levels/01_black_hole/pack.json) to learn how power changes a curve. Later chapters combine bank shots, portals, moving goals and destructible cover. The [chapter guide](levels/README.md) lists each pack and the skills it teaches.

### Default Controls

All gameplay controls are rebindable in **Settings → Controls** (with conflict-swapping).

| Action | Default Key | Notes |
| :--- | :--- | :--- |
| Aim Counter-Clockwise / Clockwise | `A` / `D` | Rotate turret on the fixed tee |
| Power Down / Up | `Q` / `E` | Scales launch speed and straight aim ray |
| Fire | `Space` | Lock aim and power, then release after a 100–500 ms windup |
| Abort Shot | `R` | Cancel during windup or flight. The stroke still counts |
| Pause / Back | `Escape` | Opens Pause menu or cancels modal |
| Confirm | `Enter` | Menu activation / score confirmation |
| Toggle Fullscreen | `F11` or `Alt+Enter` | Instant windowed/fullscreen shortcut |
| Performance Overlay | `F3` | Toggles draggable frame-time breakdown window |
| Live Shader Reload *(debug builds)* | `F5` | Reloads shaders from `assets/shaders/` with embedded fallback |

The cyan segments show launch power. Obstacles and targets keep moving during windup, so press Fire earlier for stronger shots. A stronger shot has a larger gold bow wave. Gold flecks peel toward black holes, while white holes blow blue slivers away from the ball. These effects leave the ball and its collision size intact.

### Settings and scores

Gravity Sniper saves `settings.txt` and `leaderboard.txt` in the `gravity_sniper` subfolder of your system’s configuration and data directories, respectively. On Linux these default to `~/.config` and `~/.local/share`. On macOS both use `~/Library/Application Support`. On Windows they use `%APPDATA%` and `%LOCALAPPDATA%`.

If either file is missing, the game looks for its older `gravity_sniper_settings.txt` or `gravity_sniper_leaderboard.txt` counterpart in the working directory. The next save uses the new location and leaves the original intact.

Run `zig build run -- --portable` to read and write both new files in the working directory and skip the legacy lookup.

---

## Architecture

### 1. Layer dependencies

[`main.zig`](src/main.zig) starts either the [desktop app](src/desktop_app.zig) or the [JSONL debug session](src/debug_io.zig). Both frontends drive the same platform-agnostic [`AppHost`](src/app_shell.zig) scene stack.

```mermaid
flowchart TB
    Apps["Desktop and debug frontends"]
    Host["app_shell.zig<br/>AppHost &amp; AppServices"]
    Scenes["scenes/<br/>Concrete scenes &amp; overlays"]
    Zscene["zscene/<br/>Scene stack"]
    Platform["platform/<br/>Raylib and storage"]
    Render["game_render/<br/>Game passes"]
    UI["ui/<br/>Layered Clay layout"]
    Sim["sim/<br/>Headless simulation"]
    Zrend["zrend/<br/>2D renderer"]

    Apps --> Host
    Apps --> Platform
    Apps --> Render
    Host --> Scenes
    Host --> Zscene
    Host --> UI
    Scenes --> Zscene
    Scenes --> Sim
    Scenes --> UI
    Platform --> UI
    Render --> UI
    Render --> Zrend
    UI --> Sim
    UI --> Zrend
```

**Hard Layer Invariants:**

- **`src/sim/` (`gravity_sniper` Zig module):** Strictly headless, deterministic, and platform-agnostic with pure simulation phases (`.idle`, `.playing`, `.hole_clear`, `.course_complete`). Never imports Raylib, Clay, `zrend`, `zaudio`, `zscene`, or platform code.
- **`src/zscene/` (`zscene` Zig module):** Pure-Zig (`std`-only) comptime tagged-union scene stack (`Stack`, `Policy`, `CommandQueue`). Never imports `zecs`, `src/sim/`, `src/platform/`, or game-specific types.
- **`src/zrend/` (`zrend` Zig module):** Pure-Zig (`std`-only) generic 2D renderer. Never imports `src/sim/` or game-specific types.
- **`src/scenes/`:** Concrete opaque root scenes (`TitleScene`, `GameplayScene`, `-Denable_editor`-gated `EditorScene`) with isolated world ownership and reusable translucent modal overlays (`PracticeSelectOverlay`, `LeaderboardOverlay`, `PauseOverlay`, `SettingsOverlay`).
- **`src/game_render/`:** Translates read-only `RenderSnapshot`, renderer-owned `VfxState`, and Clay render commands into `zrend` draw batches and passes.
- **`src/game_audio/`:** Maps read-only `RenderSnapshot` events/stingers, UI feedback, and top-down scene-stack `AudioSceneDirective`s (`music_mood`, `duck_music`) onto `zaudio`.
- **`src/ui/`:** Raylib-free layered Clay layout (`beginFrame` / per-scene builds with automatic pointer & focus suppression for underlying layers / `endFrame`), opaque `u32` focus-scope memory in `FocusNavigator`, and typed `UiEvent` intents; never mutates simulation stores directly.
- **`src/platform/`:** Isolates all Raylib/C interop (`c.zig`), window/display management (`display_raylib.zig`), keyboard polling (`controls.zig`), atomic file I/O (`storage.zig`), and the thin `RaylibBackend` (`render_raylib.zig`).

---

### 2. One gameplay frame

[`DesktopApp.stepFrame`](src/desktop_app.zig) coordinates the frame through [`AppHost`](src/app_shell.zig). Active scenes advance (while suspended scenes run optional `backgroundUpdate` hooks such as editor solver polling), then visible layers build UI bottom-to-top and submit a read-only snapshot for VFX, audio, and rendering.

```mermaid
sequenceDiagram
    participant H as AppHost / zscene.Stack
    participant A as DesktopApp
    participant U as UiShell
    participant R as GamePipeline

    A->>H: FrameInput and frame time
    H-->>A: Active RenderSnapshot
    A->>A: Update VFX
    A->>H: buildUi (visible layers)
    H->>U: beginFrame / layers / endFrame
    U-->>A: Layout and UI/Editor events
    A->>H: dispatchEvents (applyCommands)
    A->>A: Persist & update GameAudio
    A->>R: Snapshot, VFX and Clay commands
    R->>R: Draw frame
```

Before drawing, the app saves any changes to settings or scores and updates audio with the scene stack's resolved `AudioSceneDirective`. Both frontends drive the same [`AppHost`](#5-scene-stack--ui-event-flow).

---

### 3. Headless ECS simulation (`src/sim/`)

[`Game`](src/sim/game.zig) uses a `FixedClock` to run the simulation at 60 Hz with four physics substeps per tick and a cap on catch-up ticks. The compiler checks that `RenderSchedule` can read the [world stores](src/sim/world.zig) without modifying them.

```mermaid
flowchart TB
    Clock["FixedClock"] -->|Ticks due| Sim["SimSchedule"]
    Sim -->|Updates| World["GameWorld<br/>Components and shared state"]
    World <-->|Save or restore| Checkpoint["Game.Snapshot<br/>Checkpoint"]
    World -->|Read only| Render["RenderSchedule<br/>RenderSystem"]
    Clock -->|Interpolation factor| Render
    Render --> Frame["RenderSnapshot<br/>Views, trails, aim ray and events"]
```

Each tick runs the six stages of [`SimSchedule`](src/sim/schedules.zig) in order.

| Stage | Systems |
| --- | --- |
| 1. `.input` | `SniperControlSystem` |
| 2. `.projectile` | `ProjectilePhysicsSystem` |
| 3. `.motion` | `MotionSystem` |
| 4. `.resolve` | `DamageSystem`, `ProjectileImpactSystem` |
| 5. `.objective` | `ObjectiveSystem` |
| 6. `.preview` | `PreviewSystem` |

**Key Simulation Properties:**

- **Shared Physics Kernel (`src/sim/physics.zig`):** Live ECS projectile integration (`ProjectilePhysicsSystem`) packs active world entities into stack buffers (`packLiveWorldBodies`) and calls the exact same swept-collision and softened inverse-square gravity math used by headless course solvability tests.
- **Allocation-Free Hot Paths:** Trails, ghost traces, preview rays, hit queues, and render events all use bounded fixed-capacity buffers.
- **Deterministic Checkpoints (`Game.Snapshot`):** Backed by `GameWorld.Snapshot`, enabling instant state save/restore in unit tests and `--debug-io` sessions.

---

### 4. Rendering pipeline (`src/game_render/` and `src/zrend/`)

[`GamePipeline`](src/game_render/root.zig) runs nine passes. The numbers show execution order and the arrows show which textures each stage receives. Pass 8 combines the original scene with its blurred highlights, then pass 9 draws the UI at native resolution.

```mermaid
flowchart TB
    Raw["1 · BackdropPass"]
    Scene["2 · GravityLensPass<br/>3 · WorldPass<br/>4 · VfxPass"]
    Bloom["5 · BloomExtractPass<br/>6 · Horizontal blur<br/>7 · Vertical blur"]
    Present["8 · PresentPass"]
    UI["9 · ClayUiPass"]

    Raw -->|.scene_raw| Scene
    Scene -->|.scene| Bloom
    Scene -->|.scene| Present
    Bloom -->|.bloom_a| Present
    Present -->|.swapchain| UI
```

The [Tidal Arcs guide](tidal-arcs.html) illustrates the visual cues. Lensing bends only the sky and grid. The renderer then draws the shot, obstacles and contact effects at their world positions.

The bloom passes extract highlights into `.bloom_a`, blur horizontally into `.bloom_b`, then blur vertically back into `.bloom_a`. The same pipeline runs on `RaylibBackend` for graphical output or `zrend.NullBackend` for headless tests.

**Pipeline Highlights:**

- **Compile-Time Validation:** `zrend.Pipeline` inspects every pass's `run(...)` signature at compile time to verify target ordering (no reading unwritten targets or feedback loops), shader uniform struct types (`UseShader`), atlas bindings (`UseAtlas`), and backend capabilities.
- **Dynamic Scaling:** `RenderScale` resizes `.scene_raw` and `.scene` together. The bloom targets stay at half the scene resolution, while `ClayUiPass` draws at native resolution using scale-aware `FontSet` atlases.
- **Batching Modes:** `BackdropPass`, `WorldPass`, and `VfxPass` submit to `zrend.SortedBatch` (explicit back-to-front `u16` layer keys), while post-processing and `ClayUiPass` submit to `zrend.OrderedBatch` (strict painter's order with scissor stacks).

---

### 5. Scene stack & UI event flow

Both frontends drive [`AppHost`](src/app_shell.zig), which owns persistent [`AppServices`](src/scenes/services.zig) and a [`zscene.Stack`](src/zscene/stack.zig) of concrete [`AppScene`](src/scenes/root.zig) variants. `AppHost.buildUi` walks visible stack layers bottom-to-top through [`UiShell`](src/ui/shell.zig) (suppressing pointer and keyboard focus on underlying layers), and `AppHost.dispatchEvents` routes typed `UiEvent`/`EditorEvent` intents into the active scene or shared services, applying deferred `push`/`pop`/`reset`/`quit` commands cleanly at the frame boundary.

```mermaid
flowchart TB
    Desktop["Desktop input"] --> Host["AppHost<br/>AppServices + zscene.Stack"]
    Debug["JSONL commands"] --> Host
    Host -->|Visible layers + UiView| UI["UiShell<br/>beginFrame / layers / endFrame"]
    UI -->|UiEvent / EditorEvent| Dispatch["AppHost.dispatchEvents()"]
    Dispatch -->|Deferred commands| Stack["zscene.Stack<br/>push / pop / reset / quit"]
    Dispatch -->|Update settings/scores| Services["AppServices"]
    Services -->|Save changes| Storage["Storage<br/>Settings and scores"]
```

---

## Repository Structure

```text
.
├── build.zig                      # Zig build graph, modules, build options, & test suites
├── build.zig.zon                  # Dependencies: zecs 1.2.0, raylib 6.2, ../clay.zig
├── AGENTS.md                      # Engineering principles & layer boundary rules
├── assets/
│   ├── assets.zig                 # @embedFile declarations for fonts & shaders
│   ├── fonts/                     # OpenSans Regular & Semibold TTFs
│   └── shaders/                   # GLSL fragment shaders (black_hole, bloom_extract, bloom_blur, present)
├── openspec/
│   └── specs/                     # Architecture & subsystem specifications
└── src/
    ├── main.zig                   # Desktop entrypoint, CLI parsing, Raylib window & main loop
    ├── app_shell.zig              # Shared AppHost scene-stack coordinator & re-exported AppServices
    ├── root.zig                   # Public root for headless `gravity_sniper` module
    ├── debug_io.zig               # `--debug-io` JSONL debug & inspection session engine
    ├── debug_io/                  # JSON parsing/validation & state inspection serializers
    ├── scenes/                    # Concrete scenes (title, gameplay, editor) & modal overlays (pause, settings, etc.)
    ├── sim/                       # Headless ECS simulation (world, components, systems, physics, course)
    ├── zscene/                    # Pure-Zig (`std`-only) comptime tagged-union scene stack
    ├── zrend/                     # Pure-Zig 2D renderer (schema, pipeline, batch, tess, font, null_backend)
    ├── zaudio/                    # Pure-Zig backend-agnostic audio engine
    ├── zstorage/                  # Pure-Zig storage abstraction
    ├── zlevel_editor/             # Pure-Zig level editor core & document schema
    ├── editor/                    # Game-specific Level Editor host (`EditorHost`) & async solver
    ├── game_render/               # Game passes (world_pass, grid, vfx, clay_pass, style, root)
    ├── game_audio/                # Game audio director (`GameAudio`, `AudioSceneDirective`, synths)
    ├── ui/                        # Raylib-free layered Clay UI (shell, focus, widgets, display, fonts, screens/)
    └── platform/                  # Raylib backend, C interop, display manager, controls, disk storage
```

---

## Building, Running & Testing

### Prerequisites

- **Zig `0.17.0` or newer** (declared in `build.zig.zon`).
- Local sibling checkout of `clay.zig` at `../clay.zig` (referenced by path in `build.zig.zon`).
- Standard desktop OpenGL/windowing libraries required by Raylib 6.2.

### Common Commands

```bash
# Build the executable
zig build

# Build and run Gravity Sniper
zig build run

# Run all unit test suites (zscene, zstorage, zlevel_editor, zrend, zaudio, sim, and desktop/UI/debug_io)
zig build test

# Run focused standalone test suites
zig build zscene_tests
zig build mod_tests

# Verify without the Level Editor compiled in
zig build test -Denable_editor=false

# Optimized release build
zig build -Doptimize=ReleaseFast
```

### Build Options

Pass these to `zig build` (or `zig build run`):

| Option | Default | Description |
| :--- | :--- | :--- |
| `-Denable_logging=<bool>` | `true` in Debug, `false` in Release | Compiles in `.sim` and `.zecs` structured logging |
| `-Denable_debug_io=<bool>` | `true` in Debug, `false` in Release | Compiles in `--debug-io` JSONL mode and `F5` shader reload |
| `-Denable_editor=<bool>` | `true` in Debug, `false` in Release | Compiles in the interactive in-game Level Editor (`EditorScene`) |
| `-Dlog_level=<level>` | `off` | Initial sim log level (`off`, `err`, `warn`, `info`, `debug`, `trace`) |
| `-Decs_log_level=<level>` | `off` | Initial `zecs` log level (`off`, `err`, `warn`, `info`, `debug`, `trace`) |

### Runtime CLI Flags

Pass runtime flags after `--` when using `zig build run`:

```bash
# Enable debug simulation logs for physics and damage
zig build run -- --log-level=debug --log-categories=physics,damage

# Configure zecs runtime log level
zig build run -- --ecs-log-level=info
```

---

## Scripted Debug & Inspection Mode (`--debug-io`)

In debug builds (or builds with `-Denable_debug_io=true`), Gravity Sniper can be driven deterministically over `stdin`/`stdout` using single-line JSONL commands. Every command returns a single JSON response line containing its result and any captured `.sim`/`.zecs`/Raylib logs.

```bash
# Pure headless mode using zrend.NullBackend (no DISPLAY or GPU required)
printf '{"cmd":"schema"}\n{"cmd":"load_stage","hole":1}\n{"cmd":"quit"}\n' \
  | ./zig-out/bin/gravity_sniper --debug-io --headless

# Graphical offscreen mode (hidden Raylib window, supports PNG screenshots & shader reload)
./zig-out/bin/gravity_sniper --debug-io

# Graphical visible window mode
./zig-out/bin/gravity_sniper --debug-io --visible
```

Supported JSONL commands include: `schema`, `load_stage`, `set_sniper`, `set_gravity`, `set_display`, `ui_event`, `ui_input`, `step`, `step_until`, `snapshot_save`, `snapshot_restore`, `inspect` (`snapshot` | `ui` | `render` | `world`, each also reporting the live bottom-to-top `"scenes"` stack), `screenshot`, `reload_shader`, `set_log`, and `quit`.

---

## Further Reading

- [AGENTS.md](AGENTS.md) — Iterative design principles, ECS hot-path discipline, and architectural boundary rules.
- [`openspec/specs/`](openspec/specs/) — Detailed specifications for `sim-architecture`, `zrend-core`, `game-render-pipeline`, `raylib-render-backend`, and `ui-architecture`.
