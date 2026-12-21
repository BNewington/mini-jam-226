---
id: 3
title: How items, recipes and workstation kinds are stored as data
type: grilling
status: closed
assignee: Benjamin Newington (Claude session)
blocked_by: []
---

## Question

How are items, recipes, workstation kinds (with their size and recipe list) and other building kinds defined? Keep the `Item.Type` enum or switch to item resource files (name, look, cheer value)? What replaces the `Worker` resource now that a workstation's kind owns its recipes? Where do costs and the order list live?

## Resolution

Grilled with the owner, 2026-12-21. Scripts go in `resources/`, content `.tres` files in `data/`. `Worker.gd`, `Assembler.tres` and `WoodCarver.tres` are deleted.

- **`ItemType`** (`data/items/*.tres`, one per item) replaces the `Item.Type` enum: `id: StringName`, `display_name`, `cheer_value: int` (cheer earned on delivery), `mesh: Mesh`, `colour: Color` (placeholder box until a mesh exists), `icon: Texture2D`. The Item node holds `type: ItemType`.
- **`Recipe`** (`data/recipes/*.tres`, its own file so kinds can share it): `ingredients: Dictionary[ItemType, int]`, exactly one `product: ItemType` per craft, `craft_ticks: int` (craft time with one Elf).
- **`BuildingKind`** (`data/buildings/*.tres`): `display_name`, `icon`, `scene: PackedScene`, `size: Vector2i`, `cheer_cost: int`, and the basic speed (`ticks_per_cell` for Belt and Junction, `ticks_per_item` for Supply). Each placed building copies the speed into its own variable, so a later upgrade changes just that building. Belt, Junction and Supply each have one; Santa's Sleigh has none (never built).
- **`WorkstationKind extends BuildingKind`** replaces `Worker`: adds `recipes: Array[Recipe]` and `model: PackedScene` (its look). One shared Workstation scene reads its kind and builds itself. Glossary gained **Workstation kind**.
- **Elves** aren't a `BuildingKind`: hiring isn't placing a building, so the Elf toolbar entry is separate.
- **`GameContent`** (`data/game_content.tres`, loaded through one `const` preload, no folder scanning): `items`, `raw_materials` (what a Supply can make), `toolbar: Array[BuildingKind]` in hotkey order, `starting_cheer`, `elf_hire_cost`, `orders: Array[Order]` in the order they are given out.
- **`Order`** (inline sub-resources in `game_content.tres`): `item: ItemType`, `count: int`, `bonus_cheer: int`.

## Revised later

[Rounds and play/pause](08-rounds-and-play-pause.md): `ItemType.cheer_value` became `value` (used only to price Orders; delivering items earns nothing), `GameContent.orders` became `rounds: Array[RoundOrders]`, and `Order` now holds `item`, `count`, `max_cheer`, `min_cheer`, `duration_seconds`.
