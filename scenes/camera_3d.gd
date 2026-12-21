class_name SmartCam
extends Camera3D

func _ready() -> void:
	FactoryManager.camera = self

func find_3d_mouse_pos() -> Vector3:
	var space_state = get_world_3d().direct_space_state
	var mouse_pos = get_viewport().get_mouse_position()
	var ray_origin = project_ray_origin(mouse_pos)
	var ray_end = ray_origin + project_ray_normal(mouse_pos) * 999
	var query = PhysicsRayQueryParameters3D.create(ray_origin,ray_end)
	var ray = space_state.intersect_ray(query)
	if ray.has("position"):
		return ray["position"]
	return ray_end
