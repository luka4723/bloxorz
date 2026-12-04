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
# Leaning toward a wall that does not accept the block: it tips until it touches and comes back
const BUMP_TIME := 0.14             # duration for a tiny lean, bigger leans take longer
const BUMP_TIME_PER_RAD := 0.35     # extra time per radian of lean
const BUMP_MAX_ANGLE := PI / 4      # lean limit when nothing is touched earlier
const BUMP_OVER_ANGLE := 0.44       # limit when leaning over the top of a short wall (about 25 degrees)
const BUMP_MIN_LEAN := 0.14         # smaller leans are not worth showing (about 8 degrees), try another reaction
const SQUASH_AMOUNT := 0.15         # when there is no room to lean, the piece squashes this much against the wall
const BUMP_MARGIN := 0.02           # radians to stop before actually touching, about 1 degree
const BUMP_HIT := 0.35              # part of the time spent moving into the wall, the rest coming back
const FALL_STEP_TIME := 0.05
const MAX_FALL := 25
const VOID_FALL_TIME := 1.2   # how long a piece falls into the void before it is moved above the spawn
const VOID_ACCEL := 30.0      # fall acceleration in the void, cells per second squared
const VOID_MAX_SPEED := 25.0  # terminal speed, the fall keeps this speed through the respawn
const RESPAWN_HEIGHT := 30.0  # the block reappears this many cells above the spawn point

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

	# Falling into the void and back onto the spawn point
	var fall_speed := 0.0
	var fall_dir := Vector3.DOWN
	var landing := false # false while falling into the void, true while dropping onto the spawn
	var land_target := Vector3.ZERO
	var land_total := 0.0
	var land_from_rot := Quaternion.IDENTITY
	var land_to_rot := Quaternion.IDENTITY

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
# Fragile tiles broken since the last respawn, they come back when the block respawns
var broken: Array[Dictionary] = []

var cam: Camera3D
var sun: DirectionalLight3D
var sun_rest := Quaternion.IDENTITY # normal sun direction, the respawn turns the sun and eases it back
var sun_tween: Tween
var hud: Label
var msg: Label
var mat_active: StandardMaterial3D
var mat_idle: StandardMaterial3D
var base_plate_mesh: BoxMesh
var base_plate_mat: StandardMaterial3D
# Bridges are only animated after the first refresh, at level start they just appear in place
var bridges_ready := false


func _ready() -> void:
	build_visuals()
	build_level()
	compute_bridge_hinges()
	var p := add_piece(start_cells, start_gravity, pick_forward(Vector3i(1, 0, 0), start_gravity))
	set_active(p)
	refresh_world()
	bridges_ready = true
	cam.global_transform = camera_target_transform()


# ---------------------------------------------------------------- level

func build_level() -> void:
	for node in find_children("*", "GridMap"):
		var gm := node as GridMap
		var g := {
			"mode": MODE_TOGGLE,
			"on": false,
			"bridges": [], # [{ "cell", "key", "node", "home", "normal", "shown", "source", "order" }]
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
					# Bridges become separate nodes so each one can be animated,
					# the GridMap cell is only used to paint them in the editor.
					# Bridge faces are added and removed by update_bridges
					var lib := gm.mesh_library
					var mi := MeshInstance3D.new()
					mi.mesh = lib.get_item_mesh(ITEM_BRIDGE)
					add_child(mi)
					var home := Transform3D(ob, Vector3(c)) * lib.get_item_mesh_transform(ITEM_BRIDGE)
					mi.transform = home
					mi.visible = false
					gm.set_cell_item(c, GridMap.INVALID_CELL_ITEM)
					g["bridges"].append({ "cell": c, "key": k, "node": mi, "home": home, "normal": n, "shown": false })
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

	sun = DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-55, -35, 0)
	sun.shadow_enabled = true
	add_child(sun)
	sun_rest = sun.quaternion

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
	msg.position = Vector2(12, 190)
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
	var up := Vector3(-p.gravity)
	var axis := up.cross(Vector3(d))
	var pivot := roll_pivot(p.cells, p.gravity, d)
	var rolled := rotate_cells(p.cells, pivot, axis, PI / 2)

	if occupied_by_other(p, rolled):
		start_bump(p, pivot, axis, d)
		return

	if front_blocked(p.cells, d) or plate_between(rolled) or any_solid(rolled):
		# Blocked by a wall, stick to it if the wall is big enough
		if allow_wall_climb and supported(p.cells, d):
			set_gravity(p, d)
			on_landed(p)
		else:
			start_bump(p, pivot, axis, d)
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


