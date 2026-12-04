extends Node3D

# Rolling block prototype with switchable gravity, switches, bridges and splitting.
#
# Level: every GridMap under this node is read. Static tiles usually go in "Level".
# Linking: switches, bridges and split tiles are linked by being painted in the
# same GridMap (a link group, see scripts/link_group.gd). All soft and heavy switches
# of a group control all bridges of that group, signal switches hold them while a
# small cube rests on them, and a split switch sends the halves to the Split A and
# Split B tiles of its group. Every GridMap uses centered cells and sits at
# (-0.5, -0.5, -0.5), so cell c is centered at c and matches the editor grid.
# Duplicate an existing group (Ctrl+D) to keep that offset.
#
# Grid convention: pieces occupy unit cells (cell c is the cube centered at c).
# Tiles are thin plates lying on the faces between cells, so only the surfaces
# a designer places are walkable. A face is keyed by its doubled center
# 2 * c + n, where n is the unit normal pointing from cell c to the face.
# The same face seen from the neighbor cell gives the same key, so plates are two sided.
# A piece is either the full block (two cells) or a small cube after a split (one cell),
# and every piece has its own gravity.

const ROLL_TIME := 0.18
const FALL_STEP_TIME := 0.05
const MAX_FALL := 25

# Toggle the two sticking rules to compare how they feel
@export var allow_wall_climb := true # rolling into a wall sticks the block to it
@export var allow_edge_wrap := true  # rolling off an edge wraps onto the side face below

# Item ids in levels/tiles.tres (order of items in the MeshLibrary)
const ITEM_FLOOR := 0
const ITEM_GOAL := 1
const ITEM_START := 2
const ITEM_CUBE := 3
const ITEM_FRAGILE := 4
const ITEM_FRAGILE_CUBE := 5
const ITEM_SOFT := 6
const ITEM_HEAVY := 7
const ITEM_SIGNAL := 8
const ITEM_BRIDGE := 9
const ITEM_SPLIT := 10
const ITEM_TARGET_A := 11
const ITEM_TARGET_B := 12

# Same values as LinkGroup.Mode in scripts/link_group.gd
const MODE_TOGGLE := 0
const MODE_ON := 1
const MODE_OFF := 2

const DIRS: Array[Vector3i] = [
	Vector3i(1, 0, 0), Vector3i(-1, 0, 0),
	Vector3i(0, 1, 0), Vector3i(0, -1, 0),
	Vector3i(0, 0, 1), Vector3i(0, 0, -1)]


class Piece:
	var cells: Array[Vector3i] = []
	var gravity := Vector3i(0, -1, 0)
	var forward := Vector3i(-1, 0, 0) # camera forward, always perpendicular to gravity
	var node: MeshInstance3D

	# Animation state ("" means idle)
	var anim := ""
	var anim_t := 0.0
	var anim_dur := 0.0
	var anim_from: Transform3D
	var anim_pivot := Vector3.ZERO
	var anim_axis := Vector3.UP
	var anim_angle := 0.0
	var anim_to_pos := Vector3.ZERO
	var after_anim: Callable

	func is_small() -> bool:
		return cells.size() == 1


# face key -> { "item": int, "grid": GridMap, "cell": Vector3i }
var faces := {}
# cell -> { "item": int, "grid": GridMap } for cubes, pieces can never enter these cells
var solid := {}
# GridMap -> { "mode", "on", "bridges", "signals", "targets" }
var groups := {}

var start_cells: Array[Vector3i] = [Vector3i(1, 1, 2), Vector3i(1, 2, 2)]
var start_gravity := Vector3i(0, -1, 0)

var pieces: Array[Piece] = []
var active: Piece
var game_over := false

var cam: Camera3D
var hud: Label
var msg: Label
var mat_active: StandardMaterial3D
var mat_idle: StandardMaterial3D
var base_plate_mesh: BoxMesh
var base_plate_mat: StandardMaterial3D

# Every action since the game started, as world directions, so a session can be replayed exactly.
# Static so it survives the scene reload on restart.
static var history: Array[String] = []
const HUD_HISTORY := 20 # how many of the last actions the HUD shows

