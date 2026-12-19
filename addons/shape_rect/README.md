# ShapeRect for Godot 4.8

`ShapeRect` is a `Control` that works like `ColorRect`, except it draws a shape. The shape stretches to fill the rect, so it works with anchors, containers and size flags.

## Install

1. Copy the `addons/shape_rect` folder into your project's `addons/` folder.
2. Optionally, enable **Shape Rect** under *Project > Project Settings > Plugins*. The node is registered through `class_name`, so it shows up under **Control** in the *Create Node* dialog even if you don't enable the plugin.

To see every shape, run `addons/shape_rect/demo/gallery.tscn`. You can delete the `demo` folder if you don't need it.

## Shapes

| Group | Shapes |
|---|---|
| Basic | Rectangle, Rounded Rectangle, Snipped Rectangle, Ellipse, Semicircle, Triangle, Right Triangle, Parallelogram, Trapezoid, Diamond, Regular Polygon (3–64 sides), Hexagon, Octagon, Cross, Frame, Donut, Pie, Chord, Block Arc, Heart, Lightning Bolt, Moon, Teardrop, Cloud |
| Block arrows | Right, Left, Up, Down, Left-Right, Up-Down, Quad, Notched Right, Pentagon, Chevron |
| Equation | Minus, Multiply, Divide, Equal (use Cross for Plus) |
| Stars & banners | Star (3–64 points, adjustable inner radius), Wave |
| Flowchart | Terminator, Document, Manual Input, Off-Page Connector, Delay, Punched Card. Process = Rectangle, Decision = Diamond, Data = Parallelogram, Preparation = Hexagon, Merge/Extract = Triangle |
| Callouts | Rectangle, Rounded Rectangle, Oval, Cloud (thought bubble), each with a movable tail tip |

## Properties

- **color**: the fill color. **texture** is an optional fill texture that gets multiplied by the color. A `GradientTexture2D` gives you gradients.
- **Outline**: `outline_width` (0 turns it off; adjustable in 0.05 px steps. The width scales with the node, camera zoom and window stretch; when it works out to 1 screen pixel or less it's drawn as a crisp hairline that fades with the width), `outline_color` and `antialiased`.
- **Shape Parameters**: the inspector shows only the ones the current shape uses. These are `corner_radius`, `point_count`, `inner_radius`, `thickness`, `inset`, `apex`, `head_length`, `shaft_width`, `start_angle`/`end_angle` and `tail_tip`. They do the same job as the yellow adjustment handles in Office.
- **Orientation**: `turns` rotates the shape in 90° steps inside the rect. `flip_h` and `flip_v` mirror it. For example, Triangle with `turns = 90°` points right.
- **precise_hit_test**: when this is on, mouse events only register on the visible shape instead of the whole rect.
- **get_polygons()** returns the shape's polygons in local coordinates, which is handy for things like collision.

## Code example

```gdscript
var star := ShapeRect.new()
star.shape = ShapeRect.Shape.STAR
star.point_count = 6
star.color = Color.GOLD
star.outline_width = 3
star.size = Vector2(128, 128)
add_child(star)
```