# Reaction to a move that is refused. Only visual, the cells do not change.
# 1. If there is room, the piece tips toward d around its bottom edge until it touches
#    whatever blocks it, then comes back.
# 2. If the wall is right against it but lower than the piece, it leans over the top
#    edge of the wall instead (the bottom slides back a little).
# 3. If it cannot lean at all, it squashes against the wall and springs back.
func start_bump(p: Piece, pivot: Vector3, axis: Vector3, d: Vector3i) -> void:
	var a := axis.normalized()
	p.anim_t = 0.0
	p.anim_from = p.node.global_transform
	p.anim_axis = a

	var angle := touch_angle(p, pivot, a) - BUMP_MARGIN
	if angle < BUMP_MIN_LEAN:
		var over = lean_over_pivot(p, d)
		if over != null:
			var over_angle := minf(touch_angle(p, over, a) - BUMP_MARGIN, BUMP_OVER_ANGLE)
			if over_angle >= BUMP_MIN_LEAN:
				pivot = over
				angle = over_angle

	if angle >= BUMP_MIN_LEAN:
		p.anim = "bump"
		p.anim_dur = BUMP_TIME + BUMP_TIME_PER_RAD * angle
		p.anim_pivot = pivot
		p.anim_angle = angle
	else:
		# Squash toward d, the face touching the wall stays in place
		var dv := Vector3(d)
		var b := p.node.global_transform.basis
		var extent := absf(b.x.dot(dv)) * 0.48 + absf(b.y.dot(dv)) * (p.node.mesh as BoxMesh).size.y * 0.5 + absf(b.z.dot(dv)) * 0.48
		p.anim = "squash"
		p.anim_dur = BUMP_TIME + 0.06
		p.anim_pivot = p.node.global_position + dv * extent
		p.anim_axis = dv


# Top edge of a wall that touches the front of the piece lower than the piece itself,
# or null if there is no such wall. Used to lean over short walls.
func lean_over_pivot(p: Piece, d: Vector3i) -> Variant:
	var up := Vector3(-p.gravity)
	var front: Array[Vector3i] = []
	for c in p.cells:
		if not p.cells.has(c + d):
			front.append(c)
	front.sort_custom(func(x: Vector3i, y: Vector3i) -> bool: return Vector3(x).dot(up) < Vector3(y).dot(up))
	var top := -1
	for i in front.size():
		var c := front[i]
		var blocked := has_plate(c, d) or solid.has(c + d)
		for o in pieces:
			if o != p and o.cells.has(c + d):
				blocked = true
		if blocked:
			top = i
	# Needs a free part of the piece above the highest blocked one
	if top == -1 or top == front.size() - 1:
		return null
	if Vector3(front[top + 1] - front[top]).dot(up) <= 0.0:
		return null
	return Vector3(front[top]) + Vector3(d) * 0.5 + up * 0.5


