extends Node3D

var select_mode: bool = false

@onready var belt: Node3D = $Belt
@onready var elf: Node3D = $Elf
@onready var store: Node3D = $Store
@onready var select: Sprite3D = $Select


func _ready() -> void:
	FactoryManager.object_selected.connect(_on_object_selected)

func _process(_delta: float) -> void:
	global_position = FactoryManager.find_snapped_mouse_pos()
	if FactoryManager.can_place():
		for node in get_tree().get_nodes_in_group("valid"):
			node.show()
		for node in get_tree().get_nodes_in_group("invalid"):
			node.hide()
	else:
		for node in get_tree().get_nodes_in_group("valid"):
			node.hide()
		for node in get_tree().get_nodes_in_group("invalid"):
			node.show()
	
	if select_mode:
		var selecting = FactoryManager.is_cell_occupied(FactoryManager.find_grid_pos(global_position))
		if selecting:
			global_position = selecting.global_position + Vector3(0,selecting.select_height,0)
			select.show()
		else:
			select.hide()


func _on_object_selected(object: FactoryManager.FactoryObject):
	belt.hide()
	elf.hide()
	store.hide()
	select_mode = false
	match object:
		FactoryManager.FactoryObject.None:
			select_mode = true
		FactoryManager.FactoryObject.Belt:
			belt.show()
		FactoryManager.FactoryObject.Elf:
			elf.show()
		FactoryManager.FactoryObject.Store:
			store.show()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("scroll_up"):
		rotate_y(PI/2)
		FactoryManager.rot = rotation.y
	elif event.is_action_pressed("scroll_down"):
		rotate_y(-PI/2)
		FactoryManager.rot = rotation.y
