extends CanvasLayer

# Shifts the hue of the whole game picture, see ui/hue_shift.gdshader.
# Autoloaded as ColorFilter, so it works in every scene. The value is saved on disk.

const SAVE_PATH := "user://settings.cfg"

# 0 = original colors, 1 = a full turn around the color wheel
var hue := 0.0:
	set(v):
		hue = v
		_apply()

# The palette of the level being played (World.hue_shift), added to the player's choice.
# 0 in the menus.
var level_hue := 0.0:
	set(v):
		level_hue = v
		_apply()


func _apply() -> void:
	var total := fposmod(hue + level_hue, 1.0)
	 # Retro Mode has its own fixed look, without any palette
	if Skins.retro:
		total = 0.0
	$Rect.material.set_shader_parameter("hue_shift", total)
	# Nothing to shift, skip the extra pass
	$Rect.visible = total > 0.001


func _ready() -> void:
	var cfg := ConfigFile.new()
	cfg.load(SAVE_PATH) # a missing file is fine, the default below is used
	hue = cfg.get_value("colors", "hue", 0.0)


func save() -> void:
	var cfg := ConfigFile.new()
	cfg.load(SAVE_PATH)
	cfg.set_value("colors", "hue", hue)
	cfg.save(SAVE_PATH)
