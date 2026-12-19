extends ScrollContainer
## Shows every ShapeRect shape. Hover a shape to see precise hit testing.

func _ready() -> void:
	var grid := GridContainer.new()
	grid.columns = 6
	grid.add_theme_constant_override("h_separation", 24)
	grid.add_theme_constant_override("v_separation", 40)
	var margin := MarginContainer.new()
	for side in ["left", "top", "right", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 24)
	margin.add_child(grid)
	add_child(margin)

	var keys := ShapeRect.Shape.keys()
	for i in keys.size():
		var box := VBoxContainer.new()
		box.add_theme_constant_override("separation", 8)
		var sr := ShapeRect.new()
		sr.shape = ShapeRect.Shape[keys[i]]
		sr.custom_minimum_size = Vector2(120, 80)
		sr.color = Color.from_hsv(float(i) / keys.size(), 0.5, 0.95)
		sr.outline_width = 2.0
		sr.outline_color = sr.color.darkened(0.55)
		if String(keys[i]).begins_with("CALLOUT"):
			sr.tail_tip = Vector2(0.15, 1.25)
		sr.mouse_entered.connect(func(): sr.modulate = Color(1.3, 1.3, 1.3))
		sr.mouse_exited.connect(func(): sr.modulate = Color.WHITE)
		var label := Label.new()
		label.text = String(keys[i]).capitalize()
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		box.add_child(sr)
		box.add_child(label)
		grid.add_child(box)