# Snapshots taken before every move, Ctrl+Z reloads the scene and applies the last one.
# Static so undo also works after falling, which reloads the scene.
static var undo_stack: Array[Dictionary] = []
static var pending_restore := {}
# Face keys of fragile tiles broken so far, needed to rebuild the level on undo
var broken: Array[Vector3i] = []


func _ready() -> void:
	build_visuals()
	build_level()
	if pending_restore.is_empty():
		var p := add_piece(start_cells, start_gravity, pick_forward(Vector3i(1, 0, 0), start_gravity))
		set_active(p)
	else:
		apply_snapshot(pending_restore)
		pending_restore = {}
	refresh_world()
	cam.global_transform = camera_target_transform()


# ---------------------------------------------------------------- level

func build_level() -> void:
	for node in find_children("*", "GridMap"):
		var gm := node as GridMap
		var g := {
			"mode": MODE_TOGGLE,
			"on": false,
			"bridges": [], # [{ "cell", "ori", "key" }]
			"signals": [], # face keys
			"targets": {}, # "A" / "B" -> [cell, normal]
		}
		# Settings exported by scripts/link_group.gd, plain GridMaps use the defaults
		var mode = gm.get("mode")
		if mode != null:
			g["mode"] = mode
		var start_active = gm.get("bridges_start_active")
		if start_active != null:
			g["on"] = start_active
		groups[gm] = g

		for c in gm.get_used_cells():
			var item := gm.get_cell_item(c)
			var ori := gm.get_cell_item_orientation(c)
			var ob := gm.get_basis_with_orthogonal_index(ori)
			# Plates lie on the bottom face of their cell, the orientation moves them to another face
			var n := Vector3i((ob * Vector3.DOWN).round())
			var k := face_key(c, n)
			match item:
				ITEM_CUBE, ITEM_FRAGILE_CUBE:
					# A cube fills its cell and all six of its faces are walkable
					solid[c] = { "item": item, "grid": gm }
					for d in DIRS:
						var dk := face_key(c, d)
						if not faces.has(dk):
							faces[dk] = { "item": item, "grid": gm, "cell": c }
				ITEM_BRIDGE:
					# Bridge faces are added and removed by update_bridges
					g["bridges"].append({ "cell": c, "ori": ori, "key": k })
				_:
					# A plate overrides a cube face it lies on (so a goal plate on a cube works)
					faces[k] = { "item": item, "grid": gm, "cell": c }
					match item:
						ITEM_START:
							# The block starts standing on the start plate, gravity points into the plate
							start_cells = [c, c - n]
							start_gravity = n
						ITEM_SIGNAL:
							g["signals"].append(k)
						ITEM_TARGET_A:
							g["targets"]["A"] = [c, n]
						ITEM_TARGET_B:
							g["targets"]["B"] = [c, n]
					if item in [ITEM_SOFT, ITEM_HEAVY, ITEM_SIGNAL, ITEM_SPLIT]:
						add_base_plate(c, ob)


# Switch meshes are only symbols, this draws a normal plate under them at runtime
func add_base_plate(c: Vector3i, ob: Basis) -> void:
	var mi := MeshInstance3D.new()
	mi.mesh = base_plate_mesh
	mi.material_override = base_plate_mat
	mi.transform = Transform3D(ob, Vector3(c)) * Transform3D(Basis.IDENTITY, Vector3(0, -0.6, 0))
	add_child(mi)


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

	mat_active = make_mat(Color(0.95, 0.6, 0.15))
	mat_idle = make_mat(Color(0.6, 0.4, 0.15))
	base_plate_mesh = BoxMesh.new()
	base_plate_mesh.size = Vector3(0.98, 0.2, 0.98)
	base_plate_mat = make_mat(Color(0.5, 0.53, 0.59))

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


# ---------------------------------------------------------------- pieces

func add_piece(cs: Array[Vector3i], g: Vector3i, f: Vector3i) -> Piece:
	var p := Piece.new()
	p.cells = cs.duplicate()
	p.gravity = g
	p.forward = f
	p.node = MeshInstance3D.new()
	var m := BoxMesh.new()
	# Slightly smaller than the cells, plates and cubes end exactly at the cell faces
	m.size = Vector3(0.96, 0.96, 0.96) if p.is_small() else Vector3(0.96, 1.96, 0.96)
	p.node.mesh = m
	p.node.material_override = mat_idle
	add_child(p.node)
	p.node.global_transform = Transform3D(basis_for_cells(p.cells), cells_center(p.cells))
	pieces.append(p)
	return p


