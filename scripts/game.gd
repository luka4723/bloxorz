class_name Game
extends Node3D

# Rolling block prototype with switchable gravity, switches, bridges and splitting.
# This script holds the game rules: moving, falling, splitting, merging and winning.
# The level layout lives in World (scripts/world.gd), pieces draw and animate
# themselves (scripts/piece.gd).
# A piece is either the full block (two cells) or a small cube after a split (one cell),
# and every piece has its own gravity.

signal status_changed(piece_index: int, piece_count: int, wall_climb: bool, edge_wrap: bool, gravity: Vector3i)
signal won
signal state_changed(text: String)
signal notice(text: String)

const ROLL_TIME := 0.18
const FALL_STEP_TIME := 0.05
const MAX_FALL := 25
const PIECE_SCENE := preload("res://scenes/piece.tscn")

# Every action since the game started, as world directions, so a session can be replayed exactly.
# Static so it survives the scene reload on restart.
static var history: Array[String] = []
# Snapshots taken before every move, undo reloads the scene and applies the last one.
# Static so it survives that reload, undo also takes back a fall into the void.
static var undo_stack: Array[Dictionary] = []
static var pending_restore := {}

# Leaning toward a wall that does not accept the block: it tips until it touches and comes back
const BUMP_TIME := 0.14             # duration for a tiny lean, bigger leans take longer
const BUMP_TIME_PER_RAD := 0.35     # extra time per radian of lean
const BUMP_MAX_ANGLE := PI / 4      # lean limit when nothing is touched earlier
const BUMP_OVER_ANGLE := 0.44       # limit when leaning over the top of a short wall (about 25 degrees)
const BUMP_MIN_LEAN := 0.14         # smaller leans are not worth showing (about 8 degrees), try another reaction
const BUMP_MARGIN := 0.02           # radians to stop before actually touching, about 1 degree
const SQUASH_AMOUNT := 0.15         # when there is no room to lean, the piece squashes this much against the wall
const SWEEP_STEP := PI / 36         # rolls are checked for collisions every 5 degrees along the way

# Falling into the void and back onto the spawn point
const VOID_FALL_TIME := 0.7
const VOID_CLEARANCE_MARGIN := 1.15 # keep the last rendered frame clear before teleporting
const RESPAWN_DELAY := 0.0 # pause in the dark before the block drops in, 0 for none
const RESPAWN_TIME := 0.9
const VOID_LIGHT_SHARPNESS := 4.0 # the lights dim along with the fall instead of only at its end
const RESPAWN_HEIGHT := 40.0 # minimum clearance, extended for tall or wide levels

# Beating a level: the block crouches and shoots up out of the level, then the next
# level is loaded and the block comes down onto its start
const WIN_PAUSE := 0.3        # a moment on the goal first, so the camera can finish turning to it
const LAUNCH_CROUCH := 0.3    # crouch before the jump, it sinks slowly and springs back fast
const LAUNCH_SQUASH := 0.35   # how much shorter the block gets in the crouch
const LAUNCH_STRETCH := 0.15  # how much longer it gets as it takes off, 0 for none
const LAUNCH_TIME := 0.6      # flight out of the level
const LAUNCH_MARGIN := 1.1    # the level is out of view a little before the flight ends
const ARRIVE_TIME := 0.9      # coming down onto the start of the next level
const ARRIVE_SQUASH := 0.12   # small squash when it lands there
const ARRIVE_SQUASH_TIME := 0.18

# The usual way to the next level: the block hops up and falls back onto the same spot while
# the level slides out to the left of the screen and the next one comes in from the right
# under it (see _hop). The next level starts the same as when it is started on its own.
# The hop is a throw with constant gravity, it is made longer (and so higher) until no tile
# of either level passes through the block. When even the longest hop does not fit the high
# jump above is used instead.
const HOP_GRAVITY := 30.0     # units per second squared
const HOP_MIN_TIME := 1.2     # shortest hop, HOP_GRAVITY * time^2 / 8 = 5.4 units high
const HOP_MAX_TIME := 2.0     # longest hop, 15 units high
const HOP_TIME_STEP := 0.05   # the hop is tried this much longer each time
const HOP_SLIDE_FROM := 0.12  # part of the hop in which the levels slide, they stand still
const HOP_SLIDE_TO := 0.88    # at the take off and the landing so the block is never touched there
const HOP_STRETCH := 0.12
const HOP_SAMPLES := 96       # steps of the hop checked for tiles passing through the block
const HOP_GAP := 1.0          # at least this much space between the two levels while they slide
# When the next level starts in another view than the current one (see _hop) this level
# slides out first, speeding up, then the view turns to the next level's start while neither
# level is on screen, then the next level slides in, slowing down
const HOP_SEQ_OUT_FROM := 0.06
const HOP_SEQ_OUT_TO := 0.42
const HOP_TURN_FROM := 0.42
const HOP_TURN_TO := 0.58
const HOP_SEQ_IN_FROM := 0.58
const HOP_SEQ_IN_TO := 0.94
const HOP_CAMERA_FREE := 5.5   # the camera follows a hop only above this height, so the block stays on screen

# Beating the last level: a bigger jump out of the screen, then the level select slides up
# over the empty view (see _final_flight)
const FINAL_CROUCH := 0.45
const FINAL_SQUASH := 0.45
const FINAL_STRETCH := 0.25
const FINAL_LAUNCH_TIME := 1.2
const FINAL_MARGIN := 1.3
const LEVEL_SELECT := "res://scenes/level_select.tscn"
const MENU_SLIDE_DELAY := 0.5 # seconds after the jump starts, the block is out of view by then
const MENU_SLIDE_TIME := 0.7

# Frames longer than this are reported in debug builds, see _process (not the first few, the
# level is still loading then)
const HITCH_REPORT_TIME := 0.1
var _frames_since_load := 0

# Portals: the block sinks into one, waits a moment and comes up out of the other
const PORTAL_IN_TIME := 0.22
const PORTAL_PAUSE := 0.12
const PORTAL_OUT_TIME := 0.25

# Moving platforms and lifts (see World movers)
const MOVER_STEP_TIME := 0.45 # time to move one cell
const MOVER_PAUSE := 0.2      # wait between two cells
const MOVER_END_PAUSE := 0.8  # wait at each end of the path
# Movement keys and the screen direction each one rolls toward (x = right, y = up)
const MOVE_KEYS := {
	"move_forward": Vector2(0, 1),
	"move_back": Vector2(0, -1),
	"move_right": Vector2(1, 0),
	"move_left": Vector2(-1, 0),
}

# Developer keys: N next level, C copy state, Ctrl+Z undo, 1 / 2 toggle the sticking rules.
# Off in the game the players get, turn on while making levels
const DEV_KEYS := false

# Toggle the two sticking rules to compare how they feel
@export var allow_wall_climb := true # rolling into a wall sticks the block to it
@export var allow_edge_wrap := true  # rolling off an edge wraps onto the side face below

# Levels in play order, winning one loads the next (scenes in levels/)
@export var levels: Array[PackedScene] = []
# Index into levels, static so it survives the scene reload
static var level_index := 0
# Set when a win loads the next level, the new scene then brings the block down onto the start.
# Static so it survives the scene reload
static var arriving := false
# Pose of the block at the end of the jump, the next level starts it in the same pose
static var arrive_basis := Basis()
# Set together with arriving when the block came by the hop, it already stands on the start then
static var arrive_by_hop := false

var pieces: Array[Piece] = []
var active: Piece
var game_over := false

# A move pressed while the active piece rides a platform step, done when the step ends
var queued_event: InputEvent

var world: World
@onready var cam: FollowCamera = $Camera
@onready var pieces_root: Node3D = $Pieces

# The lights of the scene (not the ambient light) dim while a piece falls out of the
# level and come back while it drops onto the spawn point. 1 is full light, 0 dark.
var light_level := 1.0: set = _set_light_level
var _light_energy := {} # Light3D -> its energy at full light
var _light_tween: Tween


