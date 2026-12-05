extends CanvasLayer

# Shifts the hue of the whole game picture, see ui/hue_shift.gdshader.
# Autoloaded as ColorFilter, so it works in every scene. The value is saved on disk.

const SAVE_PATH := "user://settings.cfg"

# 0 = original colors, 1 = a full turn around the color wheel
var hue := 0.0:
	set(v):
		hue = v
		$Rect.material.set_shader_parameter("hue_shift", v)
		# Nothing to shift, skip the extra pass
		$Rect.visible = v > 0.0 and v < 1.0


func _ready() -> void:
	var cfg := ConfigFile.new()
	cfg.load(SAVE_PATH) # a missing file is fine, the default below is used
	hue = cfg.get_value("colors", "hue", 0.0)


func save() -> void:
	var cfg := ConfigFile.new()
	cfg.load(SAVE_PATH)
	cfg.set_value("colors", "hue", hue)
	cfg.save(SAVE_PATH)