func remove_piece(p: Piece) -> void:
	pieces.erase(p)
	p.node.queue_free()


func set_active(p: Piece) -> void:
	if active != null and is_instance_valid(active.node):
		active.node.material_override = mat_idle
	active = p
	p.node.material_override = mat_active
	update_hud()


# Model rotation whose local Y (the long axis of the mesh) matches the cells
func basis_for_cells(cs: Array[Vector3i]) -> Basis:
	if cs.size() < 2:
		return Basis.IDENTITY
	var axis := Vector3(cs[1] - cs[0])
	if absf(axis.dot(Vector3.UP)) > 0.5:
		return Basis.IDENTITY
	return Basis(Vector3.UP.cross(axis).normalized(), PI / 2)


# Keeps the preferred forward if it is perpendicular to gravity, otherwise picks one that is
func pick_forward(preferred: Vector3i, g: Vector3i) -> Vector3i:
	if Vector3(preferred).dot(Vector3(g)) == 0.0:
		return preferred
	for d in DIRS:
		if Vector3(d).dot(Vector3(g)) == 0.0:
			return d
	return preferred


# ---------------------------------------------------------------- grid helpers

func face_key(c: Vector3i, n: Vector3i) -> Vector3i:
	return c * 2 + n


func has_plate(c: Vector3i, n: Vector3i) -> bool:
	return faces.has(face_key(c, n))


func item_at(k: Vector3i) -> int:
	if faces.has(k):
		return faces[k]["item"]
	return -1


# Is there a plate between the two cells of the full block (they are always neighbors)
func plate_between(cs: Array[Vector3i]) -> bool:
	return cs.size() == 2 and faces.has(cs[0] + cs[1])


func any_solid(cs: Array[Vector3i]) -> bool:
	for c in cs:
		if solid.has(c):
			return true
	return false


# Would cells cs overlap any piece other than p
func occupied_by_other(p: Piece, cs: Array[Vector3i]) -> bool:
	for o in pieces:
		if o == p:
			continue
		for c in cs:
			if o.cells.has(c):
				return true
	return false


# Is there a plate right in front of the piece in direction d
func front_blocked(cs: Array[Vector3i], d: Vector3i) -> bool:
	for c in cs:
		if not cs.has(c + d) and has_plate(c, d):
			return true
	return false


func cells_center(cs: Array[Vector3i]) -> Vector3:
	var sum := Vector3.ZERO
	for c in cs:
		sum += Vector3(c)
	return sum / cs.size()


# Standing means the full block's long axis is parallel to gravity
func is_standing(cs: Array[Vector3i], g: Vector3i) -> bool:
	return cs.size() == 2 and absf(Vector3(cs[1] - cs[0]).dot(Vector3(g))) > 0.5


func bottom_cell(cs: Array[Vector3i], g: Vector3i) -> Vector3i:
	if cs.size() == 2 and Vector3(cs[1]).dot(Vector3(g)) > Vector3(cs[0]).dot(Vector3(g)):
		return cs[1]
	return cs[0]


# Small cubes and standing blocks need one plate under them, lying blocks need a plate under both halves
func supported(cs: Array[Vector3i], g: Vector3i) -> bool:
	if cs.size() == 1 or is_standing(cs, g):
		return has_plate(bottom_cell(cs, g), g)
	return has_plate(cs[0], g) and has_plate(cs[1], g)


# At least one cell has a plate under it
func partly_supported(cs: Array[Vector3i], g: Vector3i) -> bool:
	for c in cs:
		if has_plate(c, g):
			return true
	return false


# Faces the piece is resting on
func resting_faces(p: Piece) -> Array[Vector3i]:
	var keys: Array[Vector3i] = []
	if p.is_small() or is_standing(p.cells, p.gravity):
		keys.append(face_key(bottom_cell(p.cells, p.gravity), p.gravity))
	else:
		for c in p.cells:
			keys.append(face_key(c, p.gravity))
	var out: Array[Vector3i] = []
	for k in keys:
		if faces.has(k):
			out.append(k)
	return out


