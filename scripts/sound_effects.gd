@tool
extends Node

## Optional audio slots. Leave empty to disable a sound; use AudioStreamRandomizer for variants.
@export_group("Menus")
@export_subgroup("Menu Change")
@export var menu_change: AudioStream
@export_range(-80.0, 6.0, 0.1, "suffix:dB") var menu_change_volume_db := 0.0
@export var menu_change_bus: StringName = &"SFX"
@export_subgroup("Menu Select")
@export var menu_select: AudioStream
@export_range(-80.0, 6.0, 0.1, "suffix:dB") var menu_select_volume_db := 0.0
@export var menu_select_bus: StringName = &"SFX"
@export_group("Levels")
@export_subgroup("Level Start")
@export var level_start: AudioStream
@export_range(-80.0, 6.0, 0.1, "suffix:dB") var level_start_volume_db := 0.0
@export var level_start_bus: StringName = &"SFX"
@export_subgroup("Level End")
@export var level_end: AudioStream
@export_range(-80.0, 6.0, 0.1, "suffix:dB") var level_end_volume_db := 0.0
@export var level_end_bus: StringName = &"SFX"
@export_group("Player")
@export_subgroup("Player Move")
@export var player_move: AudioStream
@export_range(-80.0, 6.0, 0.1, "suffix:dB") var player_move_volume_db := 0.0
@export var player_move_bus: StringName = &"SFX"
@export_subgroup("Hard Landing")
@export var hard_landing: AudioStream
@export_range(-80.0, 6.0, 0.1, "suffix:dB") var hard_landing_volume_db := 0.0
@export var hard_landing_bus: StringName = &"SFX"
## Gameplay falls and respawn drops count, but jumps between levels do not.
@export_range(0.0, 2.0, 0.0, "suffix:s") var hard_landing_min_air_time := 0.25
@export_subgroup("Void Fall")
## Starts when falling off the map, before the drop back onto the respawn point.
@export var void_fall: AudioStream
@export_range(-80.0, 6.0, 0.1, "suffix:dB") var void_fall_volume_db := 0.0
@export var void_fall_bus: StringName = &"SFX"
@export_subgroup("Camera Turn")
@export var camera_turn: AudioStream
@export_range(-80.0, 6.0, 0.1, "suffix:dB") var camera_turn_volume_db := 0.0
@export var camera_turn_bus: StringName = &"SFX"
@export_subgroup("Piece Switch")
@export var piece_switch: AudioStream
@export_range(-80.0, 6.0, 0.1, "suffix:dB") var piece_switch_volume_db := 0.0
@export var piece_switch_bus: StringName = &"SFX"
@export_group("World")
@export_subgroup("Button Activate")
@export var button_activate: AudioStream
@export_range(-80.0, 6.0, 0.1, "suffix:dB") var button_activate_volume_db := 0.0
@export var button_activate_bus: StringName = &"SFX"
@export_subgroup("Bridge Open")
@export var bridge_open: AudioStream
@export_range(-80.0, 6.0, 0.1, "suffix:dB") var bridge_open_volume_db := 0.0
@export var bridge_open_bus: StringName = &"SFX"
@export_subgroup("Bridge Close")
@export var bridge_close: AudioStream
@export_range(-80.0, 6.0, 0.1, "suffix:dB") var bridge_close_volume_db := 0.0
@export var bridge_close_bus: StringName = &"SFX"
@export_subgroup("Split Teleport")
@export var split_teleport: AudioStream
@export_range(-80.0, 6.0, 0.1, "suffix:dB") var split_teleport_volume_db := 0.0
@export var split_teleport_bus: StringName = &"SFX"
@export_subgroup("Portal Teleport")
@export var portal_teleport: AudioStream
@export_range(-80.0, 6.0, 0.1, "suffix:dB") var portal_teleport_volume_db := 0.0
@export var portal_teleport_bus: StringName = &"SFX"


func _ready() -> void:
	if Engine.is_editor_hint():
		AudioServer.bus_layout_changed.connect(notify_property_list_changed)
		AudioServer.bus_renamed.connect(_on_bus_renamed)


func _on_bus_renamed(_index: int, _old_name: StringName, _new_name: StringName) -> void:
	notify_property_list_changed()


func _validate_property(property: Dictionary) -> void:
	if str(property.name).ends_with("_bus"):
		var names := PackedStringArray()
		for index in AudioServer.bus_count:
			names.append(AudioServer.get_bus_name(index))
		property.hint = PROPERTY_HINT_ENUM
		property.hint_string = ",".join(names)


func play(sound: AudioStream, volume_db: float = 0.0, bus: StringName = &"SFX") -> void:
	if sound == null:
		return
	if AudioServer.get_bus_index(bus) < 0:
		push_warning("Sound effect audio bus '%s' was not found; Godot will use Master." % bus)
	var player := AudioStreamPlayer.new()
	player.stream = sound
	player.bus = bus
	player.volume_db = volume_db
	player.finished.connect(player.queue_free)
	add_child(player)
	player.play()
