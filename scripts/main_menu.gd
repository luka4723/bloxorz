extends Control


func _ready() -> void:
	for b in $VBoxContainer.get_children():
		if b is Button:
			b.mouse_entered.connect(b.grab_focus)
	# Dugme je izabrano odmah, pa meni radi i sa tastaturom (strelice + Enter)
	$VBoxContainer/PlayButton.grab_focus()


func _on_play_button_pressed() -> void:
	get_tree().change_scene_to_file("res://scenes/main.tscn")


func _on_quit_button_pressed() -> void:
	get_tree().quit()


func _on_levels_button_pressed() -> void:
	get_tree().change_scene_to_file("res://scenes/level_select.tscn")
