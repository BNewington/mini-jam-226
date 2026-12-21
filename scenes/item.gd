class_name Item
extends Node3D

enum Type {TIMBER,COTTON,PAINT,WOODEN_ROD,WOODEN_BOX}

@export var type: Type = Type.TIMBER : set = set_type

var processing_timer: float = 0.0
var target_type: Type

@onready var mesh_dict: Dictionary = {Type.TIMBER:$Mesh/TimberMesh, Type.WOODEN_BOX:$Mesh/WoodenBoxMesh}

func _ready() -> void:
	for mesh in $Mesh.get_children():
		mesh.hide()
	mesh_dict[type].show()

func set_type(value: Type) -> void:
	type = value
	for mesh in $Mesh.get_children():
		mesh.hide()
	mesh_dict[type].show()

func move() -> void:
	var belt: BeltSegment = $Area3D.get_overlapping_areas()[0].get_parent()
	var target_cell_pos = belt.get_target_cell()
	var target_pos = FactoryManager.find_world_pos(target_cell_pos) + Vector3(0,0.5,0)
	var target_cell = FactoryManager.occupied_cells[target_cell_pos]
	
	belt.occupied = true
	if target_cell is BeltSegment:
		if processing_timer:
			await get_tree().create_timer(processing_timer).timeout
			processing_timer = 0.0
			type = target_type
		if target_cell.occupied:
			await target_cell.empty
			
		target_cell.occupied = true
		belt.occupied = false
		var tween = create_tween()
		tween.tween_property(self,"global_position",target_pos,1/belt.speed)
		tween.tween_callback(move)