func _ready() -> void:
	# A skin can give the outline its own color. A copy of the material, the shared one keeps
	# its color for when the skin is switched off
	var skin := Skins.current()
	if skin != null and skin.use_outline_color:
		var outline := $Camera/Outline as MeshInstance3D
		var mat := outline.material_override.duplicate() as ShaderMaterial
		mat.set_shader_parameter("outline_color", skin.outline_color)
		outline.material_override = mat
	# The level is added here, its _ready reads the GridMaps before add_child returns
	level_index = clampi(level_index, 0, levels.size() - 1)
	world = levels[level_index].instantiate() as World
	world.name = "Level"
	add_child(world)
	cam.world = world
	cam.pieces = pieces # the same array, so the camera always sees the current pieces
	for l in find_children("*", "Light3D", true, false):
		if not pieces_root.is_ancestor_of(l):
			_light_energy[l] = (l as Light3D).light_energy
	# Remember it now, pending_restore is cleared once it is applied
	var fresh := pending_restore.is_empty()
	if not fresh:
		apply_snapshot(pending_restore)
		pending_restore = {}
	else:
		set_active(add_piece(world.start_cells, world.start_gravity))
	refresh_world()
	world.bridges_ready = true
	# A fresh level start turns to the level's start view, undo keeps the view the player had
	cam.snap_to_target(fresh)
	world.warm_up_see_through(active.global_position)
	if arriving:
		arriving = false
		_arrive(active)
	if fresh:
		SoundEffects.play(SoundEffects.level_start, SoundEffects.level_start_volume_db, SoundEffects.level_start_bus)


# ---------------------------------------------------------------- pieces

func add_piece(cs: Array[Vector3i], g: Vector3i) -> Piece:
	var p: Piece = PIECE_SCENE.instantiate()
	p.setup(cs, g)
	pieces_root.add_child(p)
	p.set_light_scale(light_level)
	pieces.append(p)
	return p


func remove_piece(p: Piece) -> void:
	pieces.erase(p)
	p.queue_free()


func set_active(p: Piece) -> void:
	if active != null and is_instance_valid(active):
		active.set_highlighted(false)
	active = p
	cam.target = p
	p.set_highlighted(true)
	update_hud()


# Would cells cs overlap any piece other than p
func occupied_by_other(p: Piece, cs: Array[Vector3i]) -> bool:
	for o in pieces:
		if o == p:
			continue
		for c in cs:
			if o.cells.has(c):
				return true
	return false


# ---------------------------------------------------------------- movement

# Every move is a rotation around the bottom edge toward d.
# 90 degrees is a normal roll, 180 degrees wraps over a convex edge,
# and hitting a wall (concave edge) just switches gravity into the wall.
# Returns false if the piece did not move. climbing is set for the second half of a
# wall climb, then a refused move only returns false and the caller does the bump.
func try_move(p: Piece, d: Vector3i, climbing := false) -> bool:
	if not climbing:
		log_action(dir_name(d))
	var up := Vector3(-p.gravity)
	var axis := up.cross(Vector3(d))
	var pivot := GridMath.roll_pivot(p.cells, p.gravity, d)
	var rolled := GridMath.rotate_cells(p.cells, pivot, axis, PI / 2)

	if occupied_by_other(p, rolled):
		if not climbing:
			start_bump(p, pivot, axis, d)
		return false

	if world.front_blocked(p.cells, d) or world.plate_between(rolled) or world.any_solid(rolled):
		# Blocked by a wall the piece already touches. If it is big enough the piece
		# sticks to it and in the same move rolls on along the wall, away from the
		# surface it came from. If that roll is refused nothing changes.
		if not climbing and allow_wall_climb and world.supported(p.cells, d):
			var old_g := p.gravity
			p.gravity = d
			if try_move(p, -old_g, true):
				return true
			p.gravity = old_g
		if not climbing:
			start_bump(p, pivot, axis, d)
		return false

	# The landing cells are free, but the roll itself must not swing through anything
	# on the way (e.g. a cube above the landing spot that the top of the block would hit)
	if sweep_hit_angle(p, pivot, axis, 0.0, PI / 2) >= 0.0:
		if not climbing:
			start_bump(p, pivot, axis, d)
		return false

	if world.supported(rolled, p.gravity):
		start_roll(p, pivot, axis, PI / 2, rolled, p.gravity, false)
		return true

	# Wrapping over the edge only works if nothing is under the rolled position,
	# otherwise the piece would swing through that plate
	if allow_edge_wrap and not world.partly_supported(rolled, p.gravity):
		var wrapped := GridMath.rotate_cells(p.cells, pivot, axis, PI)
		if not world.plate_between(wrapped) and not world.any_solid(wrapped) and not occupied_by_other(p, wrapped) and world.supported(wrapped, -d) \
				and sweep_hit_angle(p, pivot, axis, PI / 2, PI) < 0.0:
			start_roll(p, pivot, axis, PI, wrapped, -d, false)
			return true

	# Nothing holds the piece, roll over and fall in the current gravity
	start_roll(p, pivot, axis, PI / 2, rolled, p.gravity, true)
	return true


# Reaction to a move that is refused. Only visual, the cells do not change.
# 1. If there is room, the piece tips toward d around its bottom edge until it touches
#    whatever blocks it, then comes back.
# 2. If the wall is right against it but lower than the piece, it leans over the top
#    edge of the wall instead (the bottom slides back a little).
# 3. If it cannot lean at all, it squashes against the wall and springs back.
func start_bump(p: Piece, pivot: Vector3, axis: Vector3, d: Vector3i) -> void:
	var a := axis.normalized()
	var angle := touch_angle(p, pivot, a) - BUMP_MARGIN
	if angle < BUMP_MIN_LEAN:
		var over = lean_over_pivot(p, d)
		if over != null:
			var over_angle := minf(touch_angle(p, over, a) - BUMP_MARGIN, BUMP_OVER_ANGLE)
			if over_angle >= BUMP_MIN_LEAN:
				pivot = over
				angle = over_angle

	if angle >= BUMP_MIN_LEAN:
		p.play_bump(pivot, a, angle, BUMP_TIME + BUMP_TIME_PER_RAD * angle)
	else:
		# Squash toward d, the face touching the wall stays in place
		var dv := Vector3(d)
		var b := p.global_transform.basis
		var half := p.half_size()
		var extent := absf(b.x.dot(dv)) * half.x + absf(b.y.dot(dv)) * half.y + absf(b.z.dot(dv)) * half.z
		p.play_squash(p.global_position + dv * extent, dv, SQUASH_AMOUNT, BUMP_TIME + 0.06)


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
		var blocked := world.has_plate(c, d) or world.solid.has(c + d)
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
	var half := p.half_size()
	var boxes := _obstacles_near(p, pivot)
	var t0 := p.global_transform
	if not _tipped_hits(t0, pivot, axis, BUMP_MAX_ANGLE, boxes, half):
		return BUMP_MAX_ANGLE
	var lo := 0.0
	var hi := BUMP_MAX_ANGLE
	for i in 10:
		var mid := (lo + hi) * 0.5
		if _tipped_hits(t0, pivot, axis, mid, boxes, half):
			hi = mid
		else:
			lo = mid
	return lo


# First angle between from and to at which tipping around pivot hits something,
# or -1.0 if the whole rotation is free. Checked in small steps, because something
# in the middle of the swing can be hit even when the start and the end are free,
# then the first hit is narrowed down by bisection.
func sweep_hit_angle(p: Piece, pivot: Vector3, axis: Vector3, from: float, to: float) -> float:
	var half := p.half_size()
	var boxes := _obstacles_near(p, pivot)
	var t0 := p.global_transform
	var a := axis.normalized()
	var prev := from
	var angle := from
	while angle < to - 0.0001:
		angle = minf(angle + SWEEP_STEP, to)
		if _tipped_hits(t0, pivot, a, angle, boxes, half):
			var lo := prev
			var hi := angle
			for i in 8:
				var mid := (lo + hi) * 0.5
				if _tipped_hits(t0, pivot, a, mid, boxes, half):
					hi = mid
				else:
					lo = mid
			return lo
		prev = angle
	return -1.0


