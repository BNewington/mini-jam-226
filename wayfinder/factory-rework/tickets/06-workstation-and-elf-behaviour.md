---
id: 6
title: Workstation and elf behaviour details
type: grilling
status: closed
assignee: Benjamin Newington (Claude session)
blocked_by: [1, 5]
---

## Question

Exactly how does a Workstation run each tick? Decide how stock fills and empties, how craft time (in ticks) scales with the number of Elves (including zero), what happens when an output is blocked, what happens when the chosen recipe changes mid-craft, and how a stuck workstation (no elves, missing ingredient, blocked output) shows the player why.

Already decided in [Simulation tick and belt model](01-simulation-tick-and-belt-model.md): outputs are fed in turn, skipping blocked ones; handoffs work like belt moves.

## Resolution

Grilled with the owner, 2026-12-21.

- **Starting a craft:** a craft starts when stock holds everything for one craft **and** the output slot is empty. Ingredients stay in stock while it crafts (taken at the end, not the start).
- **Progress:** each Elf adds 1 progress per tick; the craft finishes at the recipe's `craft_ticks`. With zero Elves progress pauses and is kept.
- **Finishing:** the ingredients are removed from stock and the product goes into a single **output slot**.
- **Handing out:** each tick the Workstation tries to hand the product to its next output belt, in turn, skipping blocked ones. No new craft starts until the slot is empty. No output belts at all counts as blocked.
- **Accepting ingredients:** `can_accept` is true for any ingredient of the current recipe while its stock is below 2× the amount per craft, from any input belt (no rotation between inputs).
- **Changing the recipe:** a new Workstation starts on the first recipe in its kind's list. Changing it cancels progress, keeps the stock the new recipe also uses (capped at its 2×), loses the rest, and keeps a waiting product, which still goes out.
- **Status:** **Working**, **No Elves**, **Missing ingredients**, **Output blocked** or **No output belt**. Anything but Working shows as an icon above the building and as a line in the info panel naming what's missing.
