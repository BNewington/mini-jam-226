---
id: 2
title: Godot 4.8 approaches for tick-based factory sims
type: research
status: open
assignee:
blocked_by: []
---

## Question

What does Godot 4.8 offer for a simple tick-based factory simulation in GDScript? Specifically: driving a fixed tick (`_physics_process` with a physics tick rate, a Timer, or an accumulator in `_process`), drawing a few hundred moving items cheaply (separate nodes vs MultiMeshInstance3D), typed dictionaries (`Dictionary[Vector2i, Node]`) and typed arrays of resources, and storing enums vs resources in `.tres` files safely.
