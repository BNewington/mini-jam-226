@tool
@icon("res://addons/shape_rect/icons/shape_rect.svg")
class_name ShapeRect
extends Control
## A Control that draws a solid vector shape: like [ColorRect], but for triangles, circles,
## stars, arrows, callouts and the other shapes found in Word / PowerPoint.
##
## The shape always stretches to fill the Control's rect (just like ColorRect), so it works
## with anchors, containers and size flags. Pick the shape with [member shape]; only the
## parameters that affect the selected shape are shown in the inspector.

enum Shape {
	# --- Basic shapes ---
	RECTANGLE,
	ROUNDED_RECTANGLE,
	SNIPPED_RECTANGLE,
	ELLIPSE,
	# Added later: explicit values keep existing scenes' saved shape numbers valid.
	SEMICIRCLE = 49,
	TRIANGLE = 4,
	RIGHT_TRIANGLE,
	PARALLELOGRAM,
	TRAPEZOID,
	DIAMOND,
	REGULAR_POLYGON,
	HEXAGON,
	OCTAGON,
	CROSS,
	FRAME,
	DONUT,
	PIE,
	CHORD,
	BLOCK_ARC,
	HEART,
	LIGHTNING_BOLT,
	MOON,
	TEARDROP,
	CLOUD,
	# --- Block arrows ---
	ARROW_RIGHT,
	ARROW_LEFT,
	ARROW_UP,
	ARROW_DOWN,
	ARROW_LEFT_RIGHT,
	ARROW_UP_DOWN,
	ARROW_QUAD,
	ARROW_NOTCHED_RIGHT,
	ARROW_PENTAGON,
	CHEVRON,
	# --- Equation shapes ---
	MATH_MINUS,
	MATH_MULTIPLY,
	MATH_DIVIDE,
	MATH_EQUAL,
	# --- Stars and banners ---
	STAR,
	WAVE,
	# --- Flowchart ---
	FLOWCHART_TERMINATOR,
	FLOWCHART_DOCUMENT,
	FLOWCHART_MANUAL_INPUT,
	FLOWCHART_OFF_PAGE_CONNECTOR,
	FLOWCHART_DELAY,
	FLOWCHART_PUNCHED_CARD,
	# --- Callouts ---
	CALLOUT_RECTANGLE,
	CALLOUT_ROUNDED_RECTANGLE,
	CALLOUT_OVAL,
	CALLOUT_CLOUD,
}

## Which inspector parameters each shape uses (the rest are hidden).
const _PARAM_SHAPES := {
	"corner_radius": [Shape.ROUNDED_RECTANGLE, Shape.SNIPPED_RECTANGLE, Shape.CALLOUT_ROUNDED_RECTANGLE],
	"point_count": [Shape.REGULAR_POLYGON, Shape.STAR],
	"inner_radius": [Shape.STAR],
	"thickness": [Shape.CROSS, Shape.FRAME, Shape.DONUT, Shape.BLOCK_ARC, Shape.MOON,
			Shape.MATH_MINUS, Shape.MATH_MULTIPLY, Shape.MATH_DIVIDE, Shape.MATH_EQUAL],
	"inset": [Shape.PARALLELOGRAM, Shape.TRAPEZOID, Shape.HEXAGON, Shape.OCTAGON,
			Shape.ARROW_PENTAGON, Shape.CHEVRON, Shape.WAVE],
	"apex": [Shape.TRIANGLE],
	"head_length": [Shape.ARROW_RIGHT, Shape.ARROW_LEFT, Shape.ARROW_UP, Shape.ARROW_DOWN,
			Shape.ARROW_LEFT_RIGHT, Shape.ARROW_UP_DOWN, Shape.ARROW_QUAD, Shape.ARROW_NOTCHED_RIGHT],
	"shaft_width": [Shape.ARROW_RIGHT, Shape.ARROW_LEFT, Shape.ARROW_UP, Shape.ARROW_DOWN,
			Shape.ARROW_LEFT_RIGHT, Shape.ARROW_UP_DOWN, Shape.ARROW_QUAD, Shape.ARROW_NOTCHED_RIGHT],
	"start_angle": [Shape.PIE, Shape.CHORD, Shape.BLOCK_ARC],
	"end_angle": [Shape.PIE, Shape.CHORD, Shape.BLOCK_ARC],
	"tail_tip": [Shape.CALLOUT_RECTANGLE, Shape.CALLOUT_ROUNDED_RECTANGLE, Shape.CALLOUT_OVAL, Shape.CALLOUT_CLOUD],
}

