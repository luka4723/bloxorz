class_name FollowCamera
extends Camera3D

# Follows the target piece. The surface the piece stands on is always the floor
# on screen: the camera's up is opposite to the piece's gravity. When the gravity
# changes (a wall climb or rolling over an edge) the whole view turns with it,
# so the controls work the same on a floor, a wall or a ceiling.
# Q and E turn the view 90 degrees around the piece.

# Camera position relative to the piece, in the view's own axes: y is up from the
# floor the piece stands on. All three components must be non zero to see three
# faces, and uneven so it is clear on screen which way is forward and which is right.
@export var offset := Vector3(-7.0, 6.0, 3.0)
@export var smoothing := 6.0
# How fast the view turns, larger is faster
@export var turn_speed := 7.0
# A 90 degree turn takes TURN_TIME / turn_speed seconds (half a second by default), longer
# turns a bit longer. It speeds up and slows down smoothly (see _turn_toward)
const TURN_TIME := 3.5
# The piece counts as visible when at least this part of its sample points can be seen
@export_range(0.0, 1.0) var min_visible := 0.5
@export_group("Void Wind")
@export_range(0.0, 0.2, 0.001, "or_greater") var void_wind_strength := 0.045
@export_range(0.1, 1.0, 0.01, "or_greater", "suffix:s") var void_wind_interval := 0.32
@export_group("Void Follow")
@export_range(0.0, 2.0, 0.01, "or_greater") var void_follow_max_lag := 0.75
@export_range(0.1, 30.0, 0.1, "or_greater") var void_follow_speed := 8.0

# Shake: the picture moves by a random bit for a moment (see shake)
const SHAKE_MAX := 0.55   # largest move in world units, at full strength
const SHAKE_DECAY := 2.2  # strength lost per second
var _shake := 0.0
var _wind_piece: Piece
var _wind_time := 0.0
var _wind_duration := 0.0
var _wind_gust_time := 0.0
var _wind_gust_duration := 0.0
var _wind_from := Vector2.ZERO
var _wind_to := Vector2.ZERO
var _wind_offset := Vector2.ZERO
var _wind_rng := RandomNumberGenerator.new()

var target: Piece
# Set by the game
var world: World
var pieces: Array[Piece] = []

# The view the camera turns to. Its axes always point along the grid,
# y is up on screen (opposite to the gravity of the piece)
var frame := Basis.IDENTITY
# The view shown right now, it follows frame smoothly
var _shown := Quaternion.IDENTITY
var _focus := Vector3.ZERO
var _transition_offset := Vector3.ZERO
var _void_height_offset := 0.0
var _last_gravity := Vector3i.ZERO
# While set, the view turns together with the target (see turn_with_target):
# shown view = target rotation * _turn_lock
var _turn_locked := false
var _turn_lock := Quaternion.IDENTITY
# The turn of the shown view in progress, see _turn_toward
var _turn_from := Quaternion.IDENTITY
var _turn_to := Quaternion.IDENTITY
var _turn_time := 0.0
var _turn_duration := 0.0
# While set, the view stays on _hold_point instead of following the target (see hold_focus)
var _holding := false
var _hold_point := Vector3.ZERO

# Piece and cells of the last visibility check, and the view the see-through was made for
var _checked_target: Piece
var _checked_cells: Array[Vector3i] = []
var _see_through_frame := Basis()

func _process(delta: float) -> void:
	if not is_instance_valid(target):
		return
	# Once the piece rests in a new place, the view is picked in one go: first turned
	# for the new gravity, then to a view that sees the piece. So the camera only
	# ever flies straight to the view it ends up in, never to one view and then on to
	# another. A view the player picked with Q / E is kept, only the see-through is updated.
	if not target.is_animating():
		var moved := target != _checked_target or target.cells != _checked_cells \
				or target.gravity != _last_gravity
		if moved:
			_checked_target = target
			_checked_cells = target.cells.duplicate()
			_last_gravity = target.gravity
			var previous_frame := frame
			_fit_gravity(target.gravity)
			if not frame.is_equal_approx(previous_frame):
				SoundEffects.play(SoundEffects.camera_turn, SoundEffects.camera_turn_volume_db, SoundEffects.camera_turn_bus)
			_fit_visibility()
		if moved or frame != _see_through_frame:
			_see_through_frame = frame
			_update_see_through()
	if _turn_locked:
		_shown = (target.global_basis.get_rotation_quaternion() * _turn_lock).normalized()
		_stop_turn()
		if not target.is_transitioning():
			_turn_locked = false
	else:
		_turn_toward(frame.get_rotation_quaternion(), delta)
	var k := 1.0 - exp(-smoothing * delta)
	if _holding:
		_focus = _focus.lerp(_hold_point, k)
	elif target.is_transitioning():
		_transition_offset *= 1.0 - k
		_focus = target.global_position + _transition_offset
	else:
		# Not the leaning of a bump or a squash, the camera would shake along with it
		_focus = _focus.lerp(target.rest_position(), k)
	global_transform = _transform_at(_focus, _shown)
	# Squared, so a shake fades out softly instead of stopping all at once
	_shake = maxf(_shake - SHAKE_DECAY * delta, 0.0)
	var s := _shake * _shake * SHAKE_MAX
	var wind := _update_void_wind(delta)
	h_offset = randf_range(-s, s) + wind.x
	v_offset = randf_range(-s, s) + wind.y + _update_void_height(delta)


