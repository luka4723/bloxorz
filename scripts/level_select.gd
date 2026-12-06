extends Control

const MAIN_SCENE := "res://scenes/main.tscn"

@onready var grid: GridContainer = $VBoxContainer/Grid
@onready var back_button: Button = $VBoxContainer/BackButton
@onready var reset_button: Button = $VBoxContainer/ResetButton
@onready var unlock_button: Button = $VBoxContainer/UnlockButton
@onready var shop_panel: CanvasLayer = $ShopPanel

# The first press of the reset button only asks, the second one deletes the progress
var _reset_armed := false
# A purchase changed which levels are unlocked while the shop was open
var _rebuild_on_close := false


func _ready() -> void:
	# Load the game scene only to read its level list. It is never added
	# to the tree, so none of its code runs, and it is freed right away.
	# No level here, only the player's own color choice
	ColorFilter.level_hue = 0.0
	var scene: PackedScene = load(MAIN_SCENE)
	var main: Game = scene.instantiate()
	var count := main.levels.size()
	main.free()

	for i in count:
		var b := Button.new()
		b.text = str(i + 1)
		b.custom_minimum_size = Vector2(80, 80)
		if not SaveGame.is_unlocked(i):
			# Locked until the level before it is completed
			b.disabled = true
			b.focus_mode = Control.FOCUS_NONE
		else:
			b.mouse_entered.connect(b.grab_focus)
			if SaveGame.is_completed(i):
				# Completed levels have a magenta number
				b.add_theme_color_override("font_color", Color("f0287f"))
				# Also while chosen, else the theme's dark focus color would hide that it is completed
				b.add_theme_color_override("font_focus_color", Color("f0287f"))
		b.pressed.connect(_on_level_pressed.bind(i))
		grid.add_child(b)
		UiJuice.add(b)

	back_button.mouse_entered.connect(back_button.grab_focus)
	reset_button.mouse_entered.connect(reset_button.grab_focus)
	unlock_button.mouse_entered.connect(unlock_button.grab_focus)
	UiJuice.add(back_button)
	UiJuice.add(reset_button)
	UiJuice.add(unlock_button)
	# All Levels is paid, see Shop
	unlock_button.visible = not Shop.owns(Shop.ALL_LEVELS)
	Shop.owned_changed.connect(_on_owned_changed)
	shop_panel.opened.connect(func() -> void: $VBoxContainer.hide())
	shop_panel.closed.connect(_on_shop_closed)
	# Moving away from the button cancels the question
	reset_button.focus_exited.connect(_disarm_reset)
	if count > 0:
		# Start on the first level not completed yet, so Play continues the game
		grid.get_child(mini(SaveGame.first_unfinished(count), count - 1)).grab_focus()
	else:
		back_button.grab_focus()


func _on_level_pressed(i: int) -> void:
	Game.level_index = i
	# Undo snapshots belong to the level that was played before
	Game.undo_stack.clear()
	Game.pending_restore = {}
	# A new run starts, the end screen shows only the levels beaten from here on
	RunStats.reset()
	get_tree().change_scene_to_file(MAIN_SCENE)


func _on_unlock_button_pressed() -> void:
	shop_panel.open()


# Build the buttons again with the new locks, but not under the open shop
func _on_owned_changed() -> void:
	if shop_panel.visible:
		_rebuild_on_close = true
	else:
		get_tree().reload_current_scene()


func _on_shop_closed() -> void:
	$VBoxContainer.show()
	if _rebuild_on_close:
		get_tree().reload_current_scene()


func _on_back_button_pressed() -> void:
	get_tree().change_scene_to_file("res://scenes/main_menu.tscn")


func _on_reset_button_pressed() -> void:
	if not _reset_armed:
		_reset_armed = true
		reset_button.text = "Are you sure?"
		return
	SaveGame.reset()
	# Build the buttons again, now with every level but the first locked
	get_tree().reload_current_scene()


func _disarm_reset() -> void:
	_reset_armed = false
	reset_button.text = "Reset Progress"