# Plates, cubes and other pieces near pivot as boxes, for the collision tests above
func _obstacles_near(p: Piece, pivot: Vector3) -> Array[AABB]:
	var boxes := world.obstacle_boxes(pivot, 3.0)
	for o in pieces:
		if o == p:
			continue
		for c in o.cells:
			boxes.append(AABB(Vector3(c) - Vector3(0.48, 0.48, 0.48), Vector3(0.96, 0.96, 0.96)))
	return boxes


func _tipped_hits(t0: Transform3D, pivot: Vector3, axis: Vector3, angle: float, boxes: Array[AABB], half: Vector3) -> bool:
	var t := t0.translated(-pivot).rotated(axis, angle).translated(pivot)
	for b in boxes:
		if GridMath.box_overlaps_aabb(t, half, b):
			return true
	return false


func start_roll(p: Piece, pivot: Vector3, axis: Vector3, angle: float, new_cells: Array[Vector3i], new_g: Vector3i, then_fall: bool) -> void:
	# Logic state changes right away, the animation only catches up visually
	p.cells = new_cells
	p.gravity = new_g
	var done := func() -> void:
		if then_fall:
			start_fall(p)
		else:
			on_landed(p)
	p.play_roll(pivot, axis, angle, ROLL_TIME * angle / (PI / 2), done)
	SoundEffects.play(SoundEffects.player_move, SoundEffects.player_move_volume_db, SoundEffects.player_move_bus)


func start_fall(p: Piece) -> void:
	# A platform on its way under the piece catches it: the piece waits in the air until
	# the platform's step ends, then lands on it (see _finish_mover_step)
	if _mover_arriving_under(p):
		p.waiting_for_mover = true
		return

	# A lying block hanging half over a ledge first tips over it, then falls
	if _can_tip(p, p.cells):
		var tip := _tip(p, p.cells)
		start_roll(p, tip[0], tip[1], PI / 2, tip[2], p.gravity, true)
		return

	var cs: Array[Vector3i] = p.cells.duplicate()
	var steps := 0
	var landed := false
	while steps < MAX_FALL:
		if world.supported(cs, p.gravity):
			landed = true
			break
		if world.partly_supported(cs, p.gravity):
			# Only one half comes down on something: it lands there and then tips over
			# the edge like a block rolled half over a ledge (the first case above).
			# If it has no room to tip it is wedged, and counts as lost.
			landed = steps > 0 and _can_tip(p, cs)
			break
		var next: Array[Vector3i] = []
		for c in cs:
			next.append(c + p.gravity)
		cs = next
		steps += 1

	if not landed:
		# Into the void, keeps falling for a while and then respawns
		var to_spawn := func() -> void:
			# Skipped if another piece already triggered a respawn and removed this one
			if pieces.has(p):
				respawn(p)
		var clearance := _transition_clearance(p.global_position, Vector3(p.gravity), cam.global_basis)
		p.play_void(Vector3(p.gravity), clearance * VOID_CLEARANCE_MARGIN, VOID_FALL_TIME, to_spawn)
		SoundEffects.play(SoundEffects.void_fall, SoundEffects.void_fall_volume_db, SoundEffects.void_fall_bus)
		cam.start_void_wind(p, VOID_FALL_TIME + RESPAWN_DELAY + RESPAWN_TIME)
		cam.follow_transition()
		fade_lights(0.0, VOID_FALL_TIME, Tween.EASE_IN, 0.0, VOID_LIGHT_SHARPNESS)
		return

	var duration := maxf(steps, 1) * FALL_STEP_TIME
	var done := func() -> void:
		p.cells = cs
		if steps > 0 and duration > SoundEffects.hard_landing_min_air_time:
			SoundEffects.play(SoundEffects.hard_landing, SoundEffects.hard_landing_volume_db, SoundEffects.hard_landing_bus)
		if world.supported(cs, p.gravity):
			on_landed(p)
		else:
			start_fall(p) # came down with one half on an edge, tips over it
	p.play_fall(GridMath.cells_center(cs), duration, done)


# Lying with only one half on something, and room to tip over that edge
func _can_tip(p: Piece, cs: Array[Vector3i]) -> bool:
	if cs.size() != 2 or world.supported(cs, p.gravity) or not world.partly_supported(cs, p.gravity) \
			or GridMath.is_standing(cs, p.gravity):
		return false
	var tipped: Array[Vector3i] = _tip(p, cs)[2]
	return not world.plate_between(tipped) and not world.any_solid(tipped) and not occupied_by_other(p, tipped)


# [pivot, axis, cells after] of tipping cells cs over the edge of the supported half
func _tip(p: Piece, cs: Array[Vector3i]) -> Array:
	var c: Vector3i = cs[0] if world.has_plate(cs[0], p.gravity) else cs[1]
	var e := cs[0] + cs[1] - c - c # from the supported half to the hanging one
	var pivot := Vector3(c) + Vector3(e) * 0.5 + Vector3(p.gravity) * 0.5
	var axis := Vector3(-p.gravity).cross(Vector3(e))
	return [pivot, axis, GridMath.rotate_cells(cs, pivot, axis, PI / 2)]


# ---------------------------------------------------------------- rules

# Called whenever a piece comes to rest on new faces (after a roll, a fall or sticking to a wall)
func on_landed(p: Piece) -> void:
	var full_standing := not p.is_small() and GridMath.is_standing(p.cells, p.gravity)
	if full_standing:
		var k := GridMath.face_key(GridMath.bottom_cell(p.cells, p.gravity), p.gravity)
		var item := world.item_at(k)
		if item == Tiles.FRAGILE or item == Tiles.FRAGILE_CUBE:
			# Fragile tiles only break under the full block standing upright
			world.break_face(k)
			cam.shake(0.3)
			start_fall(p)
			return
		if item == Tiles.GOAL:
			win(p)
			return
		if item == Tiles.SPLIT and split(p, k):
			world.play_press(k)
			refresh_world()
			return
		if item == Tiles.PORTAL and teleport(p, k):
			return
	elif p.is_small():
		# A small cube (half of a split block) goes through portals too
		var k := GridMath.face_key(p.cells[0], p.gravity)
		if world.item_at(k) == Tiles.PORTAL and teleport(p, k):
			return

	for k in world.resting_faces(p.cells, p.gravity):
		var item := world.item_at(k)
		if item == Tiles.SOFT or (item == Tiles.HEAVY and full_standing):
			world.press_switch(k)
			if item == Tiles.HEAVY:
				cam.shake(0.25)
		elif item == Tiles.SIGNAL and p.is_small():
			world.play_press(k)

	try_merge(p)
	refresh_world()


# Replaces the full block with two small cubes standing on the Split A and Split B
# tiles of the group the split switch at face k belongs to
func split(p: Piece, k: Vector3i) -> bool:
	var targets := world.split_targets(k)
	if not targets.has("A") or not targets.has("B"):
		return false
	SoundEffects.play(SoundEffects.split_teleport, SoundEffects.split_teleport_volume_db, SoundEffects.split_teleport_bus)
	remove_piece(p)
	var cells_a: Array[Vector3i] = [targets["A"][0]]
	var cells_b: Array[Vector3i] = [targets["B"][0]]
	var a := add_piece(cells_a, targets["A"][1])
	add_piece(cells_b, targets["B"][1])
	set_active(a)
	return true