func _update_void_height(delta: float) -> float:
	var desired := 0.0
	if is_instance_valid(_wind_piece) and _wind_piece == target and target.is_falling():
		desired = void_follow_max_lag * smoothstep(0.0, 0.65, _wind_time / _wind_duration)
	_void_height_offset = lerpf(_void_height_offset, desired, 1.0 - exp(-void_follow_speed * delta))
	if is_zero_approx(_void_height_offset):
		_void_height_offset = 0.0
	return _void_height_offset


func start_void_wind(piece: Piece, duration: float, elapsed := 0.0) -> void:
	if piece != target or _wind_piece == piece:
		return
	assert(duration > 0.0 and void_wind_interval > 0.0 and elapsed >= 0.0 and elapsed < duration)
	_wind_piece = piece
	_wind_duration = duration
	_wind_time = elapsed
	_wind_gust_time = 0.0
	_wind_from = Vector2.ZERO
	_next_wind_gust()


func stop_void_wind() -> void:
	_wind_piece = null


func _next_wind_gust() -> void:
	_wind_gust_duration = void_wind_interval * _wind_rng.randf_range(0.85, 1.15)
	_wind_to = Vector2.from_angle(_wind_rng.randf_range(0.0, TAU)) * _wind_rng.randf_range(0.55, 1.0)
	_wind_to.y *= 0.65


func _update_void_wind(delta: float) -> Vector2:
	if is_instance_valid(_wind_piece) and _wind_piece == target and target.is_falling():
		_wind_time = minf(_wind_time + delta, _wind_duration)
		_wind_gust_time += delta
		while _wind_gust_time >= _wind_gust_duration:
			_wind_gust_time -= _wind_gust_duration
			_wind_from = _wind_to
			_next_wind_gust()
		var phase := smoothstep(0.0, 1.0, _wind_gust_time / _wind_gust_duration)
		var progress := _wind_time / _wind_duration
		var envelope := smoothstep(0.0, 0.65, progress) * (1.0 - smoothstep(0.85, 1.0, progress))
		_wind_offset = _wind_from.lerp(_wind_to, phase) * void_wind_strength * envelope
		if _wind_time >= _wind_duration:
			stop_void_wind()
	else:
		stop_void_wind()
		_wind_offset *= exp(-14.0 * delta)
		if _wind_offset.is_zero_approx():
			_wind_offset = Vector2.ZERO
	return _wind_offset


func follow_transition() -> void:
	if is_instance_valid(target):
		_transition_offset = _focus - target.global_position


func finish_transition() -> void:
	_focus = target.global_position + _transition_offset
	global_transform = _transform_at(_focus, _shown)


# The view stays on point while the target moves, used for the hop between levels where the
# block comes back down on the same spot. Lasts until the scene is reloaded.
func hold_focus(point: Vector3) -> void:
	_holding = true
	_hold_point = point


# Jumps straight to the target. A fresh level start turns to the level's start view,
# a restored state (undo, skin change) keeps the view it was saved with.
func snap_to_target(fresh := true) -> void:
	if not is_instance_valid(target):
		return
	_last_gravity = target.gravity
	_fit_gravity(target.gravity)
	# The level can start from another side, as if Q was pressed that many times
	if fresh and world != null and world.start_view_turns != 0:
		frame = _snapped(Basis(frame.y, PI / 2 * world.start_view_turns) * frame)
	_shown = frame.get_rotation_quaternion()
	_stop_turn()
	_focus = target.global_position
	v_offset -= _void_height_offset
	_void_height_offset = 0.0
	global_transform = _transform_at(_focus, _shown)


# Moves the camera together with its target without any visible jump (used by respawn)
func shift(by: Vector3) -> void:
	_focus += by
	global_position += by


# Turns the view by r around pivot right away, without animation (used by respawn, which turns the
# piece by the same r), so on screen nothing turns
func turn_at_once(r: Basis, pivot: Vector3) -> void:
	_focus = pivot + r * (_focus - pivot)
	frame = _snapped(r * frame)
	_shown = (r.get_rotation_quaternion() * _shown).normalized()
	_turn_from = (r.get_rotation_quaternion() * _turn_from).normalized()
	_turn_to = (r.get_rotation_quaternion() * _turn_to).normalized()
	# Right now, not in the next _process: the piece has already turned, and a frame
	# drawn in between would show it turned on screen for a moment
	global_transform = _transform_at(_focus, _shown)


# Basis the camera will have once it has turned to frame (it may still be turning)
func target_basis() -> Basis:
	return _transform_at(Vector3.ZERO, frame.get_rotation_quaternion()).basis


