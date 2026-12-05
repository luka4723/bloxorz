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
var start_cells: Array[Vector3i] = [Vector3i(1, 1, 2), Vector3i(1, 2, 2)]
var start_gravity := Vector3i(0, -1, 0)

# Bridges are only animated after the game's first update, at level start they just appear in place
var bridges_ready := false
# Fragile tiles broken since the last respawn, they come back when the block respawns
var broken: Array[Dictionary] = []


func _ready() -> void:
	for node in find_children("*", "GridMap"):
		_read_grid(node as GridMap)
	_compute_bridge_sources()


func _read_grid(gm: GridMap) -> void:
	var g := {
		"mode": LinkGroup.Mode.TOGGLE,
		"on": false,
		"bridges": [], # [{ "cell", "key", "node", "home", "normal", "shown", "source", "order" }]
		"signals": [], # face keys
		"targets": {}, # "A" / "B" -> [cell, normal]
		"fold": false,
	}
	# Plain GridMaps use the defaults, link groups have their own settings
	var link := gm as LinkGroup
	if link != null:
		g["mode"] = link.mode
		g["on"] = link.bridges_start_active
		g["fold"] = link.fold_bridges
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
				# Bridges become separate nodes so each one can be animated,
				# the GridMap cell is only used to paint them in the editor.
				# Bridge faces are added and removed by update_bridges
				var lib := gm.mesh_library
				var mi := MeshInstance3D.new()
				mi.mesh = lib.get_item_mesh(Tiles.BRIDGE)
				add_child(mi)
				var home := Transform3D(ob, Vector3(c)) * lib.get_item_mesh_transform(Tiles.BRIDGE)
				mi.transform = home
				mi.visible = false
				gm.set_cell_item(c, GridMap.INVALID_CELL_ITEM)
				g["bridges"].append({ "cell": c, "key": k, "node": mi, "home": home, "normal": n, "shown": false })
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


# Plates and cubes within radius of center as boxes, for testing how far a piece can lean.
# Plates count as thin slabs exactly on their face, the same way the game logic sees them
# no matter from which side the plate was painted.
func obstacle_boxes(center: Vector3, radius: float) -> Array[AABB]:
	var shrink := Vector3(0.005, 0.005, 0.005)
	var boxes: Array[AABB] = []
	for k in faces:
		var f: Dictionary = faces[k]
		if f["item"] == Tiles.CUBE or f["item"] == Tiles.FRAGILE_CUBE:
			continue # cubes are added as whole boxes below
		if (Vector3(k) * 0.5).distance_to(center) > radius:
			continue
		var cell: Vector3i = f["cell"]
		var n := Vector3(k - cell * 2)
		var size := Vector3(0.98, 0.98, 0.98) - n.abs() * 0.96
		boxes.append(AABB(Vector3(k) * 0.5 - size * 0.5, size))
	for c in solid:
		if Vector3(c).distance_to(center) <= radius:
			boxes.append(AABB(Vector3(c) - Vector3(0.5, 0.5, 0.5) + shrink, Vector3.ONE - shrink * 2.0))
	return boxes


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
	var gm := f["grid"] as GridMap
	# Remember everything that is removed so restore_broken_tiles can put it back
	var removed := {}
	if f["item"] == Tiles.FRAGILE_CUBE:
		# Remove the whole cube, every face that still belongs to it
		for fk in faces:
			if faces[fk]["item"] == Tiles.FRAGILE_CUBE and faces[fk]["cell"] == c:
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


# Puts back every fragile tile broken since the last call (used on respawn)
func restore_broken_tiles() -> void:
	for t in broken:
		(t["grid"] as GridMap).set_cell_item(t["cell"], t["item"], t["ori"])
		for fk in t["faces"]:
			faces[fk] = t["faces"][fk]
		if t["solid"] != null:
			solid[t["cell"]] = t["solid"]
	broken.clear()


# Everything a move can change in the level: broken tiles and switch states.
# Broken tiles are stored by one of their face keys, groups by GridMap name,
# so the state survives a scene reload.
func get_state() -> Dictionary:
	var keys: Array[Vector3i] = []
	for t in broken:
		keys.append(t["faces"].keys()[0])
	var on := {}
	for gm in groups:
		on[gm.name] = groups[gm]["on"]
	return { "broken": keys, "on": on }


# Applies get_state() to a freshly loaded level, before the bridges are updated
func set_state(s: Dictionary) -> void:
	for k in s["broken"]:
		if faces.has(k):
			break_face(k)
	for gm in groups:
		if s["on"].has(gm.name):
			groups[gm]["on"] = s["on"][gm.name]


