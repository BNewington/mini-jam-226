---
id: 7
title: Build tools and camera controls
type: grilling
status: closed
assignee: Benjamin Newington (Claude session)
blocked_by: [5, 8]
---

## Question

How do the build tools and camera behave in detail? Decide the shape of a click-drag belt line (straight only, or L-shaped with corners), what right-click delete does for each building kind (refunds, elves returned, items on deleted belts), preview states (valid, invalid, not enough cheer), whether R on a belt drag changes the line, and the camera's limits (zoom range, pan bounds, Q/E with the isometric view).

Building happens only between rounds or while paused: see [Rounds and play/pause](08-rounds-and-play-pause.md).

## Resolution

Grilled with the owner, 2026-12-21.

- **Belt lines:** dragging with the Belt tool lays an **L-shaped** line from the press cell to the mouse cell, the corner made automatically and every belt facing along the path. **R** mid-drag flips which leg comes first. Releasing places it.
- **Over existing belts:** a line or single belt crossing an existing belt **re-faces** it (so clicking a belt with the Belt tool turns it). Cells holding anything else, or off the floor, show red and are skipped; the rest of the line is placed.
- **Placement snapping:** the footprint is centred on the mouse's exact ground position: `origin = round(mouse_ground - size / 2.0)` per axis, using the size after rotation. Odd sides snap to the cell under the mouse; even sides (a 2×2, the long side of a 2×1) snap to the nearest grid line, so they sit evenly around the cursor. One formula, no special cases.
- **Only belts drag.** Junction, Supply, Workstations and Elves place one per click.
- **Deleting:** right-click deletes; right-drag deletes everything it sweeps. Belt or Junction: its item is lost. Supply: full refund. Workstation: Elves go back to the pool, stock and any waiting product are lost. Elf: back to the pool. Santa's Sleigh: can't be deleted (red preview).
- **Preview:** green = valid; red = blocked (taken, off the floor, or an Elf not beside a Workstation with room); orange = not enough cheer, with the cost shown. While a round runs and isn't paused there's no preview, and the toolbar is greyed out with a "Pause to build" hint.
- **Leaving a tool:** Esc, or the active tool's number again. With no tool, left-click opens the clicked thing's info panel.
- **Camera:** a ground **pivot** with the orthographic camera as its child. WASD pans relative to the view; middle-drag drags the ground; the wheel sets the orthographic size between 8 and 30; the pivot is clamped to the floor's bounds; Q/E orbit 90° around the pivot with a ~0.25 s tween. R turns buildings clockwise **as seen on screen**, whichever way the camera faces.
