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
const HUD_HISTORY := 20 # how many of the last actions the HUD shows

# Every action since the game started, as world directions, so a session can be replayed exactly.
# Static so it survives the scene reload on restart.
static var history: Array[String] = []
# Snapshots taken before every move, undo reloads the scene and applies the last one.
# Static so undo also works after falling, which reloads the scene.
static var undo_stack: Array[Dictionary] = []
static var pending_restore := {}

# Toggle the two sticking rules to compare how they feel
@export var allow_wall_climb := true # rolling into a wall sticks the block to it
@export var allow_edge_wrap := true  # rolling off an edge wraps onto the side face below

var pieces: Array[Piece] = []
var active: Piece
var game_over := false

@onready var world: World = $Level
@onready var cam: FollowCamera = $Camera
@onready var pieces_root: Node3D = $Pieces


func _ready() -> void:
	# World has already read its GridMaps, children are ready before their parent
	if pending_restore.is_empty():
		var g := world.start_gravity
		var p := add_piece(world.start_cells, g, GridMath.pick_forward(Vector3i(1, 0, 0), g))
		set_active(p)
	else:
		apply_snapshot(pending_restore)
		pending_restore = {}
	refresh_world()
	cam.snap_to_target()


# ---------------------------------------------------------------- pieces

func add_piece(cs: Array[Vector3i], g: Vector3i, f: Vector3i) -> Piece:
	var p: Piece = PIECE_SCENE.instantiate()
	p.setup(cs, g, f)
	pieces_root.add_child(p)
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
func try_move(p: Piece, d: Vector3i) -> void:
	log_action(dir_name(d))
	var up := Vector3(-p.gravity)
	var axis := up.cross(Vector3(d))
	var pivot := GridMath.roll_pivot(p.cells, p.gravity, d)
	var rolled := GridMath.rotate_cells(p.cells, pivot, axis, PI / 2)

	if occupied_by_other(p, rolled):
		return

	if world.front_blocked(p.cells, d) or world.plate_between(rolled) or world.any_solid(rolled):
		# Blocked by a wall, stick to it if the wall is big enough
		if allow_wall_climb and world.supported(p.cells, d):
			set_gravity(p, d)
			on_landed(p)
		return

	if world.supported(rolled, p.gravity):
		start_roll(p, pivot, axis, PI / 2, rolled, p.gravity, false)
		return

	# Wrapping over the edge only works if nothing is under the rolled position,
	# otherwise the piece would swing through that plate
	if allow_edge_wrap and not world.partly_supported(rolled, p.gravity):
		var wrapped := GridMath.rotate_cells(p.cells, pivot, axis, PI)
		if not world.plate_between(wrapped) and not world.any_solid(wrapped) and not occupied_by_other(p, wrapped) and world.supported(wrapped, -d):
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
	# Logic state changes right away, the animation only catches up visually
	p.cells = new_cells
	set_gravity(p, new_g)
	var done := func() -> void:
		if then_fall:
			start_fall(p)
		else:
			on_landed(p)
	p.play_roll(pivot, axis, angle, ROLL_TIME * angle / (PI / 2), done)


func start_fall(p: Piece) -> void:
	# A lying block hanging half over a ledge first tips over it, then falls
	if p.cells.size() == 2 and not world.supported(p.cells, p.gravity) and world.partly_supported(p.cells, p.gravity) and not GridMath.is_standing(p.cells, p.gravity):
		var c: Vector3i = p.cells[0] if world.has_plate(p.cells[0], p.gravity) else p.cells[1]
		var e := p.cells[0] + p.cells[1] - c - c # from the supported half to the hanging one
		var pivot := Vector3(c) + Vector3(e) * 0.5 + Vector3(p.gravity) * 0.5
		var axis := Vector3(-p.gravity).cross(Vector3(e))
		var tipped := GridMath.rotate_cells(p.cells, pivot, axis, PI / 2)
		if not world.plate_between(tipped) and not world.any_solid(tipped) and not occupied_by_other(p, tipped):
			start_roll(p, pivot, axis, PI / 2, tipped, p.gravity, true)
			return

	var cs: Array[Vector3i] = p.cells.duplicate()
	var steps := 0
	var landed := false
	while steps < MAX_FALL:
		if world.supported(cs, p.gravity):
			landed = true
			break
		if world.partly_supported(cs, p.gravity):
			break # wedged on an edge with only partial support, counts as lost
		var next: Array[Vector3i] = []
		for c in cs:
			next.append(c + p.gravity)
		cs = next
		steps += 1

	var done := func() -> void:
		if landed:
			p.cells = cs
			on_landed(p)
		else:
			lose()
	if landed:
		p.play_fall(GridMath.cells_center(cs), maxf(steps, 1) * FALL_STEP_TIME, done)
	else:
		p.play_fall(p.global_position + Vector3(p.gravity) * 15.0, 0.8, done)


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
			start_fall(p)
			return
		if item == Tiles.GOAL:
			win()
			return
		if item == Tiles.SPLIT and split(p, k):
			refresh_world()
			return

	for k in world.resting_faces(p.cells, p.gravity):
		var item := world.item_at(k)
		if item == Tiles.SOFT or (item == Tiles.HEAVY and full_standing):
			world.press_switch(k)

	try_merge(p)
	refresh_world()


