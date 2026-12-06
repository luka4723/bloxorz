extends Node

# Which look the game uses. Off: the default look the levels are made with.
# On: the retro skin (skins/retro.tres), see scripts/skin.gd.
# Autoloaded as Skins. The choice is saved in user://settings.cfg.

const SAVE_PATH := "user://settings.cfg"
const RETRO: GameSkin = preload("res://skins/retro.tres")

var retro := false

# Sent when the skin is switched, for what stays between scenes (the background)
signal changed

func _ready() -> void:
	var cfg := ConfigFile.new()
	cfg.load(SAVE_PATH)
	retro = cfg.get_value("skin", "retro", false)


func set_retro(on: bool) -> void:
	retro = on
	var cfg := ConfigFile.new()
	cfg.load(SAVE_PATH)
	cfg.set_value("skin", "retro", on)
	cfg.save(SAVE_PATH)
	changed.emit()


# The skin in use, null for the default look
func current() -> GameSkin:
	return RETRO if retro else null