# Largest angle the piece can tip around pivot before it touches a plate, a cube or another piece.
# Obstacles are boxes, the piece is a rotated box, they are tested exactly (separating axes),
# and the angle is found by bisection (tipping further only ever touches more).
func touch_angle(p: Piece, pivot: Vector3, axis: Vector3) -> float:
	var half: Vector3 = (p.node.mesh as BoxMesh).size * 0.5
	var shrink := Vector3(0.005, 0.005, 0.005)
	var boxes: Array[AABB] = []
	for k in faces:
		var f: Dictionary = faces[k]
		if f["item"] == ITEM_CUBE or f["item"] == ITEM_FRAGILE_CUBE:
			continue # cubes are added as whole boxes below
		if (Vector3(k) * 0.5).distance_to(pivot) > 3.0:
			continue
		# Plates count as thin slabs exactly on their face, the same way the game logic
		# sees them no matter from which side the plate was painted
		var cell: Vector3i = f["cell"]
		var n := Vector3(k - cell * 2)
		var size := Vector3(0.98, 0.98, 0.98) - n.abs() * 0.96
		boxes.append(AABB(Vector3(k) * 0.5 - size * 0.5, size))
	for c in solid:
		if Vector3(c).distance_to(pivot) <= 3.0:
			boxes.append(AABB(Vector3(c) - Vector3(0.5, 0.5, 0.5) + shrink, Vector3.ONE - shrink * 2.0))
	for o in pieces:
		if o == p:
			continue
		for c in o.cells:
			boxes.append(AABB(Vector3(c) - Vector3(0.48, 0.48, 0.48), Vector3(0.96, 0.96, 0.96)))

	var t0 := p.node.global_transform
	if not tipped_hits(t0, pivot, axis, BUMP_MAX_ANGLE, boxes, half):
		return BUMP_MAX_ANGLE
	var lo := 0.0
	var hi := BUMP_MAX_ANGLE
	for i in 10:
		var mid := (lo + hi) * 0.5
		if tipped_hits(t0, pivot, axis, mid, boxes, half):
			hi = mid
		else:
			lo = mid
	return lo


func tipped_hits(t0: Transform3D, pivot: Vector3, axis: Vector3, angle: float, boxes: Array[AABB], half: Vector3) -> bool:
	var t := t0.translated(-pivot).rotated(axis, angle).translated(pivot)
	for b in boxes:
		if box_overlaps_aabb(t, half, b):
			return true
	return false


# Separating axis test between a rotated box (transform t, half size half) and an AABB.
# Boxes that only touch do not count as overlapping.
func box_overlaps_aabb(t: Transform3D, half: Vector3, box: AABB) -> bool:
	var a_axes: Array[Vector3] = [t.basis.x.normalized(), t.basis.y.normalized(), t.basis.z.normalized()]
	var a_half: Array[float] = [half.x, half.y, half.z]
	var b_axes: Array[Vector3] = [Vector3.RIGHT, Vector3.UP, Vector3.BACK]
	var bh := box.size * 0.5
	var b_half: Array[float] = [bh.x, bh.y, bh.z]
	var offset := box.get_center() - t.origin
	var axes: Array[Vector3] = []
	axes.append_array(a_axes)
	axes.append_array(b_axes)
	for i in 3:
		for j in 3:
			var c := a_axes[i].cross(b_axes[j])
			if c.length_squared() > 0.000001:
				axes.append(c.normalized())
	for l in axes:
		var ra := 0.0
		var rb := 0.0
		for i in 3:
			ra += a_half[i] * absf(a_axes[i].dot(l))
			rb += b_half[i] * absf(b_axes[i].dot(l))
		if absf(offset.dot(l)) >= ra + rb:
			return false
	return true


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

	if not landed:
		# Into the void, animate_piece keeps it falling and then calls respawn
		p.anim = "void"
		p.anim_t = 0.0
		p.fall_speed = 0.0
		p.fall_dir = Vector3(p.gravity)
		p.landing = false
		return

	p.anim = "fall"
	p.anim_t = 0.0
	p.anim_from = p.node.global_transform
	p.anim_to_pos = cells_center(cs)
	p.anim_dur = maxf(steps, 1) * FALL_STEP_TIME
	p.after_anim = func() -> void:
		p.cells = cs
		p.anim = ""
		on_landed(p)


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
	var gm := f["grid"] as GridMap
	# Remember everything that is removed so respawn can put it back
	var removed := {}
	if f["item"] == ITEM_FRAGILE_CUBE:
		# Remove the whole cube, every face that still belongs to it
		for fk in faces:
			if faces[fk]["item"] == ITEM_FRAGILE_CUBE and faces[fk]["cell"] == c:
				removed[fk] = faces[fk]
	else:
		removed[k] = f
	broken.append({
		"grid": gm,
		"cell": c,
		"item": gm.get_cell_item(c),
		"ori": gm.get_cell_item_orientation(c),
		"faces": removed,
		"solid": solid.get(c),
	})
	for fk in removed:
		faces.erase(fk)
	solid.erase(c)
	gm.set_cell_item(c, GridMap.INVALID_CELL_ITEM)


