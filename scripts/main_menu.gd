extends Control


func _ready() -> void:
	# Dugme je izabrano odmah, pa meni radi i sa tastaturom (strelice + Enter)
	$VBoxContainer/PlayButton.grab_focus()


func _on_play_button_pressed() -> void:
	get_tree().change_scene_to_file("res://scenes/main.tscn")


func _on_quit_button_pressed() -> void:
	get_tree().quit()
