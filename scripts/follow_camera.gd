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
# The piece counts as visible when at least this part of its sample points can be seen
@export_range(0.0, 1.0) var min_visible := 0.5

# Shake: the picture moves by a random bit for a moment (see shake)
const SHAKE_MAX := 0.23   # largest move in world units, at full strength
const SHAKE_DECAY := 3.0  # strength lost per second
var _shake := 0.0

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
var _last_gravity := Vector3i.ZERO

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
			_fit_gravity(target.gravity)
			_fit_visibility()
		if moved or frame != _see_through_frame:
			_see_through_frame = frame
			_update_see_through()
	_shown = _shown.slerp(frame.get_rotation_quaternion(), 1.0 - exp(-turn_speed * delta))
	var k := 1.0 - exp(-smoothing * delta)
	if target.is_transitioning():
		_transition_offset *= 1.0 - k
		_focus = target.global_position + _transition_offset
	else:
		_focus = _focus.lerp(target.global_position, k)
	global_transform = _transform_at(_focus, _shown)
	# Squared, so a shake fades out softly instead of stopping all at once
	_shake = maxf(_shake - SHAKE_DECAY * delta, 0.0)
	var s := _shake * _shake * SHAKE_MAX
	h_offset = randf_range(-s, s)
	v_offset = randf_range(-s, s)


func follow_transition() -> void:
	if is_instance_valid(target):
		_transition_offset = _focus - target.global_position


func finish_transition() -> void:
	_focus = target.global_position + _transition_offset
	global_transform = _transform_at(_focus, _shown)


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
	_focus = target.global_position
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
	# Right now, not in the next _process: the piece has already turned, and a frame
	# drawn in between would show it turned on screen for a moment
	global_transform = _transform_at(_focus, _shown)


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
	var up := Vector3(-g)
	if frame.y.is_equal_approx(up):
		return
	var r: Basis
	if frame.y.dot(up) < -0.5:
		# Upside down: flip over the camera's right axis
		r = Basis(frame.x, PI)
	else:
		r = Basis(frame.y.cross(up).normalized(), PI / 2)
	frame = _snapped(r * frame)


# Rounds every axis to the grid, so small errors never add up
func _snapped(b: Basis) -> Basis:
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
