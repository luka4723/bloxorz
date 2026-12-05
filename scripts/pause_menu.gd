extends CanvasLayer

@onready var hue_slider: HSlider = $VBoxContainer/HueSlider

func _ready() -> void:
	for b in $VBoxContainer.get_children():
		if b is Button:
			b.mouse_entered.connect(b.grab_focus)
	# Show the saved color shift
	hue_slider.value = ColorFilter.hue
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