func restore_broken_tiles() -> void:
	for t in broken:
		(t["grid"] as GridMap).set_cell_item(t["cell"], t["item"], t["ori"])
		for fk in t["faces"]:
			faces[fk] = t["faces"][fk]
		if t["solid"] != null:
			solid[t["cell"]] = t["solid"]
	broken.clear()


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
	var i := 0
	for b in g["bridges"]:
		# Logic changes right away, only the visuals are animated
		var k: Vector3i = b["key"]
		if shown:
			faces[k] = { "item": ITEM_BRIDGE, "grid": gm, "cell": b["cell"] }
		else:
			faces.erase(k)

		if not bridges_ready:
			b["shown"] = shown
			set_bridge_instant(b, shown, g["style"])
		elif b["shown"] != shown:
			b["shown"] = shown
			if g["style"] == "toggle":
				animate_slide_bridge(b, shown)
			else:
				# Small delay per tile so the bridge builds up one plate after another
				animate_bridge(b, shown, i * 0.06)
				i += 1


# Toggle bridges (groups without signal switches) slide out of the land they are attached to.
# Plates touching a static plate come out of it, the others come out of the neighbor plate
# one step closer to land (breadth first search), so the bridge extends from the land outward.
# Groups with signal switches are hold bridges and rise from below.
func compute_bridge_hinges() -> void:
	for gm in groups:
		var g: Dictionary = groups[gm]
		g["style"] = "toggle" if g["signals"].is_empty() else "hold"
		var bridges: Array = g["bridges"]
		var frontier: Array = []
		for b in bridges:
			b["order"] = -1
			for d in DIRS:
				if Vector3(d).dot(Vector3(b["normal"])) != 0.0:
					continue
				# Only static plates are in faces at this point, bridges are added later
				if faces.has(face_key(b["cell"] + d, b["normal"])):
					b["source"] = d
					b["order"] = 0
					frontier.append(b)
					break
		while not frontier.is_empty():
			var next: Array = []
			for b in frontier:
				for o in bridges:
					if o["order"] != -1 or o["normal"] != b["normal"]:
						continue
					var diff: Vector3i = b["cell"] - o["cell"]
					if absi(diff.x) + absi(diff.y) + absi(diff.z) == 1:
						o["source"] = diff
						o["order"] = b["order"] + 1
						next.append(o)
			frontier = next

		for b in bridges:
			if b["order"] == -1:
				# Not connected to land at all, slide in from any side
				b["order"] = 0
				b["source"] = pick_forward(Vector3i(1, 0, 0), b["normal"])


func set_bridge_instant(b: Dictionary, shown: bool, _style: String) -> void:
	var node: MeshInstance3D = b["node"]
	node.visible = shown
	node.transform = b["home"]


# Slides the plate out of the land (shown) or back into it (hidden).
# Every plate starts inside the land tile, plates further out travel further,
# so the whole bridge extends like a tongue. It moves slightly below the surface
# so it disappears under the land plate instead of flickering through it.
func animate_slide_bridge(b: Dictionary, shown: bool) -> void:
	var node: MeshInstance3D = b["node"]
	var home: Transform3D = b["home"]
	var steps: int = b["order"] + 1
	var inside := home.origin + Vector3(b["source"]) * steps + Vector3(b["normal"]) * 0.03
	var duration := 0.15 + 0.1 * steps

	if b.has("tween") and (b["tween"] as Tween).is_valid():
		(b["tween"] as Tween).kill()
	var tw := create_tween()
	b["tween"] = tw
	if shown:
		node.transform = home
		node.position = inside
		node.visible = true
		tw.tween_property(node, "position", home.origin, duration).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	else:
		tw.tween_property(node, "position", inside, duration).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_IN)
		tw.tween_callback(func() -> void:
			node.visible = false
			node.transform = home)