## Lightning bolt outline (Office's 21600-unit coordinate space).
const _BOLT := [8472, 0, 0, 3890, 7602, 8382, 5022, 9705, 12222, 13897, 10012, 14915,
		21600, 21600, 14767, 12877, 16577, 12007, 11050, 6797, 12860, 6080]

## Cloud lobes as normalized (x, y, radius) triples; their union forms the cloud.
const _CLOUD := [0.5, 0.5, 0.3, 0.18, 0.55, 0.17, 0.3, 0.33, 0.18, 0.52, 0.22, 0.2,
		0.74, 0.3, 0.18, 0.85, 0.52, 0.15, 0.72, 0.74, 0.18, 0.48, 0.78, 0.19, 0.26, 0.74, 0.16]

## The shape to draw.
@export var shape: Shape = Shape.ELLIPSE:
	set(value):
		shape = value
		notify_property_list_changed()
		_changed()

## Fill color. Like ColorRect, combine with [member CanvasItem.modulate] for tinting.
@export var color := Color(1, 1, 1):
	set(value):
		color = value
		queue_redraw()

## Optional fill texture, mapped over the Control's rect. Use a [GradientTexture2D] for gradients.
## The texture is multiplied by [member color].
@export var texture: Texture2D:
	set(value):
		texture = value
		queue_redraw()

@export_group("Outline")
## Outline width in pixels. 0 disables the outline.
@export_range(0.0, 64.0, 0.05, "or_greater", "suffix:px") var outline_width := 0.0:
	set(value):
		outline_width = value
		queue_redraw()
@export var outline_color := Color(0, 0, 0):
	set(value):
		outline_color = value
		queue_redraw()
## Smooths the shape's edges (and its outline).
@export var antialiased := true:
	set(value):
		antialiased = value
		queue_redraw()

@export_group("Shape Parameters")
## Corner radius (rounded shapes) or corner cut size (snipped rectangle), in pixels.
@export_range(0.0, 512.0, 0.5, "or_greater", "suffix:px") var corner_radius := 16.0:
	set(value):
		corner_radius = value
		_changed()
## Number of sides (regular polygon) or points (star).
@export_range(3, 64, 1) var point_count := 5:
	set(value):
		point_count = value
		_changed()
## Inner radius of a star, relative to its outer radius.
@export_range(0.05, 1.0, 0.01) var inner_radius := 0.38:
	set(value):
		inner_radius = value
		_changed()
## Thickness of the ring, bar or arms (cross, frame, donut, block arc, moon, equation shapes).
@export_range(0.01, 1.0, 0.01) var thickness := 0.5:
	set(value):
		thickness = value
		_changed()
## Slant / corner inset (parallelogram, trapezoid, hexagon, octagon, chevron, pentagon arrow, wave height).
@export_range(0.0, 1.0, 0.01) var inset := 0.5:
	set(value):
		inset = value
		_changed()
## Horizontal position of the triangle's top point (0 = left edge, 1 = right edge).
@export_range(0.0, 1.0, 0.01) var apex := 0.5:
	set(value):
		apex = value
		_changed()
## Length of block-arrow heads.
@export_range(0.05, 1.0, 0.01) var head_length := 0.5:
	set(value):
		head_length = value
		_changed()
## Width of block-arrow shafts, relative to the arrow head.
@export_range(0.05, 1.0, 0.01) var shaft_width := 0.5:
	set(value):
		shaft_width = value
		_changed()
## Start angle in degrees, clockwise from 3 o'clock (pie, chord, block arc).
@export_range(-360.0, 360.0, 0.5, "suffix:°") var start_angle := 0.0:
	set(value):
		start_angle = value
		_changed()
## End angle in degrees, clockwise from 3 o'clock (pie, chord, block arc).
@export_range(-360.0, 360.0, 0.5, "suffix:°") var end_angle := 270.0:
	set(value):
		end_angle = value
		_changed()
## Callout tail tip, relative to the rect: (0, 0) is the top-left corner, (1, 1) the bottom-right.
## Values outside 0..1 put the tip outside the rect.
@export var tail_tip := Vector2(0.2, 1.35):
	set(value):
		tail_tip = value
		_changed()

