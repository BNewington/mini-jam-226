# PROTOTYPE: starting content draft (throwaway)

A rough first pass for [Starting content draft](../tickets/04-starting-content-draft.md), there to react to, not to keep.
The columns match the fields decided in [How items, recipes and workstation kinds are stored as data](../tickets/03-item-recipe-and-kind-data.md).
10 ticks = 1 s. Craft times are for **one Elf**.

## Production chain at a glance

```
Timber ──► Carving Bench ──► Wooden Rod ─────────┐
   └─────► Carving Bench ──► Wooden Box ─────────┼──► Assembly Table ──► Toy Train
Cotton ──► Sewing Table  ──► Fabric ──┬──────────┼──► Assembly Table ──► Rag Doll
   └──────────────────────────────────┴► Sewing Table ──► Teddy Bear
Paint ───────────────────────────────────────────┘ (into the Assembly Table)
```

## Items (`ItemType`)

| id | display_name | cheer_value | raw? | placeholder colour |
|---|---|---|---|---|
| `timber` | Timber | 1 | yes | (has mesh) |
| `cotton` | Cotton | 1 | yes | white |
| `paint` | Paint | 1 | yes | crimson |
| `wooden_rod` | Wooden Rod | 3 | | burlywood |
| `wooden_box` | Wooden Box | 4 | | (has mesh) |
| `fabric` | Fabric | 3 | | light pink |
| `teddy_bear` | Teddy Bear | 12 | | sienna |
| `toy_train` | Toy Train | 25 | | red |
| `rag_doll` | Rag Doll | 30 | | orchid |

Rule of thumb: a product is worth roughly **4–5× the raw materials in it**, so crafting always beats delivering raw.

## Workstation kinds (`WorkstationKind`)

| id | display_name | size | max Elves | recipes |
|---|---|---|---|---|
| `carving_bench` | Carving Bench | 1×1 | 4 | Wooden Rod, Wooden Box |
| `sewing_table` | Sewing Table | 2×1 | 6 | Fabric, Teddy Bear |
| `assembly_table` | Assembly Table | 2×2 | 8 | Toy Train, Rag Doll |

## Recipes (`Recipe`)

| id | made at | ingredients | product | craft_ticks |
|---|---|---|---|---|
| `wooden_rod` | Carving Bench | Timber ×1 | Wooden Rod | 20 (2 s) |
| `wooden_box` | Carving Bench | Timber ×2 | Wooden Box | 30 (3 s) |
| `fabric` | Sewing Table | Cotton ×2 | Fabric | 30 (3 s) |
| `teddy_bear` | Sewing Table | Fabric ×1, Cotton ×2 | Teddy Bear | 50 (5 s) |
| `toy_train` | Assembly Table | Wooden Rod ×2, Wooden Box ×1, Paint ×1 | Toy Train | 80 (8 s) |
| `rag_doll` | Assembly Table | Fabric ×2, Wooden Rod ×1, Paint ×1 | Rag Doll | 80 (8 s) |

## Other buildings (`BuildingKind`)

| id | size | cheer_cost | basic speed |
|---|---|---|---|
| `belt` | 1×1 | 0 | 5 ticks per cell (2 cells/s) |
| `junction` | 1×1 | 0 | 5 ticks per cell |
| `supply` | 3×3 | 20 | 10 ticks per item (1 item/s) |

The Supply stays **3×3**, like the jam Store, but outputs only to belts beside the **middle cell of each side** (4 possible outputs).

## Game content (`GameContent`)

- `starting_cheer`: **40**, which is one Supply (20) plus two Elves (10 each)
- `elf_hire_cost`: **10**
- `toolbar`: Belt, Junction, Supply, (Elf), Carving Bench, Sewing Table, Assembly Table

## Orders (given out in this order, up to 3 open)

| # | item | count | bonus_cheer |
|---|---|---|---|
| 1 | Wooden Rod | 10 | 20 |
| 2 | Wooden Box | 5 | 25 |
| 3 | Fabric | 10 | 30 |
| 4 | Teddy Bear | 5 | 50 |
| 5 | Wooden Rod | 25 | 40 |
| 6 | Toy Train | 3 | 80 |
| 7 | Teddy Bear | 15 | 100 |
| 8 | Rag Doll | 5 | 120 |
| 9 | Toy Train | 10 | 200 |
| 10 | Rag Doll | 15 | 300 |

## A first minute, roughly

Place a Timber Supply (40 → 20 cheer) and hire two Elves (→ 0). Belt the Supply to a Carving Bench and the bench to the Sleigh. With 2 Elves a rod takes about 1 s if each Elf adds the same speed, so the bench makes about 1 rod/s from 1 timber/s, which is about **3 cheer/s**. The first order (10 rods) closes in roughly 10 s for +20. A second Supply is affordable in under 10 s.

## Verdict (2026-12-21)

Accepted as drafted, except that the Supply stays 3×3 with 4 outputs (the middle of each side). The numbers are left to balancing.