# The piece's bottom edge on the side it is rolling toward
func roll_pivot(cs: Array[Vector3i], g: Vector3i, d: Vector3i) -> Vector3:
	var span := Vector3.ZERO
	if cs.size() == 2:
		span = Vector3(cs[1] - cs[0])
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
func try_move(p: Piece, d: Vector3i) -> void:
	log_action(dir_name(d))
	var up := Vector3(-p.gravity)
	var axis := up.cross(Vector3(d))
	var pivot := roll_pivot(p.cells, p.gravity, d)
	var rolled := rotate_cells(p.cells, pivot, axis, PI / 2)

	if occupied_by_other(p, rolled):
		return

	if front_blocked(p.cells, d) or plate_between(rolled) or any_solid(rolled):
		# Blocked by a wall, stick to it if the wall is big enough
		if allow_wall_climb and supported(p.cells, d):
			set_gravity(p, d)
			on_landed(p)
		return

	if supported(rolled, p.gravity):
		start_roll(p, pivot, axis, PI / 2, rolled, p.gravity, false)
		return

	# Wrapping over the edge only works if nothing is under the rolled position,
	# otherwise the piece would swing through that plate
	if allow_edge_wrap and not partly_supported(rolled, p.gravity):
		var wrapped := rotate_cells(p.cells, pivot, axis, PI)
		if not plate_between(wrapped) and not any_solid(wrapped) and not occupied_by_other(p, wrapped) and supported(wrapped, -d):
			start_roll(p, pivot, axis, PI, wrapped, -d, false)
			return

	# Nothing holds the piece, roll over and fall in the current gravity
	start_roll(p, pivot, axis, PI / 2, rolled, p.gravity, true)


# Rotates the piece's forward by the same 90 degree turn that gravity makes
func set_gravity(p: Piece, new_g: Vector3i) -> void:
	var old_up := Vector3(-p.gravity)
	var new_up := Vector3(-new_g)
	var ax := old_up.cross(new_up)
	if ax.length() > 0.1:
		var f := Basis(ax.normalized(), PI / 2) * Vector3(p.forward)
		p.forward = Vector3i(f.round())
	p.gravity = new_g


func start_roll(p: Piece, pivot: Vector3, axis: Vector3, angle: float, new_cells: Array[Vector3i], new_g: Vector3i, then_fall: bool) -> void:
	p.anim = "roll"
	p.anim_t = 0.0
	p.anim_dur = ROLL_TIME * angle / (PI / 2)
	p.anim_from = p.node.global_transform
	p.anim_pivot = pivot
	p.anim_axis = axis.normalized()
	p.anim_angle = angle
	# Logic state changes right away, the animation only catches up visually
	p.cells = new_cells
	set_gravity(p, new_g)
	p.after_anim = func() -> void:
		if then_fall:
			start_fall(p)
		else:
			p.anim = ""
			on_landed(p)


func start_fall(p: Piece) -> void:
	# A lying block hanging half over a ledge first tips over it, then falls
	if p.cells.size() == 2 and not supported(p.cells, p.gravity) and partly_supported(p.cells, p.gravity) and not is_standing(p.cells, p.gravity):
		var c: Vector3i = p.cells[0] if has_plate(p.cells[0], p.gravity) else p.cells[1]
		var e := p.cells[0] + p.cells[1] - c - c # from the supported half to the hanging one
		var pivot := Vector3(c) + Vector3(e) * 0.5 + Vector3(p.gravity) * 0.5
		var axis := Vector3(-p.gravity).cross(Vector3(e))
		var tipped := rotate_cells(p.cells, pivot, axis, PI / 2)
		if not plate_between(tipped) and not any_solid(tipped) and not occupied_by_other(p, tipped):
			start_roll(p, pivot, axis, PI / 2, tipped, p.gravity, true)
			return

	var cs: Array[Vector3i] = p.cells.duplicate()
	var steps := 0
	var landed := false
	while steps < MAX_FALL:
		if supported(cs, p.gravity):
			landed = true
			break
		if partly_supported(cs, p.gravity):
			break # wedged on an edge with only partial support, counts as lost
		var next: Array[Vector3i] = []
		for c in cs:
			next.append(c + p.gravity)
		cs = next
		steps += 1

	p.anim = "fall"
	p.anim_t = 0.0
	p.anim_from = p.node.global_transform
	if landed:
		p.anim_to_pos = cells_center(cs)
		p.anim_dur = maxf(steps, 1) * FALL_STEP_TIME
	else:
		p.anim_to_pos = p.anim_from.origin + Vector3(p.gravity) * 15.0
		p.anim_dur = 0.8
	p.after_anim = func() -> void:
		if landed:
			p.cells = cs
			p.anim = ""
			on_landed(p)
		else:
			lose()


