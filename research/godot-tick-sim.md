# Godot 4.8: fixed simulation tick, item rendering, typed collections, item data

Research notes for the factory sim (isometric grid, belts, workstations). Target: Godot 4.8, GDScript, Jolt Physics (`physics/3d/physics_engine="Jolt Physics"` in `project.godot`).

Sources are official Godot docs (the `stable` branch is the 4.8 docs) and official release notes. Where a claim is my inference and not stated by a source, it says **(inference)**.

---

## 1. Driving a fixed simulation tick

### What the sources say

**`_physics_process`**
- It runs "once on each physics tick". Its `delta` equals `Engine.time_scale / Engine.physics_ticks_per_second`, and the docs warn that "accumulated delta may diverge from real world seconds". [Node](https://docs.godotengine.org/en/stable/classes/class_node.html)
- `physics_ticks_per_second` (default 60) "controls how often physics simulation and the Node._physics_process() method are run". [Engine](https://docs.godotengine.org/en/stable/classes/class_engine.html)
- `Engine.time_scale` "does not automatically adjust physics_ticks_per_second". Raising it makes each tick cover more game time, with a larger `delta`; it does not add more ticks. It also affects Timer, SceneTreeTimer and anything else driven by delta. [Engine](https://docs.godotengine.org/en/stable/classes/class_engine.html)
- `max_physics_steps_per_frame` (default 8) caps catch-up. Beyond that cap, the game visibly slows down. [Engine](https://docs.godotengine.org/en/stable/classes/class_engine.html)
- `physics_jitter_fix` (default 0.5) lets ticks drift from real time to smooth jitter. The docs recommend setting it to `0` for custom interpolation or networked games. [Engine](https://docs.godotengine.org/en/stable/classes/class_engine.html)
- Pausing: `PROCESS_MODE_PAUSABLE` nodes stop processing when `SceneTree.paused` is true. This covers both `_process` and `_physics_process`. [Node](https://docs.godotengine.org/en/stable/classes/class_node.html)

**Timer node**
- A Timer can only fire once per physics frame or once per process frame, depending on `process_callback`. An unstable frame rate makes it fire inconsistently. The docs also say "for very short timers, it is recommended to write your own code instead of using a Timer node". [Timer](https://docs.godotengine.org/en/stable/classes/class_timer.html)
- A Timer follows `Engine.time_scale` unless `ignore_time_scale` is set. It also has its own `paused` flag. [Timer](https://docs.godotengine.org/en/stable/classes/class_timer.html)

**Physics tick rate guidance**
- The interpolation docs give this rough guide: 10–30 ticks/s for better CPU performance at the cost of input delay, 30–60 for complex scenes, and 60+ for fast physics. You can change the rate at any time. [Using physics interpolation](https://docs.godotengine.org/en/stable/tutorials/physics/interpolation/using_physics_interpolation.html)

**Jolt**
- Jolt is built into the engine since 4.4 ([4.4 release](https://godotengine.org/releases/4.4/)). Since 4.6 it is the default for new 3D projects ([4.6 release](https://godotengine.org/releases/4.6/)). The [Jolt docs page](https://docs.godotengine.org/en/stable/tutorials/physics/using_jolt_physics.html) says nothing about tick rate, time scale or determinism.

### Trade-offs

| Option | Determinism | Pause | Speed-up (2x/4x) | Interaction with Jolt |
|---|---|---|---|---|
| `_physics_process` with a custom `physics_ticks_per_second` | Fixed step: one call per tick, and every tick at a given time scale has the same delta | Follows `SceneTree.paused` / `process_mode` | `time_scale` makes delta larger instead of adding ticks, so a "1 tick = 1 belt step" sim would not speed up unless it uses delta. Raising `physics_ticks_per_second` adds ticks but also steps Jolt more often **(inference)** | One global rate, so the sim rate is tied to the physics rate. Choosing the sim tick (say 10/s) for physics too makes any Jolt bodies and raycasts coarse |
| Timer node | Weakest: at most one timeout per frame, so it drops or bunches ticks under load | Own `paused` flag plus `process_mode` | Follows `time_scale` | Independent of physics |
| Accumulator (in `_process` or `_physics_process`) | Fixed step that you control, with a while-loop that catches up | Follows `process_mode` | Multiply accumulated time by a game-speed factor, so ticks become more frequent and each tick is still one step. Cap steps per frame the way `max_physics_steps_per_frame` does | Independent. Physics keeps its own 60 Hz |

### Recommendation for this project

Run the sim on a **fixed-step accumulator inside `_physics_process`** of a single `Simulation` node, for example `SIM_TICK = 0.1` s:

```gdscript
var _acc := 0.0
var speed := 1.0  # game speed-up, independent of Engine.time_scale

func _physics_process(delta: float) -> void:
    _acc += delta * speed
    var steps := 0
    while _acc >= SIM_TICK and steps < MAX_STEPS:
        _tick()          # integer, grid-based logic only; no delta inside
        _acc -= SIM_TICK
        steps += 1
```

- Belts and workstations count ticks with integers, so given the same inputs the result is identical. That makes it testable.
- Pausing works for free through `SceneTree.paused`.
- Physics stays at 60 Hz for Jolt and picking raycasts.
- Running the accumulator from `_physics_process` (and not `_process`) puts sim state changes on physics ticks. Built-in physics interpolation needs that (see section 2).
- Avoid Timer nodes for the core tick.
- Use your own `speed` multiplier rather than `Engine.time_scale` for fast-forward, so UI tweens and camera motion are unaffected. `time_scale` also works, because the accumulator reads delta, but it slows or speeds everything else too.

---

## 2. Drawing a few hundred moving items

### What the sources say

- A MultiMesh draws many copies of one mesh in one draw primitive: "extremely efficient because it uses the GPU hardware". The docs suggest using the servers directly for thousands of objects and MultiMesh for far more. [Using MultiMesh](https://docs.godotengine.org/en/stable/tutorials/performance/using_multimesh.html)
- MultiMesh limits ([Using MultiMesh](https://docs.godotengine.org/en/stable/tutorials/performance/using_multimesh.html), [MultiMesh class](https://docs.godotengine.org/en/stable/classes/class_multimesh.html)):
  - There is no per-instance frustum culling. All instances are drawn or hidden together.
  - Changing `instance_count` "clears and (re)sizes the buffers". Allocate the maximum up front and draw fewer with `visible_instance_count`.
  - `use_colors` and `use_custom_data` can only be set while `instance_count` is 0.
  - Setting `custom_aabb` "prevents costly runtime AABB recalculations".
  - Each MultiMesh draws one mesh, so you need one MultiMesh per item type.
- **Built-in physics interpolation covers 3D since Godot 4.4**. 4.3 shipped 2D interpolation only ([4.3](https://godotengine.org/releases/4.3/), [4.4](https://godotengine.org/releases/4.4/)).
  - Enable it with *Project Settings > Physics > Common > Physics Interpolation*. It is "optional, and disabled by default". [Intro](https://docs.godotengine.org/en/stable/tutorials/physics/interpolation/physics_interpolation_introduction.html)
  - It works for anything moved on the fixed tick, not only physics bodies ("fixed timestep interpolation"). The cost is about one tick of visual lag. [Intro](https://docs.godotengine.org/en/stable/tutorials/physics/interpolation/physics_interpolation_introduction.html)
  - Rules: set transforms in `_physics_process`. Call `reset_physics_interpolation()` after a teleport or spawn: set the transform first, then reset. [Using physics interpolation](https://docs.godotengine.org/en/stable/tutorials/physics/interpolation/using_physics_interpolation.html)
  - Since 4.5, interpolated parent transforms propagate to their children. [Advanced](https://docs.godotengine.org/en/stable/tutorials/physics/interpolation/advanced_physics_interpolation.html)
  - **MultiMesh supports it per instance.** `MultiMesh.set_buffer_interpolated()` makes "the renderer … automatically interpolate the data at each frame". `reset_instance_physics_interpolation()` stops one instance from interpolating on the current tick. `physics_interpolation_quality` chooses between fast and high quality. [MultiMesh class](https://docs.godotengine.org/en/stable/classes/class_multimesh.html), [Advanced](https://docs.godotengine.org/en/stable/tutorials/physics/interpolation/advanced_physics_interpolation.html)
- `Engine.get_physics_interpolation_fraction()` returns how far rendering is through the current physics tick, for rolling your own interpolation. [Engine](https://docs.godotengine.org/en/stable/classes/class_engine.html)

### Recommendation for this project

- **A few hundred items:** one `MeshInstance3D` per item is acceptable at this scale **(inference: the docs reserve servers and MultiMesh for thousands and more)**. It is the simplest option, and items can keep per-node collision for picking.
- **Better:** one `MultiMeshInstance3D` per item type, owned by a renderer that reads sim state. This keeps the sim pure data (`Item` as a plain object or struct in belt slots, with no nodes). Allocate a capped `instance_count` once, set `visible_instance_count`, and set `custom_aabb` to the factory bounds.
- **Smoothing:** the sim tick (~10 Hz) is slower than the physics tick (60 Hz). Physics interpolation smooths between *physics* ticks, so it will not smooth a 10 Hz sim on its own. Compute each item's visual position in the renderer as `lerp(cell_from, cell_to, progress)`, with `progress = (ticks_into_move + _acc / SIM_TICK) / ticks_per_cell`.
  - Write those positions every physics tick.
  - With built-in physics interpolation turned on, also use `set_buffer_interpolated()` for the 60→display-rate step.
  - Leave built-in interpolation off and write positions in `_process` with the same formula. That is simpler and nearly as good for slow-moving belts **(inference)**.
  - Call `reset_instance_physics_interpolation()` (or `reset_physics_interpolation()` on nodes) when an item spawns or jumps.

---

## 3. Typed dictionaries and typed arrays of custom Resources

- **Typed dictionaries arrived in 4.4.** The syntax is `Dictionary[KeyType, ValueType]`, and both types are required; `Variant` leaves one side untyped. [GDScript basics](https://docs.godotengine.org/en/stable/tutorials/scripting/gdscript/gdscript_basics.html), [4.4 release](https://godotengine.org/releases/4.4/)
  - Typed dictionaries "can only contain keys and values of the given types, or that inherit from the given classes". [Dictionary](https://docs.godotengine.org/en/stable/classes/class_dictionary.html)
  - `Dictionary[Vector2i, Node3D]` (a built-in key type and a native class value) is valid. So is a user `class_name` as the value type.
- **Limits:**
  - Nested typed collections such as `Dictionary[String, Dictionary[String, int]]` and `Array[Array[float]]` are not supported. [GDScript basics](https://docs.godotengine.org/en/stable/tutorials/scripting/gdscript/gdscript_basics.html), [Exports](https://docs.godotengine.org/en/stable/tutorials/scripting/gdscript/gdscript_exports.html)
  - Methods such as `get()`, `keys()` and `values()` still return `Variant`. Only the `[]` operator is type-safe. [Dictionary](https://docs.godotengine.org/en/stable/classes/class_dictionary.html)
  - Typed arrays with different element types cannot be assigned to each other, even subtype to supertype. Use `assign()`. [GDScript basics](https://docs.godotengine.org/en/stable/tutorials/scripting/gdscript/gdscript_basics.html)
  - Erasing entries while iterating is unsupported. [Dictionary](https://docs.godotengine.org/en/stable/classes/class_dictionary.html)
- **Exports:**
  - `@export var x: Array[MyResource]` works. For Resource-derived element types, the inspector lets you drag multiple files from the FileSystem dock onto the array. [Exports](https://docs.godotengine.org/en/stable/tutorials/scripting/gdscript/gdscript_exports.html)
  - The 4.4 release notes say the inspector was updated so you can assign typed keys and values in the editor ([4.4](https://godotengine.org/releases/4.4/)). The exports doc page does not cover typed dictionary exports explicitly.
- **Recommendation:**
  - Use `Dictionary[Vector2i, GridOccupant]` (or `Node3D`) at runtime for the grid map. Wrap reads in typed helper functions, since `.get()` returns Variant.
  - Use `Array[Recipe]` / `Array[ItemStack]` exports for recipe inputs. Multi-input workstations need a list of inputs, which fits `@export var inputs: Array[ItemStack]`, with `ItemStack` being a Resource holding `item: ItemType` and `count: int`.
  - Avoid nested typed collections. Wrap the inner one in a Resource instead.

---

## 4. Item types in `.tres`: enum ints vs Resource references

- An exported enum "will be stored as an integer". `@export_enum` on an `int` stores "the index of the selected option". [Exports](https://docs.godotengine.org/en/stable/tutorials/scripting/gdscript/gdscript_exports.html)
- Enum keys without an explicit value take the previous value + 1, starting from 0. [GDScript basics](https://docs.godotengine.org/en/stable/tutorials/scripting/gdscript/gdscript_basics.html)
- Inserting or reordering an enum entry therefore silently changes what every saved `.tres`/`.tscn` integer means.
  - The official docs give no warning about this. The behaviour follows from the two statements above. I found no Godot proposal addressing it; community advice is to pin explicit values and only append.
  - `@export_enum` on a `String` property stores the string, which survives reordering. [Exports](https://docs.godotengine.org/en/stable/tutorials/scripting/gdscript/gdscript_exports.html)
- Custom Resources are the documented data-container pattern. [Resources](https://docs.godotengine.org/en/stable/tutorials/scripting/resources.html)
  - Give the script `class_name` so the type appears in the Create Resource dialog.
  - `.tres` files are "version-control-friendly text files".
  - Loads are cached ("it only loads it once"), so every reference to `res://items/wood.tres` is the same instance. Compare items with `==` on the reference.
  - Exported references are saved by path (`ext_resource`). Renaming a file through the Godot editor updates the references to it, but moving it outside the editor breaks them **(inference / general Godot behaviour; not stated on these pages)**.
  - Inner classes cannot be used as Resource scripts, because "Godot will not serialize the custom properties on the script inner class properly".
- **Recommendation:** define `class_name ItemType extends Resource` with `id: StringName`, `display_name`, `icon`, `mesh`, and the "christmas cheer" value if needed. Then:
  - Make one `.tres` per item under `resources/items/`.
  - Recipes, stores and supplies reference `ItemType` resources (`@export var output: ItemType`, `@export var inputs: Array[ItemStack]`).
  - Keep the `id: StringName` for save games and debugging.
  - If an enum is kept anywhere, give every entry an explicit value and never reorder.

---

## Source list

- Node: https://docs.godotengine.org/en/stable/classes/class_node.html
- Engine: https://docs.godotengine.org/en/stable/classes/class_engine.html
- Timer: https://docs.godotengine.org/en/stable/classes/class_timer.html
- Physics interpolation intro: https://docs.godotengine.org/en/stable/tutorials/physics/interpolation/physics_interpolation_introduction.html
- Using physics interpolation: https://docs.godotengine.org/en/stable/tutorials/physics/interpolation/using_physics_interpolation.html
- Advanced physics interpolation: https://docs.godotengine.org/en/stable/tutorials/physics/interpolation/advanced_physics_interpolation.html
- Using MultiMesh: https://docs.godotengine.org/en/stable/tutorials/performance/using_multimesh.html
- MultiMesh class: https://docs.godotengine.org/en/stable/classes/class_multimesh.html
- GDScript basics: https://docs.godotengine.org/en/stable/tutorials/scripting/gdscript/gdscript_basics.html
- GDScript exports: https://docs.godotengine.org/en/stable/tutorials/scripting/gdscript/gdscript_exports.html
- Dictionary: https://docs.godotengine.org/en/stable/classes/class_dictionary.html
- Resources: https://docs.godotengine.org/en/stable/tutorials/scripting/resources.html
- Using Jolt Physics: https://docs.godotengine.org/en/stable/tutorials/physics/using_jolt_physics.html
- Release notes: https://godotengine.org/releases/4.3/ , https://godotengine.org/releases/4.4/ , https://godotengine.org/releases/4.6/
