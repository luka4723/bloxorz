class_name Piece
extends Node3D

# One piece: the full block (two cells) or a small cube after a split (one cell).
# The game sets cells and gravity, this node only draws and animates them.

@export var active_material: StandardMaterial3D
@export var idle_material: StandardMaterial3D
# With use_texture on, piece_texture is drawn over both materials, one whole tile on every cell face
@export var use_texture := false
@export var piece_texture: Texture2D

# Part of a bump or squash spent moving into the wall, the rest is coming back
const BUMP_HIT := 0.35
# Part of the crouch before a jump spent sinking down, the rest springs back up
const CROUCH_DOWN := 0.75
const TRANSITION_SHARPNESS := 12.0
const LAND_SHARPNESS := 6.0 # softer than TRANSITION_SHARPNESS, so the drop onto the spawn is visible longer
const ROLL_SQUASH := 0.12      # how much shorter a piece gets for a moment when a roll ends
const ROLL_SQUASH_STANDING := 0.05 # the same when the full block lands standing on its small end
const ROLL_SQUASH_TIME := 0.2
# Squash when the piece hits the start after falling off the map
const HARD_SQUASH := 0.6          # lying
const HARD_SQUASH_STANDING := 0.7 # standing on its small end
const HARD_SQUASH_TIME := 0.5
# Going through a portal the piece gets this much thinner while it sinks in or comes out
const PORTAL_THIN := 0.4
const FULL_MESH := preload("res://assets/models/baked/player.res")
const HALF_MESH := preload("res://assets/models/baked/player_half.res")

var cells: Array[Vector3i] = []
var gravity := Vector3i(0, -1, 0)

@onready var model: MeshInstance3D = $Model
@onready var spill_light: OmniLight3D = $SpillLight
@onready var _spill_energy: float = spill_light.light_energy
var _highlighted := false
var _light_scale := 1.0 # the game dims all lights while a piece falls out of the level
# Textured copies of the two materials, null when the texture is off
var _textured_active: StandardMaterial3D
var _textured_idle: StandardMaterial3D
var _texture_scale := 1.0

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
# Called every frame of the hop with the time since the take off, the game slides the levels with it
var _on_step: Callable
# Part of the hop in which the block turns to _to_rot (see play_hop), above 1 never
var _hop_turn := Vector2(2.0, 2.0)

# Void fall and the drop back onto the spawn point
var _from_rot := Quaternion.IDENTITY
var _to_rot := Quaternion.IDENTITY
var _grow := false # a small cube grows into the full block during the drop
var _hard_land := false # the drop speeds up like gravity and hits, instead of easing in softly

# Leaving a beaten level: how much the model stretches as it takes off
var _stretch := 0.0
var _model_scale := Vector3.ONE
# Endless flight after the last level: it turns slowly around an axis that keeps drifting
var _spin := Vector3.ZERO # radians per second around each world axis
var _spin_goal := Vector3.ZERO
var _spin_timer := 0.0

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
	# A skin with a block texture always draws it, even when use_texture is off (see GameSkin)
	var skin := Skins.current()
	if skin != null and skin.block_texture != null:
		piece_texture = skin.block_texture
		_texture_scale = skin.block_texture_scale
		_make_textured_materials()
	elif use_texture and piece_texture != null:
		_make_textured_materials()
	set_highlighted(false)


func is_small() -> bool:
	return cells.size() == 1


func is_animating() -> bool:
	return _anim != ""


func is_falling() -> bool:
	return _anim == "fall" or _anim == "void" or _anim == "land"


# Where the piece rests. A bump or a squash only leans it and brings it back, the camera follows
# this instead so it doesn't shake along
func rest_position() -> Vector3:
	if _anim == "bump" or _anim == "squash":
		return GridMath.cells_center(cells)
	return global_position


func is_transitioning() -> bool:
	return _anim == "void" or _anim == "land" or _anim == "launch" or _anim == "hop"


func set_highlighted(on: bool) -> void:
	if _textured_active != null:
		model.material_override = _textured_active if on else _textured_idle
	else:
		model.material_override = active_material if on else idle_material
	_highlighted = on
	_update_spill()


# Without active_material the model uses the mesh's own material, so that one gets the texture
func _make_textured_materials() -> void:
	var active_base := active_material
	if active_base == null:
		active_base = model.mesh.surface_get_material(0) as StandardMaterial3D
	_textured_active = _with_texture(active_base, Color.WHITE)
	_textured_idle = _with_texture(idle_material, Color.WHITE.darkened(0.35))
	_set_texture_offset(is_small())


