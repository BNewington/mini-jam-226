extends Control

@onready var subtitle: Label = $PanelContainer/MarginContainer/VBoxContainer/Subtitle
@onready var recipe_select: OptionButton = $PanelContainer/MarginContainer/VBoxContainer/RecipeSelect
@onready var requires: Label = $PanelContainer/MarginContainer/VBoxContainer/Requires
@onready var ingredients: VBoxContainer = $PanelContainer/MarginContainer/VBoxContainer/Ingredients

var worker: Worker : set = set_worker

func set_worker(value: Worker) -> void:
	worker = value
	recipe_select.clear()
	for ingredient_label in ingredients.get_children():
		ingredient_label.queue_free()
	if worker == null:
		subtitle.text = "No worker"
		requires.hide()
		return
	subtitle.text = worker.name
	for recipe in worker.recipes:
		recipe_select.add_item(Item.Type.keys()[recipe.output].capitalize())
	if worker.recipes.is_empty():
		requires.hide()
	else:
		_on_recipe_select_item_selected(0)


func _on_recipe_select_item_selected(index: int) -> void:
		requires.show()
		for ingredient_label in ingredients.get_children():
			ingredient_label.queue_free()
			
		var recipes = worker.recipes
		for input in recipes[index].inputs:
			var new_label = Label.new()
			ingredients.add_child(new_label)
			new_label.text = Item.Type.keys()[input].capitalize()
			new_label.add_theme_font_size_override("font_size", 12)
			new_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
