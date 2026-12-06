class_name Piece
extends Node3D

# One piece: the full block (two cells) or a small cube after a split (one cell).
# The game sets cells and gravity, this node only draws and animates them.

@export var active_material: StandardMaterial3D
@export var idle_material: StandardMaterial3D

# Part of a bump or squash spent moving into the wall, the rest is coming back
const BUMP_HIT := 0.35
const TRANSITION_SHARPNESS := 12.0
const LAND_SHARPNESS := 6.0 # softer than TRANSITION_SHARPNESS, so the drop onto the spawn is visible longer
const ROLL_SQUASH := 0.12      # how much shorter a piece gets for a moment when a roll ends
const ROLL_SQUASH_STANDING := 0.05 # the same when the full block lands standing on its small end
const ROLL_SQUASH_TIME := 0.2
# Squash when the piece hits the start after falling off the map
const HARD_SQUASH := 0.6          # lying
const HARD_SQUASH_STANDING := 0.7 # standing on its small end
const HARD_SQUASH_TIME := 0.5
const FULL_MESH := preload("res://assets/models/baked/player.res")
const HALF_MESH := preload("res://assets/models/baked/player_half.res")

var cells: Array[Vector3i] = []
var gravity := Vector3i(0, -1, 0)

@onready var model: MeshInstance3D = $Model
@onready var spill_light: OmniLight3D = $SpillLight
@onready var _spill_energy: float = spill_light.light_energy
var _highlighted := false
var _light_scale := 1.0 # the game dims all lights while a piece falls out of the level

# Animation state ("" means idle)
var _anim := ""
var _t := 0.0
var _dur := 0.0
var _delay := 0.0
var _from: Transform3D
var _pivot := Vector3.ZERO
var _axis := Vector3.UP
var _angle := 0.0
var _to_pos := Vector3.ZERO
var _on_done: Callable

# Void fall and the drop back onto the spawn point
var _from_rot := Quaternion.IDENTITY
var _to_rot := Quaternion.IDENTITY
var _grow := false # a small cube grows into the full block during the drop
var _hard_land := false # the drop speeds up like gravity and hits, instead of easing in softly

# Riding a moving platform or lift: the game moves the cells, this only moves the node along
var carried := false
# Hanging in the air for a moment because a platform is arriving under it (see Game.start_fall)
var waiting_for_mover := false

# Squash after a roll. Only the model is squashed, so it never holds up the next move
var _squash_tween: Tween
var _squash_dir := Vector3.DOWN # down, in the model's own axes
var _squash_rest := Vector3.ONE # model scale without the squash
var _squash_amount := ROLL_SQUASH

# Call before add_child, _ready uses these values
func setup(cs: Array[Vector3i], g: Vector3i) -> void:
	cells = cs.duplicate()
	gravity = g


func _ready() -> void:
	# Slightly smaller than the cells, plates and cubes end exactly at the cell faces
	model.mesh = _half_mesh() if is_small() else _full_mesh()
	global_transform = Transform3D(GridMath.basis_for_cells(cells), GridMath.cells_center(cells))
	set_highlighted(false)


func is_small() -> bool:
	return cells.size() == 1


func is_animating() -> bool:
	return _anim != ""


func is_falling() -> bool:
	return _anim == "fall" or _anim == "void" or _anim == "land"


func is_transitioning() -> bool:
	return _anim == "void" or _anim == "land"


func set_highlighted(on: bool) -> void:
	model.material_override = active_material if on else idle_material
	_highlighted = on
	_update_spill()


func set_light_scale(s: float) -> void:
	_light_scale = s
	if is_node_ready():
		_update_spill()


func _update_spill() -> void:
	spill_light.light_energy = _spill_energy * (1.0 if _highlighted else 0.65) * _light_scale


func half_size() -> Vector3:
	return model.mesh.get_aabb().size * model.scale.abs() * 0.5


# Model height along its long axis, 0.96 for a small cube and 1.96 for the full block
func _set_model_height(h: float) -> void:
	model.mesh = _full_mesh()
	model.scale.y = h / model.mesh.get_aabb().size.y
	

