---
title: Factory rework
type: map
status: open
---

# Factory rework

## Destination

A build-ready spec, kept in this folder on `claude-improvements`, for the reworked factory. It covers the tick-based simulation, rounds with play/pause (build between rounds or while paused), a shared building base, 1×1, 2×1 and 2×2 workstations with elves beside them, Junctions, choosing what a Supply makes, Santa's Sleigh with orders and Christmas Cheer, build tools, camera and UI. Every decision is made, and it ends with a build order.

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
- **Junction** (1×1, replaces Splitter and Merger; see [Simulation tick and belt model](tickets/01-simulation-tick-and-belt-model.md)): inputs taken in turn, outputs fed in turn.
- **Santa's Sleigh**: one, 3×3, already placed, can't be moved or deleted, takes items from any side. Only Orders earn Christmas Cheer, grouped into Rounds (revised by [Rounds and play/pause](tickets/08-rounds-and-play-pause.md); originally every delivered item earned cheer). You start with enough cheer for one Supply and a couple of elves.
- Belts and workstations are free.
- **Controls:** R rotates; mouse wheel zooms; WASD or middle-drag pans; Q/E turns the camera 90°; right-click deletes; click-drag lays a line of belts.
- **UI:** a build toolbar with icons and number hotkeys, an info panel for every building, and a HUD with cheer, delivered counts and orders.

## Decisions so far

<!-- one line per closed ticket: - [title](tickets/NN-slug.md): gist -->

- [Godot 4.8 approaches for tick-based factory sims](tickets/02-godot-tick-sim-research.md): fixed-step accumulator in `_physics_process`, renderer lerps items between cells, typed dicts OK, item types as Resources rather than enum ints.
- [Simulation tick and belt model](tickets/01-simulation-tick-and-belt-model.md): 0.1 s tick; speeds are whole ticks per cell or item (basic belt 5, Supply 10) so they can be upgraded; one item per cell, moved downstream first; belts accept from back and sides; Splitter and Merger become one Junction.
- [How items, recipes and workstation kinds are stored as data](tickets/03-item-recipe-and-kind-data.md): `ItemType`, `Recipe` and `BuildingKind`/`WorkstationKind` resources in `data/`, all gathered in one `GameContent` file with costs and the inline order list; `Worker` and the item enum go.
- [Starting content draft](tickets/04-starting-content-draft.md): 3 raw materials, 6 crafted items, 3 workstation kinds all available from the start, a 10-order list; the Supply stays 3×3 with one output per side; numbers left to balancing.
- [Building base and grid ownership](tickets/05-building-base-and-grid-ownership.md): a `Building` base (kind, origin, facing, `tick`/`can_accept`/`accept`, `can_connect`), connections only through belts, a cell→Building-or-Elf grid, and `FactoryManager` split into `Grid`, `GameState`, `Simulation` and `BuildController`.
- [Workstation and elf behaviour details](tickets/06-workstation-and-elf-behaviour.md): a craft starts with a full set of ingredients and an empty output slot, each Elf adds 1 progress per tick, ingredients are taken at the end, one output slot, recipe changes keep shared stock, and five statuses show why it's stuck.
- [Rounds and play/pause](tickets/08-rounds-and-play-pause.md): a Round runs until its own Orders are filled, then the factory is cleared; Space plays/pauses; build only while paused or between rounds; only Orders earn cheer, sliding from max to min over a timer; generated rounds follow the hand-written six.
- [Build tools and camera controls](tickets/07-build-tools-and-camera.md): L-shaped belt drags (R flips the corner) that re-face existing belts, footprints centred on the mouse by one snapping formula, right-drag delete, green/red/orange previews, and a clamped pivot camera with Q/E orbit.

## Not yet specified

Nothing left in the fog: the last patches became [UI layout](tickets/09-ui-layout.md), [Balancing and pacing](tickets/10-balancing-and-pacing.md) and [Build order](tickets/11-build-order.md).

## Out of scope

- Countdown, winning and losing.
- Tower defence. Rounds are added now as groundwork for it, but the defence itself is a later effort.
- Filters on Junctions.
- How belts and Supplies are upgraded (cost, tool, tiers). The sim keeps speed as a per-building number so upgrades can come later ([Simulation tick and belt model](tickets/01-simulation-tick-and-belt-model.md)).
- Elves walking around (no pathfinding).
- Elves with trades.
- Menus, settings and a tutorial.
- Papercraft polish (animations, sounds).
- Save and load.