# Called whenever a piece comes to rest on new faces (after a roll, a fall or sticking to a wall)
func on_landed(p: Piece) -> void:
	var full_standing := not p.is_small() and is_standing(p.cells, p.gravity)
	if full_standing:
		var k := face_key(bottom_cell(p.cells, p.gravity), p.gravity)
		var item := item_at(k)
		if item == ITEM_FRAGILE or item == ITEM_FRAGILE_CUBE:
			# Fragile tiles only break under the full block standing upright
			break_face(k)
			start_fall(p)
			return
		if item == ITEM_GOAL:
			win()
			return
		if item == ITEM_SPLIT and split(p, faces[k]["grid"]):
			refresh_world()
			return

	for k in resting_faces(p):
		var item := item_at(k)
		if item == ITEM_SOFT or (item == ITEM_HEAVY and full_standing):
			press(groups[faces[k]["grid"]])

	try_merge(p)
	refresh_world()


func press(g: Dictionary) -> void:
	match g["mode"]:
		MODE_ON:
			g["on"] = true
		MODE_OFF:
			g["on"] = false
		_:
			g["on"] = not g["on"]


func break_face(k: Vector3i) -> void:
	var f: Dictionary = faces[k]
	var c: Vector3i = f["cell"]
	if f["item"] == ITEM_FRAGILE_CUBE:
		# Remove the whole cube, every face that still belongs to it
		var to_remove: Array[Vector3i] = []
		for fk in faces:
			if faces[fk]["item"] == ITEM_FRAGILE_CUBE and faces[fk]["cell"] == c:
				to_remove.append(fk)
		for fk in to_remove:
			faces.erase(fk)
		solid.erase(c)
	else:
		faces.erase(k)
	(f["grid"] as GridMap).set_cell_item(c, GridMap.INVALID_CELL_ITEM)
	broken.append(k)


# Replaces the full block with two small cubes standing on the group's Split A and Split B tiles
func split(p: Piece, gm: GridMap) -> bool:
	var targets: Dictionary = groups[gm]["targets"]
	if not targets.has("A") or not targets.has("B"):
		return false
	var forward := p.forward
	remove_piece(p)
	var cells_a: Array[Vector3i] = [targets["A"][0]]
	var cells_b: Array[Vector3i] = [targets["B"][0]]
	var a := add_piece(cells_a, targets["A"][1], pick_forward(forward, targets["A"][1]))
	add_piece(cells_b, targets["B"][1], pick_forward(forward, targets["B"][1]))
	set_active(a)
	return true


# Two small cubes next to each other on the same surface join back into the full block
func try_merge(p: Piece) -> void:
	if not p.is_small():
		return
	for o in pieces:
		if o == p or not o.is_small() or o.gravity != p.gravity:
			continue
		var d := o.cells[0] - p.cells[0]
		if absi(d.x) + absi(d.y) + absi(d.z) == 1 and Vector3(d).dot(Vector3(p.gravity)) == 0.0:
			var cs: Array[Vector3i] = [p.cells[0], o.cells[0]]
			var g := p.gravity
			var f := p.forward
			remove_piece(o)
			remove_piece(p)
			set_active(add_piece(cs, g, f))
			return


# A signal switch is held while a small cube rests on it
func signal_held(g: Dictionary) -> bool:
	for p in pieces:
		if p.is_small() and g["signals"].has(face_key(p.cells[0], p.gravity)):
			return true
	return false