# Replaces the full block with two small cubes standing on the Split A and Split B
# tiles of the group the split switch at face k belongs to
func split(p: Piece, k: Vector3i) -> bool:
	var targets := world.split_targets(k)
	if not targets.has("A") or not targets.has("B"):
		return false
	var forward := p.forward
	remove_piece(p)
	var cells_a: Array[Vector3i] = [targets["A"][0]]
	var cells_b: Array[Vector3i] = [targets["B"][0]]
	var a := add_piece(cells_a, targets["A"][1], GridMath.pick_forward(forward, targets["A"][1]))
	add_piece(cells_b, targets["B"][1], GridMath.pick_forward(forward, targets["B"][1]))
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


# Brings bridges up to date and drops every idle piece that lost its support
func refresh_world() -> void:
	# Signal switches are held by the small cubes resting on them
	var held: Array[Vector3i] = []
	for p in pieces:
		if p.is_small():
			held.append(GridMath.face_key(p.cells[0], p.gravity))
	world.update_bridges(held)
	for p in pieces.duplicate():
		if not p.is_animating() and not world.supported(p.cells, p.gravity):
			start_fall(p)
	update_hud()


func win() -> void:
	game_over = true
	won.emit()
	get_tree().create_timer(1.2).timeout.connect(restart.bind("R-cilj"))


func lose() -> void:
	game_over = true
	restart.call_deferred("R-pad")


# Reloading the scene restores broken tiles, bridges and pieces
func restart(reason := "R") -> void:
	if not history.is_empty():
		log_action(reason)
	get_tree().reload_current_scene()


func is_busy() -> bool:
	if game_over:
		return true
	for p in pieces:
		if p.is_animating():
			return true
	return false


# ---------------------------------------------------------------- input

func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("restart"):
		restart()
		return
	if event.is_action_pressed("copy_state"):
		DisplayServer.clipboard_set(state_text(-1))
		notice.emit("Stanje kopirano")
		return
	# Works during a fall too, so the move that dropped the block can be taken back
	if event.is_action_pressed("undo"):
		undo()
		return
	if is_busy():
		return

	if event.is_action_pressed("switch_piece") and pieces.size() > 1:
		var i := pieces.find(active)
		set_active(pieces[(i + 1) % pieces.size()])
		log_action("kocka:%d" % (pieces.find(active) + 1))
		return

	var up := Vector3(-active.gravity)
	var f := Vector3(active.forward)
	var right := f.cross(up)
	var before := take_snapshot()
	var moved := true

	if event.is_action_pressed("move_forward"):
		try_move(active, Vector3i(f.round()))
	elif event.is_action_pressed("move_back"):
		try_move(active, Vector3i((-f).round()))
	elif event.is_action_pressed("move_right"):
		try_move(active, Vector3i(right.round()))
	elif event.is_action_pressed("move_left"):
		try_move(active, Vector3i((-right).round()))
	elif event.is_action_pressed("turn_left"):
		active.forward = Vector3i((Basis(up, PI / 2) * f).round())
		moved = false
	elif event.is_action_pressed("turn_right"):
		active.forward = Vector3i((Basis(up, -PI / 2) * f).round())
		moved = false
	elif event.is_action_pressed("toggle_wall_climb"):
		allow_wall_climb = not allow_wall_climb
		log_action("zid:" + on_off(allow_wall_climb))
	elif event.is_action_pressed("toggle_edge_wrap"):
		allow_edge_wrap = not allow_edge_wrap
		log_action("ivica:" + on_off(allow_edge_wrap))
	else:
		return
	# Only moves that changed something are undoable, a move against a wall is not
	if moved and (is_busy() or take_snapshot() != before):
		undo_stack.append(before)
	update_hud()


# ---------------------------------------------------------------- undo

# Everything a move can change: pieces and the level state
func take_snapshot() -> Dictionary:
	var ps := []
	for p in pieces:
		ps.append({ "cells": p.cells.duplicate(), "gravity": p.gravity, "forward": p.forward })
	return { "pieces": ps, "active": pieces.find(active), "world": world.get_state() }


# Called on a freshly loaded scene, before refresh_world
func apply_snapshot(s: Dictionary) -> void:
	world.set_state(s["world"])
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
	return "plocica"


# Full logic state of the active piece. The history alone replays the session exactly,
# the rest is a snapshot of where it ended. last_n < 0 means the whole history.
func state_text(last_n: int) -> String:
	var p := active
	var shape := "kocka" if p.is_small() else ("stoji" if GridMath.is_standing(p.cells, p.gravity) else "lezi")
	var cs := []
	var under := []
	for c in p.cells:
		cs.append(cell_str(c))
		under.append(item_name(world.item_at(GridMath.face_key(c, p.gravity))))
	var shown := history if last_n < 0 or history.size() <= last_n else history.slice(history.size() - last_n)
	var prefix := "" if shown.size() == history.size() else "... "
	return "blok: %s, %s\nispod: %s\ngravitacija: %s, kamera napred: %s\nanimacija: %s\npotezi (%d): %s%s" % [
		" ".join(cs), shape,
		" / ".join(under),
		dir_name(p.gravity), dir_name(p.forward),
		"da" if p.is_animating() else "-",
		history.size(), prefix, " ".join(shown)]


func update_hud() -> void:
	if active == null:
		return
	status_changed.emit(pieces.find(active) + 1, pieces.size(), allow_wall_climb, allow_edge_wrap, active.gravity)
	state_changed.emit(state_text(HUD_HISTORY))
