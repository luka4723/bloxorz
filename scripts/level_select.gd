extends Control

const MAIN_SCENE := "res://scenes/main.tscn"

@onready var grid: GridContainer = $VBoxContainer/Grid
@onready var back_button: Button = $VBoxContainer/BackButton


func _ready() -> void:
	# Load the game scene only to read its level list. It is never added
	# to the tree, so none of its code runs, and it is freed right away.
	var scene: PackedScene = load(MAIN_SCENE)
	var main: Game = scene.instantiate()
	var count := main.levels.size()
	main.free()

	for i in count:
		var b := Button.new()
		b.text = str(i + 1)
		b.custom_minimum_size = Vector2(80, 80)
		b.pressed.connect(_on_level_pressed.bind(i))
		b.mouse_entered.connect(b.grab_focus)
		grid.add_child(b)

	back_button.mouse_entered.connect(back_button.grab_focus)
	if count > 0:
		grid.get_child(0).grab_focus()
	else:
		back_button.grab_focus()


func _on_level_pressed(i: int) -> void:
	Game.level_index = i
	# Undo snapshots belong to the level that was played before
	Game.undo_stack.clear()
	Game.pending_restore = {}
	get_tree().change_scene_to_file(MAIN_SCENE)


func _on_back_button_pressed() -> void:
	get_tree().change_scene_to_file("res://scenes/main_menu.tscn")