@export_group("Orientation")
## Rotates the shape inside the rect in 90° steps (the shape still fills the rect).
@export_enum("0°", "90°", "180°", "270°") var turns: int = 0:
	set(value):
		turns = value
		_changed()
@export var flip_h := false:
	set(value):
		flip_h = value
		_changed()
@export var flip_v := false:
	set(value):
		flip_v = value
		_changed()

@export_group("Input")
## If on, mouse input only hits the visible shape instead of the whole rect
## (only matters when [member Control.mouse_filter] isn't Ignore).
@export var precise_hit_test := true

var _fills: Array[PackedVector2Array] = []
var _outlines: Array[PackedVector2Array] = []
var _tris: Array[PackedInt32Array] = []
var _dirty := true
var _drawn_scale := 1.0


func _init() -> void:
	# Like ColorRect, don't swallow mouse events unless asked to.
	mouse_filter = Control.MOUSE_FILTER_PASS


func _notification(what: int) -> void:
	if what == NOTIFICATION_RESIZED:
		_changed()


func _validate_property(property: Dictionary) -> void:
	var key := String(property.name)
	if _PARAM_SHAPES.has(key) and shape not in _PARAM_SHAPES[key]:
		property.usage = PROPERTY_USAGE_NO_EDITOR


func _has_point(point: Vector2) -> bool:
	if not precise_hit_test:
		return Rect2(Vector2.ZERO, size).has_point(point)
	if _dirty:
		_rebuild()
	for poly in _fills:
		if Geometry2D.is_point_in_polygon(point, poly):
			return true
	return false


## Returns the shape's filled polygons in local coordinates (most shapes have exactly one).
func get_polygons() -> Array[PackedVector2Array]:
	if _dirty:
		_rebuild()
	return _fills.duplicate()


func _draw() -> void:
	if _dirty:
		_rebuild()
	var ci := get_canvas_item()
	var tex_rid := texture.get_rid() if texture else RID()
	for i in _fills.size():
		var indices := _tris[i]
		if indices.is_empty():
			continue
		var pts := _fills[i]
		var colors := PackedColorArray()
		colors.resize(pts.size())
		colors.fill(color)
		var uvs := PackedVector2Array()
		if texture:
			uvs.resize(pts.size())
			for j in pts.size():
				uvs[j] = pts[j] / size
		RenderingServer.canvas_item_add_triangle_array(ci, indices, pts, colors, uvs,
				PackedInt32Array(), PackedFloat32Array(), tex_rid)

	_drawn_scale = _render_scale()
	var on_screen := outline_width * _drawn_scale # outline width in actual screen pixels
	if on_screen > 1.0:
		for contour in _outlines:
			draw_polyline(_closed(contour), outline_color, outline_width, antialiased)
	elif on_screen > 0.0:
		# Godot's thick lines break up below 1 screen pixel, so draw a 1-screen-pixel hairline
		# faded by the width instead: 0.5px on screen looks like a half-strength 1px line.
		var hair := outline_color
		hair.a *= on_screen
		for contour in _outlines:
			draw_polyline(_closed(contour), hair, -1.0, antialiased)
	elif antialiased and texture == null:
		# Soften the (aliased) polygon edges with a thin antialiased line in the fill color.
		for contour in _outlines:
			draw_polyline(_closed(contour), color, 1.0, true)


## How many screen pixels one local unit covers (node scale, camera zoom, window stretch, editor zoom).
func _render_scale() -> float:
	if not is_inside_tree():
		return 1.0
	var xf := get_viewport().get_final_transform() * get_global_transform_with_canvas()
	return sqrt(absf(xf.determinant()))


func _process(_delta: float) -> void:
	# Thin outlines are drawn differently depending on zoom, so redraw when the zoom changes.
	if outline_width <= 0.0:
		return
	var now := _render_scale()
	if not is_equal_approx(now, _drawn_scale) and minf(now, _drawn_scale) * outline_width <= 1.0:
		queue_redraw()


func _changed() -> void:
	_dirty = true
	queue_redraw()


func _rebuild() -> void:
	_dirty = false
	_fills.clear()
	_outlines.clear()
	_tris.clear()
	if size.x < 1.0 or size.y < 1.0:
		return
	var local := size if turns % 2 == 0 else Vector2(size.y, size.x)
	_generate(local.x, local.y)
	for i in _fills.size():
		_fills[i] = _orient(_fills[i], local)
	for i in _outlines.size():
		_outlines[i] = _orient(_outlines[i], local)
	for poly in _fills:
		_tris.append(Geometry2D.triangulate_polygon(poly))