# Sends the full block standing on the portal at face k, or a small cube resting on it, to the
# other portal of its group. It sinks into this portal and comes up out of the other one
# standing on it, with the gravity of that portal (so a portal on a wall sticks the block to the wall).
# Coming out does not send it back, the block has to step off and on again.
# False when the group has no working pair or the space over the other portal is taken.
func teleport(p: Piece, k: Vector3i) -> bool:
	var other := world.portal_pair(k)
	if other.is_empty():
		return false
	var c: Vector3i = other[0]
	var n: Vector3i = other[1]
	var to := GridMath.face_key(c, n)
	# On a plate the block stands inside the plate's cell, on a portal painted into a cube's
	# cell (facing out of the cube) it stands outside it, like on a goal (see World._add_goal_lights)
	var out := n if world.solid.has(c) else -n
	var bottom := c + out if world.solid.has(c) else c
	var cs: Array[Vector3i] = [bottom]
	if not p.is_small():
		cs.append(bottom + out)
	if world.any_solid(cs) or world.plate_between(cs) or occupied_by_other(p, cs):
		return false
	SoundEffects.play(SoundEffects.portal_teleport, SoundEffects.portal_teleport_volume_db, SoundEffects.portal_teleport_bus)
	world.play_portal(k)
	var come_out := func() -> void:
		p.cells = cs
		p.gravity = -out
		p.global_transform = Transform3D(GridMath.basis_for_cells(cs), GridMath.cells_center(cs))
		world.play_portal(to)
		p.play_portal_out(PORTAL_OUT_TIME, PORTAL_PAUSE, func() -> void:
			p.play_land_squash()
			# A small cube that comes out next to the other half joins it like after a roll
			if p.is_small():
				try_merge(p)
			refresh_world())
	p.play_portal_in(PORTAL_IN_TIME, come_out)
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
			remove_piece(o)
			remove_piece(p)
			set_active(add_piece(cs, g))
			return


# Brings bridges up to date and drops every idle piece that lost its support
func refresh_world() -> void:
	# Signal switches are held by the small cubes resting on them
	var held: Array[Vector3i] = []
	for p in pieces:
		if p.is_small():
			held.append(GridMath.face_key(p.cells[0], p.gravity))
	world.update_bridges(held)
	# Fragile tiles stop floating under a piece
	var resting: Array[Vector3i] = []
	for p in pieces:
		resting.append_array(world.resting_faces(p.cells, p.gravity))
	world.set_occupied(resting)
	for p in pieces.duplicate():
		if not p.is_animating() and not p.carried and not world.supported(p.cells, p.gravity):
			start_fall(p)
	update_hud()


func win(p: Piece) -> void:
	game_over = true
	SoundEffects.play(SoundEffects.level_end, SoundEffects.level_end_volume_db, SoundEffects.level_end_bus)
	SaveGame.complete_level(level_index)
	RunStats.level_beaten(level_index)
	won.emit()
	var next := _final_flight if level_index == levels.size() - 1 else _launch
	get_tree().create_timer(WIN_PAUSE, false).timeout.connect(next.bind(p))


# The block crouches and shoots up out of the level, the camera flies along with it.
# On the way the block and the camera turn together to the view the next level starts
# with, so when the next level is loaded (once this one is out of view) the block and
# the light on it look exactly the same. There _arrive brings the block down.
func _launch(p: Piece) -> void:
	if not is_instance_valid(p):
		return
	var up := Vector3(-p.gravity)
	# The start of the next level, read without adding it to the game
	var next_gravity := Vector3i(0, -1, 0)
	var next_turns := 0
	var next_world := levels[(level_index + 1) % levels.size()].instantiate() as World
	if next_world != null:
		next_gravity = World.start_gravity_of(next_world)
		next_turns = next_world.start_view_turns
		ColorFilter.fade_level_hue(next_world.hue_shift)
	var load_next := func() -> void:
		arrive_basis = p.global_basis
		arriving = true
		next_level()
	var fly := func() -> void:
		if next_world != null and _hop(p, next_world):
			return
		var to_next := cam.turn_with_target(FollowCamera.start_frame(next_gravity, next_turns))
		# Measured for the view the camera ends up in
		var distance := _transition_clearance(p.global_position, up, cam.target_basis(), 0.0)
		p.play_launch(up, distance * LAUNCH_MARGIN, LAUNCH_TIME, load_next, to_next * p.global_basis, LAUNCH_STRETCH)
		cam.follow_transition()
	p.play_crouch(p.global_position - up * _half_extent(p, up), -up, LAUNCH_SQUASH, LAUNCH_CROUCH, fly)


# The hop to the next level (see HOP_GRAVITY). next is the next level, instantiated but not
# added yet. While the block is in the air this level slides out to the left of the screen and
# the next one comes in from the right, so its start ends up under the block. When the block
# lands the scene is reloaded with the next level, which then looks exactly the same, and the
# level is the same as when it is started on its own (its start view, gravity and pose).
# If the next level starts in the view the camera has now, both slide together like on a belt.
# Otherwise this level slides out first, then both levels are hidden and the view turns to the
# next level's start together with the block, so on screen nothing turns and the block keeps
# its pose and texture, only the light on it changes smoothly. Then the next level slides in
# from the right of its own view. Only the block's pose differs from a level started on its
# own, which only matters for the look of the texture.
# The hop is made long enough that no tile of this level (in its gravity) or of the next level
# (in its gravity) passes through the block. Returns false (and frees next) when no hop fits,
# then the caller does the high jump.
func _hop(p: Piece, next: World) -> bool:
	next.visible = false
	add_child(next) # its _ready reads the GridMaps, the tiles are needed for the checks below
	var up := Vector3(-p.gravity)
	var view := cam.global_basis
	# Right on screen, along the floor. Not a grid direction, the levels are only moved nodes
	var dir := (view.x - up * view.x.dot(up)).normalized()
	var center := GridMath.cells_center(p.cells)
	var start := GridMath.cells_center(next.start_cells)
	var base := center - start # where the next level ends up

	# The start of the next level, the same as snap_to_target and add_piece make it
	var frame_next := FollowCamera.start_frame(next.start_gravity, next.start_view_turns)
	var belt := frame_next.is_equal_approx(cam.frame)
	var up_next := Vector3(-next.start_gravity)
	var view_next := cam._transform_at(Vector3.ZERO, frame_next.get_rotation_quaternion()).basis
	var dir_next := (view_next.x - up_next * view_next.x.dot(up_next)).normalized()
	var turn := frame_next * cam.frame.inverse() # the block turns with the view, see above
	var basis_next := turn * p.global_basis
	# Parts of the hop in which the levels slide, and how (see _hop_ease)
	var out_slide := Vector3(HOP_SLIDE_FROM, HOP_SLIDE_TO, 0)
	var in_slide := Vector3(HOP_SLIDE_FROM, HOP_SLIDE_TO, 0)
	if not belt:
		out_slide = Vector3(HOP_SEQ_OUT_FROM, HOP_SEQ_OUT_TO, 1)
		in_slide = Vector3(HOP_SEQ_IN_FROM, HOP_SEQ_IN_TO, 2)
	var half := _world_half(p, p.global_basis)
	var half_next := _world_half(p, basis_next)

	var old_boxes := world.obstacle_boxes(Vector3.ZERO, INF)
	var new_boxes: Array[AABB] = []
	for b in next.obstacle_boxes(Vector3.ZERO, INF):
		new_boxes.append(AABB(b.position + base, b.size))
	var old_slab := _in_slab(old_boxes, _span(AABB(center - half, half * 2.0), up.cross(dir)), up.cross(dir))
	var new_slab := _in_slab(new_boxes, _span(AABB(center - half_next, half_next * 2.0), up_next.cross(dir_next)), up_next.cross(dir_next))

	# How far they slide: this level has to leave the view, the next one has to start out of its
	# view. On the belt both slide the same distance and never overlap
	var slide_out := _transition_clearance(center, dir, view, 0.0)
	var slide_in := _transition_clearance(start, -dir_next, view_next, 0.0, next)
	if belt:
		var old_front := -INF
		for b in old_boxes:
			old_front = maxf(old_front, _span(b, dir).y)
		var new_back := INF
		for b in new_boxes:
			new_back = minf(new_back, _span(b, dir).x)
		slide_out = maxf(maxf(slide_out, slide_in), old_front - new_back + HOP_GAP)
		slide_in = slide_out

	# The shortest hop that clears every tile, longer hops go higher. Each level only counts
	# while it is shown: without the belt this one until the turn and the next one after it
	var duration := HOP_MIN_TIME
	while _hop_hits(duration, center, up, half, old_slab, Vector3.ZERO, -dir * slide_out, out_slide, 0.0, 1.0 if belt else HOP_TURN_FROM) \
			or _hop_hits(duration, center, up_next, half_next, new_slab, dir_next * slide_in, Vector3.ZERO, in_slide, 0.0 if belt else HOP_TURN_TO, 1.0):
		duration += HOP_TIME_STEP
		if duration > HOP_MAX_TIME + 0.001:
			next.queue_free()
			return false

	var nothing_held: Array[Vector3i] = []
	next.update_bridges(nothing_held) # bridges as the level starts, like refresh_world with nothing held
	next.position = base + dir_next * slide_in
	next.visible = belt
	cam.hold_focus(center)
	var end_basis := p.global_basis
	if not belt:
		end_basis = cam.turn_with_target(frame_next) * p.global_basis
	var place := func(time: float) -> void:
		var s := time / duration
		world.position = -dir * slide_out * _hop_ease(out_slide, s)
		next.position = base + dir_next * slide_in * (1.0 - _hop_ease(in_slide, s))
		if not belt:
			# Both are out of view during the turn, hidden so they can't swing into it
			world.visible = s < HOP_TURN_FROM
			next.visible = s >= HOP_TURN_TO
		# A high hop lifts the camera, only the part above HOP_CAMERA_FREE
		var lift := p.global_position - center
		var over := lift.length() - HOP_CAMERA_FREE
		cam.hold_focus(center + lift.normalized() * over if over > 0.0 else center)
	var landed := func() -> void:
		place.call(duration)
		arrive_basis = p.global_basis
		arriving = true
		arrive_by_hop = true
		next_level()
	if belt:
		p.play_hop(up, HOP_GRAVITY, duration, landed, HOP_STRETCH, place)
	else:
		p.play_hop(up, HOP_GRAVITY, duration, landed, HOP_STRETCH, place, HOP_TURN_FROM, HOP_TURN_TO, end_basis)
	return true


