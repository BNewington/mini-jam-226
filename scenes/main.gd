extends Node3D

func _ready() -> void:
	FactoryManager.grid_map = $GridMap
	FactoryManager.objects = $Objects
