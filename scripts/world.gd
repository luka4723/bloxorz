class_name World
extends Node3D

# Everything the level knows: which faces have plates, which cells are solid,
# and the link groups with their switches, bridges, split targets and movers.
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
#
# The parts of the level live in scripts/level/:
#   TileInfo    an entry of faces and solid
#   BrokenTile  a fragile tile that broke, until the next respawn puts it back
#   GroupState  one GridMap (link group) with its switch state, bridges and mover tiles
#   Bridge      one bridge plate and its animations
#   Mover       one moving platform or lift, its path and its visuals

# Switch meshes are only symbols, a normal plate is drawn under them with these
@export var base_plate_mesh: Mesh
@export var base_plate_material: Material

# face key -> TileInfo of the plate (or cube side) lying on that face
var faces := {}
# cell -> TileInfo for cubes, lift pillars and moving cubes, pieces can never enter these cells
var solid := {}
# GridMap -> GroupState
var groups := {}
var start_cells: Array[Vector3i] = [Vector3i(1, 1, 2), Vector3i(1, 2, 2)]
var start_gravity := Vector3i(0, -1, 0)

# Bridges are only animated after the game's first update, at level start they just appear in place
var bridges_ready := false
# Fragile tiles broken since the last respawn, they come back when the block respawns
var broken: Array[BrokenTile] = []
# Moving platforms and lifts, one per link group, see _build_movers. The game steps them.
var movers: Array[Mover] = []
var _pillar_mesh: BoxMesh
var _pillar_material: StandardMaterial3D


func _ready() -> void:
	for node in find_children("*", "GridMap"):
		_read_grid(node as GridMap)
	_compute_bridge_sources()
	_build_movers()


# ---------------------------------------------------------------- reading the GridMaps

func _read_grid(gm: GridMap) -> void:
	var g := GroupState.new()
	# Plain GridMaps use the defaults, link groups have their own settings
	var link := gm as LinkGroup
	if link != null:
		g.mode = link.mode
		g.on = link.bridges_start_active
	groups[gm] = g

	for c in gm.get_used_cells():
		var item := gm.get_cell_item(c)
		var ori := gm.get_cell_item_orientation(c)
		var ob := gm.get_basis_with_orthogonal_index(ori)
		# Plates lie on the bottom face of their cell, the orientation moves them to another face
		var n := Vector3i((ob * Vector3.DOWN).round())
		match item:
			Tiles.CUBE, Tiles.FRAGILE_CUBE:
				_add_cube(gm, c, item, item)
			Tiles.START_CUBE, Tiles.GOAL_CUBE:
				# A full cube like Tiles.CUBE, but its top face (+Y) is the start or the goal.
				# The rotation in the GridMap is ignored on purpose: a cube looks the same
				# in every rotation, so a rotated one would hide where the special face is.
				# For a start or goal on a wall or a ceiling use the plate versions.
				var top := Vector3i.UP
				_add_cube(gm, c, Tiles.CUBE, Tiles.START if item == Tiles.START_CUBE else Tiles.GOAL)
				if item == Tiles.START_CUBE:
					# The block starts standing on top of the cube
					start_cells = [c + top, c + top * 2]
					start_gravity = -top
			Tiles.MOVER_CUBE, Tiles.MOVER_SLAB:
				# Turned into a moving node by _build_movers, one mover per group
				g.mover_src = { "cell": c, "item": item, "ob": ob, "normal": n }
			Tiles.PATH_END:
				# Only marks where the mover of this group turns around, invisible in the game
				g.path_end = c
				gm.set_cell_item(c, GridMap.INVALID_CELL_ITEM)
			Tiles.LIFT_BASE:
				# A normal cube the lift pillar grows out of
				_add_cube(gm, c, item, item)
				g.lift_base = c
			Tiles.BRIDGE:
				_add_bridge(gm, g, c, ob, n)
			_:
				_add_plate(gm, g, c, item, ob, n)


# A cube fills its cell and all six of its faces are walkable. Its top face (+Y) gets
# top_item, the other faces and the solid cell get item. A face that already has a plate
# keeps it.
func _add_cube(gm: GridMap, c: Vector3i, item: int, top_item: int) -> void:
	solid[c] = TileInfo.new(item, gm, c)
	for d in GridMath.DIRS:
		var dk := GridMath.face_key(c, d)
		if not faces.has(dk):
			faces[dk] = TileInfo.new(top_item if d == Vector3i.UP else item, gm, c)


