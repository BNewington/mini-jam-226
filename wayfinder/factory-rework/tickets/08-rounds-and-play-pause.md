---
id: 8
title: Rounds and play/pause
type: grilling
status: closed
assignee: Benjamin Newington (Claude session)
blocked_by: []
---

## Question

How do rounds and play/pause work? The owner wants the game round-based: you build between rounds, and during a round the Supplies produce and the factory runs. To build mid-round you must pause. (This is groundwork for a tower defence layer, which is out of scope.)

Decide: what starts a round and what ends it (a timer, a delivery target, the player); what happens to items on belts and in workstation stock between rounds; whether Orders, cheer and Elf hiring are tied to rounds; what pausing freezes (the `Simulation` tick, item visuals) and what is still allowed while paused or between rounds (placing, deleting, moving Elves, changing recipes and Supply materials); the play/pause and start-round controls; and where round state lives (`GameState` and `Simulation` from [Building base and grid ownership](05-building-base-and-grid-ownership.md)).

Also decide **how Santa's Sleigh counts deliveries** (added from [Workstation and elf behaviour details](06-workstation-and-elf-behaviour.md)): which open Order a delivered item counts towards when two want the same item (orders 1 and 5 in [Starting content draft](04-starting-content-draft.md) both want Wooden Rods), what an item no open Order wants does (cheer only), and when the next Order opens.

## Resolution

Grilled with the owner, 2026-12-21. This redesigns how Christmas Cheer is earned.

- **A Round is a set of Orders.** The game opens between rounds; Play starts a round; it ends at the end of the tick in which its last Order fills. No timer ends a round (so "Countdown, winning and losing" stays out of scope).
- **Clean start:** when a round ends, every Item is cleared (on Belts and Junctions, in Workstation stock and output slots) and craft progress resets. The layout and the Elves stay.
- **Editing:** while paused **or** between rounds everything is editable (place, delete, place/return and hire Elves, recipes, Supply materials). While a round runs you can only watch, open info panels and move the camera.
- **Play/Pause:** one button, hotkey **Space**: between rounds it starts the next round, during a round it pauses, while paused it resumes. The HUD shows the round number and its Orders. No fast-forward.
- **State:** `GameState` holds `round_number`, `phase` (Between rounds or Running), `paused` and the round's running time. `Simulation` ticks only while Running and not paused, so item visuals freeze too. `SceneTree.paused` isn't used.
- **Orders per round:** each round has its own Orders, all open at once. `GameContent.rounds: Array[RoundOrders]` (a small inline resource holding `orders: Array[Order]`) replaces the single `orders` list and the "up to 3 open" rule. The round number is the position in that list.
- **Only Orders earn cheer.** Delivered items earn nothing on their own. An `Order` holds `item`, `count`, `max_cheer`, `min_cheer` and `duration_seconds`. Its reward slides smoothly from max to min over that duration of the round's running time (pauses don't count), then stays at min until filled. It's paid when the Order fills, and the Order UI shows the current value.
- **Santa's Sleigh** accepts every item and never blocks. An item counts towards the open Order that wants it; items no open Order wants (or whose Order is full) are discarded.
- **`ItemType.cheer_value` becomes `value`**, used only to price Orders.
- **Hand-written rounds** (the drafted Orders regrouped; numbers left to balancing): 1: Wooden Rod ×10 · 2: Wooden Box ×5, Fabric ×10 · 3: Teddy Bear ×5, Wooden Rod ×25 · 4: Toy Train ×3, Teddy Bear ×15 · 5: Rag Doll ×5, Toy Train ×10 · 6: Rag Doll ×15.
- **Generated rounds** follow the last hand-written one, endlessly: 2 Orders each, each a different random crafted (non-raw) item; count = 5 + 2 × rounds past the last hand-written one; `min_cheer` = `value` × count; `max_cheer` = 1.5 × min; `duration_seconds` = 6 × count. One function, its numbers as constants for balancing.

Revises [How items, recipes and workstation kinds are stored as data](03-item-recipe-and-kind-data.md) and [Starting content draft](04-starting-content-draft.md); glossary updated (Christmas Cheer, Order, Santa's Sleigh, new Round).
