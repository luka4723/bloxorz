class_name UiJuice
extends RefCounted

# Small animations for menu buttons: the chosen button grows a little, a pressed one
# gives a short squeeze. Call UiJuice.add(button) once for every button.

const FOCUS_SCALE := 1.03
const PRESS_SCALE := 0.94
const TIME := 0.15


static func add(b: Button) -> void:
	# Grow from the middle, not from the top left corner
	b.pivot_offset = b.size / 2.0
	b.resized.connect(func() -> void: b.pivot_offset = b.size / 2.0)
	b.focus_entered.connect(func() -> void: _scale_to(b, FOCUS_SCALE))
	b.focus_exited.connect(func() -> void: _scale_to(b, 1.0))
	b.button_down.connect(func() -> void: _scale_to(b, PRESS_SCALE))
	b.button_up.connect(func() -> void: _scale_to(b, FOCUS_SCALE if b.has_focus() else 1.0))


static func _scale_to(b: Button, s: float) -> void:
	# Stop the last animation of this button, so two never fight over its size
	if b.has_meta("ui_juice_tween"):
		(b.get_meta("ui_juice_tween") as Tween).kill()
	var tw := b.create_tween()
	# TRANS_BACK goes a little past the goal and back, a small bounce
	tw.tween_property(b, "scale", Vector2(s, s), TIME) \
				.set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	b.set_meta("ui_juice_tween", tw)
