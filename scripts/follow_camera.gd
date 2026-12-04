class_name FollowCamera
extends Camera3D

# Follows the target piece without turning with it. The camera has eight views,
# made of two independent choices:
#   yaw:    four horizontal directions, 90 degrees apart (Q turns to the next one)
#   height: 0 looks from above (offset.y), 1 from below (-offset.y) (E flips it)
# Each view sees three faces of a cube. World up is always up on screen,
# also when the camera looks from below.
# When the piece moves onto a face the current view can't see, the camera turns
# as little as it can: a floor or ceiling flips the height, a wall turns the yaw
# by 90 degrees if that is enough, otherwise by 180.

# Camera position relative to the piece in view (yaw 0, height 0). All three
# components must be non zero to see three faces, and slightly uneven so it is
# clear on screen which way is up, down, left and right.
@export var offset := Vector3(-7.0, 6.0, 3.0)
@export var smoothing := 6.0
@export var switch_time := 0.6

var target: Piece

# The view being shown or flown to. yaw is not wrapped to 0..3, so turning
# always animates the short way (3 -> 4 is one step, not three back)
var yaw := 0
var height := 0
var _yaw_t := 0.0
var _height_t := 0.0
var _focus := Vector3.ZERO
var _last_target: Piece
var _last_gravity := Vector3i.ZERO


func _process(delta: float) -> void:
	if not is_instance_valid(target):
		return
	# Pick the view again only when the piece lands on a new face or another piece
	# becomes active, so a view chosen by hand stays until then
	if target != _last_target or target.gravity != _last_gravity:
		_last_target = target
		_last_gravity = target.gravity
		_fit_face(target.gravity)
	_yaw_t = move_toward(_yaw_t, float(yaw), delta / switch_time)
	_height_t = move_toward(_height_t, float(height), delta / switch_time)
	var k := 1.0 - exp(-smoothing * delta)
	_focus = _focus.lerp(target.global_position, k)
	global_transform = _transform_at(_focus, _eased(_yaw_t, yaw), _eased(_height_t, height))


# Jumps straight to the target, used when the level starts
func snap_to_target() -> void:
	if not is_instance_valid(target):
		return
	_last_target = target
	_last_gravity = target.gravity
	_fit_face(target.gravity)
	_yaw_t = float(yaw)
	_height_t = float(height)
	_focus = target.global_position
	global_transform = _transform_at(_focus, _yaw_t, _height_t)


# Moves the camera together with its target without any visible jump (used by respawn)
func shift(by: Vector3) -> void:
	_focus += by
	global_position += by


func turn() -> void:
	yaw += 1


func toggle_height() -> void:
	height = 1 - height


# Makes the view see the face a piece with gravity g stands on, turning as little as possible
func _fit_face(g: Vector3i) -> void:
	if _sees(g, yaw, height):
		return
	if g.y != 0:
		height = 1 - height
		return
	for step in [1, -1, 2]:
		if _sees(g, yaw + step, height):
			yaw += step
			return


func _sees(g: Vector3i, y: float, h: float) -> bool:
	return Vector3(-g).dot(_offset_at(y, h)) > 0.0


# Grid direction along the surface (perpendicular to g) that looks most like
# screen_dir on screen, screen_dir uses x = right, y = up.
# Uses the view the camera is heading to, so input doesn't change mid flight.
func grid_dir(screen_dir: Vector2, g: Vector3i) -> Vector3i:
	var b := _transform_at(Vector3.ZERO, yaw, height).basis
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


# Camera position relative to the piece. y is the yaw in quarter turns, h goes from
# 0 (above) to 1 (below). The horizontal distance never shrinks to zero, so the camera
# never passes straight over or under the piece and the picture never turns upside down.
func _offset_at(y: float, h: float) -> Vector3:
	var flat := Vector3(offset.x, 0.0, offset.z)
	var o := Basis(Vector3.UP, PI / 2 * y) * flat + Vector3.UP * offset.y * cos(PI * h)
	return o.normalized() * offset.length()


func _transform_at(focus: Vector3, y: float, h: float) -> Transform3D:
	var pos := focus + _offset_at(y, h)
	return Transform3D(Basis.looking_at(focus - pos, Vector3.UP), pos)


# Smooth start and stop for each step of a flight. t moves toward goal in a straight
# line, the easing is applied inside the current whole step (yaw can be several steps away)
func _eased(t: float, goal: int) -> float:
	var base := floorf(t) if float(goal) >= t else ceilf(t)
	var f := absf(t - base)
	return base + f * f * (3.0 - 2.0 * f) * signf(t - base)
