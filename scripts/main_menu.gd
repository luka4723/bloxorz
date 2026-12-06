extends Control


func _ready() -> void:
	# No level here, only the player's own color choice
	ColorFilter.level_hue = 0.0
	for b in $VBoxContainer.get_children():
		if b is Button:
			b.mouse_entered.connect(b.grab_focus)
			UiJuice.add(b)
	# Dugme je izabrano odmah, pa meni radi i sa tastaturom (strelice + Enter)
	$VBoxContainer/PlayButton.grab_focus()


func _on_play_button_pressed() -> void:
	get_tree().change_scene_to_file("res://scenes/level_select.tscn")


func _on_shop_button_pressed() -> void:
	$ShopPanel.open()


func _on_quit_button_pressed() -> void:
	get_tree().quit()
