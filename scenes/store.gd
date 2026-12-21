extends Node3D

var select_height: float = 1.5

@export var item: PackedScene

func check_nearby_belts():
	for belt in $Area3D.get_overlapping_areas():
		if belt.get_parent().occupied:
			continue
		var belt_grid_pos = FactoryManager.find_grid_pos(belt.global_position)
		var grid_pos = FactoryManager.find_grid_pos(global_position)
		var belt_angle = round(rad_to_deg(Vector2(grid_pos-belt_grid_pos).angle()))
		var belt_rot = round(rad_to_deg(belt.global_rotation.y))
		
		if abs(belt_rot) == 90 and belt_rot == -belt_angle:
			summon_item_on_belt(belt.get_parent())
		elif abs(belt_rot) != 90 and belt_rot == belt_angle:
			summon_item_on_belt(belt.get_parent())


func summon_item_on_belt(belt: BeltSegment) -> void:
	var new_item = item.instantiate()
	add_child(new_item)
	new_item.global_position = belt.global_position + Vector3(0,0.5,0)


func _on_timer_timeout() -> void:
	check_nearby_belts()