# Does a tile of boxes pass through the block during the part time_from..time_to of a hop of
# this duration (see _hop)? The block is thrown along up from center, half is its half size
# along the world axes. The tiles move from from_offset to to_offset during the part slide of
# the hop (see _hop_ease). Each step is checked as a whole: the block's box covers its heights
# at both ends of the step and every tile box the distance it slides in it, so a fast tile
# can't skip over it.
func _hop_hits(duration: float, center: Vector3, up: Vector3, half: Vector3, boxes: Array[AABB],
		from_offset: Vector3, to_offset: Vector3, slide: Vector3, time_from: float, time_to: float) -> bool:
	var steps := maxi(1, ceili(HOP_SAMPLES * (time_to - time_from)))
	var prev := time_from
	for i in range(1, steps + 1):
		var s := lerpf(time_from, time_to, float(i) / steps)
		var h0 := Piece.hop_height(HOP_GRAVITY, duration, prev * duration)
		var h1 := Piece.hop_height(HOP_GRAVITY, duration, s * duration)
		var block := AABB(center + up * h0 - half, half * 2.0).merge(AABB(center + up * h1 - half, half * 2.0))
		var o0 := from_offset.lerp(to_offset, _hop_ease(slide, prev))
		var o1 := from_offset.lerp(to_offset, _hop_ease(slide, s))
		for b in boxes:
			if AABB(b.position + o0, b.size).merge(AABB(b.position + o1, b.size)).intersects(block):
				return true
		prev = s
	return false


# How far a level has slid (0 to 1) at part s of the hop. slide is the part of the hop it
# slides in (x to y) and how: z = 0 smoothly both ways, 1 speeding up, 2 slowing down
static func _hop_ease(slide: Vector3, s: float) -> float:
	var u := clampf((s - slide.x) / (slide.y - slide.x), 0.0, 1.0)
	match int(slide.z):
		1:
			return u * u
		2:
			return 1.0 - (1.0 - u) * (1.0 - u)
	return u * u * (3.0 - 2.0 * u)


# The boxes whose span along axis overlaps slab
func _in_slab(boxes: Array[AABB], slab: Vector2, axis: Vector3) -> Array[AABB]:
	var out: Array[AABB] = []
	for b in boxes:
		if _overlap(_span(b, axis), slab):
			out.append(b)
	return out


# Half size of the block along the world axes when it has basis b
func _world_half(p: Piece, b: Basis) -> Vector3:
	var h := p.half_size()
	return Vector3(
		absf(b.x.x) * h.x + absf(b.y.x) * h.y + absf(b.z.x) * h.z,
		absf(b.x.y) * h.x + absf(b.y.y) * h.y + absf(b.z.y) * h.z,
		absf(b.x.z) * h.x + absf(b.y.z) * h.y + absf(b.z.z) * h.z)


# Lowest and highest coordinate of box along axis (a unit vector, any direction)
func _span(box: AABB, axis: Vector3) -> Vector2:
	var c := box.get_center().dot(axis)
	var r := (box.size * 0.5).dot(axis.abs())
	return Vector2(c - r, c + r)


func _overlap(a: Vector2, b: Vector2) -> bool:
	return a.x < b.y and b.x < a.y


# The block comes down from above onto the start and the camera comes with it, so the
# level rises into view under it. Like the respawn drop, but the lights stay on.
# It starts in the pose it had at the end of the jump (see _launch).
func _arrive(p: Piece) -> void:
	var target := p.global_position
	var up := Vector3(-p.gravity)
	var end_basis := Basis(arrive_basis.x.round(), arrive_basis.y.round(), arrive_basis.z.round())
	if absf(end_basis.y.dot(up)) > 0.5:
		p.global_basis = arrive_basis
	else:
		end_basis = p.global_basis # not standing on the start, can't happen, keep the start pose
	if arrive_by_hop:
		# The hop already ended on the start, in its start view (see _hop). Only the landing
		# squash is left.
		arrive_by_hop = false
		p.global_basis = end_basis
		p.play_squash(target - up * _half_extent(p, up), -up, ARRIVE_SQUASH, ARRIVE_SQUASH_TIME)
		return
	var height := _transition_clearance(target, up, cam.target_basis(), 0.0)
	p.global_position = target + up * height
	cam.shift(up * height)
	var landed := func() -> void:
		p.play_squash(target - up * _half_extent(p, up), -up, ARRIVE_SQUASH, ARRIVE_SQUASH_TIME)
	p.play_land(target, end_basis, ARRIVE_TIME, landed)
	cam.follow_transition()


# After the last level the block crouches deeper and jumps out of the screen, the camera stays.
# Then the level select slides up from the bottom of the screen and pushes the level out at the
# top, and once it is in place the scene is switched to it (it looks the same, the background
# is shared).
func _final_flight(p: Piece) -> void:
	if not is_instance_valid(p):
		return
	var up := Vector3(-p.gravity)
	$HUD.hide()
	var fly := func() -> void:
		var distance := _transition_clearance(p.global_position, up, cam.target_basis(), 0.0)
		cam.hold_focus(p.global_position)
		p.play_launch(up, distance * FINAL_MARGIN, FINAL_LAUNCH_TIME, Callable(), p.global_basis, FINAL_STRETCH)
		var layer := CanvasLayer.new()
		layer.layer = 20
		add_child(layer)
		var menu := (load(LEVEL_SELECT) as PackedScene).instantiate() as Control
		layer.add_child(menu)
		menu.position.y = get_viewport().get_visible_rect().size.y
		# Up on screen, as far as the level has to go to leave the view at the top
		var screen_up := cam.global_basis.y
		var push := _transition_clearance(p.global_position, -screen_up, cam.global_basis, 0.0)
		var slide := create_tween().set_parallel()
		slide.tween_property(menu, "position:y", 0.0, MENU_SLIDE_TIME).set_delay(MENU_SLIDE_DELAY) \
				.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
		slide.tween_property(world, "position", screen_up * push, MENU_SLIDE_TIME).set_delay(MENU_SLIDE_DELAY) \
				.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
		slide.chain().tween_callback(_hand_over_menu.bind(menu))
	p.play_crouch(p.global_position - up * _half_extent(p, up), -up, FINAL_SQUASH, FINAL_CROUCH, fly)


