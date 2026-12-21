---
id: 5
title: Building base and grid ownership
type: grilling
status: open
assignee:
blocked_by: [1]
---

## Question

What does the shared Building base look like? Decide its footprint and rotation (including 2×1 turning lengthways/sideways), how a building finds its inputs and outputs from the belts around it (pointing in = input, pointing away = output), how Elves take up cells, what replaces `occupied_cells`, and how the `FactoryManager` autoload is split up (grid, build controller, game state such as Christmas Cheer and orders).

Each building has a `BuildingKind` (size, cost, basic speed) from [How items, recipes and workstation kinds are stored as data](03-item-recipe-and-kind-data.md); decide how the Building base uses it.
