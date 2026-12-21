extends Node

#signals
signal object_selected(object: FactoryObject)
signal world_object_selected(object: Node3D)

#enums
enum FactoryObject {None, Belt, Elf, Store}

#constants
const BELT_SEGMENT = preload("uid://bdoe2lswd1m5v")
const ELF = preload("uid://wfna88xuax8m")
const STORE = preload("uid://bty4aushytm76")

const ASSEMBLER = preload("uid://dbw61xux2akyq")
const WOOD_CARVER = preload("uid://c6a78j2g6v3o4")


#variables
var selected_object: FactoryObject = FactoryObject.None : set = set_selected_object
var rot: float = 0
var camera: Camera3D
var grid_map: GridMap: set = set_grid_map
var occupied_cells: Dictionary
var objects: Node3D
var selected_worker: Worker = WOOD_CARVER


func set_grid_map(value: GridMap):
	grid_map = value
	for cell in grid_map.get_used_cells():
		occupied_cells[Vector2i(cell.x,cell.z)] = null

func set_selected_object(object: FactoryObject):
	selected_object = object
	object_selected.emit(object)

func snap_to_grid(pos: Vector3) -> Vector3:
	return flatten_coords(grid_map.map_to_local(grid_map.local_to_map(pos)))

func flatten_coords(pos: Vector3) -> Vector3:
	return Vector3(pos.x,1,pos.z)

func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("left_click"):
		var selected_cell = find_mouse_grid_pos()
		if is_cell_occupied(selected_cell):
			if selected_object == FactoryObject.None:
				world_object_selected.emit(occupied_cells[selected_cell])
		elif can_place():
			create_selected_object(selected_cell)

func find_snapped_mouse_pos() -> Vector3:
	if camera:
		var mouse_pos = camera.find_3d_mouse_pos()
		return snap_to_grid(mouse_pos)
	return Vector3.ZERO

func find_mouse_grid_pos() -> Vector2i:
	if camera:
		return find_grid_pos(camera.find_3d_mouse_pos())
	return Vector2i.ZERO

##Returns the 2d grid cell that contains the 3d coord
func find_grid_pos(pos:Vector3) -> Vector2i:
	var grid_pos = grid_map.local_to_map(pos)
	return Vector2i(grid_pos.x,grid_pos.z)


func find_world_pos(pos:Vector2i) -> Vector3:
	var grid_pos = Vector3i(pos.x,0,pos.y)
	return(flatten_coords(grid_map.map_to_local(grid_pos)))

func create_selected_object(selected_cell: Vector2i):
	match selected_object:
		FactoryObject.None:
			pass
		FactoryObject.Belt:
			var new_belt: Node3D = BELT_SEGMENT.instantiate()
			objects.add_child(new_belt)
			new_belt.global_position = find_snapped_mouse_pos()
			new_belt.rotation.y = rot
			occupied_cells[selected_cell] = new_belt
		FactoryObject.Elf:
			var new_elf: Elf = ELF.instantiate()
			objects.add_child(new_elf)
			# Keep the elf scene's default worker if none has been picked.
			if selected_worker:
				new_elf.worker = selected_worker
			new_elf.global_position = find_snapped_mouse_pos()
			new_elf.rotation.y = rot
			occupied_cells[selected_cell] = new_elf
		FactoryObject.Store:
			var selected_cells = get_neighbours(selected_cell,1)
			for cell in selected_cells:
				if not is_cell_buildable(cell): return
				
			var new_store: Node3D = STORE.instantiate()
			objects.add_child(new_store)
			new_store.global_position = find_snapped_mouse_pos()
			
			for cell in selected_cells:
				occupied_cells[cell] = new_store


func get_neighbours(cell: Vector2i, radius: int) -> Array[Vector2i]:
	var area: Array[Vector2i] = [cell]
	var neighbour_offsets: Array[Vector2i] = [
		Vector2i(-1, -1), Vector2i(0, -1), Vector2i(1, -1),
		Vector2i(-1,  0),                  Vector2i(1,  0),
		Vector2i(-1,  1), Vector2i(0,  1), Vector2i(1,  1),
	]
	
	for i in range(radius):
		for neighbour in neighbour_offsets:
			area.append(neighbour*(i+1)+cell)
	return area

func is_cell_occupied(cell:Vector2i) -> Variant:
	if cell not in occupied_cells:
		return null
	return occupied_cells[cell]

##Returns true if the cell is part of the grid and nothing is built on it
func is_cell_buildable(cell: Vector2i) -> bool:
	return cell in occupied_cells and occupied_cells[cell] == null

func can_place() -> bool:
	var selected_cells = []
	if selected_object == FactoryObject.Store:
		selected_cells = get_neighbours(find_mouse_grid_pos(),1)
	else:
		selected_cells = [find_mouse_grid_pos()]
	
	for cell in selected_cells:
		if not is_cell_buildable(cell):
			return false
	
	return true