# The level select that slid in becomes the current scene in the same frame. Loading it
# again with change_scene_to_file leaves one frame with no scene at all (a blink).
func _hand_over_menu(menu: Control) -> void:
	var tree := get_tree()
	var focused := get_viewport().gui_get_focus_owner()
	menu.get_parent().remove_child(menu)
	tree.root.add_child(menu)
	tree.current_scene = menu
	# Leaving the tree took the focus away, give it back to the same button
	if focused != null and menu.is_ancestor_of(focused):
		focused.grab_focus()
	queue_free()


# Distance from the center of the piece to its face in direction d (d along a grid axis)
func _half_extent(p: Piece, d: Vector3) -> float:
	var b := p.global_transform.basis
	var half := p.half_size()
	return absf(b.x.dot(d)) * half.x + absf(b.y.dot(d)) * half.y + absf(b.z.dot(d)) * half.z


# Falling into the void drops the full block back onto the spawn point from the sky.
# It keeps the pose it fell in, as seen on screen, and never turns on the way back:
# standing, it lands on the spawn plate; lying, with one half on it and the other
# wherever there is room, or on whatever is in the way (and then tips over as usual).
# Only a small cube grows into the standing block. The camera moves and turns along with it.
# The level keeps its state (bridges and switches stay as they are), only broken
# fragile tiles come back, so the level can never become unwinnable.
func respawn(p: Piece) -> void:
	# Finish the outgoing camera motion before moving both ends of the teleport.
	if cam.target == p:
		cam.finish_transition()
	if _light_tween != null:
		_light_tween.kill()
	light_level = 0.0
	log_action("pad")
	RunStats.add(level_index, "falls")
	for o in pieces.duplicate():
		if o != p:
			remove_piece(o)
	world.restore_broken_tiles()

	# Rotation that turns the old gravity into the spawn gravity. The piece and the camera
	# both turn by it at once, so on screen the piece keeps the pose it fell in: upright on
	# screen it lands upright, lying it lands lying the same way.
	var g_old := Vector3(p.gravity)
	var g_new := Vector3(world.start_gravity)
	var r := Basis.IDENTITY
	if g_old.dot(g_new) < -0.5:
		r = Basis(Vector3(GridMath.pick_forward(Vector3i(1, 0, 0), p.gravity)), PI)
	elif g_old.dot(g_new) < 0.5:
		r = Basis(g_old.cross(g_new).normalized(), PI / 2)
	var old_pos := p.global_position
	var b := r * p.global_transform.basis
	b = Basis(b.x.round(), b.y.round(), b.z.round())
	var end_basis := b
	var grow := false

	# Cells in that pose at the spawn point: standing on it, or lying with one half on it
	var spawn: Vector3i = world.start_cells[0] # the cell standing on the start plate
	var cells: Array[Vector3i] = world.start_cells.duplicate()
	if p.is_small():
		# A small cube from a split grows back into the full block during the drop.
		# A cube looks the same in every pose, so it can take the standing pose right away.
		end_basis = GridMath.basis_for_cells(cells)
		b = end_basis
		grow = true
	elif absf(b.y.dot(g_new)) < 0.5:
		# Lying: the other half goes on the side of the spawn with a plate under it,
		# else on a side where nothing stands, else on either one (it lands on what is there)
		var axis := Vector3i(b.y.round())
		var best := -1
		for d in [axis, -axis]:
			var pair: Array[Vector3i] = [spawn, spawn + d]
			var score := 0 # a cube there, the block comes down on top of it
			if not world.solid.has(spawn + d):
				if world.plate_between(pair):
					continue # a thin wall plate right between the two halves, nothing to land on
				score = 1
				if world.has_plate(spawn + d, world.start_gravity):
					score = 2
			if score > best:
				best = score
				cells = pair
		if best < 0:
			# Thin wall plates on both sides cut through where it would lie, only then it turns upright
			end_basis = GridMath.basis_for_cells(cells)

	# Drops from the sky along the spawn gravity onto the first thing in the way: the start
	# plate, or whatever stands where the other half comes down
	var cs: Array[Vector3i] = []
	for c in cells:
		cs.append(c - world.start_gravity * int(RESPAWN_HEIGHT))
	for i in int(RESPAWN_HEIGHT) * 2:
		if world.partly_supported(cs, world.start_gravity):
			break
		var next: Array[Vector3i] = []
		for c in cs:
			next.append(c + world.start_gravity)
		if world.any_solid(next) or world.plate_between(next):
			break
		cs = next
	cells = cs

	p.cells = cells
	p.gravity = world.start_gravity
	set_active(p)
	cam.start_void_wind(p, VOID_FALL_TIME + RESPAWN_DELAY + RESPAWN_TIME, VOID_FALL_TIME)

	var target := GridMath.cells_center(cells)
	# Measure the incoming view after the gravity rotation, not the outgoing one.
	var height := _transition_clearance(target, -g_new, r * cam.global_basis)
	var top := target - g_new * height
	p.global_transform = Transform3D(b, top)
	cam.shift(top - old_pos)
	cam.turn_at_once(r, top)

	# Lying half on something and half over nothing, it tips over or falls on as usual
	var landed := func() -> void:
		cam.finish_transition()
		cam.stop_void_wind()
		cam.shake(0.8)
		p.play_land_squash(true)
		if RESPAWN_TIME > SoundEffects.hard_landing_min_air_time:
			SoundEffects.play(SoundEffects.hard_landing, SoundEffects.hard_landing_volume_db, SoundEffects.hard_landing_bus)
		if _light_tween != null:
			_light_tween.kill()
		light_level = 1.0
		if world.supported(p.cells, p.gravity):
			on_landed(p)
		else:
			start_fall(p)
	p.play_land(target, end_basis, RESPAWN_TIME, landed, grow, RESPAWN_DELAY, true)
	cam.follow_transition()
	fade_lights(1.0, RESPAWN_TIME, Tween.EASE_OUT, RESPAWN_DELAY, Piece.LAND_SHARPNESS)


# How far a piece at origin has to move in direction so the whole level leaves the view,
# never less than minimum (the void fall and the respawn keep their old height on small levels).
# level is the current one unless given (the hop measures the next level too, origin in its cells)
func _transition_clearance(origin: Vector3, direction: Vector3, view: Basis, minimum := RESPAWN_HEIGHT, level: World = null) -> float:
	var viewport_size := cam.get_viewport().get_visible_rect().size
	var half_width := cam.project_position(Vector2.ZERO, 0.0).distance_to(
		cam.project_position(Vector2(viewport_size.x, 0.0), 0.0)) * 0.5
	var half_height := cam.project_position(Vector2.ZERO, 0.0).distance_to(
		cam.project_position(Vector2(0.0, viewport_size.y), 0.0)) * 0.5
	var axis := view.y
	var half_extent := half_height
	if absf(direction.dot(view.x)) / half_width > absf(direction.dot(view.y)) / half_height:
		axis = view.x
		half_extent = half_width
	var travel := direction.dot(axis)
	var distance := minimum
	for face: Dictionary in (world if level == null else level).faces.values():
		var height := (Vector3(face["cell"]) - origin).dot(axis)
		# Include tile thickness, outlines and camera settling beyond the screen edge.
		var edge := height + signf(travel) * (half_extent + 3.0)
		distance = maxf(distance, edge / travel)
	return distance


# R key and winning reload the scene, which resets everything including bridges
func restart(reason := "R") -> void:
	if not history.is_empty():
		log_action(reason)
	RunStats.add(level_index, "restarts")
	get_tree().reload_current_scene()


# Loads the next level, after the last one it starts over from the first.
# Undo snapshots belong to the old level, so they are dropped.
func next_level() -> void:
	level_index = (level_index + 1) % levels.size()
	undo_stack.clear()
	pending_restore = {}
	log_action("nivo:%d" % (level_index + 1))
	get_tree().reload_current_scene()


func is_busy() -> bool:
	if game_over:
		return true
	for p in pieces:
		if p.is_animating() or p.waiting_for_mover:
			return true
	return false


# ---------------------------------------------------------------- input

