extends CanvasLayer

# Shifts the hue of the whole game picture, see ui/hue_shift.gdshader.
# Autoloaded as ColorFilter, so it works in every scene. The value is saved on disk.

const SAVE_PATH := "user://settings.cfg"

# How long the palette takes to change into the next level's (see fade_level_hue)
const FADE_TIME := 1.5

var _fade: Tween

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

# Changes level_hue to target smoothly instead of at once, used between levels.
# Goes the short way around the color wheel (0.9 -> 0.1 passes through 0, not 0.5).
func fade_level_hue(target: float, time := FADE_TIME) -> void:
	if _fade != null:
		_fade.kill()
	var from := level_hue
	var to := from + wrapf(target - from, -0.5, 0.5)
	_fade = create_tween()
	_fade.tween_property(self, "level_hue", to, time) \
		.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)


func is_fading() -> bool:
	return _fade != null and _fade.is_running()