# Rotates around pivot, then calls on_done
func play_roll(pivot: Vector3, axis: Vector3, angle: float, duration: float, on_done: Callable) -> void:
	_start("roll", duration, on_done)
	_pivot = pivot
	_axis = axis.normalized()
	_angle = angle


# Falls in a straight line to to_pos, then calls on_done
func play_fall(to_pos: Vector3, duration: float, on_done: Callable) -> void:
	_start("fall", duration, on_done)
	_to_pos = to_pos


# Tips toward a wall by angle around pivot and comes back, only visual
func play_bump(pivot: Vector3, axis: Vector3, angle: float, duration: float) -> void:
	_start("bump", duration, Callable())
	_pivot = pivot
	_axis = axis.normalized()
	_angle = angle


# Squashes against a wall in direction dir and springs back, the face at anchor stays in place
func play_squash(anchor: Vector3, dir: Vector3, amount: float, duration: float) -> void:
	_start("squash", duration, Callable())
	_pivot = anchor
	_axis = dir
	_angle = amount


# Moves the old level out of view before the teleport.
func play_void(dir: Vector3, distance: float, duration: float, on_done: Callable) -> void:
	_start("void", duration, on_done)
	_to_pos = global_position + dir * distance


# Eases onto the spawn point. With grow a small cube stretches into the full block.
# Call right after moving the piece above the target.
func play_land(target: Vector3, end_basis: Basis, duration: float, on_done: Callable, grow := false, delay := 0.0, hard := false) -> void:
	_start("land", duration, on_done)
	_delay = delay
	_grow = grow
	_hard_land = hard
	_to_pos = target
	_from_rot = global_transform.basis.get_rotation_quaternion()
	_to_rot = end_basis.get_rotation_quaternion()


# Moves along with a platform by offset, with the same easing the platform uses
func play_carry(offset: Vector3, duration: float) -> void:
	carried = true
	var tw := create_tween()
	tw.tween_property(self, "global_position", global_position + offset, duration).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)


# The platform step is over, the node snaps exactly onto the (already moved) cells
func end_carry() -> void:
	carried = false
	global_position = GridMath.cells_center(cells)


func _start(kind: String, duration: float, on_done: Callable) -> void:
	# A squash only changes the model, so it can go on while the piece moves on
	# (a block that lands half over an edge tips over right away). Only the drop with
	# grow changes the model's size itself, so that one starts from the normal shape.
	if kind == "land":
		_end_squash()
	_anim = kind
	_t = 0.0
	_dur = duration
	_delay = 0.0
	_from = global_transform
	_on_done = on_done


func _process(delta: float) -> void:
	match _anim:
		"":
			return
	if _delay > 0.0:
		var wait := minf(delta, _delay)
		_delay -= wait
		delta -= wait
		if delta <= 0.0:
			return
	_t = minf(_t + delta / _dur, 1.0)
	match _anim:
		"void", "land":
			# The void fall speeds up like gravity, so it starts moving right away
			var w := _t * _t
			if _anim == "land" and not _hard_land:
				w = transition_weight(_t, Tween.EASE_OUT, LAND_SHARPNESS)
			global_position = _from.origin.lerp(_to_pos, w)
			if _anim == "land":
				global_basis = Basis(_from_rot.slerp(_to_rot, w))
				if _grow:
					_set_model_height(lerpf(0.96, 1.96, w))
		"roll":
			var e := _t * _t * (3.0 - 2.0 * _t) # ease in out
			global_transform = _from.translated(-_pivot).rotated(_axis, _angle * e).translated(_pivot)
		"fall":
			global_position = _from.origin.lerp(_to_pos, _t * _t)
		"bump":
			global_transform = _from.translated(-_pivot).rotated(_axis, _angle * _bump_profile(_t)).translated(_pivot)
		"squash":
			var amount := _bump_profile(_t)
			# Shorter along the push direction, a little wider across it
			var along := 1.0 - _angle * amount
			var across := 1.0 + _angle * 0.5 * amount
			var dv := _axis
			var sq := Basis(
				Vector3(across, 0, 0) + (along - across) * dv.x * dv,
				Vector3(0, across, 0) + (along - across) * dv.y * dv,
				Vector3(0, 0, across) + (along - across) * dv.z * dv)
			global_transform = Transform3D(sq * _from.basis, _pivot + sq * (_from.origin - _pivot))
	if _t >= 1.0:
		if _anim == "roll":
			_snap()
			play_land_squash()
		elif _anim == "bump" or _anim == "squash":
			global_transform = _from
		_done()