func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("restart"):
		restart()
		return
	if DEV_KEYS and event.is_action_pressed("next_level"):
		next_level()
		return
	if DEV_KEYS and event.is_action_pressed("copy_state"):
		DisplayServer.clipboard_set(copy_text())
		notice.emit("Stanje kopirano")
		return
	# Works during a fall too, so the move that dropped the block can be taken back
	if DEV_KEYS and event.is_action_pressed("undo"):
		undo()
		return
	if is_busy():
		return

	if event.is_action_pressed("switch_piece") and pieces.size() > 1:
		queued_event = null
		var i := pieces.find(active)
		set_active(pieces[(i + 1) % pieces.size()])
		SoundEffects.play(SoundEffects.piece_switch, SoundEffects.piece_switch_volume_db, SoundEffects.piece_switch_bus)
		log_action("kocka:%d" % (pieces.find(active) + 1))
		return

	# Riding a platform, or standing right next to one that is between two cells and
	# making a move that could pass through it: the move waits until the platform reaches
	# the next cell. Moves that stay clear of the platform go right away.
	var is_move := false
	var move_dir := Vector3i.ZERO
	for a: String in MOVE_KEYS:
		if event.is_action_pressed(a):
			is_move = true
			move_dir = cam.grid_dir(MOVE_KEYS[a], active.gravity)
	if is_move and (active.carried or (_next_to_moving_mover(active) and not _move_clear_of_movers(active, move_dir))):
		queued_event = event
		return

	# Movement keys follow the screen (x = right, y = up), the camera picks the grid direction
	var piece := active
	var g := active.gravity
	var before := take_snapshot()
	var moved := true

	if event.is_action_pressed("move_forward"):
		try_move(active, cam.grid_dir(Vector2(0, 1), g))
	elif event.is_action_pressed("move_back"):
		try_move(active, cam.grid_dir(Vector2(0, -1), g))
	elif event.is_action_pressed("move_right"):
		try_move(active, cam.grid_dir(Vector2(1, 0), g))
	elif event.is_action_pressed("move_left"):
		try_move(active, cam.grid_dir(Vector2(-1, 0), g))
	elif event.is_action_pressed("turn_left"):
		cam.turn(1)
		SoundEffects.play(SoundEffects.camera_turn, SoundEffects.camera_turn_volume_db, SoundEffects.camera_turn_bus)
		moved = false
	elif event.is_action_pressed("turn_right"):
		cam.turn(-1)
		SoundEffects.play(SoundEffects.camera_turn, SoundEffects.camera_turn_volume_db, SoundEffects.camera_turn_bus)
		moved = false
	elif DEV_KEYS and event.is_action_pressed("toggle_wall_climb"):
		allow_wall_climb = not allow_wall_climb
		log_action("zid:" + on_off(allow_wall_climb))
	elif DEV_KEYS and event.is_action_pressed("toggle_edge_wrap"):
		allow_edge_wrap = not allow_edge_wrap
		log_action("ivica:" + on_off(allow_edge_wrap))
	else:
		return
	# Only moves that changed something are undoable, a refused move only plays a bump.
	# Rolls and falls change the cells right away, so comparing snapshots is enough.
	if moved and take_snapshot() != before:
		undo_stack.append(before)
		RunStats.add(level_index, "moves")
		if piece.gravity != g:
			RunStats.add(level_index, "gravity")
	update_hud()


# ---------------------------------------------------------------- movers

# Steps every moving platform and lift whose pause is over. Groups with a signal switch
# only move while the signal is held, the others move all the time.
func _process(delta: float) -> void:
	# Debug aid: a frame that took much longer than usual is reported with what was going on,
	# so a stutter can be traced (only in debug builds, e.g. when run from the editor)
	_frames_since_load += 1
	if OS.is_debug_build() and delta > HITCH_REPORT_TIME and _frames_since_load > 3 and is_instance_valid(active):
		print("[stutter] frame took %d ms, block %s %s, animation '%s', see-through tiles %d, last action %s" % [
			int(delta * 1000.0), cell_str(active.cells[0]), "small" if active.is_small() else "full",
			active._anim, world._see_through.size() if world != null else -1, history.back() if not history.is_empty() else "-"])
	if game_over or world == null:
		return
	RunStats.add(level_index, "time", delta)
	for m in world.movers:
		if m["moving"]:
			continue
		m["timer"] -= delta
		if m["timer"] > 0.0:
			continue
		var g: Dictionary = m["group"]
		if not g["signals"].is_empty() and not g["held"]:
			continue
		_try_step_mover(m)


func _try_step_mover(m: Dictionary) -> void:
	var next := world.mover_next_cell(m)
	if next == m["cell"]:
		m["timer"] = 1.0 # no path, nothing to do
		return
	# A piece rolling onto the mover, or rolling or falling right next to it, finishes first.
	# Try again next frame.
	if _piece_settling_on(m) or _piece_busy_near(m, next):
		return
	var riders := _riders_of(m)
	if not _mover_path_clear(m, next, riders):
		m["timer"] = MOVER_PAUSE # something is in the way, wait and try again
		return
	var cell: Vector3i = m["cell"]
	var delta := next - cell
	var rider_cells: Array[Vector3i] = []
	for r in riders:
		for c in r.cells:
			rider_cells.append(c + delta)
	m["region"] = _mover_region(m, next)
	m["next"] = next
	world.begin_mover_step(m, next, rider_cells)
	for r in riders:
		r.play_carry(Vector3(delta), MOVER_STEP_TIME)
	world.animate_mover(m, next, MOVER_STEP_TIME, _finish_mover_step.bind(m, next, riders))


func _finish_mover_step(m: Dictionary, next: Vector3i, riders: Array[Piece]) -> void:
	var cell: Vector3i = m["cell"]
	var delta := next - cell
	m["region"] = []
	world.end_mover_step(m, next)
	for r in riders:
		if not pieces.has(r):
			continue
		var cs: Array[Vector3i] = []
		for c in r.cells:
			cs.append(c + delta)
		r.cells = cs
		r.end_carry()
	m["timer"] = MOVER_END_PAUSE if world.mover_at_end(m) else MOVER_PAUSE
	m.erase("next")
	# Pieces waiting in the air for this platform try again: they land on it now, keep
	# waiting for another platform or fall
	var waiting: Array[Piece] = []
	for p in pieces:
		if p.waiting_for_mover:
			p.waiting_for_mover = false
			waiting.append(p)
	# Pieces that were only partly on the mover lose their support and fall
	refresh_world()
	for p in waiting:
		if pieces.has(p) and not p.is_animating() and not p.waiting_for_mover:
			on_landed(p)
	if queued_event != null and is_instance_valid(active) and not active.carried:
		var ev := queued_event
		queued_event = null
		_unhandled_input(ev)


# Idle pieces resting only on faces of this mover, they ride along with it.
# That includes pieces stuck to a side of a moving cube.
func _riders_of(m: Dictionary) -> Array[Piece]:
	var out: Array[Piece] = []
	for p in pieces:
		if p.is_animating() or p.carried:
			continue
		var rest := world.resting_faces(p.cells, p.gravity)
		if rest.is_empty():
			continue
		var all_on := true
		for k in rest:
			if not world.is_mover_face(k, m):
				all_on = false
		if all_on:
			out.append(p)
	return out


# Is a piece in the middle of an animation that ends resting on this mover
func _piece_settling_on(m: Dictionary) -> bool:
	for p in pieces:
		if not p.is_animating():
			continue
		for k in world.resting_faces(p.cells, p.gravity):
			if world.is_mover_face(k, m):
				return true
	return false


# Cells a step from the mover's cell to next passes through: both positions of the
# moving part (both sides of a slab) and the lift pillar
func _mover_region(m: Dictionary, next: Vector3i) -> Array[Vector3i]:
	var cell: Vector3i = m["cell"]
	var out: Array[Vector3i] = [cell, next]
	if not m["cube"]:
		var n: Vector3i = m["normal"]
		out.append(cell + n)
		out.append(next + n)
	out.append_array(world.pillar_cells_for(m, cell))
	out.append_array(world.pillar_cells_for(m, next))
	return out


