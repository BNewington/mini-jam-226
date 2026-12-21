---
id: 8
title: Rounds and play/pause
type: grilling
status: open
assignee:
blocked_by: []
---

## Question

How do rounds and play/pause work? The owner wants the game round-based: you build between rounds, and during a round the Supplies produce and the factory runs. To build mid-round you must pause. (This is groundwork for a tower defence layer, which is out of scope.)

Decide: what starts a round and what ends it (a timer, a delivery target, the player); what happens to items on belts and in workstation stock between rounds; whether Orders, cheer and Elf hiring are tied to rounds; what pausing freezes (the `Simulation` tick, item visuals) and what is still allowed while paused or between rounds (placing, deleting, moving Elves, changing recipes and Supply materials); the play/pause and start-round controls; and where round state lives (`GameState` and `Simulation` from [Building base and grid ownership](05-building-base-and-grid-ownership.md)).
