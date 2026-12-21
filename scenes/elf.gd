class_name Elf
extends Node3D

var select_height: float = 3

@export var worker: Worker : set = set_worker
@export var input: Item.Type = Item.Type.TIMBER
@export var output: Item.Type = Item.Type.WOODEN_BOX
@export var processing_time: float = 2

@onready var workstation: CSGBox3D = $Workstation

func set_worker(value: Worker) -> void:
	worker = value
	
func get_occupied_cell() -> Vector2i:
	return FactoryManager.find_grid_pos(global_position)

func get_target_cell() -> Vector2i:
	var target_vector = Vector2.LEFT.rotated(-rotation.y)
	return Vector2i(target_vector)+get_occupied_cell()

func _on_area_3d_area_entered(area: Area3D) -> void:
	var item: Item = area.get_parent()
	if item.type == input:
		item.processing_timer = processing_time
		item.target_type = output