# Are any of cells within one cell (also diagonally) of any of region
func _near(cells: Array[Vector3i], region: Array) -> bool:
	for c in cells:
		for r in region:
			var rv: Vector3i = r
			var d := c - rv
			if absi(d.x) <= 1 and absi(d.y) <= 1 and absi(d.z) <= 1:
				return true
	return false


# Is p right next to a platform that is between two cells
func _next_to_moving_mover(p: Piece) -> bool:
	for m in world.movers:
		if m["moving"] and _near(p.cells, m.get("region", [])):
			return true
	return false


# Can p roll toward d right now even though a platform near it is between two cells.
# Only a plain roll that lands on a plate (so it does not fall, climb or wrap) and whose
# whole swing stays clear of every moving platform is sure not to pass through one.
# The box around the start and end cells holds the whole swing, one more layer along
# gravity holds the plates it lands on. Everything else waits for the platform like before.
func _move_clear_of_movers(p: Piece, d: Vector3i) -> bool:
	var axis := Vector3(-p.gravity).cross(Vector3(d))
	var pivot := GridMath.roll_pivot(p.cells, p.gravity, d)
	var rolled := GridMath.rotate_cells(p.cells, pivot, axis, PI / 2)
	if world.front_blocked(p.cells, d) or world.plate_between(rolled) or world.any_solid(rolled) \
			or not world.supported(rolled, p.gravity):
		return false
	var lo := p.cells[0]
	var hi := p.cells[0]
	for c: Vector3i in p.cells + rolled:
		lo = lo.min(c).min(c + p.gravity)
		hi = hi.max(c).max(c + p.gravity)
	for m in world.movers:
		if not m["moving"]:
			continue
		for r: Vector3i in m.get("region", []):
			if r.x >= lo.x and r.y >= lo.y and r.z >= lo.z and r.x <= hi.x and r.y <= hi.y and r.z <= hi.z:
				return false
	return true


# Is a piece (not riding this mover) falling right next to the step to next.
# Rolling pieces do not stop the mover, so a platform can arrive under a piece that jumps
# toward it: their cells already are the landing cells, _mover_path_clear checks those,
# and start_fall lets the piece wait for a platform that is on its way under it.
func _piece_busy_near(m: Dictionary, next: Vector3i) -> bool:
	var region := _mover_region(m, next)
	for p in pieces:
		if p.is_falling() and _near(p.cells, region):
			return true
	return false


# Will a platform that is moving right now put a face under p when its step ends
func _mover_arriving_under(p: Piece) -> bool:
	var below: Array[Vector3i] = []
	if p.cells.size() == 1 or GridMath.is_standing(p.cells, p.gravity):
		below.append(GridMath.face_key(GridMath.bottom_cell(p.cells, p.gravity), p.gravity))
	else:
		for c in p.cells:
			below.append(GridMath.face_key(c, p.gravity))
	for m in world.movers:
		if not m["moving"] or not m.has("next"):
			continue
		for k in world.mover_faces_at(m, m["next"]):
			if below.has(k):
				return true
	return false


# Can the mover and its riders move to next: no solid cell, plate or other piece in the way
func _mover_path_clear(m: Dictionary, next: Vector3i, riders: Array[Piece]) -> bool:
	var cell: Vector3i = m["cell"]
	var delta := next - cell
	var cells_to_check: Array[Vector3i] = world.pillar_cells_for(m, next)
	if m["cube"]:
		cells_to_check.append(next)
		var k := GridMath.face_key(cell, delta)
		if world.faces.has(k) and not world.is_mover_face(k, m):
			return false # a plate between the mover and the next cell
	else:
		# A slab lies on a face, nothing may be in the two cells on either side of it.
		# Except a piece that would rest on the slab there (it jumped toward the platform),
		# as long as the slab does not pass through that cell on the way (a lift moving
		# up or down sweeps through one cell).
		var n: Vector3i = m["normal"]
		for c in [next, next + n]:
			var swept: bool = (delta == n and c == next) or (delta == -n and c == next + n)
			for o in pieces:
				if riders.has(o) or not o.cells.has(c):
					continue
				var rests_on: bool = (c == next + n and o.gravity == -n) or (c == next and o.gravity == n)
				if swept or not rests_on:
					return false
	for r in riders:
		for c in r.cells:
			var dst := c + delta
			if r.cells.has(dst):
				continue
			cells_to_check.append(dst)
			var k := GridMath.face_key(c, delta)
			if world.faces.has(k) and not world.is_mover_face(k, m):
				return false # a plate the rider would be pushed through
	for c in cells_to_check:
		if world.solid.has(c) and not is_same(world.solid[c].get("mover"), m):
			return false
		for o in pieces:
			if not riders.has(o) and o.cells.has(c):
				return false
	return true


# ---------------------------------------------------------------- undo

# Everything a move can change: pieces and the level state
func take_snapshot() -> Dictionary:
	var ps := []
	for p in pieces:
		ps.append({ "cells": p.cells.duplicate(), "gravity": p.gravity })
	# The camera view is kept too, so undo does not throw the camera back to its first view
	return { "pieces": ps, "active": pieces.find(active), "world": world.get_state(), "camera": cam.frame }


# Called on a freshly loaded scene, before refresh_world
func apply_snapshot(s: Dictionary) -> void:
	world.set_state(s["world"])
	for d in s["pieces"]:
		var cs: Array[Vector3i] = []
		cs.assign(d["cells"])
		add_piece(cs, d["gravity"])
	cam.frame = s["camera"]
	set_active(pieces[clampi(s["active"], 0, pieces.size() - 1)])


func undo() -> void:
	if undo_stack.is_empty():
		return
	log_action("undo")
	RunStats.add(level_index, "undos")
	pending_restore = undo_stack.pop_back()
	get_tree().reload_current_scene()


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
		Tiles.GOAL: return "cilj"
		Tiles.FRAGILE, Tiles.FRAGILE_CUBE: return "krhka"
		Tiles.SOFT: return "meki prekidac"
		Tiles.HEAVY: return "teski prekidac"
		Tiles.SIGNAL: return "signal"
		Tiles.BRIDGE: return "most"
		Tiles.SPLIT: return "razdvajanje"
		Tiles.PORTAL: return "portal"
	return "plocica"


# Where the active piece is and what it rests on, shown in the HUD
func state_text() -> String:
	var p := active
	var shape := "kocka" if p.is_small() else ("stoji" if GridMath.is_standing(p.cells, p.gravity) else "lezi")
	var cs := []
	var under := []
	for c in p.cells:
		cs.append(cell_str(c))
		under.append(item_name(world.item_at(GridMath.face_key(c, p.gravity))))
	return "nivo: %d/%d\nblok: %s, %s\nispod: %s\ngravitacija: %s" % [
				level_index + 1, levels.size(),
				" ".join(cs), shape,
				" / ".join(under),
				dir_name(p.gravity)]


# State plus the whole history, which alone replays the session exactly
func copy_text() -> String:
	return "%s\npotezi (%d): %s" % [state_text(), history.size(), " ".join(history)]


func update_hud() -> void:
	if active == null:
		return
	status_changed.emit(pieces.find(active) + 1, pieces.size(), allow_wall_climb, allow_edge_wrap, active.gravity)
	state_changed.emit(state_text())


# ---------------------------------------------------------------- light

# Dims or brightens the lights to level `to` over `time` seconds
func fade_lights(to: float, time: float, easing := Tween.EASE_OUT, delay := 0.0, sharpness := Piece.TRANSITION_SHARPNESS) -> void:
	if _light_tween != null:
		_light_tween.kill()
	_light_tween = create_tween()
	if delay > 0.0:
		_light_tween.tween_interval(delay)
	var from := light_level
	_light_tween.tween_method(func(progress: float) -> void:
		light_level = lerpf(from, to, Piece.transition_weight(progress, easing, sharpness))
	, 0.0, 1.0, time)


func _set_light_level(v: float) -> void:
	light_level = v
	for l in _light_energy:
		if is_instance_valid(l):
			l.light_energy = _light_energy[l] * v
	for p in pieces:
		p.set_light_scale(v)
