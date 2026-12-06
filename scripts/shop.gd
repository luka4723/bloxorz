extends Node

# Paid features: which ones the player owns, and buying them through our backend
# (backend/, see backend/docs/backend.md). The game never talks to Payten and knows
# no Payten secret, only BACKEND_URL. The backend is the truth about what is owned,
# the copy in user://player.cfg only lets the game work while the backend is down.
# Autoloaded as Shop.

signal owned_changed
signal products_loaded
signal purchase_started(product_id: String)
# Paid: the feature is unlocked
signal purchase_finished(product_id: String)
signal purchase_failed(product_id: String, message: String)
signal purchase_cancelled

# 127.0.0.1, not localhost: Godot may resolve localhost to IPv6 (::1), where uvicorn
# does not listen by default
const BACKEND_URL := "http://127.0.0.1:8000"
const PLAYER_PATH := "user://player.cfg"

# Product ids, the same as in backend/app/products.py
const RETRO := "retro"
const COLORS := "colors"
const ALL_LEVELS := "all_levels"
# The ones the game sells, in the order the shop shows them
const FOR_SALE: Array[String] = [RETRO, COLORS, ALL_LEVELS]
# Used until the backend sends the real names and prices
const DEFAULT_NAMES := {RETRO: "Retro Mode", COLORS: "Color Scheme", ALL_LEVELS: "All Levels"}

# The backend checks with Payten at most every 5 s, asking more often is no faster
const POLL_INTERVAL := 2.0
# After this the player most likely closed the payment page, the game stops asking
const POLL_TIMEOUT := 600.0
const REQUEST_TIMEOUT := 10.0

# Stays the same between runs, the backend sends it to Payten as CUSTOMER
var player_id := ""
# id -> {name, price, currency}, from the backend
var products := {}
# The product being bought, "" when nothing is
var pending_product := ""

var _owned: Array = []
var _pending_order := ""
var _poll_started := 0.0
var _poll_in_flight := false
var _poll_timer: Timer


func _ready() -> void:
	# The pause menu sells too, while the game is paused
	process_mode = Node.PROCESS_MODE_ALWAYS
	var cfg := ConfigFile.new()
	cfg.load(PLAYER_PATH) # a missing file is fine, a new player id is made below
	player_id = cfg.get_value("player", "id", "")
	_owned = cfg.get_value("shop", "owned", [])
	if player_id == "":
		player_id = "p-" + Crypto.new().generate_random_bytes(8).hex_encode()
		_save()

	_poll_timer = Timer.new()
	_poll_timer.wait_time = POLL_INTERVAL
	_poll_timer.timeout.connect(_poll)
	add_child(_poll_timer)

	load_products()
	refresh()


func owns(product_id: String) -> bool:
	return product_id in _owned


func is_buying() -> bool:
	return pending_product != ""


func product_name(product_id: String) -> String:
	if products.has(product_id):
		return products[product_id].get("name", product_id)
	return DEFAULT_NAMES.get(product_id, product_id)


# "99.00 RSD", or "" while the price is not known
func price_text(product_id: String) -> String:
	if not products.has(product_id):
		return ""
	var p: Dictionary = products[product_id]
	return "%s %s" % [p.get("price", ""), p.get("currency", "")]


func load_products() -> void:
	var res := await _request(HTTPClient.METHOD_GET, "/api/products")
	if res.code != 200 or not res.data is Array:
		return
	for p in res.data:
		if p is Dictionary and p.has("id"):
			products[p.id] = p
	products_loaded.emit()


# Asks the backend what the player owns. The backend also checks payments that were
# still open, so a purchase made while the game was closed shows up here.
func refresh() -> void:
	var res := await _request(HTTPClient.METHOD_GET, "/api/players/%s/entitlements" % player_id)
	if res.code == 200 and res.data is Dictionary and res.data.get("owned") is Array:
		_set_owned(res.data.owned)


# Opens the payment page in the browser and waits for the backend to say it is paid
func buy(product_id: String) -> void:
	if is_buying() or owns(product_id):
		return
	pending_product = product_id
	purchase_started.emit(product_id)
	var res := await _request(HTTPClient.METHOD_POST, "/api/orders",
			{"playerId": player_id, "productId": product_id})
	if pending_product != product_id:
		return # cancelled while waiting for the backend
	if res.code == 201 and res.data is Dictionary and res.data.has("paymentUrl"):
		_pending_order = res.data.orderId
		_poll_started = Time.get_ticks_msec() / 1000.0
		OS.shell_open(res.data.paymentUrl)
		_poll_timer.start()
	elif res.code == 409:
		# Bought before, maybe on another run: take it from the backend
		_clear_pending()
		await refresh()
		purchase_finished.emit(product_id)
	else:
		_fail("The shop is not available right now.")


# Stops waiting. If the player still pays, refresh() finds it later.
func cancel() -> void:
	if not is_buying():
		return
	_clear_pending()
	purchase_cancelled.emit()


func _notification(what: int) -> void:
	# The player is most likely back from the browser, no need to wait for the timer
	if what == NOTIFICATION_APPLICATION_FOCUS_IN and _pending_order != "":
		_poll()


func _poll() -> void:
	if _pending_order == "" or _poll_in_flight:
		return
	if Time.get_ticks_msec() / 1000.0 - _poll_started > POLL_TIMEOUT:
		_fail("No payment arrived. Try again.")
		return
	var order := _pending_order
	_poll_in_flight = true
	var res := await _request(HTTPClient.METHOD_GET, "/api/orders/" + order)
	_poll_in_flight = false
	if order != _pending_order or res.code != 200 or not res.data is Dictionary:
		return # cancelled meanwhile, or the backend did not answer: ask again next time
	match res.data.get("status"):
		"PAID":
			var product := pending_product
			_clear_pending()
			if not owns(product):
				_set_owned(_owned + [product])
			purchase_finished.emit(product)
		"FAILED":
			var msg = res.data.get("message")
			_fail(msg if msg is String and msg != "" else "The payment did not go through.")


func _fail(message: String) -> void:
	var product := pending_product
	_clear_pending()
	purchase_failed.emit(product, message)


func _clear_pending() -> void:
	pending_product = ""
	_pending_order = ""
	_poll_timer.stop()


func _set_owned(owned: Array) -> void:
	var sorted := owned.duplicate()
	sorted.sort()
	if sorted == _owned:
		return
	_owned = sorted
	_save()
	owned_changed.emit()


func _save() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("player", "id", player_id)
	cfg.set_value("shop", "owned", _owned)
	cfg.save(PLAYER_PATH)


# One call to the backend. code is 0 when it did not answer.
func _request(method: int, path: String, body := {}) -> Dictionary:
	var http := HTTPRequest.new()
	http.timeout = REQUEST_TIMEOUT
	add_child(http)
	var data := JSON.stringify(body) if method == HTTPClient.METHOD_POST else ""
	var err := http.request(BACKEND_URL + path, ["Content-Type: application/json"], method, data)
	if err != OK:
		http.queue_free()
		return {"code": 0, "data": null}
	var r: Array = await http.request_completed # [result, code, headers, body]
	http.queue_free()
	if r[0] != HTTPRequest.RESULT_SUCCESS:
		return {"code": 0, "data": null}
	return {"code": r[1], "data": JSON.parse_string((r[3] as PackedByteArray).get_string_from_utf8())}
