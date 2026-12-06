class_name GameScene
extends RefCounted

# The game scene (main.tscn) holds every level, so loading it takes almost a second.
# It is loaded once, in the background while the main menu is shown, and kept, so
# opening the level select and starting a level don't wait for it.

const PATH := "res://scenes/main.tscn"

static var _scene: PackedScene


# Starts loading in the background. Does nothing if it is loaded or already loading.
static func load_in_background() -> void:
	if _scene == null and not _requested():
		ResourceLoader.load_threaded_request(PATH)


# The scene, ready to play. Waits for the background load if it is not done yet.
static func get_scene() -> PackedScene:
	if _scene == null:
		_scene = ResourceLoader.load_threaded_get(PATH) if _requested() else load(PATH)
	return _scene


# How many levels the game has, read from the scene without building it
static func level_count() -> int:
	var state := get_scene().get_state()
	for i in state.get_node_property_count(0):
		if state.get_node_property_name(0, i) == "levels":
			return (state.get_node_property_value(0, i) as Array).size()
	return 0


static func _requested() -> bool:
	return ResourceLoader.load_threaded_get_status(PATH) != ResourceLoader.THREAD_LOAD_INVALID_RESOURCE