func animate_bridge(b: Dictionary, shown: bool, delay: float) -> void:
	var node: MeshInstance3D = b["node"]
	var home: Transform3D = b["home"]
	# Hidden position is one cell below the face, on the side away from the walkable surface
	var below := home.translated(Vector3(b["normal"]))
	var tiny := Vector3(0.1, 0.1, 0.1)

	# Stop an animation that is still running, e.g. when a switch is pressed twice quickly
	if b.has("tween") and (b["tween"] as Tween).is_valid():
		(b["tween"] as Tween).kill()

	var tw := create_tween()
	b["tween"] = tw
	# Parallel so position and scale move together, the delay is set on each step
	tw.set_parallel(true)
	if shown:
		# Start tiny and below the surface, practically invisible until it rises
		node.transform = below
		node.scale = tiny
		node.visible = true
		tw.tween_property(node, "position", home.origin, 0.35).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT).set_delay(delay)
		tw.tween_property(node, "scale", Vector3.ONE, 0.35).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT).set_delay(delay)
	else:
		tw.tween_property(node, "position", below.origin, 0.25).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN).set_delay(delay)
		tw.tween_property(node, "scale", tiny, 0.25).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN).set_delay(delay)
		tw.chain().tween_callback(func() -> void:
			node.visible = false
			node.transform = home)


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
	get_tree().create_timer(1.2).timeout.connect(restart)


# Falling into the void drops the full block back onto the spawn point from above.
# It is seamless: the falling piece and the camera are moved together by one rigid
# transform (rotation + translation) that turns the old gravity into the spawn gravity.
# Because both move the same way, the picture on screen does not change at all, even
# when the block was falling sideways or up, and the piece keeps its speed and pose.
# A lying block lands lying across the spawn plate if there is room for it.
# The level keeps its state (bridges and switches stay as they are), only broken
# fragile tiles come back, so the level can never become unwinnable.
func respawn(p: Piece) -> void:
	for o in pieces.duplicate():
		if o != p:
			remove_piece(o)
	restore_broken_tiles()

	# Rotation that turns the old gravity into the spawn gravity
	var g_old := Vector3(p.gravity)
	var g_new := Vector3(start_gravity)
	var r := Basis.IDENTITY
	if g_old.dot(g_new) < -0.5:
		r = Basis(Vector3(p.forward), PI)
	elif g_old.dot(g_new) < 0.5:
		r = Basis(g_old.cross(g_new).normalized(), PI / 2)

	var old_pos := p.node.global_position
	var b := r * p.node.global_transform.basis
	b = Basis(b.x.round(), b.y.round(), b.z.round())

	# Choose where it lands, keeping the pose it falls in when possible
	var spawn: Vector3i = start_cells[0] # the cell standing on the start plate
	var cells: Array[Vector3i] = start_cells.duplicate()
	var end_basis := b
	if p.is_small():
		# A small cube from a split becomes the full block again, standing
		var m := BoxMesh.new()
		m.size = Vector3(0.96, 1.96, 0.96)
		p.node.mesh = m
		end_basis = basis_for_cells(cells)
	elif absf(b.y.dot(g_new)) < 0.5:
		# Lying: put the other half on whichever side of the spawn has a plate under it
		var axis := Vector3i(b.y.round())
		var found := false
		for d in [axis, -axis]:
			var other: Vector3i = spawn + d
			if has_plate(other, start_gravity) and not solid.has(other):
				cells = [spawn, other]
				found = true
				break
		if not found:
			# No room to lie down, turn upright during the drop
			end_basis = basis_for_cells(cells)

	p.cells = cells
	p.gravity = start_gravity
	p.forward = Vector3i((r * Vector3(p.forward)).round())
	set_active(p)

	# Move piece and camera by the same rigid transform, so nothing changes on screen
	var target := cells_center(cells)
	var top := target - g_new * RESPAWN_HEIGHT
	p.node.global_transform = Transform3D(b, top)
	cam.global_transform = Transform3D(r * cam.global_transform.basis, r * (cam.global_position - old_pos) + top)
	# The sun turns with them so the lighting on screen does not jump either,
	# then it slowly returns to its normal direction during the drop
	sun.quaternion = (r * sun.basis).get_rotation_quaternion()
	if sun_tween != null and sun_tween.is_valid():
		sun_tween.kill()
	sun_tween = create_tween()
	sun_tween.tween_property(sun, "quaternion", sun_rest, 1.8).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)

	p.landing = true
	p.fall_dir = g_new
	p.land_target = target
	p.land_total = RESPAWN_HEIGHT
	p.land_from_rot = b.get_rotation_quaternion()
	p.land_to_rot = end_basis.get_rotation_quaternion()