func update_bridges(gm: GridMap, g: Dictionary) -> void:
	# Signals flip the group's state while they are held
	var shown: bool = g["on"] != signal_held(g)
	for b in g["bridges"]:
		var k: Vector3i = b["key"]
		if shown:
			faces[k] = { "item": ITEM_BRIDGE, "grid": gm, "cell": b["cell"] }
			gm.set_cell_item(b["cell"], ITEM_BRIDGE, b["ori"])
		else:
			faces.erase(k)
			gm.set_cell_item(b["cell"], GridMap.INVALID_CELL_ITEM)


# Brings bridges up to date and drops every idle piece that lost its support
func refresh_world() -> void:
	for gm in groups:
		update_bridges(gm, groups[gm])
	for p in pieces.duplicate():
		if p.anim == "" and not supported(p.cells, p.gravity):
			start_fall(p)
	update_hud()


func win() -> void:
	game_over = true
	msg.text = "Pobeda!"
	get_tree().create_timer(1.2).timeout.connect(restart.bind("R-cilj"))


func lose() -> void:
	game_over = true
	restart.call_deferred("R-pad")


# Reloading the scene restores broken tiles, bridges and pieces
func restart(reason := "R") -> void:
	if not history.is_empty():
		log_action(reason)
	get_tree().reload_current_scene()


# ---------------------------------------------------------------- undo

# Everything a move can change: pieces, broken tiles and bridge states
func take_snapshot() -> Dictionary:
	var ps := []
	for p in pieces:
		ps.append({ "cells": p.cells.duplicate(), "gravity": p.gravity, "forward": p.forward })
	var on := {}
	for gm in groups:
		on[gm.name] = groups[gm]["on"]
	return { "pieces": ps, "active": pieces.find(active), "broken": broken.duplicate(), "on": on }


# Called on a freshly loaded scene, before refresh_world
func apply_snapshot(s: Dictionary) -> void:
	for k in s["broken"]:
		if faces.has(k):
			break_face(k)
	for gm in groups:
		if s["on"].has(gm.name):
			groups[gm]["on"] = s["on"][gm.name]
	for d in s["pieces"]:
		var cs: Array[Vector3i] = []
		cs.assign(d["cells"])
		add_piece(cs, d["gravity"], d["forward"])
	set_active(pieces[clampi(s["active"], 0, pieces.size() - 1)])


func undo() -> void:
	if undo_stack.is_empty():
		return
	log_action("undo")
	pending_restore = undo_stack.pop_back()
	get_tree().reload_current_scene()


func is_busy() -> bool:
	if game_over:
		return true
	for p in pieces:
		if p.anim != "":
			return true
	return false


# ---------------------------------------------------------------- frame loop

func _process(delta: float) -> void:
	for p in pieces.duplicate():
		animate_piece(p, delta)

	if active != null:
		var k := 1.0 - exp(-6.0 * delta)
		cam.global_transform = cam.global_transform.interpolate_with(camera_target_transform(), k)


func animate_piece(p: Piece, delta: float) -> void:
	if p.anim == "roll":
		p.anim_t = minf(p.anim_t + delta / p.anim_dur, 1.0)
		var e := ease_in_out(p.anim_t)
		p.node.global_transform = p.anim_from.translated(-p.anim_pivot).rotated(p.anim_axis, p.anim_angle * e).translated(p.anim_pivot)
		if p.anim_t >= 1.0:
			snap_piece(p)
			p.after_anim.call()
	elif p.anim == "fall":
		p.anim_t = minf(p.anim_t + delta / p.anim_dur, 1.0)
		p.node.global_position = p.anim_from.origin.lerp(p.anim_to_pos, p.anim_t * p.anim_t)
		if p.anim_t >= 1.0:
			p.after_anim.call()


func ease_in_out(t: float) -> float:
	return t * t * (3.0 - 2.0 * t)


# Removes float drift after a rotation
func snap_piece(p: Piece) -> void:
	var b := p.node.global_transform.basis
	p.node.global_transform = Transform3D(Basis(b.x.round(), b.y.round(), b.z.round()), cells_center(p.cells))


func camera_target_transform() -> Transform3D:
	var up := Vector3(-active.gravity)
	var f := Vector3(active.forward)
	var target := active.node.global_position
	var pos := target - f * 7.0 + up * 6.0
	return Transform3D(Basis.looking_at(target - pos, up), pos)


# ---------------------------------------------------------------- input