#region Shape generation

func _generate(w: float, h: float) -> void:
	var s := minf(w, h)
	var c := Vector2(w, h) * 0.5
	var full := Rect2(0.0, 0.0, w, h)
	var sweep := fposmod(end_angle - start_angle, 360.0)
	if is_zero_approx(sweep):
		sweep = 360.0

	match shape:
		Shape.RECTANGLE:
			_add(_rect_pts(full))
		Shape.ROUNDED_RECTANGLE:
			_add(_rounded_rect(full, corner_radius))
		Shape.SNIPPED_RECTANGLE:
			_add(_snipped_rect(full, corner_radius))
		Shape.ELLIPSE:
			_add(_ellipse(c, c))
		Shape.SEMICIRCLE:
			# Dome with the flat side at the bottom; use turns / flip_v for other directions.
			_add(_arc(Vector2(c.x, h), Vector2(c.x, h), 180.0, 360.0))
		Shape.TRIANGLE:
			_add(_pts([apex * w, 0, w, h, 0, h]))
		Shape.RIGHT_TRIANGLE:
			_add(_pts([0, 0, w, h, 0, h]))
		Shape.PARALLELOGRAM:
			var o := minf(inset * s * 0.5, w)
			_add(_pts([o, 0, w, 0, w - o, h, 0, h]))
		Shape.TRAPEZOID:
			var o := minf(inset * s * 0.5, w * 0.5)
			_add(_pts([o, 0, w - o, 0, w, h, 0, h]))
		Shape.DIAMOND:
			_add(_pts([c.x, 0, w, c.y, c.x, h, 0, c.y]))
		Shape.REGULAR_POLYGON:
			_add(_fit(_star_unit(point_count, 1.0, false), full))
		Shape.HEXAGON:
			var o := minf(inset * s * 0.5, w * 0.5)
			_add(_pts([o, 0, w - o, 0, w, c.y, w - o, h, o, h, 0, c.y]))
		Shape.OCTAGON:
			_add(_snipped_rect(full, inset * s * 0.586))
		Shape.CROSS:
			var t := thickness * s * 0.98
			var x0 := (w - t) * 0.5
			var x1 := (w + t) * 0.5
			var y0 := (h - t) * 0.5
			var y1 := (h + t) * 0.5
			_add(_pts([x0, 0, x1, 0, x1, y0, w, y0, w, y1, x1, y1,
					x1, h, x0, h, x0, y1, 0, y1, 0, y0, x0, y0]))
		Shape.FRAME:
			var t := thickness * s * 0.5
			if t >= s * 0.5 - 0.5:
				_add(_rect_pts(full))
			else:
				_add_ring(_rect_pts(full), _rect_pts(full.grow(-t)))
		Shape.DONUT:
			var t := thickness * s * 0.5
			if t >= s * 0.5 - 0.5:
				_add(_ellipse(c, c))
			else:
				var n := _segs(c, 360.0)
				_add_ring(_ellipse(c, c, n), _ellipse(c, c - Vector2(t, t), n))
		Shape.PIE:
			if sweep >= 360.0:
				_add(_ellipse(c, c))
			else:
				var pts := PackedVector2Array([c])
				pts.append_array(_arc(c, c, start_angle, start_angle + sweep))
				_add(pts)
		Shape.CHORD:
			_add(_arc(c, c, start_angle, start_angle + minf(sweep, 359.9)))
		Shape.BLOCK_ARC:
			var t := thickness * s * 0.5
			var ri := c - Vector2(t, t)
			if sweep >= 360.0 and ri.x > 0.5 and ri.y > 0.5:
				var n := _segs(c, 360.0)
				_add_ring(_ellipse(c, c, n), _ellipse(c, ri, n))
			elif ri.x <= 0.5 or ri.y <= 0.5:
				var pts := PackedVector2Array([c])
				pts.append_array(_arc(c, c, start_angle, start_angle + minf(sweep, 359.9)))
				_add(pts)
			else:
				var pts := _arc(c, c, start_angle, start_angle + sweep)
				var inner := _arc(c, ri, start_angle, start_angle + sweep)
				inner.reverse()
				pts.append_array(inner)
				_add(pts)
		Shape.HEART:
			var pts := PackedVector2Array()
			var n := _segs(c, 360.0)
			for i in n:
				var a := TAU * i / n
				pts.append(Vector2(16.0 * pow(sin(a), 3.0),
						-(13.0 * cos(a) - 5.0 * cos(2.0 * a) - 2.0 * cos(3.0 * a) - cos(4.0 * a))))
			_add(_fit(pts, full))
		Shape.LIGHTNING_BOLT:
			var pts := PackedVector2Array()
			for i in range(0, _BOLT.size(), 2):
				pts.append(Vector2(_BOLT[i] * w / 21600.0, _BOLT[i + 1] * h / 21600.0))
			_add(pts)
		Shape.MOON:
			var mc := Vector2(w, c.y)
			var pts := _arc(mc, Vector2(w, c.y), 90.0, 270.0)
			var rx := w * (1.0 - thickness)
			if rx > 0.5:
				pts.append_array(_arc(mc, Vector2(rx, c.y), 270.0, 90.0))
			_add(pts)
		Shape.TEARDROP:
			var pts := _arc(c, c, 0.0, 270.0)
			pts.append(Vector2(w, 0))
			_add(pts)
		Shape.CLOUD:
			_add(_cloud(full))

		Shape.ARROW_RIGHT:
			_add(_arrow_right(w, h))
		Shape.ARROW_LEFT:
			_add(_flip_x(_arrow_right(w, h), w))
		Shape.ARROW_UP:
			_add(_rotate(_arrow_right(h, w), Vector2(h, w), 3))
		Shape.ARROW_DOWN:
			_add(_rotate(_arrow_right(h, w), Vector2(h, w), 1))
		Shape.ARROW_LEFT_RIGHT:
			_add(_arrow_left_right(w, h))
		Shape.ARROW_UP_DOWN:
			_add(_rotate(_arrow_left_right(h, w), Vector2(h, w), 1))
		Shape.ARROW_QUAD:
			_add(_arrow_quad(w, h))
		Shape.ARROW_NOTCHED_RIGHT:
			var pts := _arrow_right(w, h)
			var hl := minf(head_length * s, w)
			pts.append(Vector2(minf(hl * shaft_width, w - hl), c.y))
			_add(pts)
		Shape.ARROW_PENTAGON:
			var d := minf(inset * s, w)
			_add(_pts([0, 0, w - d, 0, w, c.y, w - d, h, 0, h]))
		Shape.CHEVRON:
			var d := minf(inset * s, w * 0.98)
			_add(_pts([0, 0, w - d, 0, w, c.y, w - d, h, 0, h, d, c.y]))

		Shape.MATH_MINUS:
			var bh := thickness * h * 0.47
			_add(_rect_pts(Rect2(w * 0.1, c.y - bh * 0.5, w * 0.8, bh)))
		Shape.MATH_MULTIPLY:
			var a := thickness * 0.4
			var pts := _pts([-a, -1, a, -1, a, -a, 1, -a, 1, a, a, a,
					a, 1, -a, 1, -a, a, -1, a, -1, -a, -a, -a])
			for i in pts.size():
				pts[i] = pts[i].rotated(PI * 0.25)
			_add(_fit(pts, full.grow_individual(-w * 0.1, -h * 0.1, -w * 0.1, -h * 0.1)))
		Shape.MATH_DIVIDE:
			var bh := minf(thickness * h * 0.2, h / 6.4)
			var r := minf(bh * 0.9, w * 0.5)
			var gap := bh * 0.8
			var dy := bh * 0.5 + gap + r
			_add(_rect_pts(Rect2(w * 0.1, c.y - bh * 0.5, w * 0.8, bh)))
			_add(_ellipse(Vector2(c.x, c.y - dy), Vector2(r, r)))
			_add(_ellipse(Vector2(c.x, c.y + dy), Vector2(r, r)))
		Shape.MATH_EQUAL:
			var bh := minf(thickness * h * 0.3, h / 2.9)
			var gap := bh * 0.8
			_add(_rect_pts(Rect2(w * 0.1, c.y - gap * 0.5 - bh, w * 0.8, bh)))
			_add(_rect_pts(Rect2(w * 0.1, c.y + gap * 0.5, w * 0.8, bh)))

		Shape.STAR:
			_add(_fit(_star_unit(point_count, inner_radius, true), full))
		Shape.WAVE:
			var a := inset * h * 0.25
			var n := maxi(_segs(c, 360.0), 16)
			var pts := PackedVector2Array()
			for i in n + 1:
				pts.append(Vector2(w * i / n, a - a * sin(TAU * i / n)))
			for i in range(n, -1, -1):
				pts.append(Vector2(w * i / n, h - a - a * sin(TAU * i / n)))
			_add(pts)

		Shape.FLOWCHART_TERMINATOR:
			_add(_rounded_rect(full, s * 0.5))
		Shape.FLOWCHART_DOCUMENT:
			var pts := _pts([0, 0, w, 0])
			var n := maxi(_segs(c, 360.0), 16)
			for i in n + 1:
				pts.append(Vector2(w * (1.0 - float(i) / n), h * 0.88 - h * 0.08 * sin(TAU * i / n)))
			_add(pts)
		Shape.FLOWCHART_MANUAL_INPUT:
			_add(_pts([0, h * 0.2, w, 0, w, h, 0, h]))
		Shape.FLOWCHART_OFF_PAGE_CONNECTOR:
			_add(_pts([0, 0, w, 0, w, h * 0.8, c.x, h, 0, h * 0.8]))
		Shape.FLOWCHART_DELAY:
			var pts := _pts([0, 0])
			pts.append_array(_arc(Vector2(c.x, c.y), c, -90.0, 90.0))
			pts.append(Vector2(0, h))
			_add(pts)
		Shape.FLOWCHART_PUNCHED_CARD:
			_add(_pts([w * 0.2, 0, w, 0, w, h, 0, h, 0, h * 0.2]))

		Shape.CALLOUT_RECTANGLE:
			_add(_with_tail(_rect_pts(full), w, h))
		Shape.CALLOUT_ROUNDED_RECTANGLE:
			_add(_with_tail(_rounded_rect(full, corner_radius), w, h))
		Shape.CALLOUT_OVAL:
			_add(_with_tail(_ellipse(c, c), w, h))
		Shape.CALLOUT_CLOUD:
			var body := _cloud(full)
			_add(body)
			var tip := tail_tip * Vector2(w, h)
			if not Geometry2D.is_point_in_polygon(tip, body) and tip != c:
				var d := (tip - c).normalized()
				# Where the ray towards the tip leaves the cloud's bounding ellipse.
				var edge := c + d / sqrt(pow(d.x / c.x, 2.0) + pow(d.y / c.y, 2.0))
				var radii := [0.09, 0.065, 0.04]
				var at := [0.2, 0.55, 0.9]
				for i in 3:
					var r: float = radii[i] * s
					_add(_ellipse(edge.lerp(tip, at[i]), Vector2(r, r)))