# Only the texture's own colors are used, the idle copy is just darker like the plain idle material.
# Triplanar in the model's own space, so the texture rolls with the block instead of sliding over it.
func _with_texture(base: StandardMaterial3D, tint: Color) -> StandardMaterial3D:
	var m := base.duplicate() as StandardMaterial3D
	m.albedo_texture = piece_texture
	m.albedo_color = tint
	# The glow keeps its strength but takes the texture's colors instead of the pink, and it is
	# darker on the idle copy like before. Multiply, the default (add) would put a flat white
	# glow on top and wash the texture out.
	m.emission = tint
	m.emission_texture = piece_texture
	m.emission_operator = BaseMaterial3D.EMISSION_OP_MULTIPLY
	m.uv1_triplanar = true
	m.uv1_world_triplanar = false
	m.uv1_scale = Vector3.ONE * _texture_scale
	return m


# Faces end at +-0.48 around each cell center. The full block has its two cells at y = +-0.5,
# so it needs no offset along y, the small cube is centered at 0 and needs the half offset.
func _set_texture_offset(small: bool) -> void:
	if _textured_active == null:
		return
	var offset := Vector3(0.5, 0.5 if small else 0.0, 0.5)
	_textured_active.uv1_offset = offset
	_textured_idle.uv1_offset = offset


func set_light_scale(s: float) -> void:
	_light_scale = s
	if is_node_ready():
		_update_spill()


func _update_spill() -> void:
	spill_light.light_energy = _spill_energy * (1.0 if _highlighted else 0.65) * _light_scale


func half_size() -> Vector3:
	# Without the squash after a roll: it only changes the look, the collision tests of the
	# next move must see the block at its real size (else a quick move bumps into nothing)
	var s := _squash_rest if _squash_tween != null else model.scale
	return model.mesh.get_aabb().size * s.abs() * 0.5


# Model height along its long axis, 0.96 for a small cube and 1.96 for the full block
func _set_model_height(h: float) -> void:
	model.mesh = _full_mesh()
	_set_texture_offset(false)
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


# Sinks into the portal under it, the face on the portal stays in place and the piece
# gets flatter and thinner until it is gone, then calls on_done
func play_portal_in(duration: float, on_done: Callable) -> void:
	_start("portal_in", duration, on_done)


# Comes up out of the portal under it after waiting delay seconds (hidden until then),
# the reverse of play_portal_in, then calls on_done
func play_portal_out(duration: float, delay: float, on_done: Callable) -> void:
	_start("portal_out", duration, on_done)
	_delay = delay
	_apply_portal(0.0)


# Sinks into a crouch along dir and springs back up fast, the face at anchor stays in place,
# then calls on_done. Used right before the jump out of a beaten level.
func play_crouch(anchor: Vector3, dir: Vector3, amount: float, duration: float, on_done: Callable) -> void:
	_start("crouch", duration, on_done)
	_pivot = anchor
	_axis = dir
	_angle = amount


# Shoots off in direction dir, fast at first and slowing down toward the end like a thrown
# object, turning to end_basis on the way, then calls on_done. The model stretches by
# stretch as it takes off. Used to leave a beaten level.
func play_launch(dir: Vector3, distance: float, duration: float, on_done: Callable, end_basis: Basis, stretch := 0.0) -> void:
	_start("launch", duration, on_done)
	_to_pos = global_position + dir * distance
	_from_rot = global_transform.basis.get_rotation_quaternion()
	_to_rot = end_basis.get_rotation_quaternion()
	_stretch = stretch
	_model_scale = model.scale


# Jumps up along up and falls back onto the same spot like a thrown object: speed up at the
# take off, constant gravity, back down after duration. Stretches by stretch as it takes off.
# on_step gets the time since the take off every frame, then on_done is called. Used for the
# hop from a beaten level onto the next one.
# With turn_from and turn_to (parts of the hop, 0 to 1) the block turns to end_basis in that part
# and the direction it is thrown in turns along, so it comes down on its new floor. The game
# turns the view together with it while no level is on screen, so on screen it keeps its pose.
func play_hop(up: Vector3, gravity: float, duration: float, on_done: Callable, stretch := 0.0,
		on_step := Callable(), turn_from := 2.0, turn_to := 2.0, end_basis := Basis()) -> void:
	_start("hop", duration, on_done)
	_on_step = on_step
	_axis = up.normalized()
	_angle = gravity
	_from_rot = global_transform.basis.get_rotation_quaternion()
	_hop_turn = Vector2(turn_from, turn_to)
	_to_rot = end_basis.get_rotation_quaternion() if turn_from <= 1.0 else _from_rot
	_stretch = stretch
	_model_scale = model.scale


# Height of a hop with this gravity and duration after time, see play_hop
static func hop_height(gravity: float, duration: float, time: float) -> float:
	return gravity * 0.5 * time * (duration - time)


# How fast and around which axis the block turns while it flies after the last level
# (radians per second around each world axis), zero otherwise
func spin_velocity() -> Vector3:
	return _spin if _anim == "fly" else Vector3.ZERO


