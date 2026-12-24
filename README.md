# Gravity Sniper

**Gravity Sniper** is a 2D precision physics "Cosmic Golf" game built in **Zig**, featuring a deterministic headless ECS simulation ([`zecs`](https://github.com/stayler92/zecs)), a pure-Zig `comptime`-verified 2D rendering engine (`zrend`), a declarative UI shell ([`clay.zig`](https://github.com/nicbarker/clay)), and a thin [Raylib 6.2](https://github.com/raysan5/raylib) platform backend.

Aim from a fixed tee, dial in launch power, and bend shots around attractive Black Holes, repulsive White Holes, angled light-barrier Reflectors, Speed Zones, and paired Wormholes across a 10-hole course rendered in a Tron-inspired neon-on-obsidian visual style with a warped spacetime grid and multi-pass GPU bloom.

---

## Gameplay Overview

- **Two Play Modes**
  - **Course Mode (Ranked):** Play all 10 handcrafted holes sequentially (Course Par: **30**) with universal gravity physics, no mid-hole freebies, and local leaderboard submission.
  - **Practice Mode (Unranked):** Jump directly to any hole (`1–10`) with instant hole replay.
- **Six Interactive Space Hazards & Mechanics**
  - **Black Holes** (`mass > 0`): Attractive inverse-square gravity wells rendered with a procedural GLSL singularity shader and inward spacetime grid funnels.
  - **White Holes** (`mass < 0`): Repulsive gravity wells that push trajectories outward and elevate the warped grid into crystalline domes.
  - **Reflectors:** Flat angled mirrors that elastically bounce projectiles.
  - **Speed Zones:** Accelerator boost fields and decelerator drag nebulae.
  - **Wormholes:** Bidirectional paired portals with seamless trail discontinuity tracking.
  - **Monolith Blocks & Objectives:** Static or moving solid/destructible barriers and target goals.

### Shipped 10-Hole Course

| Hole | Name | Par | Hole | Name | Par |
| ---: | :--- | :-: | ---: | :--- | :-: |
| 1 | First Pull | 2 | 6 | Afterburner | 3 |
| 2 | Orbital Cadence | 2 | 7 | Nebula Hook | 3 |
| 3 | Mirror Bank | 3 | 8 | Event Warp | 3 |
| 4 | White Crest | 3 | 9 | Ricochet Rift | 4 |
| 5 | Binary Slalom | 3 | 10 | Cosmic Finale | 4 |

### Default Controls

All gameplay controls are rebindable in **Settings → Controls** (with conflict-swapping).

| Action | Default Key | Notes |
| :--- | :--- | :--- |
| Aim Counter-Clockwise / Clockwise | `A` / `D` | Rotate turret on the fixed tee |
| Power Down / Up | `Q` / `E` | Scales launch speed and straight aim ray |
| Fire | `Space` | Launch projectile |
| Abort Shot | `R` | Cancel an in-flight shot |
| Pause / Back | `Escape` | Opens Pause menu or cancels modal |
| Confirm | `Enter` | Menu activation / score confirmation |
| Toggle Fullscreen | `F11` or `Alt+Enter` | Instant windowed/fullscreen shortcut |
| Performance Overlay | `F3` | Toggles draggable frame-time breakdown window |
| Live Shader Reload *(debug builds)* | `F5` | Reloads shaders from `assets/shaders/` with embedded fallback |

### Settings and scores

Gravity Sniper saves `settings.txt` and `leaderboard.txt` in the `gravity_sniper` subfolder of your system’s configuration and data directories, respectively. On Linux these default to `~/.config` and `~/.local/share`. On macOS both use `~/Library/Application Support`. On Windows they use `%APPDATA%` and `%LOCALAPPDATA%`.

If either file is missing, the game looks for its older `gravity_sniper_settings.txt` or `gravity_sniper_leaderboard.txt` counterpart in the working directory. The next save uses the new location and leaves the original intact.

Run `zig build run -- --portable` to read and write both new files in the working directory and skip the legacy lookup.

---

## Architecture

Gravity Sniper enforces strict one-way architectural boundaries across five core layers plus two shared frontends (`main.zig` for desktop play and `debug_io.zig` for scripted JSONL testing).

### 1. High-Level Layer & Dependency Architecture

```mermaid
flowchart TB
    subgraph Entrypoints["Application Entrypoints & Shared Shell"]
        main["src/main.zig - Desktop Interactive Loop"]
        debugio["src/debug_io.zig - JSONL Debug Session"]
        shell["src/app_shell.zig - AppState, UiEvent Dispatch & Log Routing"]
    end

    subgraph Presentation["Presentation & UI Layers"]
        ui["src/ui/ - Clay Layout, Screens, Widgets & Display Policy"]
        gr["src/game_render/ - 7-Pass GamePipeline, Warped Grid & VFX"]
    end

    subgraph Core["Pure Headless / Agnostic Core Modules"]
        sim["src/sim/ (gravity_sniper) - Headless ECS, Physics & Course"]
        zrend["src/zrend/ (zrend) - Pure-Zig 2D Renderer, Schema & Pipeline"]
    end

    subgraph Platform["Platform & Embedded Assets"]
        plat["src/platform/ - RaylibBackend, Windowing, Input & Disk I/O"]
        assets["assets/ - Embedded OpenSans Fonts & GLSL Shaders"]
    end

    main --> shell
    main --> ui
    main --> gr
    main --> plat
    main --> sim
    main --> assets

    debugio --> shell
    debugio --> ui
    debugio --> gr
    debugio --> plat
    debugio --> sim
    debugio --> zrend
    debugio --> assets

    shell --> ui
    shell --> sim
    shell --> plat

    gr --> sim
    gr --> zrend
    gr --> ui

    ui --> sim
    ui --> zrend

    plat --> zrend
    plat --> sim
    plat --> ui
    plat --> assets
```

**Hard Layer Invariants:**

- **`src/sim/` (`gravity_sniper` Zig module):** Strictly headless, deterministic, and platform-agnostic. Imports only `std`, `ecs` (`zecs`), and `sim_build_options`. Never imports Raylib, Clay, `zrend`, or platform code.
- **`src/zrend/` (`zrend` Zig module):** Pure-Zig (`std`-only) generic 2D renderer. Never imports `src/sim/` or game-specific types.
- **`src/game_render/`:** Translates read-only `RenderSnapshot`, renderer-owned `VfxState`, and Clay render commands into `zrend` draw batches and passes.
- **`src/ui/`:** Raylib-free Clay layout and widgets. Reads an immutable `UiView` and emits typed `UiEvent` intents; never mutates simulation stores directly.
- **`src/platform/`:** Isolates all Raylib/C interop (`c.zig`), window/display management (`display_raylib.zig`), keyboard polling (`controls.zig`), atomic file I/O (`storage.zig`), and the thin `RaylibBackend` (`render_raylib.zig`).

---

### 2. Per-Frame Execution & Data Flow

Every frame follows a unidirectional loop: input flows into the fixed-timestep simulation, a read-only `RenderSnapshot` feeds VFX, UI layout, and rendering, and UI interactions return as typed `UiEvent` intents dispatched through `app_shell`.

```mermaid
sequenceDiagram
    participant P as Platform (Raylib / Controls)
    participant G as sim/Game (zecs)
    participant V as game_render/VfxState
    participant U as ui/UiShell (Clay)
    participant A as app_shell (AppState)
    participant R as game_render/GamePipeline (zrend)
    participant B as Backend (RaylibBackend / NullBackend)

    P->>G: setInput(SimInput)
    G->>G: stepFrame(frame_dt) via FixedClock (60 Hz)
    Note over G: SimSchedule (N fixed steps) then read-only RenderSchedule
    G-->>V: *const RenderSnapshot (seq-stamped RenderEvents)
    V->>V: update(snapshot, frame_dt)

    P->>U: UiInput (mouse + nav)
    A->>U: UiView (snapshot + bindings + display metrics)
    U->>U: buildFrame() -> Clay layout + playfield_slot + []UiEvent

    U-->>A: eventsSlice() ([]UiEvent)
    A->>G: handleUiEvents() -> typed Game methods
    A->>P: Persist settings/leaderboard if dirty

    U-->>R: []clay.RenderCommand + playfield_box_physical
    G-->>R: *const RenderSnapshot
    V-->>R: *const VfxState
    R->>B: Execute 7-pass comptime Pipeline
    B-->>P: Present to swapchain / PNG capture
```

---

### 3. Headless ECS Simulation (`src/sim/`)

`Game` owns a `zecs` `GameWorld`, a `FixedClock` (`1/60s` fixed timestep with 4 physics substeps per tick and catch-up capping), a 6-stage `SimSchedule`, and a `comptime`-verified read-only `RenderSchedule` (`std.debug.assert(RenderSchedule.is_read_only)`).

```mermaid
flowchart LR
    subgraph World["GameWorld (zecs)"]
        direction TB
        Comps["SparseSet Components\nPosition, Velocity, Motion, Collider,\nGravitySource, Reflector, SpeedZone,\nWormhole, Health, Objective,\nProjectile, Sniper"]
        Sings["Singletons & Queues\nSimInput, SimConfig, StageClock, RunState,\nTrailBuffer, GhostTrails, PreviewCache,\nEventQueue(HitEvent), RenderEvents"]
    end

    subgraph SimSched["SimSchedule (Fixed 60 Hz Tick)"]
        direction LR
        S1[".input\nSniperControlSystem"] --> S2[".projectile\nProjectilePhysicsSystem"]
        S2 --> S3[".motion\nMotionSystem"]
        S3 --> S4[".resolve\nDamageSystem +\nProjectileImpactSystem"]
        S4 --> S5[".objective\nObjectiveSystem"]
        S5 --> S6[".preview\nPreviewSystem"]
    end

    subgraph RenderSched["RenderSchedule (comptime Read-Only)"]
        RS[".render\nRenderSystem"]
    end

    Snap["RenderSnapshot\nInterpolated Views, Trails,\nPreview Ray & RenderEvents"]
    Chk["Game.Snapshot\nDeterministic Checkpoint\nCapture & Restore"]

    World <--> SimSched
    World -->|"const *GameWorld + alpha"| RenderSched
    RenderSched --> Snap
    World <--> Chk
```

**Key Simulation Properties:**

- **Shared Physics Kernel (`src/sim/physics.zig`):** Live ECS projectile integration (`ProjectilePhysicsSystem`) packs active world entities into stack buffers (`packLiveWorldBodies`) and calls the exact same swept-collision and softened inverse-square gravity math used by headless course solvability tests.
- **Allocation-Free Hot Paths:** Trails, ghost traces, preview rays, hit queues, and render events all use bounded fixed-capacity buffers.
- **Deterministic Checkpoints (`Game.Snapshot`):** Backed by `GameWorld.Snapshot`, enabling instant state save/restore in unit tests and `--debug-io` sessions.

---

### 4. Comptime-Verified 7-Pass Rendering Pipeline (`src/zrend/` + `src/game_render/`)

`zrend` separates pure-Zig geometry tessellation, sorting, font atlas layout, and resource graph validation from the minimal GPU execution backend. `GamePipeline(Backend)` is parameterized over any type satisfying `zrend.verifyBackend(Backend)` — **`RaylibBackend`** in desktop/graphical runs and **`zrend.NullBackend`** in headless tests and CI.

```mermaid
flowchart LR
    subgraph Inputs["Per-Frame Inputs (FrameCtx)"]
        Snap["RenderSnapshot"]
        Vfx["VfxState +\nProceduralAtlas (.vfx)"]
        ClayCmd["Clay RenderCommands +\nFontSet"]
    end

    subgraph ScenePasses["Offscreen .scene Target (Dynamic RenderScale)"]
        P1["Pass 1: WorldPass\nSortedBatch + black_hole.fs\nWriteTarget(.scene, clear)"]
        P2["Pass 2: VfxPass\nSortedBatch + .vfx atlas\nWriteTarget(.scene, load)"]
    end

    subgraph BloomPasses["Half-Res Bloom Ping-Pong (.bloom_a / .bloom_b)"]
        P3["Pass 3: BloomExtractPass\nOrderedBatch + bloom_extract.fs\nRead(.scene) -> Write(.bloom_a)"]
        P4["Pass 4: BloomBlurHPass\nOrderedBatch + bloom_blur.fs\nRead(.bloom_a) -> Write(.bloom_b)"]
        P5["Pass 5: BloomBlurVPass\nOrderedBatch + bloom_blur.fs\nRead(.bloom_b) -> Write(.bloom_a)"]
    end

    subgraph SwapchainPasses["Physical .swapchain Target"]
        P6["Pass 6: PresentPass\nOrderedBatch + present.fs\nRead(.scene, .bloom_a) -> Write(.swapchain, clear)"]
        P7["Pass 7: ClayUiPass\nOrderedBatch + .vfx atlas + FontSet\nWriteTarget(.swapchain, load)"]
    end

    subgraph Backends["Interchangeable Backends"]
        RL["RaylibBackend\n(OpenGL / rlgl)"]
        NB["zrend.NullBackend\n(Headless Telemetry)"]
    end

    Snap --> P1
    P1 --> P2
    Vfx --> P2
    P2 --> P3
    P3 --> P4
    P4 --> P5
    P2 --> P6
    P5 --> P6
    P6 --> P7
    ClayCmd --> P7
    P7 --> RL
    P7 --> NB
```

**Pipeline Highlights:**

- **Compile-Time Validation:** `zrend.Pipeline` inspects every pass's `run(...)` signature at compile time to verify target ordering (no reading unwritten targets or feedback loops), shader uniform struct types (`UseShader`), atlas bindings (`UseAtlas`), and backend capabilities.
- **Dynamic Scaling:** `.scene` scales independently via `RenderScale` (keeping half-resolution `.bloom_a` / `.bloom_b` targets in sync), while `ClayUiPass` renders UI at crisp native physical resolution using scale-aware rasterized `FontSet` atlases.
- **Batching Modes:** `WorldPass` and `VfxPass` submit to `zrend.SortedBatch` (explicit back-to-front `u16` layer keys), while post-processing and `ClayUiPass` submit to `zrend.OrderedBatch` (strict painter's order with scissor stacks).

---

### 5. UI Shell, Shared `AppState` & Dual Frontends

Both the interactive desktop app (`src/main.zig`) and the scripted JSONL debug harness (`src/debug_io.zig`) share the exact same `AppState`, `UiShell`, `handleUiEvents`, and `renderGameFrame` paths so interactive behavior and automated tests never drift.

```mermaid
flowchart LR
    subgraph Frontends["Frontends"]
        Main["src/main.zig\nRaylib Window + Live Input"]
        Debug["src/debug_io.zig\nstdin/stdout JSONL Protocol"]
    end

    subgraph Shared["Shared Orchestration (src/app_shell.zig)"]
        AppState["AppState\nBindings, DisplayConfig/Draft,\n10s Confirm Timer, Leaderboard,\nPerfMetrics"]
        Dispatch["handleUiEvents()\nUnified UiEvent Dispatcher"]
    end

    subgraph UiLayer["Raylib-Free UI (src/ui/)"]
        Shell["UiShell\nClay Arena, Spatial Keyboard Focus,\nPlayfield Slot & Event Queue"]
        Screens["Screens\nTitle, HUD, Practice Select,\nLeaderboard, Pause, Settings,\nSummary, Perf & Gravity Windows"]
    end

    Sim["src/sim/Game"]
    Storage["src/platform/storage.zig\nAtomic Settings & Leaderboard Files"]

    Main --> AppState
    Debug --> AppState
    AppState -->|"UiView (read-only)"| Shell
    Shell --- Screens
    Shell -->|"[]UiEvent"| Dispatch
    Dispatch --> AppState
    Dispatch --> Sim
    AppState -->|"dirty flags"| Storage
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
    ├── app_shell.zig              # Shared AppState, UiEvent dispatch, and log routing/capture
    ├── root.zig                   # Public root for headless `gravity_sniper` module
    ├── debug_io.zig               # `--debug-io` JSONL debug & inspection session engine
    ├── debug_io/                  # JSON parsing/validation & state inspection serializers
    ├── sim/                       # Headless ECS simulation (world, components, systems, physics, course)
    ├── zrend/                     # Pure-Zig 2D renderer (schema, pipeline, batch, tess, font, null_backend)
    ├── game_render/               # Game passes (world_pass, grid, vfx, clay_pass, style, root)
    ├── ui/                        # Raylib-free Clay UI (shell, widgets, display, fonts, theme, screens/)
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

# Run all unit test suites (zrend, gravity_sniper sim, and desktop/UI/debug_io integration)
zig build test

# Optimized release build
zig build -Doptimize=ReleaseFast
```

### Build Options

Pass these to `zig build` (or `zig build run`):

| Option | Default | Description |
| :--- | :--- | :--- |
| `-Denable_logging=<bool>` | `true` in Debug, `false` in Release | Compiles in `.sim` and `.zecs` structured logging |
| `-Denable_debug_io=<bool>` | `true` in Debug, `false` in Release | Compiles in `--debug-io` JSONL mode and `F5` shader reload |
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

Supported JSONL commands include: `schema`, `load_stage`, `set_sniper`, `set_gravity`, `set_display`, `ui_event`, `ui_input`, `step`, `step_until`, `snapshot_save`, `snapshot_restore`, `inspect` (`snapshot` | `ui` | `render` | `world`), `screenshot`, `reload_shader`, `set_log`, and `quit`.

---

## Further Reading

- [AGENTS.md](AGENTS.md) — Iterative design principles, ECS hot-path discipline, and architectural boundary rules.
- [`openspec/specs/`](openspec/specs/) — Detailed specifications for `sim-architecture`, `zrend-core`, `game-render-pipeline`, `raylib-render-backend`, and `ui-architecture`.