# Bridges become separate nodes so each one can be animated,
# the GridMap cell is only used to paint them in the editor.
# Bridge faces are added and removed by update_bridges
func _add_bridge(gm: GridMap, g: GroupState, c: Vector3i, ob: Basis, n: Vector3i) -> void:
	var lib := gm.mesh_library
	var mi := MeshInstance3D.new()
	mi.mesh = lib.get_item_mesh(Tiles.BRIDGE)
	add_child(mi)
	var home := Transform3D(ob, Vector3(c)) * lib.get_item_mesh_transform(Tiles.BRIDGE)
	mi.transform = home
	mi.visible = false
	gm.set_cell_item(c, GridMap.INVALID_CELL_ITEM)
	g.bridges.append(Bridge.new(c, GridMath.face_key(c, n), mi, home, n))


# Every other tile is a plate lying on face n of cell c
func _add_plate(gm: GridMap, g: GroupState, c: Vector3i, item: int, ob: Basis, n: Vector3i) -> void:
	var k := GridMath.face_key(c, n)
	# A plate overrides a cube face it lies on (so a goal plate on a cube works)
	faces[k] = TileInfo.new(item, gm, c)
	match item:
		Tiles.START:
			# The block starts standing on the start plate, gravity points into the plate
			start_cells = [c, c - n]
			start_gravity = n
		Tiles.SIGNAL:
			g.signals.append(k)
		Tiles.TARGET_A:
			g.targets["A"] = [c, n]
		Tiles.TARGET_B:
			g.targets["B"] = [c, n]
	if item in [Tiles.SOFT, Tiles.HEAVY, Tiles.SIGNAL, Tiles.SPLIT]:
		_add_base_plate(c, ob)


func _add_base_plate(c: Vector3i, ob: Basis) -> void:
	var mi := MeshInstance3D.new()
	mi.mesh = base_plate_mesh
	mi.material_override = base_plate_material
	mi.transform = Transform3D(ob, Vector3(c)) * Transform3D(Basis.IDENTITY, Vector3(0, -0.6, 0))
	add_child(mi)


# Toggle bridges (groups without signal switches) slide out of the land they are attached to.
# Plates touching a static plate come out of it, the others come out of the neighbor plate
# one step closer to land (breadth first search), so the bridge extends from the land outward.
# Groups with signal switches are hold bridges and rise from below.
func _compute_bridge_sources() -> void:
	for gm in groups:
		var g: GroupState = groups[gm]
		g.bridge_style = GroupState.BridgeStyle.TOGGLE if g.signals.is_empty() else GroupState.BridgeStyle.HOLD
		var bridges := g.bridges
		var frontier: Array[Bridge] = []
		for b in bridges:
			b.order = -1
			for d in GridMath.DIRS:
				if Vector3(d).dot(Vector3(b.normal)) != 0.0:
					continue
				# Only static plates are in faces at this point, bridges are added later
				if faces.has(GridMath.face_key(b.cell + d, b.normal)):
					b.source = d
					b.order = 0
					frontier.append(b)
					break
		while not frontier.is_empty():
			var next: Array[Bridge] = []
			for b in frontier:
				for o in bridges:
					if o.order != -1 or o.normal != b.normal:
						continue
					var diff: Vector3i = b.cell - o.cell
					if absi(diff.x) + absi(diff.y) + absi(diff.z) == 1:
						o.source = diff
						o.order = b.order + 1
						next.append(o)
			frontier = next

		for b in bridges:
			if b.order == -1:
				# Not connected to land at all, slide in from any side
				b.order = 0
				b.source = GridMath.pick_forward(Vector3i(1, 0, 0), b.normal)


