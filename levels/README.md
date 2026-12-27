# Level design · Interaction matrix and chapter progression

**Teach one element at a time, then give each combination its own chapter.** A player who finishes Black Hole Solo should be able to predict which way a shot will bend. White Hole Solo then gives them a familiar shot where that prediction reverses. Save the first push–pull puzzle until every element has had a solo introduction.

The campaign has **24 chapters and 74 holes**. Choose a chapter on the title screen to play it in order, or select any of its holes in Practice. The tables below link to the level folders.

## Authoring and publication

Create or open any `.level.json` under this directory in the editor. Save it with a unique, stable document ID and set its par. Saving a level leaves the [campaign](campaign.json) unchanged. To publish it, add its relative path to a chapter’s `levels` array using forward slashes. Chapter and hole numbers follow array order. Chapter par is the sum of the listed pars. Keep chapter IDs stable for existing leaderboards.

After a clean under-par playtest with no aborts, use **SAVE CLEAR** to verify the recording from the default pose and update [reference clears](reference_clears.json). Each ID has one solution, even across folder moves. Both legacy custom files declare `custom_01`, so saving a clear for either replaces the shared entry.

| Chapters | Design goal |
| --- | --- |
| 01–06 | Learn how each flight element changes direction, position or speed. |
| 07–09 | Learn what persists between shots and what it takes to clear a hole. |
| 10–11 | Learn to predict motion on a line, then on a circle. |
| 12–23 | Solve one pair of elements per chapter. |
| 24 | Combine three elements after practising all three pairs. |

## What counts as one element?

Start with a fixed tee, aim and power, one stationary one-hit target and optional indestructible walls. These are the common parts of a hole. Use walls to close shortcuts or frame a gap. Keep them still and leave a readable route.

Group holes by the **set of skills the player needs**. Count each distinct element once, regardless of how many copies appear or which one the shot encounters first.

| Layout | Chapter | Reason |
| --- | --- | --- |
| Three black holes, static walls, one goal | Black Hole | The player only has to read attraction. |
| Two linked portal mouths | Wormhole | The pair is one device. A second pair still belongs here. |
| One black hole and one white hole | Black Hole × White Hole | The shot must use both pull and push. |
| One black hole on a patrol path | Black Hole × Patrol | The player must predict where the pull will come from. |
| One black hole, two stationary one-hit targets | Black Hole × Multiple Targets | Both routes must be solved to clear the hole. |

Vary tee height, target radius, wall dimensions and spacing within a chapter. A breakable wall, another objective, extra target HP or a moving object changes the task and gets its own introduction. Remove any element the player can ignore, or change the layout until it matters.

## Solo chapters

Start each chapter with a generous example. Change one property on the next hole so the player can see what caused the difference. Finish by asking them to apply the same rule in a new layout. Give a mechanic more holes only when it offers more decisions.

| Chapter | Holes | Par | Opening hole | Variation | Final test |
| --- | ---: | ---: | --- | --- | --- |
| [01 · Black Hole Solo](01_black_hole/) | 5 | 13 | Pull a shot around a wall | Change power, then skim a stronger core | Pass between two wells and bend around a third |
| [02 · White Hole Solo](02_white_hole/) | 5 | 13 | Push a shot away from a core | Change distance, then power | Thread offset repulsors without being pushed into a wall |
| [03 · Reflector Solo](03_reflector/) | 3 | 7 | Bank off a long horizontal face | Tilt the face and move the contact point | Link two banks around a blind corner |
| [04 · Wormhole Solo](04_wormhole/) | 3 | 7 | Cross a solid divider through one pair | Offset the goal to reveal how the exit keeps the entry heading | Line up two successive pairs |
| [05 · Accelerator Solo](05_accelerator/) | 2 | 4 | Cross a broad boost strip | Repeat the line through a longer strip at the same rate | Compare arrival times at the same launch power |
| [06 · Decelerator Solo](06_decelerator/) | 3 | 7 | Cross a short drag strip | Extend the strip until a soft shot expires | Choose enough power to reach a distant goal in time |
| [07 · Breakable Block](07_breakable_block/) | 3 | 11 | Break a one-hit screen, then shoot through | Compare a thick one-hit block with a thin two-hit block | Choose which half of a large goal to expose for fewer strokes |
| [08 · Reinforced Target](08_reinforced_target/) | 2 | 7 | Hit a two-HP goal once and see it survive | Repeat the same aim to finish it | Recognise how many strokes a three-HP goal requires |
| [09 · Multiple Targets](09_multiple_targets/) | 3 | 10 | Clear two widely separated goals | Place one directly behind the other | Find three distinct firing lines through wall gaps |
| [10 · Patrol](10_patrol/) | 3 | 8 | Lead a slowly travelling target | Compare the turnaround with the faster middle of its path | Fire through a passing gap between moving walls |
| [11 · Orbit](11_orbit/) | 3 | 7 | Intercept a goal on a wide circle | Reverse its direction in a familiar layout | Pick the visible arc and lead the goal through a fixed gap |

