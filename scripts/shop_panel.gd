extends CanvasLayer

# The shop window: every paid feature with its price and a Buy button, and what
# is happening with the purchase. The buying itself is done by Shop (scripts/shop.gd).
# Used from the main menu, the level select and the pause menu, so it works while paused.
# The menu under it hides its own buttons on opened, so only the blurred game shows.
# The blur is made once, from a picture of the screen taken when the shop opens:
# reading the screen every frame was slow on weak GPUs.

signal opened
signal closed

# How long the blur and the window take to come in
const OPEN_TIME := 0.25
# How many times the screen picture is halved: 4 = 1/16 of the size, so stretched
# back over the screen it is blurred
const BLUR_SHRINKS := 4

@onready var items: VBoxContainer = %Items
@onready var status_label: Label = %Status
@onready var cancel_button: Button = %CancelButton
@onready var close_button: Button = %CloseButton
@onready var backdrop: TextureRect = %Backdrop
@onready var window: PanelContainer = %Window

# The button that had focus before the shop opened, it gets it back on close
var _focus_back: Control
var _open_tween: Tween
# Waiting for the screen picture, the shop is not shown yet
var _opening := false


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	hide()
	for b in [cancel_button, close_button]:
		b.mouse_entered.connect(b.grab_focus)
		UiJuice.add(b)
	Shop.owned_changed.connect(_build)
	Shop.products_loaded.connect(_build)
	Shop.purchase_started.connect(_on_purchase_started)
	Shop.purchase_finished.connect(_on_purchase_finished)
	Shop.purchase_failed.connect(_on_purchase_failed)
	Shop.purchase_cancelled.connect(_on_purchase_cancelled)


func open() -> void:
	if visible or _opening:
		return
	_opening = true
	_focus_back = get_viewport().gui_get_focus_owner()
	# The menu under the shop hides its buttons first, so the picture is only the game
	opened.emit()
	await RenderingServer.frame_post_draw
	_opening = false
	backdrop.texture = _blurred_screen()
	show()
	_animate_in()
	if Shop.is_buying():
		_set_status("Finish the payment in your browser...")
	else:
		_set_status("")
	_build()
	# Prices may be missing if the backend was down at start, and the player may
	# have paid while the game was closed
	if Shop.products.is_empty():
		Shop.load_products()
	Shop.refresh()


func close() -> void:
	if _open_tween != null:
		_open_tween.kill()
	hide()
	backdrop.texture = null
	AnimatedBackground.freeze(false)
	# First the menu under it shows its buttons again, then one of them gets the focus
	closed.emit()
	if is_instance_valid(_focus_back) and _focus_back.is_visible_in_tree():
		_focus_back.grab_focus()


# A small copy of what is on the screen now, blurry once stretched over it
func _blurred_screen() -> Texture2D:
	var img := get_viewport().get_texture().get_image()
	# Each halving averages 2x2 pixels, so nothing flickers the way one big
	# resize would
	for i in BLUR_SHRINKS:
		img.shrink_x2()
	return ImageTexture.create_from_image(img)


# The game behind blurs and darkens, the window fades in and grows to its size
func _animate_in() -> void:
	if _open_tween != null:
		_open_tween.kill()
	var mat := backdrop.material as ShaderMaterial
	mat.set_shader_parameter("amount", 0.0)
	window.modulate.a = 0.0
	window.scale = Vector2(0.92, 0.92)
	# The window gets its size in this frame, grow it from its middle
	await get_tree().process_frame
	window.pivot_offset = window.size / 2.0
	_open_tween = create_tween().set_parallel()
	_open_tween.tween_method(func(v: float) -> void: mat.set_shader_parameter("amount", v),
			0.0, 1.0, OPEN_TIME).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	_open_tween.tween_property(window, "modulate:a", 1.0, OPEN_TIME)
	_open_tween.tween_property(window, "scale", Vector2.ONE, OPEN_TIME).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	# Once the backdrop covers the screen, the moving background under it is not seen
	_open_tween.finished.connect(AnimatedBackground.freeze.bind(true))


# The scene can go away with the shop still open, the background must not stay stopped
func _exit_tree() -> void:
	if visible:
		AnimatedBackground.freeze(false)


func _unhandled_input(event: InputEvent) -> void:
	if visible and (event.is_action_pressed("pause") or event.is_action_pressed("ui_cancel")):
		close()
		get_viewport().set_input_as_handled()


# One row per product: name, price and Buy (or Owned)
func _build() -> void:
	if not is_node_ready():
		return
	# The rows are made again, so a focused row button (or none, or one outside the
	# shop) means the focus has to be set again below
	var focused := get_viewport().gui_get_focus_owner()
	var refocus := focused == null or not is_ancestor_of(focused) or items.is_ancestor_of(focused)
	for c in items.get_children():
		items.remove_child(c)
		c.queue_free()
	var first: Button = null
	for id in Shop.FOR_SALE:
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 24)
		var name_label := Label.new()
		name_label.text = Shop.product_name(id)
		name_label.custom_minimum_size.x = 260
		name_label.add_theme_font_size_override("font_size", 26)
		row.add_child(name_label)
		var price := Label.new()
		price.text = Shop.price_text(id)
		price.custom_minimum_size.x = 150
		price.add_theme_font_size_override("font_size", 22)
		price.modulate.a = 0.8
		price.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		row.add_child(price)
		var b := Button.new()
		b.custom_minimum_size = Vector2(160, 50)
		if Shop.owns(id):
			b.text = "Owned"
			b.disabled = true
		else:
			b.text = "Buy"
			b.disabled = Shop.is_buying()
			b.pressed.connect(Shop.buy.bind(id))
			b.mouse_entered.connect(b.grab_focus)
			if first == null and not b.disabled:
				first = b
		b.focus_mode = Control.FOCUS_NONE if b.disabled else Control.FOCUS_ALL
		UiJuice.add(b)
		row.add_child(b)
		items.add_child(row)
	cancel_button.visible = Shop.is_buying()
	if visible and refocus:
		_grab_default_focus(first)


func _grab_default_focus(first: Button) -> void:
	if first != null:
		first.grab_focus()
	elif cancel_button.visible:
		cancel_button.grab_focus()
	else:
		close_button.grab_focus()


func _set_status(text: String) -> void:
	status_label.text = text
	status_label.visible = text != ""


func _on_purchase_started(_id: String) -> void:
	_set_status("Finish the payment in your browser...")
	_build()
	if visible:
		cancel_button.grab_focus()


func _on_purchase_finished(id: String) -> void:
	_set_status("%s unlocked!" % Shop.product_name(id))
	_build()


func _on_purchase_failed(_id: String, message: String) -> void:
	_set_status(message)
	_build()


func _on_purchase_cancelled() -> void:
	_set_status("")
	_build()


func _on_cancel_button_pressed() -> void:
	Shop.cancel()


func _on_close_button_pressed() -> void:
	close()
