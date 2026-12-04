extends Node3D

# Rolling block prototype with switchable gravity.
# The level, block, camera and lights are all built from code,
# so the scene file is just one Node3D with this script.
#
# Grid convention: a tile at Vector3i c fills the unit cube centered at c.
# The block always occupies exactly two cells.

const ROLL_TIME := 0.18
const FALL_STEP_TIME := 0.05
const MAX_FALL := 25

# Toggle the two sticking rules to compare how they feel
@export var allow_wall_climb := true # rolling into a wall sticks the block to it
@export var allow_edge_wrap := true  # rolling off an edge wraps onto the side face below

enum Tile { FLOOR, GOAL }

var tiles := {} # Vector3i -> Tile
var start_cells: Array[Vector3i] = [Vector3i(1, 1, 2), Vector3i(1, 2, 2)]
var cells: Array[Vector3i] = []
var gravity := Vector3i(0, -1, 0)
var forward := Vector3i(1, 0, 0) # camera forward, always perpendicular to gravity

var block: MeshInstance3D
@onready
#var cam = $"Camera3D"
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


func _ready() -> void:
	build_level()
	build_visuals()
	reset_level()
	cam.global_transform = camera_target_transform()


# ---------------------------------------------------------------- level

func build_level() -> void:
	# Lower floor, one tile thick
	for x in range(0, 8):
		for z in range(0, 5):
			tiles[Vector3i(x, 0, z)] = Tile.FLOOR
	# Raised solid block, its face toward -X is the climbable wall
	for x in range(8, 12):
		for y in range(0, 4):
			for z in range(0, 5):
				tiles[Vector3i(x, y, z)] = Tile.FLOOR
	tiles[Vector3i(10, 3, 2)] = Tile.GOAL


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

	var tile_mesh := BoxMesh.new()
	tile_mesh.size = Vector3.ONE * 0.97
	var mat_a := make_mat(Color(0.55, 0.58, 0.64))
	var mat_b := make_mat(Color(0.45, 0.48, 0.54))
	var mat_goal := make_mat(Color(0.85, 0.2, 0.2))
	for c in tiles:
		var mi := MeshInstance3D.new()
		mi.mesh = tile_mesh
		if tiles[c] == Tile.GOAL:
			mi.material_override = mat_goal
		elif (c.x + c.y + c.z) % 2 == 0:
			mi.material_override = mat_a
		else:
			mi.material_override = mat_b
		mi.position = Vector3(c)
		add_child(mi)

	block = MeshInstance3D.new()
	var block_mesh := BoxMesh.new()
	block_mesh.size = Vector3(0.94, 1.94, 0.94) # local Y is the long axis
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
	msg.position = Vector2(12, 150)
	msg.add_theme_font_size_override("font_size", 32)
	layer.add_child(msg)