func _arrow_right(w: float, h: float) -> PackedVector2Array:
	var hl := minf(head_length * minf(w, h), w)
	var y0 := (h - shaft_width * h) * 0.5
	var y1 := (h + shaft_width * h) * 0.5
	return _pts([0, y0, w - hl, y0, w - hl, 0, w, h * 0.5, w - hl, h, w - hl, y1, 0, y1])


func _arrow_left_right(w: float, h: float) -> PackedVector2Array:
	var hl := minf(head_length * minf(w, h), w * 0.4) # always leave some shaft
	var y0 := (h - shaft_width * h) * 0.5
	var y1 := (h + shaft_width * h) * 0.5
	return _pts([0, h * 0.5, hl, 0, hl, y0, w - hl, y0, w - hl, 0, w, h * 0.5,
			w - hl, h, w - hl, y1, hl, y1, hl, h])


func _arrow_quad(w: float, h: float) -> PackedVector2Array:
	var s := minf(w, h)
	var cx := w * 0.5
	var cy := h * 0.5
	var hw := s * 0.2 # half width of each head
	var a := shaft_width * hw # half width of each shaft
	# Heads must not reach the centre square, or the outline crosses itself.
	var hl := minf(head_length * s * 0.4, minf(cx, cy) - a - 0.5)
	return _pts([
		cx, 0, cx + hw, hl, cx + a, hl, cx + a, cy - a,
		w - hl, cy - a, w - hl, cy - hw, w, cy, w - hl, cy + hw, w - hl, cy + a, cx + a, cy + a,
		cx + a, h - hl, cx + hw, h - hl, cx, h, cx - hw, h - hl, cx - a, h - hl, cx - a, cy + a,
		hl, cy + a, hl, cy + hw, 0, cy, hl, cy - hw, hl, cy - a, cx - a, cy - a,
		cx - a, hl, cx - hw, hl,
	])


