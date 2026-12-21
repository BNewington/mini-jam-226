class_name Item
extends Node3D

enum Type {TIMBER,COTTON,PAINT,WOODEN_ROD,WOODEN_BOX}

## How long to wait before trying again when the belt ahead leads nowhere.
const RETRY_DELAY: float = 0.25

## Colours for item types that don't have a mesh yet.
const PLACEHOLDER_COLOURS: Dictionary = {
	Type.COTTON: Color.WHITE,
	Type.PAINT: Color.CRIMSON,
	Type.WOODEN_ROD: Color.BURLYWOOD,
}

@export var type: Type = Type.TIMBER : set = set_type

var processing_timer: float = 0.0
var target_type: Type

@onready var mesh_dict: Dictionary = {Type.TIMBER:$Mesh/TimberMesh, Type.WOODEN_BOX:$Mesh/WoodenBoxMesh}
@onready var timer: Timer = $Timer

var placeholder: MeshInstance3D

func _ready() -> void:
	_update_mesh()

func set_type(value: Type) -> void:
	type = value
	# The setter also runs while the scene is loading, before @onready vars exist.
	if is_node_ready():
		_update_mesh()

func _update_mesh() -> void:
	for mesh in $Mesh.get_children():
		mesh.hide()
	if mesh_dict.has(type):
		mesh_dict[type].show()
	else:
		_show_placeholder()

## Shows a coloured box for item types that don't have their own mesh yet.
func _show_placeholder() -> void:
	if placeholder == null:
		placeholder = MeshInstance3D.new()
		var box := BoxMesh.new()
		box.size = Vector3(0.3, 0.3, 0.3)
		placeholder.mesh = box
		$Mesh.add_child(placeholder)
	var material := StandardMaterial3D.new()
	material.albedo_color = PLACEHOLDER_COLOURS.get(type, Color.MAGENTA)
	placeholder.material_override = material
	placeholder.show()

func move() -> void:
	# Look the belt up on the grid rather than through physics overlaps,
	# which can lag a frame behind and are empty when off a belt.
	var belt := FactoryManager.is_cell_occupied(FactoryManager.find_grid_pos(global_position)) as BeltSegment
	if belt == null:
		return
	belt.occupied = true

	if processing_timer > 0.0:
		await get_tree().create_timer(processing_timer).timeout
		processing_timer = 0.0
		type = target_type

	var target_cell_pos := belt.get_target_cell()
	var target_cell := FactoryManager.is_cell_occupied(target_cell_pos) as BeltSegment
	if target_cell == null:
		# The belt points off the grid, at an empty cell or at a building.
		# Wait here and try again, so the line resumes if a belt is placed later.
		timer.start(RETRY_DELAY)
		return

	# Several items can be waiting on the same belt. Only the first one to wake
	# up gets it; the rest see it occupied again and keep waiting.
	while target_cell.occupied:
		await target_cell.empty

	target_cell.occupied = true
	belt.occupied = false
	var target_pos = FactoryManager.find_world_pos(target_cell_pos) + Vector3(0,0.5,0)
	var tween = create_tween()
	tween.tween_property(self,"global_position",target_pos,1/belt.speed)
	tween.tween_callback(move)
