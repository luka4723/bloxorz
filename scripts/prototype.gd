extends Node3D

# Rolling block prototype with switchable gravity.
# The level is painted in the "Level" GridMap child node.
# Block, camera, lights and HUD are built from code.
#
# Grid convention: the block occupies two unit cells (cell c is the cube centered at c).
# Tiles are thin plates lying on the faces between cells, so only the surfaces
# a designer places are walkable. A face is keyed by its doubled center
# 2 * c + n, where n is the unit normal pointing from cell c to the face.
# The same face seen from the neighbor cell gives the same key, so plates are two sided.

const ROLL_TIME := 0.18
const FALL_STEP_TIME := 0.05
const MAX_FALL := 25

# Toggle the two sticking rules to compare how they feel
@export var allow_wall_climb := true # rolling into a wall sticks the block to it
@export var allow_edge_wrap := true  # rolling off an edge wraps onto the side face below

enum Tile { FLOOR, GOAL }

# Item ids in levels/tiles.tres (order of items in the MeshLibrary)
const ITEM_FLOOR := 0
const ITEM_GOAL := 1
const ITEM_START := 2
const ITEM_CUBE := 3

const DIRS: Array[Vector3i] = [
	Vector3i(1, 0, 0), Vector3i(-1, 0, 0),
	Vector3i(0, 1, 0), Vector3i(0, -1, 0),
	Vector3i(0, 0, 1), Vector3i(0, 0, -1)]

@onready var grid: GridMap = $Level

var faces := {} # doubled face center (Vector3i) -> Tile
var solid := {} # cells filled by cubes (Vector3i -> true), the block can never enter them
var start_cells: Array[Vector3i] = [Vector3i(1, 1, 2), Vector3i(1, 2, 2)]
var start_gravity := Vector3i(0, -1, 0)
var start_forward := Vector3i(1, 0, 0)
var cells: Array[Vector3i] = []
var gravity := Vector3i(0, -1, 0)
var forward := Vector3i(1, 0, 0) # camera forward, always perpendicular to gravity

var block: MeshInstance3D
var cam: Camera3D
var hud: Label
var msg: Label

# Animation state ("" means idle and accepting input)
var anim := ""
var anim_t := 0.0
var anim_dur := 0.0
var anim_from: Transform3D
var anim_pivot := Vector3.ZERO
var anim_axis := Vector3.UP
var anim_angle := 0.0
var anim_to_pos := Vector3.ZERO
var after_anim: Callable

# Every action since the game started, as world directions, so a session can be replayed exactly
var history: Array[String] = []
const HUD_HISTORY := 20 # how many of the last actions the HUD shows


func _ready() -> void:
	build_level()
	build_visuals()
	reset_level()
	cam.global_transform = camera_target_transform()


# ---------------------------------------------------------------- level

func build_level() -> void:
	# Reads the plates painted in the GridMap editor.
	# Each GridMap item is a plate on the bottom face of its cell,
	# the item orientation decides which face of the cell it really is on.
	for c in grid.get_used_cells():
		var item := grid.get_cell_item(c)
		if item == ITEM_CUBE:
			# A cube fills its cell and all six of its faces are walkable
			solid[c] = true
			for n in DIRS:
				var k := face_key(c, n)
				if not faces.has(k):
					faces[k] = Tile.FLOOR
			continue
		var b := grid.get_basis_with_orthogonal_index(grid.get_cell_item_orientation(c))
		var n := Vector3i((b * Vector3.DOWN).round())
		# A plate overrides a cube face it lies on (so a goal plate on a cube works)
		faces[face_key(c, n)] = Tile.GOAL if item == ITEM_GOAL else Tile.FLOOR
		if item == ITEM_START:
			# The block starts standing on the start plate, gravity points into the plate
			start_cells = [c, c - n]
			start_gravity = n
			start_forward = Vector3i(1, 0, 0) if n.x == 0 else Vector3i(0, 0, -1)


