extends CanvasLayer

@onready var controls: Label = $Controls
@onready var state: Label = $State
@onready var message: Label = $Message


func _on_prototype_status_changed(piece_index: int, piece_count: int, wall_climb: bool, edge_wrap: bool, gravity: Vector3i) -> void:
	var piece_info := ""
	if piece_count > 1:
		piece_info = "\nSpace - promena kocke (%d/%d)" % [piece_index, piece_count]
	controls.text = "strelice - kotrljanje\nA / D - okretanje kamere levo / desno\nW / S - kamera odozgo / odozdo\nR - restart, N - sledeci nivo, Ctrl+Z - korak nazad, C - kopiraj stanje%s\n1 - lepljenje za zid: %s\n2 - prelazak preko ivice: %s\ngravitacija: %s" % [
		piece_info,
		"ON" if wall_climb else "OFF",
		"ON" if edge_wrap else "OFF",
		str(gravity)]


func _on_prototype_state_changed(text: String) -> void:
	state.text = text


func _on_prototype_won() -> void:
	message.text = "Pobeda!"


# Short message that clears itself unless something else replaced it
func _on_prototype_notice(text: String) -> void:
	message.text = text
	get_tree().create_timer(1.5).timeout.connect(func() -> void:
		if message.text == text:
			message.text = "")