# Builds the Mover of every group that has a Moving Cube or Moving Slab (see scripts/level/mover.gd).
# The game decides when a mover steps (it has to carry the pieces), World only keeps
# the faces, the solid cells and the visuals in order.
func _build_movers() -> void:
	_pillar_mesh = BoxMesh.new()
	_pillar_mesh.size = Vector3(0.5, 1.0, 0.5)
	_pillar_material = StandardMaterial3D.new()
	_pillar_material.albedo_color = Color(0.45, 0.47, 0.52)
	for gm in groups:
		var g: GroupState = groups[gm]
		if g.mover_src.is_empty():
			continue
		var src := g.mover_src
		var start: Vector3i = src["cell"]
		var end: Vector3i = g.path_end if g.path_end != null else start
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
		var m := Mover.new()
		m.grid = gm
		m.group = g
		m.cube = src["item"] == Tiles.MOVER_CUBE
		m.normal = src["normal"]
		m.ob = src["ob"]
		m.mesh_xf = lib.get_item_mesh_transform(src["item"])
		m.node = mi
		m.start = start
		m.end = end
		m.dir = Vector3i(signi(diff.x), signi(diff.y), signi(diff.z))
		m.cell = start
		if g.lift_base != null:
			m.is_lift = true
			m.base = g.lift_base
			var pillar := MeshInstance3D.new()
			pillar.mesh = _pillar_mesh
			pillar.material_override = _pillar_material
			add_child(pillar)
			m.pillar = pillar
		movers.append(m)
		_add_mover_parts(m)
		m.place_at(Vector3(start))


# ---------------------------------------------------------------- questions

func has_plate(c: Vector3i, n: Vector3i) -> bool:
	return faces.has(GridMath.face_key(c, n))


func item_at(k: Vector3i) -> int:
	if faces.has(k):
		return faces[k].item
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
		var f: TileInfo = faces[k]
		if f.item in [Tiles.CUBE, Tiles.FRAGILE_CUBE, Tiles.LIFT_BASE, Tiles.MOVER_CUBE]:
			continue # cubes are added as whole boxes below
		if (Vector3(k) * 0.5).distance_to(center) > radius:
			continue
		var cell := f.cell
		var n := Vector3(k - cell * 2)
		var size := Vector3(0.98, 0.98, 0.98) - n.abs() * 0.96
		boxes.append(AABB(Vector3(k) * 0.5 - size * 0.5, size))
	for c in solid:
		if Vector3(c).distance_to(center) <= radius:
			boxes.append(AABB(Vector3(c) - Vector3(0.5, 0.5, 0.5) + shrink, Vector3.ONE - shrink * 2.0))
	return boxes


# Split A / Split B of the group the split switch at face k belongs to, "A" / "B" -> [cell, normal]
func split_targets(k: Vector3i) -> Dictionary:
	return _group_at(k).targets


func is_mover_face(k: Vector3i, m: Mover) -> bool:
	return faces.has(k) and faces[k].mover == m


# The group the tile on face k was painted in
func _group_at(k: Vector3i) -> GroupState:
	return groups[faces[k].grid]


# ---------------------------------------------------------------- changes

# A soft or heavy switch at face k was pressed
func press_switch(k: Vector3i) -> void:
	_group_at(k).press()


func break_face(k: Vector3i) -> void:
	var f: TileInfo = faces[k]
	var c := f.cell
	var gm := f.grid
	# Remember everything that is removed so restore_broken_tiles can put it back
	var removed := {}
	if f.item == Tiles.FRAGILE_CUBE:
		# Remove the whole cube, every face that still belongs to it
		for fk in faces:
			if faces[fk].item == Tiles.FRAGILE_CUBE and faces[fk].cell == c:
				removed[fk] = faces[fk]
	else:
		removed[k] = f
	var t := BrokenTile.new()
	t.grid = gm
	t.cell = c
	t.item = gm.get_cell_item(c)
	t.ori = gm.get_cell_item_orientation(c)
	t.faces = removed
	t.solid = solid.get(c)
	broken.append(t)
	for fk in removed:
		faces.erase(fk)
	solid.erase(c)
	gm.set_cell_item(c, GridMap.INVALID_CELL_ITEM)


# Puts back every fragile tile broken since the last call (used on respawn)
func restore_broken_tiles() -> void:
	for t in broken:
		t.grid.set_cell_item(t.cell, t.item, t.ori)
		for fk in t.faces:
			faces[fk] = t.faces[fk]
		if t.solid != null:
			solid[t.cell] = t.solid
	broken.clear()


