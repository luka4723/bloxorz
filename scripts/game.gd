class_name Game
extends Node3D

# Rolling block prototype with switchable gravity, switches, bridges and splitting.
# A piece is either the full block (two cells) or a small cube after a split (one cell),
# and every piece has its own gravity.
#
# This node ties the game together: it loads the level, owns the pieces, reads the input
# and hands the work to the parts that hold the rules (scripts/game/):
#   PieceMoves      rolling, wrapping over edges, sticking to walls and falling
#   PieceCollision  how far a piece can tip before it touches something, the bump of a refused move
#   Rules           what happens when a piece comes to rest (switches, fragile tiles, goal, split, merge)
#   Respawn         falling into the void and dropping back onto the spawn point
#   MoverControl    stepping the moving platforms and lifts, carrying the pieces on them
#   StateText       texts for the HUD and the copied state
# The level layout lives in World (scripts/world.gd), pieces draw and animate
# themselves (scripts/piece.gd).

signal status_changed(piece_index: int, piece_count: int, wall_climb: bool, edge_wrap: bool, gravity: Vector3i)
signal won
signal state_changed(text: String)
signal notice(text: String)

const PIECE_SCENE := preload("res://scenes/piece.tscn")

# Every action since the game started, as world directions, so a session can be replayed exactly.
# Static so it survives the scene reload on restart.
static var history: Array[String] = []
# Snapshots taken before every move, undo reloads the scene and applies the last one.
# Static so it survives that reload, undo also takes back a fall into the void.
static var undo_stack: Array[Dictionary] = []
static var pending_restore := {}

# Toggle the two sticking rules to compare how they feel
@export var allow_wall_climb := true # rolling into a wall sticks the block to it
@export var allow_edge_wrap := true  # rolling off an edge wraps onto the side face below

# Levels in play order, winning one loads the next (scenes in levels/)
@export var levels: Array[PackedScene] = []
# Index into levels, static so it survives the scene reload
static var level_index := 0

var pieces: Array[Piece] = []
var active: Piece
var game_over := false
# A move pressed while the active piece rides a platform step, done when the step ends
var queued_event: InputEvent

# The parts that hold the rules, see the top of this file
var moves: PieceMoves
var collision: PieceCollision
var rules: Rules
var respawner: Respawn
var mover_control: MoverControl

var world: World
@onready var cam: FollowCamera = $Camera
@onready var pieces_root: Node3D = $Pieces
@onready var sun: DirectionalLight3D = $Sun


func _init() -> void:
	moves = PieceMoves.new(self)
	collision = PieceCollision.new(self)
	rules = Rules.new(self)
	respawner = Respawn.new(self)
	mover_control = MoverControl.new(self)


func _ready() -> void:
	# The level is added here, its _ready reads the GridMaps before add_child returns
	level_index = clampi(level_index, 0, levels.size() - 1)
	world = levels[level_index].instantiate() as World
	world.name = "Level"
	add_child(world)
	if pending_restore.is_empty():
		var g := world.start_gravity
		var p := add_piece(world.start_cells, g, GridMath.pick_forward(Vector3i(1, 0, 0), g))
		set_active(p)
	else:
		apply_snapshot(pending_restore)
		pending_restore = {}
	rules.refresh_world()
	world.bridges_ready = true
	cam.snap_to_target()
	respawner.sun_rest = sun.quaternion


# Moving platforms and lifts step on their own, see MoverControl
func _process(delta: float) -> void:
	if game_over or world == null:
		return
	mover_control.update(delta)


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


func is_busy() -> bool:
	if game_over:
		return true
	for p in pieces:
		if p.is_animating() or p.waiting_for_mover:
			return true
	return false


# ---------------------------------------------------------------- level flow

func win() -> void:
	game_over = true
	won.emit()
	get_tree().create_timer(1.2).timeout.connect(next_level)


# R key and winning reload the scene, which resets everything including bridges
func restart(reason := "R") -> void:
	if not history.is_empty():
		log_action(reason)
	get_tree().reload_current_scene()


# Loads the next level, after the last one it starts over from the first.
# Undo snapshots belong to the old level, so they are dropped.
func next_level() -> void:
	level_index = (level_index + 1) % levels.size()
	undo_stack.clear()
	pending_restore = {}
	log_action("nivo:%d" % (level_index + 1))
	get_tree().reload_current_scene()


# ---------------------------------------------------------------- input

func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("restart"):
		restart()
		return
	if event.is_action_pressed("next_level"):
		next_level()
		return
	if event.is_action_pressed("copy_state"):
		DisplayServer.clipboard_set(StateText.copy_text(self))
		notice.emit("Stanje kopirano")
		return
	# Works during a fall too, so the move that dropped the block can be taken back
	if event.is_action_pressed("undo"):
		undo()
		return
	if is_busy():
		return

	if event.is_action_pressed("switch_piece") and pieces.size() > 1:
		queued_event = null
		var i := pieces.find(active)
		set_active(pieces[(i + 1) % pieces.size()])
		log_action("kocka:%d" % (pieces.find(active) + 1))
		return

	# Riding a platform, or standing right next to one that is between two cells:
	# the move waits until the platform reaches the next cell, so it can't pass through it
	var is_move := false
	for a in ["move_forward", "move_back", "move_left", "move_right"]:
		if event.is_action_pressed(a):
			is_move = true
	if is_move and (active.carried or mover_control.next_to_moving_mover(active)):
		queued_event = event
		return

	var up := Vector3(-active.gravity)
	var f := Vector3(active.forward)
	var right := f.cross(up)
	var before := take_snapshot()
	var moved := true

	if event.is_action_pressed("move_forward"):
		moves.try_move(active, Vector3i(f.round()))
	elif event.is_action_pressed("move_back"):
		moves.try_move(active, Vector3i((-f).round()))
	elif event.is_action_pressed("move_right"):
		moves.try_move(active, Vector3i(right.round()))
	elif event.is_action_pressed("move_left"):
		moves.try_move(active, Vector3i((-right).round()))
	elif event.is_action_pressed("turn_left"):
		active.forward = Vector3i((Basis(up, PI / 2) * f).round())
		moved = false
	elif event.is_action_pressed("turn_right"):
		active.forward = Vector3i((Basis(up, -PI / 2) * f).round())
		moved = false
	elif event.is_action_pressed("toggle_wall_climb"):
		allow_wall_climb = not allow_wall_climb
		log_action("zid:" + StateText.on_off(allow_wall_climb))
	elif event.is_action_pressed("toggle_edge_wrap"):
		allow_edge_wrap = not allow_edge_wrap
		log_action("ivica:" + StateText.on_off(allow_edge_wrap))
	else:
		return
	# Only moves that changed something are undoable, a refused move only plays a bump.
	# Rolls and falls change the cells right away, so comparing snapshots is enough.
	if moved and take_snapshot() != before:
		undo_stack.append(before)
	update_hud()


# A move held back while a platform step ran (see above), called when the step ends
func replay_queued_event() -> void:
	if queued_event != null and is_instance_valid(active) and not active.carried:
		var ev := queued_event
		queued_event = null
		_unhandled_input(ev)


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


func update_hud() -> void:
	if active == null:
		return
	status_changed.emit(pieces.find(active) + 1, pieces.size(), allow_wall_climb, allow_edge_wrap, active.gravity)
	state_changed.emit(StateText.state_text(self))
