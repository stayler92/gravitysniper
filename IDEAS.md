# Gravity Sniper — Ideas & Future Mechanics

A parking lot for gravity well variants, player abilities, scoring hooks, and game modes to explore beyond the core MVP.

## Gravity Well Variants

- **Anti-Gravity / Repulsor Well**: Pushes projectiles away instead of pulling them in. Enables S-curves, slalom corridors, and bouncing a shot *around* a dense attractive well.
- **Binary Orbit Pair**: Two wells orbiting a shared center along a deterministic circular path (wells still don't dynamically simulate N-body gravity on each other). Creates a rhythmic timing gate.
- **Pulsing / Breathing Well**: Stationary well whose effective mass oscillates sinusoidally over time, visualized by expanding/contracting field rings. Adds timing skill even without translation.
- **Singularity (High-Risk Slingshot)**: Very strong gravity paired with a larger lethal event horizon. Grazing just outside the core delivers a massive speed boost; clipping it destroys the shot.
- **Drag Nebula / Cloud**: A soft region of space that applies linear damping to projectile velocity, altering how sharply downstream gravity wells bend the arc.
- **Wormhole Pair**: Linked entry/exit portals that teleport a projectile across the field while preserving its velocity vector (or rotating it by a fixed angle).

## Player & Ammo Mechanics

- **Focus / Breath Hold**: Temporary slow-motion window while aiming, helping time shots against fast-moving wells and targets (limited resource or cooldown).
- **Ammo Types**:
  - *Standard Round*: Baseline mass and muzzle speed.
  - *Heavy Slug*: Less affected by gravity wells; punches straighter through dense fields.
  - *Light Dart*: High curvature; useful for tight hooks around obstacles.
  - *Split Shot*: Splits into 2–3 sub-projectiles mid-flight on secondary input.
- **Shot Banking / Charge**: Holding fire to charge muzzle velocity vs. setting power explicitly.

## Scoring & Style Bonuses

- **One-Shot Kill**: Clear a stage on the first projectile fired.
- **Slingshot Bonus**: Pass within a tight grazing threshold of a well's core without colliding before hitting the target.
- **Hook / Orbit Shot**: Total accumulated deflection angle exceeds 180 degrees before impact.
- **Long Bomb**: Hit the target after an extended flight duration.
- **Thread the Needle**: Pass directly between two close gravity wells.

## Modes & Meta Features

- **Shareable / Daily Seeds**: Deterministic `u64` procedural seeds so players can share tricky stages or compete on the same daily sequence.
- **Ghost Replay / Killcam**: Slow-motion replay of the winning shot with full trajectory trail and grazing highlights.
- **Sandbox / Field Editor**: Place custom wells, motion paths, and targets to craft and share puzzle shots.

## Tooling & Testing

- **Headless CLI Campaign Solver & Batch Reporter**: A `zig build` CLI runner that replays all chapters without stopping on the first failure (printing every broken hole in one pass) and reuses `course.findWinningShot` to suggest replacement clears for broken single-shot holes after level or physics edits.
