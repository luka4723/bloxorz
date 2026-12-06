extends CanvasLayer

@onready var hue_slider: HSlider = $VBoxContainer/HueSlider
@onready var colors_label: Label = $VBoxContainer/ColorsLabel
@onready var retro_check_box: CheckBox = $VBoxContainer/RetroCheckBox
@onready var shop_panel: CanvasLayer = $ShopPanel

# Whether this level was loaded with the retro skin. When that changes while paused
# (Retro Mode bought in the shop), the level is loaded again on resume.
var _retro_loaded := false

# The controls shown on the Options page, [key, action]
const CONTROLS := [
	["W / ↑", "Kotrljanje napred"],
	["S / ↓", "Kotrljanje nazad"],
	["A / ←", "Kotrljanje levo"],
	["D / →", "Kotrljanje desno"],
	["Q", "Rotacija kamere ulevo"],
	["E", "Rotacija kamere udesno"],
	["Space", "Prebacivanje na drugu kocku (kad je blok podeljen)"],
	["Z", "Poništavanje poteza"],
	["R", "Restart nivoa"],
	["Esc", "Pauza"],
]

# The Options page, built in _build_options, shown instead of the menu
var _options: VBoxContainer
var _options_back: Button


func _ready() -> void:
	for b in $VBoxContainer.get_children():
		if b is Button:
			b.mouse_entered.connect(b.grab_focus)
			UiJuice.add(b)
	# Show the saved color shift
	hue_slider.value = ColorFilter.hue
	_retro_loaded = Skins.active()
	_update_locks()
	Shop.owned_changed.connect(_update_locks)
	Shop.purchase_finished.connect(_on_purchase_finished)
	# Under the open shop only the blurred game shows, not this menu
	shop_panel.opened.connect(_show_menu.bind(false))
	shop_panel.closed.connect(_show_menu.bind(true))
	_build_options()
	hide()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("pause"):
		toggle()
		get_viewport().set_input_as_handled()


func toggle() -> void:
	visible = not visible
	if not visible and Skins.active() != _retro_loaded:
		_reload_level()
		return
	get_tree().paused = visible
	if visible:
		_show_options(false)
		$VBoxContainer/ResumeButton.grab_focus()


# Color scheme and Retro Mode are paid (see Shop). Until bought they are shown, but locked.
func _update_locks() -> void:
	var colors := Shop.owns(Shop.COLORS)
	hue_slider.editable = colors
	hue_slider.focus_mode = Control.FOCUS_ALL if colors else Control.FOCUS_NONE
	colors_label.text = "Color scheme" if colors else "Color scheme (locked)"
	var retro := Shop.owns(Shop.RETRO)
	retro_check_box.disabled = not retro
	retro_check_box.focus_mode = Control.FOCUS_ALL if retro else Control.FOCUS_NONE
	retro_check_box.text = "Retro Mode" if retro else "Retro Mode (locked)"
	# Show the saved choice, without the signal reloading the level
	retro_check_box.set_pressed_no_signal(Skins.active())


# Buying Retro Mode only unlocks the checkbox, the player turns it on. A choice saved
# from before it was paid is dropped, so the checkbox starts unchecked.
func _on_purchase_finished(product_id: String) -> void:
	if product_id == Shop.RETRO:
		Skins.set_retro(false)
		_update_locks()


func _on_resume_button_pressed() -> void:
	toggle()


func _on_restart_button_pressed() -> void:
	get_tree().paused = false
	get_parent().restart()


func _on_main_menu_button_pressed() -> void:
	get_tree().paused = false
	get_tree().change_scene_to_file("res://scenes/main_menu.tscn")


func _on_shop_button_pressed() -> void:
	shop_panel.open()


func _on_options_button_pressed() -> void:
	_show_options(true)


# The Options page: the controls in two columns and a Back button, centered like the menu,
# in the same theme so it has the same font
func _build_options() -> void:
	_options = VBoxContainer.new()
	_options.theme = $VBoxContainer.theme
	_options.add_theme_constant_override("separation", 24)
	_options.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	_options.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_options.grow_vertical = Control.GROW_DIRECTION_BOTH
	var title := Label.new()
	title.text = "Options"
	title.add_theme_font_size_override("font_size", 40)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_options.add_child(title)
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 48)
	grid.add_theme_constant_override("v_separation", 10)
	for row in [["Taster", "Akcija"]] + CONTROLS:
		for text: String in row:
			var l := Label.new()
			l.text = text
			l.add_theme_font_size_override("font_size", 22)
			grid.add_child(l)
	_options.add_child(grid)
	_options_back = Button.new()
	_options_back.text = "Back"
	_options_back.custom_minimum_size = Vector2(220, 50)
	_options_back.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_options_back.pressed.connect(_show_options.bind(false))
	_options_back.mouse_entered.connect(_options_back.grab_focus)
	UiJuice.add(_options_back)
	_options.add_child(_options_back)
	_options.hide()
	add_child(_options)


func _show_options(on: bool) -> void:
	_options.visible = on
	$VBoxContainer.visible = not on
	if on:
		_options_back.grab_focus()
	elif visible:
		$VBoxContainer/OptionsButton.grab_focus()


func _show_menu(on: bool) -> void:
	$Dim.visible = on
	$VBoxContainer.visible = on


func _on_hue_slider_value_changed(value: float) -> void:
	ColorFilter.hue = value
	ColorFilter.save()


func _on_retro_check_box_toggled(toggled_on: bool) -> void:
	Skins.set_retro(toggled_on)
	_reload_level()


# The skin is applied when a level loads, so load it again, in the same state
# (the same way undo does it)
func _reload_level() -> void:
	Game.pending_restore = get_parent().take_snapshot()
	get_tree().paused = false
	get_tree().reload_current_scene()
