class_name World
extends Node3D

# Everything the level knows: which faces have plates, which cells are solid,
# and the link groups with their switches, bridges and split targets.
# Every GridMap under this node is read when the level starts. Keep this node at the origin.
#
# Linking: switches, bridges and split tiles are linked by being painted in the
# same GridMap (a link group, see scripts/link_group.gd). All soft and heavy switches
# of a group control all bridges of that group, signal switches hold them while a
# small cube rests on them, and a split switch sends the halves to the Split A and
# Split B tiles of its group. Every GridMap uses centered cells and sits at
# (-0.5, -0.5, -0.5), so cell c is centered at c and matches the editor grid.
# Duplicate an existing group (Ctrl+D) to keep that offset.
#
# Tiles are thin plates lying on the faces between cells, so only the surfaces
# a designer places are walkable (see GridMath.face_key).

# Switch meshes are only symbols, a normal plate is drawn under them with these
@export var base_plate_mesh: Mesh
@export var base_plate_material: Material

# face key -> { "item": int, "grid": GridMap, "cell": Vector3i }
var faces := {}
# cell -> { "item": int, "grid": GridMap } for cubes, pieces can never enter these cells
var solid := {}
# GridMap -> { "mode", "on", "bridges", "signals", "targets" }
var groups := {}
# Face keys of the fragile tiles broken so far, in order
var broken: Array[Vector3i] = []

var start_cells: Array[Vector3i] = [Vector3i(1, 1, 2), Vector3i(1, 2, 2)]
var start_gravity := Vector3i(0, -1, 0)


func _ready() -> void:
	for node in find_children("*", "GridMap"):
		_read_grid(node as GridMap)


func _read_grid(gm: GridMap) -> void:
	var g := {
		"mode": LinkGroup.Mode.TOGGLE,
		"on": false,
		"bridges": [], # [{ "cell", "ori", "key" }]
		"signals": [], # face keys
		"targets": {}, # "A" / "B" -> [cell, normal]
	}
	# Plain GridMaps use the defaults, link groups have their own settings
	var link := gm as LinkGroup
	if link != null:
		g["mode"] = link.mode
		g["on"] = link.bridges_start_active
	groups[gm] = g

	for c in gm.get_used_cells():
		var item := gm.get_cell_item(c)
		var ori := gm.get_cell_item_orientation(c)
		var ob := gm.get_basis_with_orthogonal_index(ori)
		# Plates lie on the bottom face of their cell, the orientation moves them to another face
		var n := Vector3i((ob * Vector3.DOWN).round())
		var k := GridMath.face_key(c, n)
		match item:
			Tiles.CUBE, Tiles.FRAGILE_CUBE:
				# A cube fills its cell and all six of its faces are walkable
				solid[c] = { "item": item, "grid": gm }
				for d in GridMath.DIRS:
					var dk := GridMath.face_key(c, d)
					if not faces.has(dk):
						faces[dk] = { "item": item, "grid": gm, "cell": c }
			Tiles.BRIDGE:
				# Bridge faces are added and removed by update_bridges
				g["bridges"].append({ "cell": c, "ori": ori, "key": k })
			_:
				# A plate overrides a cube face it lies on (so a goal plate on a cube works)
				faces[k] = { "item": item, "grid": gm, "cell": c }
				match item:
					Tiles.START:
						# The block starts standing on the start plate, gravity points into the plate
						start_cells = [c, c - n]
						start_gravity = n
					Tiles.SIGNAL:
						g["signals"].append(k)
					Tiles.TARGET_A:
						g["targets"]["A"] = [c, n]
					Tiles.TARGET_B:
						g["targets"]["B"] = [c, n]
				if item in [Tiles.SOFT, Tiles.HEAVY, Tiles.SIGNAL, Tiles.SPLIT]:
					_add_base_plate(c, ob)


func _add_base_plate(c: Vector3i, ob: Basis) -> void:
	var mi := MeshInstance3D.new()
	mi.mesh = base_plate_mesh
	mi.material_override = base_plate_material
	mi.transform = Transform3D(ob, Vector3(c)) * Transform3D(Basis.IDENTITY, Vector3(0, -0.6, 0))
	add_child(mi)


# ---------------------------------------------------------------- questions

