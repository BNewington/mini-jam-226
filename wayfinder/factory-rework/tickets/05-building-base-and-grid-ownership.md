---
id: 5
title: Building base and grid ownership
type: grilling
status: closed
assignee: Benjamin Newington (Claude session)
blocked_by: [1]
---

## Question

What does the shared Building base look like? Decide its footprint and rotation (including 2×1 turning lengthways/sideways), how a building finds its inputs and outputs from the belts around it (pointing in = input, pointing away = output), how Elves take up cells, what replaces `occupied_cells`, and how the `FactoryManager` autoload is split up (grid, build controller, game state such as Christmas Cheer and orders).

Each building has a `BuildingKind` (size, cost, basic speed) from [How items, recipes and workstation kinds are stored as data](03-item-recipe-and-kind-data.md); decide how the Building base uses it.

The Supply is 3×3 but connects only through the middle cell of each side ([Starting content draft](04-starting-content-draft.md)), while Santa's Sleigh takes items from every side cell: decide how a building says which of its edge cells can connect.

## Resolution

Grilled with the owner, 2026-12-21.

- **`Building`** (`class_name Building extends Node3D`) is the base of `Belt`, `Junction`, `Supply`, `Workstation` and `SantasSleigh`. It holds `kind: BuildingKind`, `origin: Vector2i` (the footprint's top-left cell), `facing: int` (0–3 quarter turns, replacing the raw `rot` angle) and `get_cells()`. Size comes from `kind.size`, swapped on facings 1 and 3 (a 2×1 Sewing Table turned becomes 1×2). On square buildings facing only changes the look.
- **Three virtual methods** every kind overrides: `tick()` (called by the sim in downstream-first order), `can_accept(item, from_cell) -> bool` and `accept(item, from_cell)`. A belt hands on an item by calling those on whatever is in front of it.
- **Santa's Sleigh gets a `BuildingKind`** too (`santas_sleigh.tres`, 3×3, cost 0, not on the toolbar), so every Building has a kind. This revises [How items, recipes and workstation kinds are stored as data](03-item-recipe-and-kind-data.md).
- **Connection points:** `can_connect(cell, side) -> bool` on the base, true by default; only the Supply overrides it to allow the middle of each side.
- **Connections go only through Belts.** When the layout changes (together with the downstream-first order), each building recomputes its inputs and outputs: a Belt on a connectable side pointing in is an input, pointing away is an output. Buildings touching each other directly don't pass items.
- **Grid ownership:** `occupied_cells` becomes `cells: Dictionary[Vector2i, Node3D]` mapping each occupied cell to its Building **or Elf**, plus a set of floor (buildable) cells. Elves share that dictionary, so Elves and Belts can't share a cell. Items aren't in the grid: each building holds its own (`Belt.item`, `Junction.item`, a Workstation's stock, the Supply's next item).
- **`FactoryManager` is split into four and removed:**
  - `Grid` (autoload): floor and occupant cells, cell↔world conversion, place and remove, a `layout_changed` signal.
  - `GameState` (autoload): Christmas Cheer, the idle Elf pool, open Orders, delivered counts, with signals for the HUD.
  - `Simulation` (node in `main.tscn`): the tick accumulator, update order, calling `tick()`.
  - `BuildController` (node in `main.tscn`): selected tool, facing, preview, placing and deleting; absorbs most of `object_preview.gd`.

The owner also made the game **round-based** during this ticket; that is its own ticket, [Rounds and play/pause](08-rounds-and-play-pause.md).