# From now until the target's transition ends the view turns together with the target,
# as if the camera was fixed to it: on screen the target keeps its pose while the world
# and the light turn around it. Returns the rotation the target has to make for the view
# to end up in to_frame (used by the jump out of a beaten level).
func turn_with_target(to_frame: Basis) -> Basis:
	frame = to_frame
	_turn_lock = target.global_basis.get_rotation_quaternion().inverse() * _shown
	_turn_locked = true
	return Basis((to_frame.get_rotation_quaternion() * _shown.inverse()).normalized())


# The view a new camera picks at the start of a level with start gravity g and
# World.start_view_turns view_turns, the same as snap_to_target
static func start_frame(g: Vector3i, view_turns: int) -> Basis:
	var f := _fitted(Basis.IDENTITY, g)
	if view_turns != 0:
		f = _snapped(Basis(f.y, PI / 2 * view_turns) * f)
	return f


# Turns the shown view toward q. Each turn starts and ends with zero speed (smootherstep), so
# a turn that starts right after a roll (to see the piece behind a wall, or for a new gravity)
# doesn't jerk the camera. When q changes in the middle of a turn a new one starts from here.
func _turn_toward(q: Quaternion, delta: float) -> void:
	if not q.is_equal_approx(_turn_to):
		_turn_from = _shown
		_turn_to = q
		_turn_time = 0.0
		_turn_duration = TURN_TIME / turn_speed * sqrt(_shown.angle_to(q) / (PI / 2))
	if _turn_time >= _turn_duration:
		_shown = _turn_to
		return
	_turn_time = minf(_turn_time + delta, _turn_duration)
	var u := _turn_time / _turn_duration
	_shown = _turn_from.slerp(_turn_to, u * u * u * (u * (u * 6.0 - 15.0) + 10.0))


# Ends the turn in progress where the view is now
func _stop_turn() -> void:
	_turn_from = _shown
	_turn_to = _shown
	_turn_time = 0.0
	_turn_duration = 0.0


# Turns the view 90 degrees around the piece, dir is 1 or -1
func turn(dir := 1) -> void:
	frame = _snapped(Basis(frame.y, PI / 2 * dir) * frame)

# Shakes the picture for a moment, strength 0 to 1. Shakes add up, to at most 1.
func shake(strength: float) -> void:
	_shake = minf(_shake + strength, 1.0)

# Turns the view so the face a piece with gravity g stands on becomes the floor.
# It turns around the edge between the old and the new floor, as if the world
# rolled together with the piece.
func _fit_gravity(g: Vector3i) -> void:
	frame = _fitted(frame, g)


# The view f turned for gravity g, see _fit_gravity
static func _fitted(f: Basis, g: Vector3i) -> Basis:
	var up := Vector3(-g)
	if f.y.is_equal_approx(up):
		return f
	var r: Basis
	if f.y.dot(up) < -0.5:
		# Upside down: flip over the camera's right axis
		r = Basis(f.x, PI)
	else:
		r = Basis(f.y.cross(up).normalized(), PI / 2)
	return _snapped(r * f)


# Rounds every axis to the grid, so small errors never add up
static func _snapped(b: Basis) -> Basis:
	return Basis(b.x.round(), b.y.round(), b.z.round())


# Grid direction along the surface (perpendicular to g) that looks most like
# screen_dir on screen, screen_dir uses x = right, y = up.
# Uses the view the camera is heading to, so input doesn't change mid turn.
func grid_dir(screen_dir: Vector2, g: Vector3i) -> Vector3i:
	var b := _transform_at(Vector3.ZERO, frame.get_rotation_quaternion()).basis
	var best := Vector3i.ZERO
	var best_dot := -INF
	for d in GridMath.DIRS:
		if Vector3(d).dot(Vector3(g)) != 0.0:
			continue
		var s := Vector2(Vector3(d).dot(b.x), Vector3(d).dot(b.y)).normalized()
		var dot := s.dot(screen_dir)
		if dot > best_dot:
			best_dot = dot
			best = d
	return best


func _transform_at(focus: Vector3, q: Quaternion) -> Transform3D:
	var b := Basis(q)
	var pos := focus + b * offset
	return Transform3D(Basis.looking_at(focus - pos, b.y), pos)

# If the piece is hidden, turns the view around it (90 degrees either way, then 180)
# to the first view that sees it. When no view does, the view stays and the tiles
# in front of the piece become see-through.
func _fit_visibility() -> void:
	if world == null:
		return
	var points := _sample_points()
	var limit := int(points.size() * (1.0 - min_visible))
	if world.hidden_count(points, frame * offset) <= limit:
		return
	for dir in [1, -1, 2]:
		var f := _snapped(Basis(frame.y, PI / 2 * dir) * frame)
		if world.hidden_count(points, f * offset) <= limit:
			frame = f
			return

func _update_see_through() -> void:
	if world == null:
		return
	world.set_see_through(world.tiles_between(_sample_points(), frame * offset))


# The center of every cell of the target and eight points near its corners
func _sample_points() -> Array[Vector3]:
	var pts: Array[Vector3] = []
	for c in target.cells:
		var p := Vector3(c)
		pts.append(p)
		for x in [-1, 1]:
			for y in [-1, 1]:
				for z in [-1, 1]:
					pts.append(p + Vector3(x, y, z) * 0.35)
	return pts