# Shows or hides every bridge. held: face keys that small cubes are resting on,
# a signal switch flips its group's bridges while it is held.
# Logic changes right away, only the visuals are animated.
func update_bridges(held: Array[Vector3i]) -> void:
	for gm in groups:
		var g: Dictionary = groups[gm]
		var signal_held := false
		for k in held:
			if g["signals"].has(k):
				signal_held = true
		var shown: bool = g["on"] != signal_held
		var i := 0
		for b in g["bridges"]:
			var k: Vector3i = b["key"]
			if shown:
				faces[k] = { "item": Tiles.BRIDGE, "grid": gm, "cell": b["cell"] }
			else:
				faces.erase(k)

			if not bridges_ready:
				b["shown"] = shown
				_set_bridge_instant(b, shown, g["style"])
			elif b["shown"] != shown:
				b["shown"] = shown
				if g["style"] == "fold":
					_animate_fold_bridge(b, shown)
				elif g["style"] == "toggle":
					_animate_slide_bridge(b, shown)
				else:
					# Small delay per tile so the bridge builds up one plate after another
					_animate_rise_bridge(b, shown, i * 0.06)
					i += 1


# Toggle bridges (groups without signal switches) slide out of the land they are attached to.
# Plates touching a static plate come out of it, the others come out of the neighbor plate
# one step closer to land (breadth first search), so the bridge extends from the land outward.
# Groups with signal switches are hold bridges and rise from below.
func _compute_bridge_sources() -> void:
	for gm in groups:
		var g: Dictionary = groups[gm]
		if g["fold"]:
			g["style"] = "fold"
		else:
			g["style"] = "toggle" if g["signals"].is_empty() else "hold"
		var bridges: Array = g["bridges"]
		var frontier: Array = []
		for b in bridges:
			b["order"] = -1
			for d in GridMath.DIRS:
				if Vector3(d).dot(Vector3(b["normal"])) != 0.0:
					continue
				# Only static plates are in faces at this point, bridges are added later
				if faces.has(GridMath.face_key(b["cell"] + d, b["normal"])):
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
				b["source"] = GridMath.pick_forward(Vector3i(1, 0, 0), b["normal"])


func _set_bridge_instant(b: Dictionary, shown: bool, style: String) -> void:
	var node: MeshInstance3D = b["node"]
	if style == "fold":
		# Folded bridges are always visible, closed ones are hidden under the land next to them
		b["fold"] = 0.0 if shown else 1.0
		node.visible = true
		node.transform = _fold_transform(b, b["fold"])
		return
	node.visible = shown
	node.transform = b["home"]


# How far under the land plates a closed bridge plate lies
const FOLD_DEPTH := 0.25

# The plate at fold progress p. 0 is the plate in place, 1 lies under the land it comes
# out of. The first half of the way it sinks below the land plane, the second half it slides
# back under the land, so opening is: slide out under the gap, then rise into place.
# Every plate slides back as far as its order, so a longer bridge is stacked under the land.
func _fold_transform(b: Dictionary, p: float) -> Transform3D:
	var n := Vector3(b["normal"])
	var s := Vector3(b["source"])
	var sink := smoothstep(0.0, 1.0, clampf(p * 2.0, 0.0, 1.0))
	var slide := smoothstep(0.0, 1.0, clampf(p * 2.0 - 1.0, 0.0, 1.0))
	var offset := n * FOLD_DEPTH * sink + s * (int(b["order"]) + 1) * slide
	return Transform3D(Basis.IDENTITY, offset) * (b["home"] as Transform3D)


# Opens the plate (slide out under the gap, then rise into place) or closes it (sink, then
# slide back under the land). All plates move at once, so the halves of a bridge meet in the
# middle and rise together. Starts from the current progress, so pressing the switch again
# mid-move turns it around.
func _animate_fold_bridge(b: Dictionary, shown: bool) -> void:
	var node: MeshInstance3D = b["node"]
	var from: float = b.get("fold", 1.0 if shown else 0.0)
	var to := 0.0 if shown else 1.0

	_kill_bridge_tween(b)
	node.visible = true
	var tw := create_tween()
	b["tween"] = tw
	var set_fold := func(p: float) -> void:
		b["fold"] = p
		node.transform = _fold_transform(b, p)
	tw.tween_method(set_fold, from, to, 0.9 * absf(to - from))


func _kill_bridge_tween(b: Dictionary) -> void:
	# Stop an animation that is still running, e.g. when a switch is pressed twice quickly
	if b.has("tween") and (b["tween"] as Tween).is_valid():
		(b["tween"] as Tween).kill()


# Slides the plate out of the land (shown) or back into it (hidden).
# Every plate starts inside the land tile, plates further out travel further,
# so the whole bridge extends like a tongue. It moves slightly below the surface
# so it disappears under the land plate instead of flickering through it.
func _animate_slide_bridge(b: Dictionary, shown: bool) -> void:
	var node: MeshInstance3D = b["node"]
	var home: Transform3D = b["home"]
	var steps: int = b["order"] + 1
	var inside := home.origin + Vector3(b["source"]) * steps + Vector3(b["normal"]) * 0.03
	var duration := 0.15 + 0.1 * steps

	_kill_bridge_tween(b)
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


# Hold bridges rise from below the surface and grow, and sink back when released
func _animate_rise_bridge(b: Dictionary, shown: bool, delay: float) -> void:
	var node: MeshInstance3D = b["node"]
	var home: Transform3D = b["home"]
	# Hidden position is one cell below the face, on the side away from the walkable surface
	var below := home.translated(Vector3(b["normal"]))
	var tiny := Vector3(0.1, 0.1, 0.1)

	_kill_bridge_tween(b)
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
