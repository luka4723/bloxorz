extends CanvasLayer

@onready var hue_slider: HSlider = $VBoxContainer/HueSlider

func _ready() -> void:
	for b in $VBoxContainer.get_children():
		if b is Button:
			b.mouse_entered.connect(b.grab_focus)
			UiJuice.add(b)
	# Show the saved color shift
	hue_slider.value = ColorFilter.hue
	# Show the saved choice, without the signal reloading the level
	$VBoxContainer/RetroCheckBox.set_pressed_no_signal(Skins.retro)
	hide()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("pause"):
		toggle()
		get_viewport().set_input_as_handled()


func toggle() -> void:
	visible = not visible
	get_tree().paused = visible
	if visible:
		$VBoxContainer/ResumeButton.grab_focus()


func _on_resume_button_pressed() -> void:
	toggle()


func _on_restart_button_pressed() -> void:
	get_tree().paused = false
	get_parent().restart()


func _on_main_menu_button_pressed() -> void:
	get_tree().paused = false
	get_tree().change_scene_to_file("res://scenes/main_menu.tscn")


func _on_hue_slider_value_changed(value: float) -> void:
	ColorFilter.hue = value
	ColorFilter.save()


func _on_retro_check_box_toggled(toggled_on: bool) -> void:
	Skins.set_retro(toggled_on)
	# The skin is applied when a level loads, so load it again, in the same state
	# (the same way undo does it)
	Game.pending_restore = get_parent().take_snapshot()
	get_tree().paused = false
	get_tree().reload_current_scene()
