# Gravity Sniper — Current Game Rules

Summary of the rules as implemented in this repository (README, `levels/README.md`, level files, and `src/sim/`). This describes the game as it is now, not planned features.

## Overview

Gravity Sniper is a 2D precision physics game in the style of cosmic golf. You aim from a fixed tee, set launch power, and bend shots through a playfield of gravity wells, mirrors, speed zones, portals, walls and targets.

## Firing and strokes

- The tee is fixed on the left edge of the playfield. You rotate the aim and adjust power; power sets launch speed between 260 and 860 units per second.
- Pressing Fire commits the shot and counts one stroke immediately. The ball then waits through a windup of 0.1 to 0.5 seconds, longer for stronger shots, before it launches. Obstacles and targets keep moving during the windup.
- Aborting (`R`) during the windup or in flight cancels the shot, but the stroke still counts.
- Attempts are unlimited. A hole is never failed for taking too many strokes.
- The previous shot's trail stays on screen so you can adjust the next attempt.

## When a shot ends

A shot ends when any of these happens:

- It hits a solid object: a wall, a breakable block, a target, or the core of a black hole or white hole.
- It leaves the 1200×720 playfield.
- It has been in flight for 8 seconds.
- The player aborts it.

## Targets, blocks and clearing a hole

- A target is an objective with hit points (`max_hp`, at least 1). Each hit removes one HP and ends the shot. A reinforced target survives until its HP reaches zero.
- The hole is cleared when no targets remain. With multiple targets, every one must be destroyed.
- Blocks are walls. A block with `max_hp` of 0 is indestructible and ends the shot on contact. A block with HP can be broken, one HP per hit, and each hit also ends the shot.
- The "door" in the Breach chapter is a breakable block, not a separate door mechanic.

## Field elements

- **Black holes** have positive mass and pull the ball inward. **White holes** have negative mass and push it outward. Gravity is softened near the core and capped. Contact with either core ends the shot.
- **Reflectors** are flat, angled mirrors that bounce the ball elastically.
- **Accelerators** speed the ball up and **decelerators** slow it down, without changing its heading. Speed while inside a zone stays between 90 and 1400.
- **Wormholes** are linked pairs and work in both directions. The ball spends about 0.13 seconds in transit, and that time counts toward the 8-second flight limit. It exits the paired mouth heading the same way it entered, at the same speed, and cannot re-enter the exit mouth until it has moved clear of it.
- Wells, reflectors, speed zones, wormholes, blocks and targets can be static, patrolling back and forth, or orbiting.

## Switches and doors

There are no switches, and no doors that open or close. The entity kinds used in levels are tee, black hole, white hole, reflector, accelerator, decelerator, wormhole, block and target.

## Levels

- Each hole is a `.level.json` file with playfield bounds, a par (clamped from 1 to 9) and a list of entities.
- Each entity has a kind, position, rotation, shape, properties, links (used to pair wormholes) and motion.
- The campaign has 24 chapters and 74 holes, plus two loose custom levels outside the chapter sequence.

## Modes and scoring

- **Course Mode (ranked):** play the selected chapter in order. The score is the total stroke count, recorded on a local leaderboard ranked by fewest strokes, with the oldest entry winning ties. A hole cannot be replayed in Course Mode once a shot has been fired.
- **Practice Mode (unranked):** jump to any hole in the selected chapter and replay it freely.
- Par is a target stroke count for each hole, and chapter scores are compared against total par.

## Open TODOs

From `TODOS.md`. Completed items are omitted.

### Level editor ergonomics

- **2a. Wormhole pair radius sync:** editing the second wormhole's radius changes its gizmo and inspector without affecting the first wormhole or the simulated pair. Decide between syncing paired shapes or supporting independent radii.
- **2b & 2c. Draw.io-style line and box manipulation for reflectors and walls:** replace centre-anchored resizing with opposite-endpoint or opposite-edge pinning and click-and-drag placement, keeping level geometry backward compatible. Decide whether wall blocks stay axis-aligned or gain angle support.
- **2d. Clarify the `PLAY t` toolbar button:** the motion-preview toggle sits near `PLAYTEST` and is cryptic, especially on static levels. Rename or restyle it, or dim or hide it when nothing moves.
- **2e. Orbit start position (phase) editing:** orbit motion already has a phase, but neither the inspector nor the canvas handle can change where an orbiting object starts. Add start-angle dragging and/or an inspector control, and consider patrol phase too.

### Rendering performance and the `zrend` pipeline

Baseline on `01_black_hole` Hole 5 at 1280×800: about 0.34 ms ReleaseFast and about 2.12 ms Debug.

- **4a. Optimise C dependencies in Debug builds:** build `raylib` and `clay_zig` with release-fast optimisation even in Debug.
- **4b. Dynamic indexed vertex and index buffers in `RaylibBackend.submitMesh`:** replace the per-index immediate-mode loop to remove the CPU cost that grows with vertex count.
- **4c. Framebuffer and empty-pass hygiene in `zrend.Pipeline`:** merge consecutive passes that write the same render target, and skip framebuffer switches for empty passes.
- **4d. Reduce `ClayUi` draw-call interleaving** (low priority): revisit only if heavy screens such as the level editor regress.