func _cloud(rect: Rect2) -> PackedVector2Array:
	var result := PackedVector2Array()
	for i in range(0, _CLOUD.size(), 3):
		var lobe := _ellipse(
				Vector2(_CLOUD[i] * rect.size.x, _CLOUD[i + 1] * rect.size.y),
				Vector2(_CLOUD[i + 2] * rect.size.x, _CLOUD[i + 2] * rect.size.y))
		result = lobe if result.is_empty() else _largest(Geometry2D.merge_polygons(result, lobe))
	return _fit(result, rect)


func _with_tail(body: PackedVector2Array, w: float, h: float) -> PackedVector2Array:
	body = _clean(body)
	var c := Vector2(w, h) * 0.5
	var tip := tail_tip * Vector2(w, h)
	if tip == c or Geometry2D.is_point_in_polygon(tip, body):
		return body
	var d := (tip - c).normalized()
	var perp := Vector2(-d.y, d.x) * minf(w, h) * 0.18
	var tail := PackedVector2Array([c + perp, tip, c - perp])
	return _largest(Geometry2D.merge_polygons(body, tail))

#endregion


#region Geometry helpers

func _add(poly: PackedVector2Array) -> void:
	poly = _clean(poly)
	if poly.size() >= 3:
		_fills.append(poly)
		_outlines.append(poly)