func _unhandled_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if key == null or not key.pressed or key.echo:
		return
	if key.keycode == KEY_R:
		restart()
		return
	if key.keycode == KEY_C:
		DisplayServer.clipboard_set(state_text(-1))
		msg.text = "Stanje kopirano"
		get_tree().create_timer(1.5).timeout.connect(func() -> void:
			if msg.text == "Stanje kopirano":
				msg.text = "")
		return
	# Works during a fall too, so the move that dropped the block can be taken back
	if key.keycode == KEY_Z and key.ctrl_pressed:
		undo()
		return
	if is_busy():
		return

	if key.keycode == KEY_SPACE and pieces.size() > 1:
		var i := pieces.find(active)
		set_active(pieces[(i + 1) % pieces.size()])
		log_action("kocka:%d" % (pieces.find(active) + 1))
		return

	var up := Vector3(-active.gravity)
	var f := Vector3(active.forward)
	var right := f.cross(up)
	var before := take_snapshot()
	match key.keycode:
		KEY_W, KEY_UP:
			try_move(active, Vector3i(f.round()))
		KEY_S, KEY_DOWN:
			try_move(active, Vector3i((-f).round()))
		KEY_D, KEY_RIGHT:
			try_move(active, Vector3i(right.round()))
		KEY_A, KEY_LEFT:
			try_move(active, Vector3i((-right).round()))
		KEY_Q:
			active.forward = Vector3i((Basis(up, PI / 2) * f).round())
		KEY_E:
			active.forward = Vector3i((Basis(up, -PI / 2) * f).round())
		KEY_1:
			allow_wall_climb = not allow_wall_climb
			log_action("zid:" + on_off(allow_wall_climb))
		KEY_2:
			allow_edge_wrap = not allow_edge_wrap
			log_action("ivica:" + on_off(allow_edge_wrap))
	# Only moves that changed something are undoable, a move against a wall is not
	if key.keycode not in [KEY_Q, KEY_E] and (is_busy() or take_snapshot() != before):
		undo_stack.append(before)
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


func item_name(item: int) -> String:
	match item:
		-1: return "prazno"
		ITEM_GOAL: return "cilj"
		ITEM_FRAGILE, ITEM_FRAGILE_CUBE: return "krhka"
		ITEM_SOFT: return "meki prekidac"
		ITEM_HEAVY: return "teski prekidac"
		ITEM_SIGNAL: return "signal"
		ITEM_BRIDGE: return "most"
		ITEM_SPLIT: return "razdvajanje"
	return "plocica"


# Full logic state of the active piece. The history alone replays the session exactly,
# the rest is a snapshot of where it ended. last_n < 0 means the whole history.
func state_text(last_n: int) -> String:
	var p := active
	var shape := "kocka" if p.is_small() else ("stoji" if is_standing(p.cells, p.gravity) else "lezi")
	var cs := []
	var under := []
	for c in p.cells:
		cs.append(cell_str(c))
		under.append(item_name(item_at(face_key(c, p.gravity))))
	var shown := history if last_n < 0 or history.size() <= last_n else history.slice(history.size() - last_n)
	var prefix := "" if shown.size() == history.size() else "... "
	return "blok: %s, %s\nispod: %s\ngravitacija: %s, kamera napred: %s\nanimacija: %s\npotezi (%d): %s%s" % [
		" ".join(cs), shape,
		" / ".join(under),
		dir_name(p.gravity), dir_name(p.forward),
		p.anim if p.anim != "" else "-",
		history.size(), prefix, " ".join(shown)]


func update_hud() -> void:
	if hud == null or active == null:
		return
	var piece_info := ""
	if pieces.size() > 1:
		piece_info = "\nSpace - promena kocke (%d/%d)" % [pieces.find(active) + 1, pieces.size()]
	hud.text = "WASD / strelice - kotrljanje\nQ / E - okretanje kamere\nR - restart, Ctrl+Z - korak nazad, C - kopiraj stanje%s\n1 - lepljenje za zid: %s\n2 - prelazak preko ivice: %s\n\n%s" % [
		piece_info,
		on_off(allow_wall_climb),
		on_off(allow_edge_wrap),
		state_text(HUD_HISTORY)]