Keep 05 and 08 to two short demonstrations apiece. A boost preserves heading and a stationary reinforced goal accepts repeated shots. The stronger decisions come later when arrival time or repeatability matters.

### From pull to push

Use the existing first chapter as a reference for how far to explore one rule. Play all five holes in 01 before starting 02.

| Step | 01 · Black Hole Solo | 02 · White Hole Solo | What the player should discover in 02 |
| --- | --- | --- | --- |
| 1 | First Pull | First Push | Put the well below an open firing line. A horizontal shot rises. Aim a little lower to compensate. |
| 2 | Power & Curve | Wide Berth | Move the well nearer the line. A closer pass gives a bigger shove. |
| 3 | Event Horizon Hook | Punch Through | Frame the exit with a wide gap. Add power to limit deflection and reach it. |
| 4 | Binary S-Curve | Crosswind | Place one well below the approach and another above the exit. Let the second push undo the first. |
| 5 | Lagrange Needle | Off Centre | Begin with two repulsors either side of the firing line. Offset one and place the goal beyond a side gap so straight down the middle fails. |

For the first comparison, keep the tee, goal and power fixed while swapping the well in a design playtest. The bends should be visibly opposite. Give the first white hole its own open layout if copying the black hole's wall would hide the effect.

## Interaction matrix

These three tables cover all 55 distinct pairs of the 11 elements. The diagonal points to the solo chapters. Read each pair once, with the dash marking a mirrored cell. **Bold numbers** after 11 mark the main route. Unnumbered cells are candidates for extra chapters. **Hold** means the combination currently adds too little for a chapter of its own.

### Flight × flight

| Element | Black Hole | White Hole | Reflector | Wormhole | Accelerator | Decelerator |
| --- | --- | --- | --- | --- | --- | --- |
| Black Hole | 01 | **12** Pull then push | **14** Curve into a bank | Hook out of an exit | **16** Flatten a bend | **17** Tighten a hook |
| White Hole | — | 02 | Push onto a mirror | **15** Push into a mouth | Resist a shove | Amplify a shove |
| Reflector | — | — | 03 | **13** Bank into a mouth | Hold | Long bank before expiry |
| Wormhole | — | — | — | 04 | Hold | Skip part of a drag strip |
| Accelerator | — | — | — | — | 05 | Recover speed after drag |
| Decelerator | — | — | — | — | — | 06 |

### Flight × objectives and motion

| Element | Breakable Block | Reinforced Target | Multiple Targets | Patrol | Orbit |
| --- | --- | --- | --- | --- | --- |
| Black Hole | Hook around or break through | Repeat a close pass | Solve both sides of a well | **22** Time a moving pull | Slip past an orbiting core |
| White Hole | Deflect around a screen | Repeat a glancing pass | Split shots above and below | Wait for a repulsor to move clear | Use a rotating push |
| Reflector | Bank behind cover or pay to break it | Repeat a bank | Use opposite ends of one mirror | Catch a sliding mirror | **23** Bank to a moving goal |
| Wormhole | Break open an entrance | Repeat an angled exit | Reach two goals from one exit | Catch a moving entrance | Lead an orbiting exit |
| Accelerator | Hold | Hold | Hold | **20** Reduce the lead | Catch the near arc early |
| Decelerator | Hold | Hold | Reach a near and a far goal | **21** Increase the lead | Meet the goal on its return |

### Pairs within objectives and motion

| Element | Breakable Block | Reinforced Target | Multiple Targets | Patrol | Orbit |
| --- | --- | --- | --- | --- | --- |
| Breakable Block | 07 | Budget cover and goal hits | **18** Open a shared sightline | Break a sliding shutter or wait | Shoot through revolving cover |
| Reinforced Target | — | 08 | Count hits across mixed goals | **19** Reacquire on the return | Hit on two different arcs |
| Multiple Targets | — | — | 09 | Separate crossing targets | Pick off a rotating formation |
| Patrol | — | — | — | 10 | Align a sliding gap with an orbiting goal |
| Orbit | — | — | — | — | 11 |