## Adds a shape with a hole. It's filled as two hole-free halves (so plain triangulation
## works) while the outer and inner contours are outlined separately.
## [param outer] and [param inner] must have the same number of matching points.
func _add_ring(outer: PackedVector2Array, inner: PackedVector2Array) -> void:
	var n := outer.size()
	var m := n / 2
	var a := PackedVector2Array()
	var b := PackedVector2Array()
	for i in range(0, m + 1):
		a.append(outer[i])
	for i in range(m, -1, -1):
		a.append(inner[i])
	for i in range(m, n + 1):
		b.append(outer[i % n])
	for i in range(n, m - 1, -1):
		b.append(inner[i % n])
	_fills.append(a)
	_fills.append(b)
	_outlines.append(outer)
	_outlines.append(inner)


func _orient(pts: PackedVector2Array, local_size: Vector2) -> PackedVector2Array:
	var out := _rotate(pts, local_size, turns)
	if flip_h or flip_v:
		for i in out.size():
			var p := out[i]
			if flip_h:
				p.x = size.x - p.x
			if flip_v:
				p.y = size.y - p.y
			out[i] = p
	return out


## Rotates points inside a box of size [param s] clockwise by [param quarter] * 90°.
## The result fills a box of size (s.y, s.x) for odd quarters.
static func _rotate(pts: PackedVector2Array, s: Vector2, quarter: int) -> PackedVector2Array:
	if quarter % 4 == 0:
		return pts
	var out := PackedVector2Array()
	out.resize(pts.size())
	for i in pts.size():
		var p := pts[i]
		match quarter % 4:
			1:
				out[i] = Vector2(s.y - p.y, p.x)
			2:
				out[i] = Vector2(s.x - p.x, s.y - p.y)
			3:
				out[i] = Vector2(p.y, s.x - p.x)
	return out


static func _flip_x(pts: PackedVector2Array, w: float) -> PackedVector2Array:
	for i in pts.size():
		pts[i].x = w - pts[i].x
	return pts


static func _pts(coords: Array) -> PackedVector2Array:
	var out := PackedVector2Array()
	for i in range(0, coords.size(), 2):
		out.append(Vector2(coords[i], coords[i + 1]))
	return out


static func _rect_pts(r: Rect2) -> PackedVector2Array:
	return PackedVector2Array([r.position, Vector2(r.end.x, r.position.y), r.end, Vector2(r.position.x, r.end.y)])


func _rounded_rect(r: Rect2, radius: float) -> PackedVector2Array:
	var rad := minf(radius, minf(r.size.x, r.size.y) * 0.5)
	if rad <= 0.0:
		return _rect_pts(r)
	var p := r.position
	var e := r.end
	var rv := Vector2(rad, rad)
	var out := PackedVector2Array()
	out.append_array(_arc(Vector2(p.x + rad, p.y + rad), rv, 180.0, 270.0))
	out.append_array(_arc(Vector2(e.x - rad, p.y + rad), rv, 270.0, 360.0))
	out.append_array(_arc(Vector2(e.x - rad, e.y - rad), rv, 0.0, 90.0))
	out.append_array(_arc(Vector2(p.x + rad, e.y - rad), rv, 90.0, 180.0))
	return out