# R key and winning reload the scene, which resets everything including bridges
func restart() -> void:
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
	# A piece removed earlier this frame (e.g. by a respawn) must not animate anymore
	if not pieces.has(p):
		return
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
	elif p.anim == "bump":
		p.anim_t = minf(p.anim_t + delta / p.anim_dur, 1.0)
		var angle := p.anim_angle * bump_profile(p.anim_t)
		p.node.global_transform = p.anim_from.translated(-p.anim_pivot).rotated(p.anim_axis, angle).translated(p.anim_pivot)
		if p.anim_t >= 1.0:
			p.node.global_transform = p.anim_from
			p.anim = ""
	elif p.anim == "squash":
		p.anim_t = minf(p.anim_t + delta / p.anim_dur, 1.0)
		var amount := bump_profile(p.anim_t)
		# Shorter along the push direction, a little wider across it
		var along := 1.0 - SQUASH_AMOUNT * amount
		var across := 1.0 + SQUASH_AMOUNT * 0.5 * amount
		var dv := p.anim_axis
		var sq := Basis(
			Vector3(across, 0, 0) + (along - across) * dv.x * dv,
			Vector3(0, across, 0) + (along - across) * dv.y * dv,
			Vector3(0, 0, across) + (along - across) * dv.z * dv)
		var anchor := p.anim_pivot
		p.node.global_transform = Transform3D(sq * p.anim_from.basis, anchor + sq * (p.anim_from.origin - anchor))
		if p.anim_t >= 1.0:
			p.node.global_transform = p.anim_from
			p.anim = ""
	elif p.anim == "void":
		p.fall_speed = minf(p.fall_speed + VOID_ACCEL * delta, VOID_MAX_SPEED)
		var step := p.fall_speed * delta
		if not p.landing:
			p.node.global_position += p.fall_dir * step
			p.anim_t += delta
			if p.anim_t >= VOID_FALL_TIME:
				respawn(p)
		else:
			var remaining := (p.land_target - p.node.global_position).dot(p.fall_dir)
			if step >= remaining:
				p.node.global_transform = Transform3D(Basis(p.land_to_rot), p.land_target)
				p.anim = ""
				p.landing = false
				on_landed(p)
			else:
				var pos := p.node.global_position + p.fall_dir * step
				var w := clampf(1.0 - (remaining - step) / p.land_total, 0.0, 1.0)
				p.node.global_transform = Transform3D(Basis(p.land_from_rot.slerp(p.land_to_rot, w)), pos)


# 0 -> 1 -> 0: speeds up toward the wall, touches it at the peak and springs straight back
func bump_profile(t: float) -> float:
	if t < BUMP_HIT:
		var u := t / BUMP_HIT
		return u * u
	var v := (t - BUMP_HIT) / (1.0 - BUMP_HIT)
	return (1.0 - v) * (1.0 - v)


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
	if is_busy():
		return

	if key.keycode == KEY_SPACE and pieces.size() > 1:
		var i := pieces.find(active)
		set_active(pieces[(i + 1) % pieces.size()])
		return

	var up := Vector3(-active.gravity)
	var f := Vector3(active.forward)
	var right := f.cross(up)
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
		KEY_2:
			allow_edge_wrap = not allow_edge_wrap
	update_hud()


func update_hud() -> void:
	if hud == null or active == null:
		return
	var piece_info := ""
	if pieces.size() > 1:
		piece_info = "\nSpace - promena kocke (%d/%d)" % [pieces.find(active) + 1, pieces.size()]
	hud.text = "WASD / strelice - kotrljanje\nQ / E - okretanje kamere\nR - restart%s\n1 - lepljenje za zid: %s\n2 - prelazak preko ivice: %s\ngravitacija: %s" % [
		piece_info,
		"ON" if allow_wall_climb else "OFF",
		"ON" if allow_edge_wrap else "OFF",
		str(active.gravity)]
