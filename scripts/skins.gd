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
	# Buying Retro Mode (or learning from the server that it is owned) changes current()
	# without set_retro, so the background has to hear about it too
	Shop.owned_changed.connect(changed.emit)


func set_retro(on: bool) -> void:
	retro = on
	var cfg := ConfigFile.new()
	cfg.load(SAVE_PATH)
	cfg.set_value("skin", "retro", on)
	cfg.save(SAVE_PATH)
	changed.emit()


# Retro Mode is paid (see Shop): the choice counts only once it is bought
func active() -> bool:
	return retro and Shop.owns(Shop.RETRO)


# The skin in use, null for the default look
func current() -> GameSkin:
	return RETRO if active() else null