func make_mat(color: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	return m


func reset_level() -> void:
	cells = start_cells.duplicate()
	gravity = Vector3i(0, -1, 0)
	forward = Vector3i(1, 0, 0)
	anim = ""
	msg.text = ""
	block.global_transform = Transform3D(Basis.IDENTITY, cells_center(cells))
	update_hud()


# ---------------------------------------------------------------- grid helpers

func is_solid(c: Vector3i) -> bool:
	return tiles.has(c)


func any_solid(cs: Array[Vector3i]) -> bool:
	return is_solid(cs[0]) or is_solid(cs[1])


func cells_center(cs: Array[Vector3i]) -> Vector3:
	return (Vector3(cs[0]) + Vector3(cs[1])) * 0.5


# Standing means the long axis is parallel to gravity
func is_standing(cs: Array[Vector3i], g: Vector3i) -> bool:
	return absf(Vector3(cs[1] - cs[0]).dot(Vector3(g))) > 0.5


func bottom_cell(cs: Array[Vector3i], g: Vector3i) -> Vector3i:
	if Vector3(cs[0]).dot(Vector3(g)) > Vector3(cs[1]).dot(Vector3(g)):
		return cs[0]
	return cs[1]


# Standing needs one tile under it, lying needs a tile under both halves
func supported(cs: Array[Vector3i], g: Vector3i) -> bool:
	if is_standing(cs, g):
		return is_solid(bottom_cell(cs, g) + g)
	return is_solid(cs[0] + g) and is_solid(cs[1] + g)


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
func try_move(d: Vector3i, chained := false) -> void:
	var up := Vector3(-gravity)
	var axis := up.cross(Vector3(d))
	var pivot := roll_pivot(cells, gravity, d)
	var rolled := rotate_cells(cells, pivot, axis, PI / 2)

	if any_solid(rolled):
		# Blokiran zidom: zalepi se i odmah nastavi kotrljanje uz zid
		if allow_wall_climb and not chained and supported(cells, d):
			set_gravity(d)
			update_hud()
			try_move(forward, true)
		return

	# Silazak sa zida na pod: blok dodiruje obe ravni, pa se gravitacija
	# menja zajedno sa potezom (mora pre provere oslonca u staroj gravitaciji)
	if allow_wall_climb and gravity.y == 0 and d.y < 0 and supported(rolled, d):
		start_roll(pivot, axis, PI / 2, rolled, d, false)
		return

	if supported(rolled, gravity):
		start_roll(pivot, axis, PI / 2, rolled, gravity, false)
		return

	if allow_edge_wrap:
		var wrapped := rotate_cells(cells, pivot, axis, PI)
		if not any_solid(wrapped) and supported(wrapped, -d):
			start_roll(pivot, axis, PI, wrapped, -d, false)
			return

	# Nothing holds the block, roll over and fall in the current gravity
	start_roll(pivot, axis, PI / 2, rolled, gravity, true)
#func try_move(d: Vector3i) -> void:
	#var up := Vector3(-gravity)
	#var axis := up.cross(Vector3(d))
	#var pivot := roll_pivot(cells, gravity, d)
	#var rolled := rotate_cells(cells, pivot, axis, PI / 2)
#
	#if any_solid(rolled):
		## Blocked by a wall, stick to it if the wall is big enough
		#if allow_wall_climb and supported(cells, d):
			#set_gravity(d)
			#update_hud()
		#return
#
	#if supported(rolled, gravity):
		#start_roll(pivot, axis, PI / 2, rolled, gravity, false)
		#return
#
	#if allow_edge_wrap:
		#var wrapped := rotate_cells(cells, pivot, axis, PI)
		#if not any_solid(wrapped) and supported(wrapped, -d):
			#start_roll(pivot, axis, PI, wrapped, -d, false)
			#return
#
	## Nothing holds the block, roll over and fall in the current gravity
	#start_roll(pivot, axis, PI / 2, rolled, gravity, true)

#staro
func set_gravity(new_g: Vector3i) -> void:
	var old_up := Vector3(-gravity)
	var new_up := Vector3(-new_g)
	var ax := old_up.cross(new_up)
	if ax.length() > 0.1:
		var f := Basis(ax.normalized(), PI / 2) * Vector3(forward)
		forward = Vector3i(f.round())
	gravity = new_g
	
#novo
#func set_gravity(new_g: Vector3i) -> void:
	#var old_up := Vector3(-gravity)
	#var new_up := Vector3(-new_g)
	#var ax := old_up.cross(new_up)
	#if ax.length() > 0.1:
		#var f := Basis(ax.normalized(), PI / 2) * Vector3(forward)
		#if absf(f.dot(new_up)) > 0.9:
			#var old_f := Vector3(forward)
			#if absf(old_f.dot(new_up)) < 0.9:
				#f = old_f
			#else:
				#f = new_up.cross(Vector3.RIGHT)
				#if f.length_squared() < 0.01:
					#f = new_up.cross(Vector3.FORWARD)
		#forward = Vector3i(f.round())
	## Na zidu kamera uvek gleda odozgo (iznad bloka u svetskim koordinatama)
	#if new_g.y == 0:
		#forward = Vector3i(0, -1, 0)
	#gravity = new_g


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
	var cs: Array[Vector3i] = cells.duplicate()
	var steps := 0
	var landed := false
	while steps < MAX_FALL:
		if supported(cs, gravity):
			landed = true
			break
		var nxt: Array[Vector3i] = [cs[0] + gravity, cs[1] + gravity]
		if any_solid(nxt):
			break # wedged on an edge with only partial support, counts as lost
		cs = nxt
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
			check_win()
		else:
			reset_level()


func check_win() -> void:
	if not is_standing(cells, gravity):
		return
	var under := bottom_cell(cells, gravity) + gravity
	if tiles.get(under, -1) == Tile.GOAL:
		msg.text = "Pobeda!"
		anim = "win"
		get_tree().create_timer(1.2).timeout.connect(reset_level)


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

#staro
#func camera_target_transform() -> Transform3D:
	#var up := Vector3(-gravity)
	#var f := Vector3(forward)
	#var target := block.global_position
	#var pos := target - f * 7.0 + up * 6.0
	#return Transform3D(Basis.looking_at(target - pos, up), pos)

#novo
func camera_target_transform() -> Transform3D:
	var up := Vector3(-gravity)
	var f := Vector3(forward)
	var target := block.global_position
	var offset := up * 6.0 - f * 7.0
	var view_up := up
	# Zid, a "napred" pokazuje nagore: kamera bi bila ispod poda.
	# Umesto toga ostaje iznad, a ekranski "gore" je smer kretanja.
	if absf(up.y) < 0.5 and f.y > 0.5:
		offset = up * 7.0 + f * 6.0
		view_up = f
	var pos := target + offset
	return Transform3D(Basis.looking_at(target - pos, view_up), pos)

# ---------------------------------------------------------------- input

func _unhandled_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if key == null or not key.pressed or key.echo:
		return
	if key.keycode == KEY_R:
		reset_level()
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
		KEY_2:
			allow_edge_wrap = not allow_edge_wrap
	update_hud()


func update_hud() -> void:
	hud.text = "WASD / strelice - kotrljanje\nQ / E - okretanje kamere\nR - restart\n1 - lepljenje za zid: %s\n2 - prelazak preko ivice: %s\ngravitacija: %s" % [
		"ON" if allow_wall_climb else "OFF",
		"ON" if allow_edge_wrap else "OFF",
		str(gravity)]
