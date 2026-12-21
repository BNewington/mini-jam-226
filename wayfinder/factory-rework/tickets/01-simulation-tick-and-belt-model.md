---
id: 1
title: Simulation tick and belt model
type: grilling
status: closed
assignee: Benjamin Newington (Claude session)
blocked_by: []
---

## Question

How does the factory move items each tick? Decide the tick rate (and whether belt speed is tied to it), that a belt cell holds one item, the order buildings are updated in so items pass between cells without two items taking the same cell, how items move through Splitters and Mergers, and how item visuals are animated smoothly between ticks.

Use what [Godot 4.8 approaches for tick-based factory sims](02-godot-tick-sim-research.md) finds, if it has reported.

## Resolution

Grilled with the owner, 2026-12-21.

- **Tick:** a fixed 0.1 s tick (`TICK_SECONDS`), run by an accumulator in `_physics_process` (as the research recommends). Building and deleting happen between ticks, never during one.
- **Speed is counted in whole ticks, per building**, so belts and Supplies can be upgraded later: a Belt has *ticks per cell* (basic 5 = 2 cells/s), a Supply *ticks per item* (basic 10 = 1 item/s), a Junction *ticks per cell* like a belt (basic 5). Craft times are in ticks too. An upgrade only lowers the number; *how* you upgrade is out of scope for this map.
- **One Item per cell.** The sim's grid data owns where items are; Items are passive and only render.
- **Moving:** an item counts ticks on its cell; when the count reaches the leaving belt's ticks per cell it moves into the next cell if that cell is free. A finished but blocked item moves the moment the cell frees, without counting again.
- **Update order: downstream first**, from the head of each line backwards, so a packed line moves together. The order is rebuilt only when the layout changes. A completely full loop stalls.
- **Belt inputs:** a belt accepts items from its back and both sides, never its front; when two neighbours offer an item on the same tick it takes them in turn.
- **Junction** replaces Splitter and Merger: one 1×1 building that takes inputs in turn and feeds outputs in turn; the belts around it decide whether it splits or merges. Glossary updated.
- **Outputs in turn, skipping blocked ones:** Junctions, Supplies and Workstations rotate through their outputs and skip any that is full.
- **Building handoffs** (into a Workstation or Santa's Sleigh, out of a Workstation or Supply) work like a belt move; the item waits on its belt if the building won't take it.
- **Visuals:** one Node3D per Item, lerped from its previous cell by `progress / ticks_per_cell` plus the accumulator fraction; it sits still while blocked.
