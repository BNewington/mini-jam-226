class_name BeltSegment
extends Node3D

signal empty

var select_height: float = 1

@export var speed: float = 1 ##m/s

var occupied: bool = false: set = set_occupied

func set_occupied(value: bool) -> void:
	occupied = value
	if occupied == false:
		empty.emit()

func get_occupied_cell() -> Vector2i:
	return FactoryManager.find_grid_pos(global_position)

func get_target_cell() -> Vector2i:
	var target_vector = Vector2.LEFT.rotated(-rotation.y)
	return Vector2i(target_vector)+get_occupied_cell()
