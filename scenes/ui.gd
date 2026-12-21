extends CanvasLayer

@onready var sub_select_panels: Control = $ObjectSelectPanel/SubSelectPanels
@onready var belt_select: PanelContainer = $ObjectSelectPanel/SubSelectPanels/BeltSelect
@onready var elf_select: PanelContainer = $ObjectSelectPanel/SubSelectPanels/ElfSelect
@onready var store_select: PanelContainer = $ObjectSelectPanel/SubSelectPanels/StoreSelect
@onready var elf_info_panel: Control = $ElfInfoPanel


func _ready() -> void:
	FactoryManager.world_object_selected.connect(_on_object_selected)

func hide_all() -> void:
	for panel in sub_select_panels.get_children():
		panel.hide()

func _on_object_selected(object: Node3D) -> void:
	if object is Elf:
		elf_info_panel.show()
		elf_info_panel.worker = object.worker

func _on_belt_button_pressed() -> void:
	FactoryManager.selected_object = FactoryManager.FactoryObject.Belt
	hide_all()
	belt_select.show()


func _on_elf_button_pressed() -> void:
	FactoryManager.selected_object = FactoryManager.FactoryObject.Elf
	hide_all()
	elf_select.show()


func _on_store_button_pressed() -> void:
	FactoryManager.selected_object = FactoryManager.FactoryObject.Store
	hide_all()
	store_select.show()


func _on_select_button_pressed() -> void:
	FactoryManager.selected_object = FactoryManager.FactoryObject.None
	hide_all()


func _on_wood_carver_button_pressed() -> void:
	FactoryManager.selected_worker = FactoryManager.WOOD_CARVER


func _on_assembler_button_pressed() -> void:
	FactoryManager.selected_worker = FactoryManager.ASSEMBLER