static func _snipped_rect(r: Rect2, cut: float) -> PackedVector2Array:
	var k := minf(cut, minf(r.size.x, r.size.y) * 0.5)
	var p := r.position
	var e := r.end
	return _pts([p.x + k, p.y, e.x - k, p.y, e.x, p.y + k, e.x, e.y - k,
			e.x - k, e.y, p.x + k, e.y, p.x, e.y - k, p.x, p.y + k])


## Star (or, with [param alternate] off, a regular polygon) around the origin, pointing up.
static func _star_unit(points: int, inner: float, alternate: bool) -> PackedVector2Array:
	var out := PackedVector2Array()
	var count := points * 2 if alternate else points
	for i in count:
		var a := -PI * 0.5 + TAU * i / count
		var r := inner if alternate and i % 2 == 1 else 1.0
		out.append(Vector2(cos(a), sin(a)) * r)
	return out


## Full ellipse (no repeated end point). Point count is even so it can be split by _add_ring.
static func _ellipse(c: Vector2, r: Vector2, n: int = 0) -> PackedVector2Array:
	if n <= 0:
		n = _segs(r, 360.0)
	n += n % 2
	var out := PackedVector2Array()
	for i in n:
		var a := TAU * i / n
		out.append(c + Vector2(cos(a) * r.x, sin(a) * r.y))
	return out


## Elliptical arc from [param a0] to [param a1] degrees (clockwise on screen), both ends included.
static func _arc(c: Vector2, r: Vector2, a0: float, a1: float) -> PackedVector2Array:
	var n := _segs(r, absf(a1 - a0))
	var out := PackedVector2Array()
	for i in n + 1:
		var a := deg_to_rad(lerpf(a0, a1, float(i) / n))
		out.append(c + Vector2(cos(a) * r.x, sin(a) * r.y))
	return out


## Segment count for a curve, scaled with its size so big shapes stay smooth.
static func _segs(r: Vector2, sweep_degrees: float) -> int:
	var full := clampf((absf(r.x) + absf(r.y)) * 0.5, 24.0, 160.0)
	return clampi(ceili(sweep_degrees / 360.0 * full), 2, 256)


## Scales and moves points so their bounding box fills [param r].
static func _fit(pts: PackedVector2Array, r: Rect2) -> PackedVector2Array:
	if pts.is_empty():
		return pts
	var mn := pts[0]
	var mx := pts[0]
	for p in pts:
		mn = Vector2(minf(mn.x, p.x), minf(mn.y, p.y))
		mx = Vector2(maxf(mx.x, p.x), maxf(mx.y, p.y))
	var span := mx - mn
	var out := PackedVector2Array()
	out.resize(pts.size())
	for i in pts.size():
		var p := pts[i]
		out[i] = r.position + Vector2(
				(p.x - mn.x) / span.x * r.size.x if span.x > 0.0 else r.size.x * 0.5,
				(p.y - mn.y) / span.y * r.size.y if span.y > 0.0 else r.size.y * 0.5)
	return out


## Removes repeated consecutive points (including a repeated closing point).
static func _clean(pts: PackedVector2Array) -> PackedVector2Array:
	var out := PackedVector2Array()
	for p in pts:
		if out.is_empty() or out[out.size() - 1].distance_squared_to(p) > 1e-4:
			out.append(p)
	while out.size() > 1 and out[0].distance_squared_to(out[out.size() - 1]) <= 1e-4:
		out.remove_at(out.size() - 1)
	return out


static func _largest(polys: Array[PackedVector2Array]) -> PackedVector2Array:
	var best := PackedVector2Array()
	var best_area := -1.0
	for poly in polys:
		var area := 0.0
		for i in poly.size():
			area += poly[i].cross(poly[(i + 1) % poly.size()])
		area = absf(area)
		if area > best_area:
			best_area = area
			best = poly
	return best


## Closed polyline that starts and ends mid-edge, so every corner gets a proper joint.
static func _closed(pts: PackedVector2Array) -> PackedVector2Array:
	var mid := (pts[0] + pts[1]) * 0.5
	var out := PackedVector2Array([mid])
	for i in range(1, pts.size()):
		out.append(pts[i])
	out.append(pts[0])
	out.append(mid)
	return out

#endregion
