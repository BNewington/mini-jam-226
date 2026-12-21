---
title: Factory rework
type: map
status: open
---

# Factory rework

## Destination

A build-ready spec, kept in this folder on `claude-improvements`, for the reworked factory. It covers the tick-based simulation, a shared building base, 1×1, 2×1 and 2×2 workstations with elves beside them, splitters and mergers, choosing what a Supply makes, Santa's Sleigh with orders and Christmas Cheer, build tools, camera and UI. Every decision is made, and it ends with a build order.

## Notes

- Godot 4.8, GDScript. A learning-focused post-jam project: keep it simple, readable GDScript in the style the project already uses, not an engine.
- Use the words in [GLOSSARY.md](../../GLOSSARY.md); update it when a term changes.
- Sessions consult the `grilling` and `domain-modeling` skills.
- Plan, don't build: tickets produce decisions, not code. Who builds the spec is decided later, so write it so either the owner or Claude can build from it.
- Never commit to `main`; all of this lives on `claude-improvements`.

Decided while charting (the starting point for every ticket):

- **Supply** replaces Store, in code too. You choose its raw material per Supply. It costs Christmas Cheer to place, fully refunded on delete.
- **Workstations** are the buildings. Their kind fixes their size (1×1, 2×1 or 2×2) and their recipes. They work only while Elves are at them.
- **Elves** are hired once with Christmas Cheer into an idle pool and can't be un-hired. You place one from the toolbar onto a free cell orthogonally beside a workstation, facing it; R picks which workstation when a cell touches two. Right-click returns it to the pool. Max elves = number of sides of the workstation (4 / 6 / 8). Elves and belts can't share a cell. Each elf adds the same amount of speed. All elves are the same.
- **Inputs and outputs, for every building:** a belt pointing in is an input, a belt pointing away is an output. Several outputs are fed in turn. R only changes shape and looks.
- **Workstation stock:** it holds each ingredient of its chosen recipe, up to twice what one craft uses, and crafts once everything is in. Items it can't take wait on the belt and block it.
- Deleting a workstation sends its elves back to the pool and loses its stored ingredients.
- **Splitter** (1×1): one input, outputs fed in turn. **Merger** (1×1): inputs taken in turn, one output.
- **Santa's Sleigh**: one, 3×3, already placed, can't be moved or deleted, takes items from any side. Every delivered item earns Christmas Cheer, more for complex items. Orders come from a fixed hand-written list, up to 3 open at a time, with a cheer bonus for finishing one. You start with enough cheer for one Supply and a couple of elves.
- Belts and workstations are free.
- **Controls:** R rotates; mouse wheel zooms; WASD or middle-drag pans; Q/E turns the camera 90°; right-click deletes; click-drag lays a line of belts.
- **UI:** a build toolbar with icons and number hotkeys, an info panel for every building, and a HUD with cheer, delivered counts and orders.

## Decisions so far

<!-- one line per closed ticket: - [title](tickets/NN-slug.md): gist -->

- [Godot 4.8 approaches for tick-based factory sims](tickets/02-godot-tick-sim-research.md): fixed-step accumulator in `_physics_process`, renderer lerps items between cells, typed dicts OK, item types as Resources rather than enum ints.

## Not yet specified

- **UI layout:** how the toolbar, info panels and HUD look and fit together. Needs content and workstation behaviour settled first.
- **Balancing and pacing:** the order list, cheer values and costs as one curve: how fast the game ramps up and when each workstation kind becomes needed.
- **Build order:** the final step-by-step order to build everything, once the decisions are in.

## Out of scope

- Countdown, winning and losing.
- Filters on splitters.
- Elves walking around (no pathfinding).
- Elves with trades.
- Menus, settings and a tutorial.
- Papercraft polish (animations, sounds).
- Save and load.