static func transition_weight(progress: float, easing: Tween.EaseType, sharpness := TRANSITION_SHARPNESS) -> float:
	var t := 1.0 - progress if easing == Tween.EASE_OUT else progress
	var weight := (pow(2.0, sharpness * t) - 1.0) / (pow(2.0, sharpness) - 1.0)
	return 1.0 - weight if easing == Tween.EASE_OUT else weight


func _done() -> void:
	# Cleared before the callback, it may start the next animation right away
	_anim = ""
	if _on_done.is_valid():
		_on_done.call()


# 0 -> 1 -> 0: speeds up toward the wall, touches it at the peak and springs straight back
func _bump_profile(t: float) -> float:
	if t < BUMP_HIT:
		var u := t / BUMP_HIT
		return u * u
	var v := (t - BUMP_HIT) / (1.0 - BUMP_HIT)
	return (1.0 - v) * (1.0 - v)


# Removes float drift after a rotation
func _snap() -> void:
	var b := global_transform.basis
	global_transform = Transform3D(Basis(b.x.round(), b.y.round(), b.z.round()), GridMath.cells_center(cells))

# Block models of the skin in use, the default ones when it has none
func _full_mesh() -> Mesh:
	var s := Skins.current()
	return s.block_mesh if s != null and s.block_mesh != null else FULL_MESH

func _half_mesh() -> Mesh:
	var s := Skins.current()
	return s.half_block_mesh if s != null and s.half_block_mesh != null else HALF_MESH

# ---------------------------------------------------------------- roll squash

# The squash after a roll, or a stronger and longer one with hard (falling onto the start)
func play_land_squash(hard := false) -> void:
	_end_squash()
	_squash_rest = model.scale
	_squash_dir = (global_basis.inverse() * Vector3(gravity)).round()
	# Standing, the block squashes along its long side, so the same amount would look twice as strong
	var standing := not is_small() and GridMath.is_standing(cells, gravity)
	if hard:
		_squash_amount = HARD_SQUASH_STANDING if standing else HARD_SQUASH
	else:
		_squash_amount = ROLL_SQUASH_STANDING if standing else ROLL_SQUASH
	var time := HARD_SQUASH_TIME if hard else ROLL_SQUASH_TIME
	_squash_tween = create_tween()
	_squash_tween.tween_method(_apply_squash, 0.0, 1.0, time * 0.3) \
				.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	# TRANS_BACK goes a little past 0, the piece stretches for a moment like a spring
	_squash_tween.tween_method(_apply_squash, 1.0, 0.0, time * 0.7) \
				.set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	_squash_tween.tween_callback(_reset_model)


# s = 0: normal shape, s = 1: fully squashed. The face on the floor stays in place.
func _apply_squash(s: float) -> void:
	var d := _squash_dir
	var along := 1.0 - _squash_amount * s
	var across := 1.0 + _squash_amount * 0.5 * s
	var sq := Basis(
		Vector3(across, 0, 0) + (along - across) * d.x * d,
		Vector3(0, across, 0) + (along - across) * d.y * d,
		Vector3(0, 0, across) + (along - across) * d.z * d)
	var half := model.mesh.get_aabb().size * _squash_rest.abs() * 0.5
	var anchor := d * absf(d.dot(half))
	model.transform = Transform3D(sq, anchor - sq * anchor) * Transform3D(Basis.from_scale(_squash_rest), Vector3.ZERO)


func _end_squash() -> void:
	if _squash_tween == null:
		return
	_squash_tween.kill()
	_squash_tween = null
	_reset_model()


func _reset_model() -> void:
	model.transform = Transform3D(Basis.from_scale(_squash_rest), Vector3.ZERO)