# Shows or hides every bridge. held: face keys that small cubes are resting on,
# a signal switch flips its group's bridges while it is held.
# Logic changes right away, only the visuals are animated.
func update_bridges(held: Array[Vector3i]) -> void:
	for gm in groups:
		var g: GroupState = groups[gm]
		var signal_held := false
		for k in held:
			if g.signals.has(k):
				signal_held = true
		g.held = signal_held
		var shown: bool = g.on != signal_held
		var i := 0
		for b in g.bridges:
			if shown:
				faces[b.key] = TileInfo.new(Tiles.BRIDGE, gm, b.cell)
			else:
				faces.erase(b.key)

			if not bridges_ready:
				b.shown = shown
				b.set_instant(shown)
			elif b.shown != shown:
				b.shown = shown
				if g.bridge_style == GroupState.BridgeStyle.TOGGLE:
					b.animate_slide(shown)
				else:
					# Small delay per tile so the bridge builds up one plate after another
					b.animate_rise(shown, i * 0.06)
					i += 1


# ---------------------------------------------------------------- state

# Everything a move can change in the level: broken tiles, switch states and movers.
# Broken tiles are stored by one of their face keys, groups and movers by GridMap name,
# so the state survives a scene reload.
func get_state() -> Dictionary:
	var keys: Array[Vector3i] = []
	for t in broken:
		keys.append(t.faces.keys()[0])
	var on := {}
	for gm in groups:
		on[gm.name] = groups[gm].on
	var mv := {}
	for m in movers:
		mv[m.grid.name] = [m.cell, m.heading]
	return { "broken": keys, "on": on, "movers": mv }


# Applies get_state() to a freshly loaded level, before the bridges are updated
func set_state(s: Dictionary) -> void:
	for k in s["broken"]:
		if faces.has(k):
			break_face(k)
	for gm in groups:
		if s["on"].has(gm.name):
			groups[gm].on = s["on"][gm.name]
	for m in movers:
		var gname: String = m.grid.name
		if s.get("movers", {}).has(gname):
			_remove_mover_parts(m)
			m.cell = s["movers"][gname][0]
			m.heading = s["movers"][gname][1]
			_add_mover_parts(m)
			m.place_at(Vector3(m.cell))


# ---------------------------------------------------------------- movers in the tables

# The mover's faces and solid cells (moving cube, lift pillar) in its current cell
func _add_mover_parts(m: Mover) -> void:
	var gm := m.grid
	var item := Tiles.MOVER_CUBE if m.cube else Tiles.MOVER_SLAB
	for k in m.faces():
		faces[k] = TileInfo.new(item, gm, m.cell, m)
	if m.cube:
		solid[m.cell] = TileInfo.new(Tiles.MOVER_CUBE, gm, m.cell, m)
	m.pillar_cells = m.pillar_cells_for(m.cell)
	for c in m.pillar_cells:
		solid[c] = TileInfo.new(Tiles.LIFT_BASE, gm, c, m)


func _remove_mover_parts(m: Mover) -> void:
	for k in m.faces():
		if is_mover_face(k, m):
			faces.erase(k)
	for c in [m.cell] + m.pillar_cells:
		if solid.has(c) and solid[c].mover == m:
			solid.erase(c)


# Starts a step to next: while it runs the mover has no faces (nothing can land on it),
# and the cells it moves through plus the ones its riders move into are blocked
func begin_mover_step(m: Mover, next: Vector3i, rider_cells: Array[Vector3i]) -> void:
	_remove_mover_parts(m)
	var blocked: Array[Vector3i] = []
	blocked.append_array(rider_cells)
	blocked.append_array(m.pillar_cells_for(m.cell))
	blocked.append_array(m.pillar_cells_for(next))
	if m.cube:
		blocked.append(m.cell)
		blocked.append(next)
	m.transit = []
	for c in blocked:
		if not solid.has(c):
			solid[c] = TileInfo.new(Tiles.MOVER_CUBE, m.grid, c, m, true)
			m.transit.append(c)
	m.moving = true


func end_mover_step(m: Mover, next: Vector3i) -> void:
	for c in m.transit:
		if solid.has(c) and solid[c].transit:
			solid.erase(c)
	m.transit = []
	m.cell = next
	_add_mover_parts(m)
	m.moving = false
