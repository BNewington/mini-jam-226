---
id: 6
title: Workstation and elf behaviour details
type: grilling
status: open
assignee:
blocked_by: [1, 5]
---

## Question

Exactly how does a Workstation run each tick? Decide how stock fills and empties, how craft time (in ticks) scales with the number of Elves (including zero), what happens when an output is blocked, what happens when the chosen recipe changes mid-craft, and how a stuck workstation (no elves, missing ingredient, blocked output) shows the player why.

Already decided in [Simulation tick and belt model](01-simulation-tick-and-belt-model.md): outputs are fed in turn, skipping blocked ones; handoffs work like belt moves.