func build_visuals() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.11, 0.12, 0.15)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.65, 0.67, 0.75)
	env.ambient_light_energy = 0.7
	var world_env := WorldEnvironment.new()
	world_env.environment = env
	add_child(world_env)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-55, -35, 0)
	sun.shadow_enabled = true
	add_child(sun)

	block = MeshInstance3D.new()
	var block_mesh := BoxMesh.new()
	block_mesh.size = Vector3(0.8, 1.8, 0.8) # local Y is the long axis, 0.1 smaller per side so it rests on the 0.2 plates
	block.mesh = block_mesh
	block.material_override = make_mat(Color(0.95, 0.6, 0.15))
	add_child(block)

	cam = Camera3D.new()
	cam.fov = 60
	add_child(cam)

	var layer := CanvasLayer.new()
	add_child(layer)
	hud = Label.new()
	hud.position = Vector2(12, 10)
	layer.add_child(hud)
	msg = Label.new()
	msg.position = Vector2(12, 400)
	msg.add_theme_font_size_override("font_size", 32)
	layer.add_child(msg)


func make_mat(color: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	return m


func reset_level(reason := "R") -> void:
	if not history.is_empty():
		log_action(reason)
	cells = start_cells.duplicate()
	gravity = start_gravity
	forward = start_forward
	anim = ""
	msg.text = ""
	# Rotate the model so its long axis matches the start cells
	var axis := Vector3(cells[1] - cells[0])
	var b := Basis.IDENTITY
	if absf(axis.dot(Vector3.UP)) < 0.5:
		b = Basis(Vector3.UP.cross(axis).normalized(), PI / 2)
	block.global_transform = Transform3D(b, cells_center(cells))
	update_hud()


# ---------------------------------------------------------------- grid helpers

func face_key(c: Vector3i, n: Vector3i) -> Vector3i:
	return c * 2 + n


func has_plate(c: Vector3i, n: Vector3i) -> bool:
	return faces.has(face_key(c, n))


# Is there a plate between the two cells of the block (they are always neighbors)
func plate_between(cs: Array[Vector3i]) -> bool:
	return faces.has(cs[0] + cs[1])


func any_solid(cs: Array[Vector3i]) -> bool:
	return solid.has(cs[0]) or solid.has(cs[1])


# Is there a plate right in front of the block in direction d
func front_blocked(cs: Array[Vector3i], d: Vector3i) -> bool:
	for c in cs:
		if not cs.has(c + d) and has_plate(c, d):
			return true
	return false


func cells_center(cs: Array[Vector3i]) -> Vector3:
	return (Vector3(cs[0]) + Vector3(cs[1])) * 0.5


# Standing means the long axis is parallel to gravity
func is_standing(cs: Array[Vector3i], g: Vector3i) -> bool:
	return absf(Vector3(cs[1] - cs[0]).dot(Vector3(g))) > 0.5


func bottom_cell(cs: Array[Vector3i], g: Vector3i) -> Vector3i:
	if Vector3(cs[0]).dot(Vector3(g)) > Vector3(cs[1]).dot(Vector3(g)):
		return cs[0]
	return cs[1]


# Standing needs one plate under it, lying needs a plate under both halves
func supported(cs: Array[Vector3i], g: Vector3i) -> bool:
	if is_standing(cs, g):
		return has_plate(bottom_cell(cs, g), g)
	return has_plate(cs[0], g) and has_plate(cs[1], g)


# At least one half has a plate under it
func partly_supported(cs: Array[Vector3i], g: Vector3i) -> bool:
	return has_plate(cs[0], g) or has_plate(cs[1], g)


# The block's bottom edge on the side it is rolling toward
func roll_pivot(cs: Array[Vector3i], g: Vector3i, d: Vector3i) -> Vector3:
	var span := Vector3(cs[1] - cs[0])
	var dv := Vector3(d)
	var gv := Vector3(g)
	var half_d := 0.5 + absf(span.dot(dv)) * 0.5
	var half_g := 0.5 + absf(span.dot(gv)) * 0.5
	return cells_center(cs) + dv * half_d + gv * half_g


func rotate_cells(cs: Array[Vector3i], pivot: Vector3, axis: Vector3, angle: float) -> Array[Vector3i]:
	var b := Basis(axis.normalized(), angle)
	var out: Array[Vector3i] = []
	for c in cs:
		var p := b * (Vector3(c) - pivot) + pivot
		out.append(Vector3i(p.round()))
	return out


# ---------------------------------------------------------------- movement

# Every move is a rotation around the bottom edge toward d.
# 90 degrees is a normal roll, 180 degrees wraps over a convex edge,
# and hitting a wall (concave edge) just switches gravity into the wall.
func try_move(d: Vector3i) -> void:
	log_action(dir_name(d))
	var up := Vector3(-gravity)
	var axis := up.cross(Vector3(d))
	var pivot := roll_pivot(cells, gravity, d)
	var rolled := rotate_cells(cells, pivot, axis, PI / 2)

	if front_blocked(cells, d) or plate_between(rolled) or any_solid(rolled):
		# Blocked by a wall plate, stick to it if the wall is big enough
		if allow_wall_climb and supported(cells, d):
			set_gravity(d)
			update_hud()
		return

	if supported(rolled, gravity):
		start_roll(pivot, axis, PI / 2, rolled, gravity, false)
		return

	# Wrapping over the edge only works if nothing is under the rolled position,
	# otherwise the block would swing through that plate
	if allow_edge_wrap and not partly_supported(rolled, gravity):
		var wrapped := rotate_cells(cells, pivot, axis, PI)
		if not plate_between(wrapped) and not any_solid(wrapped) and supported(wrapped, -d):
			start_roll(pivot, axis, PI, wrapped, -d, false)
			return

	# Nothing holds the block, roll over and fall in the current gravity
	start_roll(pivot, axis, PI / 2, rolled, gravity, true)


# Rotates the camera forward by the same 90 degree turn that gravity makes
func set_gravity(new_g: Vector3i) -> void:
	var old_up := Vector3(-gravity)
	var new_up := Vector3(-new_g)
	var ax := old_up.cross(new_up)
	if ax.length() > 0.1:
		var f := Basis(ax.normalized(), PI / 2) * Vector3(forward)
		forward = Vector3i(f.round())
	gravity = new_g


func start_roll(pivot: Vector3, axis: Vector3, angle: float, new_cells: Array[Vector3i], new_g: Vector3i, then_fall: bool) -> void:
	anim = "roll"
	anim_t = 0.0
	anim_dur = ROLL_TIME * angle / (PI / 2)
	anim_from = block.global_transform
	anim_pivot = pivot
	anim_axis = axis.normalized()
	anim_angle = angle
	# Logic state changes right away, the animation only catches up visually
	cells = new_cells
	set_gravity(new_g)
	update_hud()
	after_anim = func() -> void:
		if then_fall:
			start_fall()
		else:
			anim = ""
			check_win()


func start_fall() -> void:
	# A lying block hanging half over a ledge first tips over it, then falls
	if not supported(cells, gravity) and partly_supported(cells, gravity) and not is_standing(cells, gravity):
		var c := cells[0] if has_plate(cells[0], gravity) else cells[1]
		var e := cells[0] + cells[1] - c - c # from the supported half to the hanging one
		var pivot := Vector3(c) + Vector3(e) * 0.5 + Vector3(gravity) * 0.5
		var axis := Vector3(-gravity).cross(Vector3(e))
		var tipped := rotate_cells(cells, pivot, axis, PI / 2)
		if not plate_between(tipped) and not any_solid(tipped):
			start_roll(pivot, axis, PI / 2, tipped, gravity, true)
			return

	var cs: Array[Vector3i] = cells.duplicate()
	var steps := 0
	var landed := false
	while steps < MAX_FALL:
		if supported(cs, gravity):
			landed = true
			break
		if partly_supported(cs, gravity):
			break # wedged on an edge with only partial support, counts as lost
		cs = [cs[0] + gravity, cs[1] + gravity]
		steps += 1

	anim = "fall"
	anim_t = 0.0
	anim_from = block.global_transform
	if landed:
		anim_to_pos = cells_center(cs)
		anim_dur = maxf(steps, 1) * FALL_STEP_TIME
	else:
		anim_to_pos = anim_from.origin + Vector3(gravity) * 15.0
		anim_dur = 0.8
	after_anim = func() -> void:
		if landed:
			cells = cs
			anim = ""
			update_hud()
			check_win()
		else:
			reset_level("R-pad")


func check_win() -> void:
	if not is_standing(cells, gravity):
		return
	var under := face_key(bottom_cell(cells, gravity), gravity)
	if faces.get(under, -1) == Tile.GOAL:
		msg.text = "Pobeda!"
		anim = "win"
		get_tree().create_timer(1.2).timeout.connect(reset_level.bind("R-cilj"))


# ---------------------------------------------------------------- frame loop

func _process(delta: float) -> void:
	if anim == "roll":
		anim_t = minf(anim_t + delta / anim_dur, 1.0)
		var e := ease_in_out(anim_t)
		block.global_transform = anim_from.translated(-anim_pivot).rotated(anim_axis, anim_angle * e).translated(anim_pivot)
		if anim_t >= 1.0:
			snap_block()
			after_anim.call()
	elif anim == "fall":
		anim_t = minf(anim_t + delta / anim_dur, 1.0)
		block.global_position = anim_from.origin.lerp(anim_to_pos, anim_t * anim_t)
		if anim_t >= 1.0:
			after_anim.call()

	var k := 1.0 - exp(-6.0 * delta)
	cam.global_transform = cam.global_transform.interpolate_with(camera_target_transform(), k)


func ease_in_out(t: float) -> float:
	return t * t * (3.0 - 2.0 * t)


# Removes float drift after a rotation
func snap_block() -> void:
	var b := block.global_transform.basis
	block.global_transform = Transform3D(Basis(b.x.round(), b.y.round(), b.z.round()), cells_center(cells))


func camera_target_transform() -> Transform3D:
	var up := Vector3(-gravity)
	var f := Vector3(forward)
	var target := block.global_position
	var pos := target - f * 7.0 + up * 6.0
	return Transform3D(Basis.looking_at(target - pos, up), pos)


# ---------------------------------------------------------------- input

func _unhandled_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if key == null or not key.pressed or key.echo:
		return
	if key.keycode == KEY_R:
		reset_level()
		return
	if key.keycode == KEY_C:
		DisplayServer.clipboard_set(state_text(-1))
		msg.text = "Stanje kopirano"
		get_tree().create_timer(1.5).timeout.connect(func() -> void:
			if msg.text == "Stanje kopirano":
				msg.text = "")
		return
	if anim != "":
		return

	var up := Vector3(-gravity)
	var f := Vector3(forward)
	var right := f.cross(up)
	match key.keycode:
		KEY_W, KEY_UP:
			try_move(Vector3i(f.round()))
		KEY_S, KEY_DOWN:
			try_move(Vector3i((-f).round()))
		KEY_D, KEY_RIGHT:
			try_move(Vector3i(right.round()))
		KEY_A, KEY_LEFT:
			try_move(Vector3i((-right).round()))
		KEY_Q:
			forward = Vector3i((Basis(up, PI / 2) * f).round())
		KEY_E:
			forward = Vector3i((Basis(up, -PI / 2) * f).round())
		KEY_1:
			allow_wall_climb = not allow_wall_climb
			log_action("zid:" + on_off(allow_wall_climb))
		KEY_2:
			allow_edge_wrap = not allow_edge_wrap
			log_action("ivica:" + on_off(allow_edge_wrap))
	update_hud()


# ---------------------------------------------------------------- state display

func log_action(a: String) -> void:
	history.append(a)
	print(a)


func on_off(v: bool) -> String:
	return "ON" if v else "OFF"


# World axis name of a unit direction, e.g. Vector3i(0, -1, 0) -> "-Y"
func dir_name(v: Vector3i) -> String:
	for i in 3:
		if v[i] != 0:
			return ("+" if v[i] > 0 else "-") + "XYZ"[i]
	return "0"


func cell_str(c: Vector3i) -> String:
	return "(%d, %d, %d)" % [c.x, c.y, c.z]


# Full logic state. The history alone replays the session exactly,
# the rest is a snapshot of where it ended. last_n < 0 means the whole history.
func state_text(last_n: int) -> String:
	var shape := "stoji" if is_standing(cells, gravity) else "lezi"
	var under := []
	for c in cells:
		var t: int = faces.get(face_key(c, gravity), -1)
		under.append("cilj" if t == Tile.GOAL else ("plocica" if t == Tile.FLOOR else "prazno"))
	var shown := history if last_n < 0 or history.size() <= last_n else history.slice(history.size() - last_n)
	var prefix := "" if shown.size() == history.size() else "... "
	return "blok: %s %s, %s\nispod: %s / %s\ngravitacija: %s, kamera napred: %s\nanimacija: %s\npotezi (%d): %s%s" % [
		cell_str(cells[0]), cell_str(cells[1]), shape,
		under[0], under[1],
		dir_name(gravity), dir_name(forward),
		anim if anim != "" else "-",
		history.size(), prefix, " ".join(shown)]


func update_hud() -> void:
	hud.text = "WASD / strelice - kotrljanje\nQ / E - okretanje kamere\nR - restart, C - kopiraj stanje\n1 - lepljenje za zid: %s\n2 - prelazak preko ivice: %s\n\n%s" % [
		on_off(allow_wall_climb),
		on_off(allow_edge_wrap),
		state_text(HUD_HISTORY)]
