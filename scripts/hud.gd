extends CanvasLayer

@onready var controls: Label = $Controls
@onready var message: Label = $Message


func _on_prototype_status_changed(piece_index: int, piece_count: int, wall_climb: bool, edge_wrap: bool, gravity: Vector3i) -> void:
	var piece_info := ""
	if piece_count > 1:
		piece_info = "\nSpace - promena kocke (%d/%d)" % [piece_index, piece_count]
	controls.text = "WASD / strelice - kotrljanje\nQ - okretanje kamere za 90°\nE - kamera gore / dole\nR - restart%s\n1 - lepljenje za zid: %s\n2 - prelazak preko ivice: %s\ngravitacija: %s" % [
		piece_info,
		"ON" if wall_climb else "OFF",
		"ON" if edge_wrap else "OFF",
		str(gravity)]


func _on_prototype_won() -> void:
	message.text = "Pobeda!"