A speed change alone cannot alter a static bank angle, portal heading or damage. That's why some speed pairings are on hold. A long drag route can still make the eight-second flight limit matter. Test it with a slow shot and a fast shot before investing in a chapter.

## Combination chapters

Each numbered pair has a three-hole chapter. Open with both effects easy to see, vary their order or relative strength, then ask the player to choose a solution. Keep the element set constant across all three holes. Each row below links two consecutive chapters through a shared lesson.

| Order | First chapter | Next chapter | What carries over |
| --- | --- | --- | --- |
| 12 → 13 | [Push and Pull](12_push_and_pull/) · Black Hole × White Hole | [Mirror Gate](13_mirror_gate/) · Reflector × Wormhole | Read the shot in two stages. Move from continuous bends to a precise contact point and exit heading. |
| 14 → 15 | [Bent Light](14_bent_light/) · Black Hole × Reflector | [Escape Velocity](15_escape_velocity/) · White Hole × Wormhole | Predict where a curve will meet a small surface or opening. |
| 16 → 17 | [Slingshot](16_slingshot/) · Black Hole × Accelerator | [Capture](17_capture/) · Black Hole × Decelerator | Reuse the same well and tee. Shift the goal from the shallow route to the deep hook. |
| 18 → 19 | [Breach](18_breach/) · Breakable Block × Multiple Targets | [Encore](19_encore/) · Reinforced Target × Patrol | Plan several strokes. First change the board, then learn to repeat a shot on a changing board. |
| 20 → 21 | [Fast Forward](20_fast_forward/) · Accelerator × Patrol | [Slow Motion](21_slow_motion/) · Decelerator × Patrol | Repeat a crossing target with the same period. Change how far ahead to aim. |
| 22 → 23 | [Wandering Stars](22_wandering_stars/) · Black Hole × Patrol | [Lunar Banks](23_lunar_banks/) · Reflector × Orbit | Move the source of the bend, then move the destination of a bank. |

### Chapter 12 · Push and Pull

1. **Relay.** Put the black hole above the approach and the white hole below the exit. Both bend the shot upward. Leave room to see each contribution.
2. **Countersteer.** Put both wells above the route. Pull up over a wall, then push back down toward the goal. Keep the tee and power range familiar.
3. **Return lane.** Reverse the order. Push down through the first gap, then let attraction lift the shot through the second. A straight shot and a single bend should each miss a different gap.

### First three-element chapter

[24 · Gravity Sniper](24_gravity_sniper/) combines **Black Hole × Accelerator × Patrol**. It brings together 16, 20 and 22. Start with a stationary well and a patrolling goal. The boost changes both the amount of bend and the arrival time. Next, put the well on patrol and fix the goal. Finish by moving the boost strip across the approach so the launch window determines how much speed the shot gains.

Use the same prerequisite rule for later triples. Teach every constituent pair first. If a pair is on hold, defer the triple until there is a reason to teach that pair.

## Playtest checks

Run `zig build test` after editing a level or the campaign. The [campaign replay](../src/platform/campaign_test.zig) checks every listed hole under default and varied controls. Each shot records `angle_deg`, `power` and optionally `release_tick`. Unpublished levels may have solutions too. Remove a solution when the last document declaring its ID is deleted.

- **Readability.** After one miss, can a player say what to change about aim, power, launch time or shot order? Use the previous trail to compare attempts.
- **Necessity.** Remove one element at a time and replay the intended shot. Look for a change in route, arrival window or strokes. Check for a simpler direct shot that bypasses the lesson. For the accelerator demonstration, measure travel time.
- **Fairness.** Check a small range of nearby angles, powers and launch times. Start generously. Tighten one variable at a time.
- **Completion.** The [shot search](../src/sim/course.zig) finds a hit on any target. Play through every required hit and destroyed block before setting par. Each hit removes one HP from a target or breakable block and ends the shot. Allow for the minimum required strokes plus room to learn.

The [level schema](../src/sim/level_adapter.zig) lists available properties. The [physics kernel](../src/sim/physics.zig) defines how they interact. Only listed levels enter the chapter sequence.