# Flies on forever after the last level, tumbling slowly in random directions
func play_fly() -> void:
	_start("fly", 0.0, Callable())
	_spin = Vector3.ZERO
	_spin_timer = 0.0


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
	# (a block that lands half over an edge tips over right away). The drop with grow,
	# the launch and the hop change the model's size themselves, so those start from
	# the normal shape (else they keep a squashed size and fight the squash tween).
	if kind == "land" or kind == "launch" or kind == "hop" or kind == "portal_in" or kind == "portal_out":
		_end_squash()
	_anim = kind
	_t = 0.0
	_dur = duration
	_delay = 0.0
	_from = global_transform
	_on_done = on_done
	_on_step = Callable()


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
	if _anim == "fly":
		_tumble(delta)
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
		"launch":
			global_position = _from.origin.lerp(_to_pos, 1.0 - (1.0 - _t) * (1.0 - _t))
			# Starts turning a little after the take off, while the level is leaving the view
			global_basis = Basis(_from_rot.slerp(_to_rot, smoothstep(0.1, 1.0, _t)))
			var s := _stretch * sin(PI * clampf(_t / 0.45, 0.0, 1.0))
			model.scale = _model_scale * Vector3(1.0 - s * 0.5, 1.0 + s, 1.0 - s * 0.5)
		"hop":
			var time := _t * _dur
			var turn := _from_rot
			if _hop_turn.x <= 1.0:
				turn = _from_rot.slerp(_to_rot, smoothstep(_hop_turn.x, _hop_turn.y, _t))
			global_basis = Basis(turn)
			var up_now := Basis(turn * _from_rot.inverse()) * _axis
			global_position = _from.origin + up_now * hop_height(_angle, _dur, time)
			var s := _stretch * sin(PI * clampf(_t / 0.3, 0.0, 1.0))
			model.scale = _model_scale * Vector3(1.0 - s * 0.5, 1.0 + s, 1.0 - s * 0.5)
			if _on_step.is_valid():
				_on_step.call(time)
		"roll":
			var e := _t * _t * (3.0 - 2.0 * _t) # ease in out
			global_transform = _from.translated(-_pivot).rotated(_axis, _angle * e).translated(_pivot)
		"fall":
			global_position = _from.origin.lerp(_to_pos, _t * _t)
		"portal_in":
			# Speeds up as it goes in
			_apply_portal(1.0 - _t * _t)
		"portal_out":
			# Shoots out and slows down, the land squash after it gives the little bounce
			_apply_portal(1.0 - (1.0 - _t) * (1.0 - _t))
		"bump":
			global_transform = _from.translated(-_pivot).rotated(_axis, _angle * _bump_profile(_t)).translated(_pivot)
		"squash", "crouch":
			var amount := _bump_profile(_t) if _anim == "squash" else _crouch_profile(_t)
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
		elif _anim == "bump" or _anim == "squash" or _anim == "crouch":
			global_transform = _from
		elif _anim == "portal_out":
			_reset_model()
		elif _anim == "launch":
			model.scale = _model_scale
		elif _anim == "hop":
			model.scale = _model_scale
			global_transform = Transform3D(Basis(_to_rot), _from.origin)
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


# Every few seconds a new random spin is picked, the current one eases toward it
func _tumble(delta: float) -> void:
	_spin_timer -= delta
	if _spin_timer <= 0.0:
		_spin_timer = randf_range(1.5, 3.5)
		var axis := Vector3(randf_range(-1.0, 1.0), randf_range(-1.0, 1.0), randf_range(-1.0, 1.0))
		if axis.length() < 0.1:
			axis = Vector3.UP
		_spin_goal = axis.normalized() * randf_range(0.25, 0.6)
	_spin = _spin.lerp(_spin_goal, 1.0 - exp(-0.8 * delta))
	var speed := _spin.length()
	if speed > 0.0001:
		global_basis = (Basis(_spin / speed, speed * delta) * global_basis).orthonormalized()


# 0 -> 1 -> 0: sinks into the crouch, slowing down at the bottom, then springs back up fast
static func _crouch_profile(t: float) -> float:
	if t < CROUCH_DOWN:
		var u := t / CROUCH_DOWN
		return 1.0 - (1.0 - u) * (1.0 - u)
	var v := (t - CROUCH_DOWN) / (1.0 - CROUCH_DOWN)
	return 1.0 - v * v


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


# s = 1: normal shape, s = 0: sunk into the portal. Like _apply_squash, the face on the
# floor stays in place, but the piece goes all the way flat and thinner across.
func _apply_portal(s: float) -> void:
	var d := (global_basis.inverse() * Vector3(gravity)).round()
	var along := maxf(s, 0.001)
	var across := lerpf(PORTAL_THIN, 1.0, s)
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
