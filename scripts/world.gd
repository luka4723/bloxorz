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
# Split B tiles of its group. The two portals of a group send the standing block to
# each other. Every GridMap uses centered cells and sits at
# (-0.5, -0.5, -0.5), so cell c is centered at c and matches the editor grid.
# Duplicate an existing group (Ctrl+D) to keep that offset.
#
# Tiles are thin plates lying on the faces between cells, so only the surfaces
# a designer places are walkable (see GridMath.face_key).

# Switch meshes are only symbols, a normal plate is drawn under them with these
@export var base_plate_mesh: Mesh
@export var base_plate_material: Material
# How many 90 degree turns (like pressing Q) the camera makes at the level start,
# for levels where the default view looks at the start from behind a wall
@export_range(-1, 2) var start_view_turns := 0

# This level's palette: how far the hue of the whole picture is turned (0 to 1, like the
# color slider in the pause menu, which is added on top)
@export_range(0.0, 1.0, 0.01) var hue_shift := 0.0

# face key -> { "item": int, "grid": GridMap, "cell": Vector3i }
var faces := {}
# cell -> { "item": int, "grid": GridMap } for cubes, pieces can never enter these cells
var solid := {}
# GridMap -> { "mode", "on", "bridges", "signals", "targets", "portals" }
var groups := {}
var start_cells: Array[Vector3i] = [Vector3i(1, 1, 2), Vector3i(1, 2, 2)]
var start_gravity := Vector3i(0, -1, 0)

# Bridges are only animated after the game's first update, at level start they just appear in place
var bridges_ready := false
# Fragile tiles broken since the last respawn, they come back when the block respawns
var broken: Array[Dictionary] = []
# Moving platforms and lifts, one per link group, see _build_movers. The game steps them.
var movers: Array[Dictionary] = []
var _pillar_mesh: Mesh = preload("res://assets/models/baked/lift_pillar.res")

# Tiles made see-through because they hide the piece, see set_see_through:
# [{ "grid", "cell", "item", "ori", "node" }]
var _see_through: Array[Dictionary] = []
var _ghost_material: StandardMaterial3D
@export var see_through_color := Color(0.91, 0.93, 0.76, 0.25)

# Fragile tiles float a little and fall when they break, see _extract_fragile
const FRAGILE_FLOAT := 0.12       # how far they sink while floating, in cells
const FRAGILE_FLOAT_SPEED := 2.5  # radians per second, about 2.5 s for one float
const FRAGILE_DROP := 8.0         # how far a broken tile falls before it disappears
const FRAGILE_DROP_TIME := 0.9

const FRAGILE_DIP := 0.1         # how far a tile dips for a moment when a piece lands on it
const FRAGILE_DIP_TIME := 0.3
const FRAGILE_SETTLE := 0.03     # how much lower it stays while a piece rests on it

const SWITCH_PRESS_DEPTH := 0.08     # how far a switch sinks when it is pressed
const FLASH_COLOR := Color(0.94, 0.16, 0.5) # magenta, for switch flashes and the goal glow
const GOAL_PULSE_SPEED := 2.0        # radians per second
# Face key -> { "node", "home", "up", "tween" }, switches as nodes of their own (see play_press)
var switch_tiles := {}
var _goal_lights: Array[OmniLight3D] = []

# [GridMap, cell] -> { "node", "home", "up", "phase", "offset", "broken", "tween" }
var fragile_tiles := {}
# [GridMap, cell] of the tiles a piece rests on, they stop floating (see set_occupied)
var _occupied := {}
var _float_time := 0.0

func _ready() -> void:
	# The level's palette, unless it is still changing into it on the way from the last level
	if not ColorFilter.is_fading():
		ColorFilter.level_hue = hue_shift
	# A skin with its own tiles replaces the tile library before the grids are read,
	# so everything built from the library (bridges, movers) uses the skin too
	var skin := Skins.current()
	for node in find_children("*", "GridMap"):
		var gm := node as GridMap
		if skin != null:
			if skin.tiles != null:
				gm.mesh_library = skin.tiles
			gm.mesh_library = skin.textured_tiles(gm.mesh_library)
		_read_grid(gm)
	_compute_bridge_sources()
	_build_movers()
	_add_goal_lights()


