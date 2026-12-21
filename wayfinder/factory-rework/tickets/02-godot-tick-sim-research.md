---
id: 2
title: Godot 4.8 approaches for tick-based factory sims
type: research
status: closed
assignee: Claude (research subagent)
blocked_by: []
---

## Question

What does Godot 4.8 offer for a simple tick-based factory simulation in GDScript? Specifically: driving a fixed tick (`_physics_process` with a physics tick rate, a Timer, or an accumulator in `_process`), drawing a few hundred moving items cheaply (separate nodes vs MultiMeshInstance3D), typed dictionaries (`Dictionary[Vector2i, Node]`) and typed arrays of resources, and storing enums vs resources in `.tres` files safely.

## Resolution

Full notes, with sources: [research/godot-tick-sim.md](https://github.com/BNewington/mini-jam-226/blob/research/godot-tick-sim/research/godot-tick-sim.md) on the throwaway branch `research/godot-tick-sim` (never merged).

- **Tick:** run a fixed-step accumulator inside `_physics_process` (for example one sim tick every 0.1 s) with integer per-tick logic, its own game-speed multiplier and a cap on catch-up steps. Pause through `SceneTree.paused`. Leave Jolt at 60 Hz. Not a Timer node (it fires at most once per frame), and don't change the global physics rate (that also changes Jolt).
- **Items:** a node per item is fine for a few hundred. A MultiMeshInstance3D per item type is cleaner once the sim holds plain data. Built-in physics interpolation won't smooth a 10 Hz sim, so the renderer lerps each item between cells using the accumulator fraction.
- **Typed collections:** `Dictionary[Vector2i, Node3D]` works (since 4.4), but `.get()` still returns Variant and nested typed collections aren't supported. Exported `Array[MyResource]` works.
- **Item data:** exported enums are saved as ints, so reordering one silently changes saved data. Use an `ItemType` Resource (`class_name`, `StringName` id) with one `.tres` per item, which recipes and Supplies reference.
