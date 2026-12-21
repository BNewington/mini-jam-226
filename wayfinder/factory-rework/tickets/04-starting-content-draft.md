---
id: 4
title: Starting content draft
type: prototype
status: closed
assignee: Benjamin Newington (Claude session)
blocked_by: []
---

## Question

What starting content does the game ship with? Claude drafts a rough table for the owner to react to: workstation kinds (with size), raw materials per Supply, items, recipes (ingredients, product, base craft time), cheer value per item, costs for Supplies and Elves, starting cheer, and a first order list. Example to start from: a 1×1 Carving Bench (timber → wooden rod), a 2×1 Sewing Table (cotton + paint → ...), a 2×2 Assembly Table (rods + box + paint → toy).

Shape the table to the fields decided in [How items, recipes and workstation kinds are stored as data](03-item-recipe-and-kind-data.md) so it can be typed straight into `.tres` files (craft times in ticks: 10 ticks = 1 s).

## Resolution

Prototyped with the owner, 2026-12-21. The draft is kept on the throwaway branch `prototype/starting-content`: [starting-content.PROTOTYPE.md](https://github.com/BNewington/mini-jam-226/blob/prototype/starting-content/wayfinder/factory-rework/prototypes/starting-content.PROTOTYPE.md) (never merged). It was accepted as drafted except for the Supply's size. Every number below is a first guess that the **Balancing and pacing** work will tune.

- **Three workstation kinds, all available from the start** (no unlocks; the order list does the pacing).
- **A product earns roughly 4–5× the cheer of the raw materials in it**, and raw materials earn 1, so crafting always beats delivering raw.
- **The Supply stays 3×3** (like the jam Store) but outputs only to belts beside the **middle cell of each side**: 4 possible outputs, fed in turn.
- **When the order list runs out**, no new orders come; deliveries still earn cheer.

**Items** (`id`, cheer): raw `timber` 1, `cotton` 1, `paint` 1; `wooden_rod` 3, `wooden_box` 4, `fabric` 3, `teddy_bear` 12, `toy_train` 25, `rag_doll` 30.

**Workstation kinds:** `carving_bench` 1×1 (Wooden Rod, Wooden Box); `sewing_table` 2×1 (Fabric, Teddy Bear); `assembly_table` 2×2 (Toy Train, Rag Doll).

| Recipe | Ingredients | Product | craft_ticks (one Elf) |
|---|---|---|---|
| `wooden_rod` | Timber ×1 | Wooden Rod | 20 |
| `wooden_box` | Timber ×2 | Wooden Box | 30 |
| `fabric` | Cotton ×2 | Fabric | 30 |
| `teddy_bear` | Fabric ×1, Cotton ×2 | Teddy Bear | 50 |
| `toy_train` | Wooden Rod ×2, Wooden Box ×1, Paint ×1 | Toy Train | 80 |
| `rag_doll` | Fabric ×2, Wooden Rod ×1, Paint ×1 | Rag Doll | 80 |

**Buildings:** `belt` 1×1, free, 5 ticks per cell; `junction` 1×1, free, 5 ticks per cell; `supply` 3×3, 20 cheer, 10 ticks per item.

**Game content:** `starting_cheer` 40, `elf_hire_cost` 10; toolbar order Belt, Junction, Supply, (Elf), Carving Bench, Sewing Table, Assembly Table.

**Orders** (item × count, bonus): Wooden Rod ×10, 20 · Wooden Box ×5, 25 · Fabric ×10, 30 · Teddy Bear ×5, 50 · Wooden Rod ×25, 40 · Toy Train ×3, 80 · Teddy Bear ×15, 100 · Rag Doll ×5, 120 · Toy Train ×10, 200 · Rag Doll ×15, 300.

## Revised later

[Rounds and play/pause](08-rounds-and-play-pause.md): item cheer values are now each item's `value` (used only to price Orders), and the 10 Orders are regrouped into 6 hand-written rounds, after which rounds are generated.