func _read_grid(gm: GridMap) -> void:
	var g := {
		"mode": LinkGroup.Mode.TOGGLE,
		"on": false,
		"bridges": [], # [{ "cell", "key", "node", "home", "normal", "shown", "source", "order" }]
		"signals": [], # face keys
		"targets": {}, # "A" / "B" -> [cell, normal]
		"portals": [], # [cell, normal], a working pair has exactly two
		"fold": false,
		"held": false, # a signal switch of the group is held right now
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
			Tiles.START_CUBE, Tiles.GOAL_CUBE:
				# A full cube like Tiles.CUBE, but one face is the start or the goal.
				# The start is always its top face (+Y), the rotation in the GridMap is ignored.
				# The goal is the top face of the cube turned with its rotation in the GridMap,
				# so a goal cube can also have the goal under it or on a side. Its goal frame
				# turns along, so it always shows which face is the goal.
				solid[c] = { "item": Tiles.CUBE, "grid": gm }
				var top := Vector3i.UP if item == Tiles.START_CUBE else Vector3i((ob * Vector3.UP).round())
				var special := Tiles.START if item == Tiles.START_CUBE else Tiles.GOAL
				for d in GridMath.DIRS:
					var dk := GridMath.face_key(c, d)
					if not faces.has(dk):
						faces[dk] = { "item": special if d == top else Tiles.CUBE, "grid": gm, "cell": c }
				if item == Tiles.START_CUBE:
					# The block starts standing on top of the cube
					start_cells = [c + top, c + top * 2]
					start_gravity = -top
			Tiles.MOVER_CUBE, Tiles.MOVER_SLAB:
				# Turned into a moving node by _build_movers, one mover per group
				g["mover_src"] = { "cell": c, "item": item, "ob": ob, "normal": n }
			Tiles.PATH_END:
				# Only marks where the mover of this group turns around, invisible in the game
				g["path_end"] = c
				gm.set_cell_item(c, GridMap.INVALID_CELL_ITEM)
			Tiles.LIFT_BASE:
				# A normal cube the lift pillar grows out of
				solid[c] = { "item": item, "grid": gm }
				for d in GridMath.DIRS:
					var dk := GridMath.face_key(c, d)
					if not faces.has(dk):
						faces[dk] = { "item": item, "grid": gm, "cell": c }
				g["lift_base"] = c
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
					Tiles.PORTAL:
						g["portals"].append([c, n])
				if item in [Tiles.SOFT, Tiles.HEAVY, Tiles.SIGNAL, Tiles.SPLIT]:
					_add_base_plate(c, ob, gm)
					switch_tiles[k] = _extract_tile(gm, c, ob, n)
		if item == Tiles.FRAGILE or item == Tiles.FRAGILE_CUBE:
			_extract_fragile(gm, c, ob, n)
	if g["portals"].size() not in [0, 2]:
		push_warning("%s has %d portals, a pair needs exactly 2 in one link group, these do nothing" % [gm.name, g["portals"].size()])


# Start gravity of a level that is instantiated but not added to the game, found the
# same way _read_grid finds it (the game turns toward the next level during the jump)
static func start_gravity_of(level: World) -> Vector3i:
	var g := Vector3i(0, -1, 0)
	for gm: GridMap in level.find_children("*", "GridMap"):
		for c in gm.get_used_cells():
			var item := gm.get_cell_item(c)
			if item == Tiles.START_CUBE:
				g = -Vector3i.UP
			elif item == Tiles.START:
				var ob := gm.get_basis_with_orthogonal_index(gm.get_cell_item_orientation(c))
				g = Vector3i((ob * Vector3.DOWN).round())
	return g


func _add_base_plate(c: Vector3i, ob: Basis, gm: GridMap) -> void:
	var mi := MeshInstance3D.new()
	mi.mesh = base_plate_mesh
	mi.material_override = base_plate_material
	# A skin with tile textures puts its own floor tile under the switch
	var skin := Skins.current()
	if skin != null and skin.use_tile_textures and skin.floor_texture != null:
		mi.mesh = gm.mesh_library.get_item_mesh(Tiles.FLOOR)
		mi.material_override = null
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
		if f["item"] in [Tiles.CUBE, Tiles.FRAGILE_CUBE, Tiles.LIFT_BASE, Tiles.MOVER_CUBE]:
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


# The other portal of the group the portal at face k belongs to, [cell, normal],
# empty when the group does not have exactly two portals
func portal_pair(k: Vector3i) -> Array:
	var portals: Array = groups[faces[k]["grid"]]["portals"]
	if portals.size() != 2:
		return []
	for pt: Array in portals:
		if GridMath.face_key(pt[0], pt[1]) != k:
			return pt
	return []


# ---------------------------------------------------------------- changes

# A soft or heavy switch at face k was pressed
func press_switch(k: Vector3i) -> void:
	var gm: GridMap = faces[k]["grid"]
	_press_group(groups[gm])
	# A link group can press one more group with the same switch (LinkGroup.also_press)
	var link := gm as LinkGroup
	if link != null and not link.also_press.is_empty():
		var other := link.get_node_or_null(link.also_press)
		if groups.has(other) and other != gm:
			_press_group(groups[other])
	play_press(k)


func _press_group(g: Dictionary) -> void:
	match g["mode"]:
		LinkGroup.Mode.ON:
			g["on"] = true
		LinkGroup.Mode.OFF:
			g["on"] = false
		_:
			g["on"] = not g["on"]


func break_face(k: Vector3i) -> void:
	# A see-through tile is out of its GridMap, put it back first so it breaks properly
	clear_see_through()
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
	if fragile_tiles.has([gm, c]):
		_drop_fragile(fragile_tiles[[gm, c]])
	else:
		gm.set_cell_item(c, GridMap.INVALID_CELL_ITEM)


# Puts back every fragile tile broken since the last call (used on respawn)
func restore_broken_tiles() -> void:
	for t in broken:
		(t["grid"] as GridMap).set_cell_item(t["cell"], t["item"], t["ori"])
		var key := [t["grid"], t["cell"]]
		if fragile_tiles.has(key):
			_return_fragile(fragile_tiles[key])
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
	var mv := {}
	for m in movers:
		mv[(m["grid"] as GridMap).name] = [m["cell"], m["sign"]]
	return { "broken": keys, "on": on, "movers": mv }


# Applies get_state() to a freshly loaded level, before the bridges are updated
func set_state(s: Dictionary) -> void:
	for k in s["broken"]:
		if faces.has(k):
			break_face(k)
	for gm in groups:
		if s["on"].has(gm.name):
			groups[gm]["on"] = s["on"][gm.name]
	for m in movers:
		var gname: String = (m["grid"] as GridMap).name
		if s.get("movers", {}).has(gname):
			_remove_mover_parts(m)
			m["cell"] = s["movers"][gname][0]
			m["sign"] = s["movers"][gname][1]
			_add_mover_parts(m)
			_place_mover_at(Vector3(m["cell"]), m)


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
		g["held"] = signal_held
		var shown: bool = g["on"] != signal_held
		var i := 0
		var bridge_changed := false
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
				bridge_changed = true
				b["shown"] = shown
				if g["style"] == "fold":
					_animate_fold_bridge(b, shown)
				elif g["style"] == "toggle":
					_animate_slide_bridge(b, shown)
				else:
					# Small delay per tile so the bridge builds up one plate after another
					_animate_rise_bridge(b, shown, i * 0.06)
					i += 1
		if bridge_changed:
			SoundEffects.play(
				SoundEffects.bridge_open if shown else SoundEffects.bridge_close,
				SoundEffects.bridge_open_volume_db if shown else SoundEffects.bridge_close_volume_db,
				SoundEffects.bridge_open_bus if shown else SoundEffects.bridge_close_bus
			)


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
	var sink := clampf(p * 2.0, 0.0, 1.0)
	var slide := clampf(p * 2.0 - 1.0, 0.0, 1.0)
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
	var tw := create_tween().set_trans(Tween.TRANS_EXPO).set_ease(Tween.EASE_OUT)
	b["tween"] = tw
	var set_fold := func(p: float) -> void:
		b["fold"] = p
		node.transform = _fold_transform(b, p)
	if (from < 0.5 and to > 0.5) or (from > 0.5 and to < 0.5):
		tw.tween_method(set_fold, from, 0.5, 0.9 * absf(0.5 - from))
		from = 0.5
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


# ---------------------------------------------------------------- movers

# A Moving Cube or Moving Slab painted in a link group travels in a straight line
# between where it is painted and the Path End tile of the same group, one cell at a time,
# back and forth. Groups with a signal switch only move while the signal is held.
# With a Lift Base in the group it is a lift: a pillar fills the cells between the base
# and the moving part. The base can be anywhere on that line, also deep below the level.
# The game decides when a mover steps (it has to carry the pieces), this only keeps
# the faces, the solid cells and the visuals in order.
func _build_movers() -> void:
	for gm in groups:
		var g: Dictionary = groups[gm]
		if not g.has("mover_src"):
			continue
		var src: Dictionary = g["mover_src"]
		var start: Vector3i = src["cell"]
		var end: Vector3i = g.get("path_end", start)
		var diff := end - start
		# The path has to be a straight line along one axis, otherwise the mover stays in place
		var axes := int(diff.x != 0) + int(diff.y != 0) + int(diff.z != 0)
		if axes > 1:
			push_warning("%s: Path End is not in a straight line with the mover, it will not move" % gm.name)
			end = start
			diff = Vector3i.ZERO
		var lib: MeshLibrary = (gm as GridMap).mesh_library
		var mi := MeshInstance3D.new()
		mi.mesh = lib.get_item_mesh(src["item"])
		add_child(mi)
		gm.set_cell_item(start, GridMap.INVALID_CELL_ITEM)
		var m := {
			"grid": gm,
			"group": g,
			"cube": src["item"] == Tiles.MOVER_CUBE,
			"normal": src["normal"], # plate normal, for a slab
			"ob": src["ob"],
			"mesh_xf": lib.get_item_mesh_transform(src["item"]),
			"node": mi,
			"start": start,
			"end": end,
			"dir": Vector3i(signi(diff.x), signi(diff.y), signi(diff.z)),
			"sign": 1, # 1 heading to the end, -1 heading back to the start
			"cell": start,
			"moving": false,
			"timer": 0.0,
			"transit": [], # cells blocked while a step is running
			"pillar_cells": [],
		}
		if g.has("lift_base"):
			m["base"] = g["lift_base"]
			var pillar := MeshInstance3D.new()
			pillar.mesh = _pillar_mesh
			var skin := Skins.current()
			if skin != null:
				pillar.material_override = skin.pillar_material(_pillar_mesh.surface_get_material(0))
			add_child(pillar)
			m["pillar"] = pillar
		movers.append(m)
		_add_mover_parts(m)
		_place_mover_at(Vector3(start), m)


func mover_faces(m: Dictionary) -> Array[Vector3i]:
	return mover_faces_at(m, m["cell"])


# Faces the mover would have with its moving part in cell c
func mover_faces_at(m: Dictionary, c: Vector3i) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	if m["cube"]:
		for d in GridMath.DIRS:
			out.append(GridMath.face_key(c, d))
	else:
		out.append(GridMath.face_key(c, m["normal"]))
	return out


func is_mover_face(k: Vector3i, m: Dictionary) -> bool:
	return faces.has(k) and is_same(faces[k].get("mover"), m)


# Next cell of the mover along its path, turning around at the ends
func mover_next_cell(m: Dictionary) -> Vector3i:
	if m["start"] == m["end"]:
		return m["cell"]
	if m["cell"] == m["end"]:
		m["sign"] = -1
	elif m["cell"] == m["start"]:
		m["sign"] = 1
	return m["cell"] + m["dir"] * m["sign"]


func mover_at_end(m: Dictionary) -> bool:
	return m["cell"] == m["end"] or m["cell"] == m["start"]


# Cells between the lift base and the moving part, filled by the pillar
func pillar_cells_for(m: Dictionary, top: Vector3i) -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	if not m.has("base"):
		return out
	var base: Vector3i = m["base"]
	var diff := top - base
	var step := Vector3i(signi(diff.x), signi(diff.y), signi(diff.z))
	var c := base + step
	while c != top and step != Vector3i.ZERO:
		out.append(c)
		c += step
	return out


func _add_mover_parts(m: Dictionary) -> void:
	var gm: GridMap = m["grid"]
	var item := Tiles.MOVER_CUBE if m["cube"] else Tiles.MOVER_SLAB
	for k in mover_faces(m):
		faces[k] = { "item": item, "grid": gm, "cell": m["cell"], "mover": m }
	if m["cube"]:
		solid[m["cell"]] = { "item": Tiles.MOVER_CUBE, "grid": gm, "mover": m }
	m["pillar_cells"] = pillar_cells_for(m, m["cell"])
	for c in m["pillar_cells"]:
		solid[c] = { "item": Tiles.LIFT_BASE, "grid": gm, "mover": m }


func _remove_mover_parts(m: Dictionary) -> void:
	for k in mover_faces(m):
		if is_mover_face(k, m):
			faces.erase(k)
	for c in [m["cell"]] + m["pillar_cells"]:
		if solid.has(c) and is_same(solid[c].get("mover"), m):
			solid.erase(c)


# Starts a step to next: while it runs the mover has no faces (nothing can land on it),
# and the cells it moves through plus the ones its riders move into are blocked
func begin_mover_step(m: Dictionary, next: Vector3i, rider_cells: Array[Vector3i]) -> void:
	_remove_mover_parts(m)
	var blocked: Array[Vector3i] = []
	blocked.append_array(rider_cells)
	blocked.append_array(pillar_cells_for(m, m["cell"]))
	blocked.append_array(pillar_cells_for(m, next))
	if m["cube"]:
		blocked.append(m["cell"])
		blocked.append(next)
	m["transit"] = []
	for c in blocked:
		if not solid.has(c):
			solid[c] = { "item": Tiles.MOVER_CUBE, "grid": m["grid"], "mover": m, "transit": true }
			m["transit"].append(c)
	m["moving"] = true


func end_mover_step(m: Dictionary, next: Vector3i) -> void:
	for c in m["transit"]:
		if solid.has(c) and solid[c].get("transit", false):
			solid.erase(c)
	m["transit"] = []
	m["cell"] = next
	_add_mover_parts(m)
	m["moving"] = false


# Moves the node (and the pillar) to next over duration with the same easing the
# carried pieces use, then calls on_done
func animate_mover(m: Dictionary, next: Vector3i, duration: float, on_done: Callable) -> void:
	var tw := create_tween()
	tw.tween_method(_place_mover_at.bind(m), Vector3(m["cell"]), Vector3(next), duration).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	tw.tween_callback(on_done)


# Puts the moving part with its cell center at center and stretches the lift pillar to it
func _place_mover_at(center: Vector3, m: Dictionary) -> void:
	var ob: Basis = m["ob"]
	var mesh_xf: Transform3D = m["mesh_xf"]
	(m["node"] as MeshInstance3D).transform = Transform3D(ob, center) * mesh_xf
	if not m.has("pillar"):
		return
	var pillar: MeshInstance3D = m["pillar"]
	var base := Vector3(m["base"])
	var u := center - base
	if u.length() < 0.01:
		pillar.visible = false
		return
	u = u.normalized()
	var from := base + u * 0.5
	# A slab lying on the face toward the base sits 0.2 further out, the pillar ends under it
	var top_offset := 0.5
	if not m["cube"] and Vector3(m["normal"]).dot(u) < -0.5:
		top_offset = 0.7
	var to := center - u * top_offset
	var length := (to - from).dot(u)
	if length <= 0.01:
		pillar.visible = false
		return
	pillar.visible = true
	var rot := Basis(Vector3.RIGHT, PI) if u.dot(Vector3.UP) < -0.99 else Basis(Quaternion(Vector3.UP, u))
	pillar.transform = Transform3D(rot * Basis.from_scale(Vector3(1.0, length, 1.0)), (from + to) * 0.5)
	
	
# ---------------------------------------------------------------- see-through

# Items whose faces are not tested one by one, the whole cube is one box (see _tile_boxes)
const WHOLE_CUBE_ITEMS := [Tiles.CUBE, Tiles.FRAGILE_CUBE, Tiles.LIFT_BASE, Tiles.MOVER_CUBE]
# Only boxes this close to the line of sight from the first point are tested. The other
# points are at most about 1.6 from the first one and a box reaches at most 0.87 from
# its middle, so a box farther away can't be on the line from any of them.
const SIGHT_RADIUS := 3.0

# GridMap cells with a tile on a line from one of the points to that point + o
# (o points to the camera), so the tiles that hide those points
func tiles_between(points: Array[Vector3], o: Vector3) -> Array[Dictionary]:
	var found: Array[Dictionary] = []
	for t in _boxes_near_sight(_tile_boxes(), points[0], o):
		var box: AABB = t["box"]
		for p in points:
			if box.intersects_segment(p, p + o) != null:
				found.append({ "grid": t["grid"], "cell": t["cell"] })
				break
	return found


# Every tile as a box with its GridMap cell: a plate is a thin box, a cube a whole one
func _tile_boxes() -> Array[Dictionary]:
	var shrink := Vector3(0.005, 0.005, 0.005)
	var boxes: Array[Dictionary] = []
	for k in faces:
		var f: Dictionary = faces[k]
		if f["item"] in WHOLE_CUBE_ITEMS:
			continue # cubes are added as whole boxes below
		var cell: Vector3i = f["cell"]
		var n := Vector3(k - cell * 2)
		var size := Vector3(0.98, 0.98, 0.98) - n.abs() * 0.96
		boxes.append({ "grid": f["grid"], "cell": cell, "box": AABB(Vector3(k) * 0.5 - size * 0.5, size) })
	for c in solid:
		var box := AABB(Vector3(c) - Vector3(0.5, 0.5, 0.5) + shrink, Vector3.ONE - shrink * 2.0)
		boxes.append({ "grid": solid[c]["grid"], "cell": c, "box": box })
	return boxes


# The boxes whose middle is within SIGHT_RADIUS of the line from center to center + o
func _boxes_near_sight(boxes: Array[Dictionary], center: Vector3, o: Vector3) -> Array[Dictionary]:
	var near: Array[Dictionary] = []
	var length_sq := o.length_squared()
	for t in boxes:
		var m := (t["box"] as AABB).get_center()
		var along := clampf((m - center).dot(o) / length_sq, 0.0, 1.0)
		if m.distance_to(center + o * along) <= SIGHT_RADIUS:
			near.append(t)
	return near


# Shows the tiles of these GridMap cells see-through and every other tile normally.
# A see-through tile is taken out of its GridMap and a transparent copy is put in its place.
# Tiles that stay see-through are left as they are, so a GridMap is only rebuilt when
# one of its tiles really changes.
func set_see_through(tiles: Array[Dictionary]) -> void:
	var wanted := {}
	for t in tiles:
		wanted[[t["grid"], t["cell"]]] = true
	var kept: Array[Dictionary] = []
	for s in _see_through:
		var key := [s["grid"], s["cell"]]
		if wanted.has(key):
			wanted.erase(key) # already see-through
			kept.append(s)
		else:
			(s["grid"] as GridMap).set_cell_item(s["cell"], s["item"], s["ori"])
			(s["node"] as Node).queue_free()
	_see_through = kept
	for t in tiles:
		if not wanted.has([t["grid"], t["cell"]]):
			continue # kept from before
		var gm: GridMap = t["grid"]
		var c: Vector3i = t["cell"]
		var item := gm.get_cell_item(c)
		if item == GridMap.INVALID_CELL_ITEM:
			continue # listed twice, or a bridge or a broken tile
		var lib := gm.mesh_library
		var mi := MeshInstance3D.new()
		mi.mesh = lib.get_item_mesh(item)
		mi.material_override = _get_ghost_material()
		add_child(mi)
		mi.global_transform = gm.global_transform \
				* Transform3D(gm.get_cell_item_basis(c), gm.map_to_local(c)) \
				* lib.get_item_mesh_transform(item)
		_see_through.append({ "grid": gm, "cell": c, "item": item, "ori": gm.get_cell_item_orientation(c), "node": mi })
		gm.set_cell_item(c, GridMap.INVALID_CELL_ITEM)


# Puts every see-through tile back into its GridMap
func clear_see_through() -> void:
	for s in _see_through:
		(s["grid"] as GridMap).set_cell_item(s["cell"], s["item"], s["ori"])
		(s["node"] as Node).queue_free()
	_see_through.clear()


# The see-through copies use a transparent material. The first time it is drawn the renderer
# has to compile its shaders, which can stop the game for a moment (slow on D3D12), right when
# the player walks behind a wall. So it is drawn while the level loads instead: a copy of every
# tile mesh of this level with that material, far too small to be seen, for a couple of frames
# at point (in view).
func warm_up_see_through(point: Vector3) -> void:
	var copies: Array[MeshInstance3D] = []
	var seen := {}
	for gm: GridMap in find_children("*", "GridMap"):
		var lib := gm.mesh_library
		if lib == null:
			continue
		for c in gm.get_used_cells():
			var mesh := lib.get_item_mesh(gm.get_cell_item(c))
			if mesh == null or seen.has(mesh):
				continue
			seen[mesh] = true
			var mi := MeshInstance3D.new()
			mi.mesh = mesh
			mi.material_override = _get_ghost_material()
			add_child(mi)
			mi.global_transform = Transform3D(Basis.IDENTITY.scaled(Vector3.ONE * 0.001), point)
			copies.append(mi)
	for i in 2:
		await get_tree().process_frame
	for mi in copies:
		mi.queue_free()


func _get_ghost_material() -> StandardMaterial3D:
	if _ghost_material == null:
		_ghost_material = StandardMaterial3D.new()
		_ghost_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		_ghost_material.albedo_color = see_through_color
	return _ghost_material

# How many of the points have a tile on the line from the point to point + o
func hidden_count(points: Array[Vector3], o: Vector3) -> int:
	var near := _boxes_near_sight(_tile_boxes(), points[0], o)
	var n := 0
	for p in points:
		for t in near:
			if (t["box"] as AABB).intersects_segment(p, p + o) != null:
				n += 1
				break
	return n

# ---------------------------------------------------------------- fragile tiles

func _extract_tile(gm: GridMap, c: Vector3i, ob: Basis, n: Vector3i) -> Dictionary:
	var lib := gm.mesh_library
	var item := gm.get_cell_item(c)
	var mi := MeshInstance3D.new()
	mi.mesh = lib.get_item_mesh(item)
	add_child(mi)
	var home := Transform3D(ob, Vector3(c)) * lib.get_item_mesh_transform(item)
	mi.transform = home
	gm.set_cell_item(c, GridMap.INVALID_CELL_ITEM)
	# up: away from the face the piece stands on
	return { "node": mi, "home": home, "up": -Vector3(n), "tween": null }


func _extract_fragile(gm: GridMap, c: Vector3i, ob: Basis, n: Vector3i) -> void:
	var t := _extract_tile(gm, c, ob, n)
	# Every tile floats in its own rhythm
	t.merge({ "phase": randf() * TAU, "offset": 0.0, "broken": false, "dip": 0.0 })
	fragile_tiles[[gm, c]] = t


# Face keys pieces rest on, the fragile tiles under them stop floating
# Face keys pieces rest on, the fragile tiles under them stop floating and give a little
func set_occupied(keys: Array[Vector3i]) -> void:
	var before := _occupied
	_occupied = {}
	for k in keys:
		if not faces.has(k):
			continue
		var key := [faces[k]["grid"], faces[k]["cell"]]
		_occupied[key] = true
		# A piece just landed on this tile, it dips under the weight
		if bridges_ready and not before.has(key) and fragile_tiles.has(key):
			fragile_tiles[key]["dip"] = 1.0


func _process(delta: float) -> void:
	_float_time += delta
	for key in fragile_tiles:
		var t: Dictionary = fragile_tiles[key]
		if t["broken"]:
			continue
		# Only below the home position (sin - 1 is 0 to -2), so a tile never pushes into a piece
		var goal := 0.0
		if _occupied.has(key):
			# Under a piece: a dip when it lands, then a little lower than home
			goal = -FRAGILE_SETTLE - t["dip"] * FRAGILE_DIP
		else:
			goal = (sin(_float_time * FRAGILE_FLOAT_SPEED + t["phase"]) - 1.0) * 0.5 * FRAGILE_FLOAT
		t["dip"] = maxf(t["dip"] - delta / FRAGILE_DIP_TIME, 0.0)
		t["offset"] = lerpf(t["offset"], goal, 1.0 - exp(-12.0 * delta))
		var home: Transform3D = t["home"]
		var up: Vector3 = t["up"]
		(t["node"] as Node3D).transform = Transform3D(home.basis, home.origin + up * t["offset"])
	# The goals glow softly, so it is always clear where to go
	var pulse := 0.5 + 0.5 * sin(_float_time * GOAL_PULSE_SPEED)
	for l in _goal_lights:
		l.light_energy = lerpf(0.2, 1.2, pulse)


func _drop_fragile(t: Dictionary) -> void:
	t["broken"] = true
	var node: Node3D = t["node"]
	if not bridges_ready:
		# A saved state is being restored (undo), the tile is just gone
		node.hide()
		return
	var home: Transform3D = t["home"]
	var up: Vector3 = t["up"]
	var spin := Vector3(randf_range(-1.5, 1.5), randf_range(-1.5, 1.5), randf_range(-1.5, 1.5))
	var tw := create_tween().set_parallel()
	tw.tween_property(node, "position", home.origin - up * FRAGILE_DROP, FRAGILE_DROP_TIME) \
				.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	tw.tween_property(node, "rotation", node.rotation + spin, FRAGILE_DROP_TIME)
	tw.chain().tween_callback(node.hide)
	t["tween"] = tw


# Puts a broken tile back in place (used on respawn)
func _return_fragile(t: Dictionary) -> void:
	if t["tween"] != null:
		(t["tween"] as Tween).kill()
	t["tween"] = null
	t["broken"] = false
	t["offset"] = 0.0
	t["dip"] = 0.0
	var node: Node3D = t["node"]
	node.transform = t["home"]
	node.show()


# ---------------------------------------------------------------- switches and goals

# The switch at face k sinks, springs back and flashes. Only visual.
func play_press(k: Vector3i) -> void:
	if not bridges_ready or not switch_tiles.has(k):
		return # restoring a saved state (undo), or not a switch
	if item_at(k) != Tiles.SPLIT:
		SoundEffects.play(SoundEffects.button_activate, SoundEffects.button_activate_volume_db, SoundEffects.button_activate_bus)
	var t: Dictionary = switch_tiles[k]
	var node: Node3D = t["node"]
	var home: Transform3D = t["home"]
	var up: Vector3 = t["up"]
	if t["tween"] != null:
		(t["tween"] as Tween).kill()
	node.transform = home
	var tw := create_tween()
	tw.tween_property(node, "position", home.origin - up * SWITCH_PRESS_DEPTH, 0.06) \
					.set_ease(Tween.EASE_OUT)
	tw.tween_property(node, "position", home.origin, 0.4) \
					.set_trans(Tween.TRANS_ELASTIC).set_ease(Tween.EASE_OUT)
	t["tween"] = tw
	_flash(home.origin + up * 0.4)


# A portal the block goes into or comes out of flashes. Only visual.
func play_portal(k: Vector3i) -> void:
	if not bridges_ready or not faces.has(k):
		return
	var c: Vector3i = faces[k]["cell"]
	var n := Vector3(k - c * 2)
	# Over the side the block stands on, like the goal lights
	var out := n if solid.has(c) else -n
	_flash(Vector3(k) * 0.5 + out * 0.6)


# A short magenta light at position p
func _flash(p: Vector3) -> void:
	var light := OmniLight3D.new()
	light.light_color = FLASH_COLOR
	light.omni_range = 2.5
	light.light_energy = 0.0
	light.position = p
	add_child(light)
	var lt := create_tween()
	lt.tween_property(light, "light_energy", 3.0, 0.05)
	lt.tween_property(light, "light_energy", 0.0, 0.45)
	lt.tween_callback(light.queue_free)


# A softly pulsing light above every goal face (see _process)
func _add_goal_lights() -> void:
	for k in faces:
		if faces[k]["item"] != Tiles.GOAL:
			continue
		var c: Vector3i = faces[k]["cell"]
		var n := Vector3(k - c * 2)
		# On a cube the piece stands outside the cell, on a plate inside it
		var out := n if solid.has(c) else -n
		var l := OmniLight3D.new()
		l.light_color = FLASH_COLOR
		l.omni_range = 2.0
		l.position = Vector3(k) * 0.5 + out * 0.5
		add_child(l)
		_goal_lights.append(l)