func has_plate(c: Vector3i, n: Vector3i) -> bool:
	return faces.has(GridMath.face_key(c, n))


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


# Is there a plate right in front of the cells in direction d
func front_blocked(cs: Array[Vector3i], d: Vector3i) -> bool:
	for c in cs:
		if not cs.has(c + d) and has_plate(c, d):
			return true
	return false


# Small cubes and standing blocks need one plate under them, lying blocks need a plate under both halves
func supported(cs: Array[Vector3i], g: Vector3i) -> bool:
	if cs.size() == 1 or GridMath.is_standing(cs, g):
		return has_plate(GridMath.bottom_cell(cs, g), g)
	return has_plate(cs[0], g) and has_plate(cs[1], g)


# At least one cell has a plate under it
func partly_supported(cs: Array[Vector3i], g: Vector3i) -> bool:
	for c in cs:
		if has_plate(c, g):
			return true
	return false


# Faces that cells cs with gravity g are resting on
func resting_faces(cs: Array[Vector3i], g: Vector3i) -> Array[Vector3i]:
	var keys: Array[Vector3i] = []
	if cs.size() == 1 or GridMath.is_standing(cs, g):
		keys.append(GridMath.face_key(GridMath.bottom_cell(cs, g), g))
	else:
		for c in cs:
			keys.append(GridMath.face_key(c, g))
	var out: Array[Vector3i] = []
	for k in keys:
		if faces.has(k):
			out.append(k)
	return out


# Split A / Split B of the group the split switch at face k belongs to, "A" / "B" -> [cell, normal]
func split_targets(k: Vector3i) -> Dictionary:
	return groups[faces[k]["grid"]]["targets"]


# ---------------------------------------------------------------- changes

# A soft or heavy switch at face k was pressed
func press_switch(k: Vector3i) -> void:
	var g: Dictionary = groups[faces[k]["grid"]]
	match g["mode"]:
		LinkGroup.Mode.ON:
			g["on"] = true
		LinkGroup.Mode.OFF:
			g["on"] = false
		_:
			g["on"] = not g["on"]


func break_face(k: Vector3i) -> void:
	var f: Dictionary = faces[k]
	var c: Vector3i = f["cell"]
	if f["item"] == Tiles.FRAGILE_CUBE:
		# Remove the whole cube, every face that still belongs to it
		var to_remove: Array[Vector3i] = []
		for fk in faces:
			if faces[fk]["item"] == Tiles.FRAGILE_CUBE and faces[fk]["cell"] == c:
				to_remove.append(fk)
		for fk in to_remove:
			faces.erase(fk)
		solid.erase(c)
	else:
		faces.erase(k)
	(f["grid"] as GridMap).set_cell_item(c, GridMap.INVALID_CELL_ITEM)
	broken.append(k)


# Everything a move can change in the level: broken tiles and switch states.
# Groups are keyed by GridMap name so the state survives a scene reload.
func get_state() -> Dictionary:
	var on := {}
	for gm in groups:
		on[gm.name] = groups[gm]["on"]
	return { "broken": broken.duplicate(), "on": on }


# Applies get_state() to a freshly loaded level, before the bridges are updated
func set_state(s: Dictionary) -> void:
	for k in s["broken"]:
		if faces.has(k):
			break_face(k)
	for gm in groups:
		if s["on"].has(gm.name):
			groups[gm]["on"] = s["on"][gm.name]


# Shows or hides every bridge. held: face keys that small cubes are resting on,
# a signal switch flips its group's bridges while it is held
func update_bridges(held: Array[Vector3i]) -> void:
	for gm in groups:
		var g: Dictionary = groups[gm]
		var signal_held := false
		for k in held:
			if g["signals"].has(k):
				signal_held = true
		var shown: bool = g["on"] != signal_held
		for b in g["bridges"]:
			var k: Vector3i = b["key"]
			if shown:
				faces[k] = { "item": Tiles.BRIDGE, "grid": gm, "cell": b["cell"] }
				gm.set_cell_item(b["cell"], Tiles.BRIDGE, b["ori"])
			else:
				faces.erase(k)
				gm.set_cell_item(b["cell"], GridMap.INVALID_CELL_ITEM)
