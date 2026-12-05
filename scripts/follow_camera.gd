class_name FollowCamera
extends Camera3D

# Follows the target piece without turning with it. The camera has eight views,
# made of two independent choices, and only the player changes them:
#   yaw:    four horizontal directions, 90 degrees apart (A / D turn left / right)
#   height: 0 looks from above (offset.y, W), 1 from below (-offset.y, S)
# Each view sees three faces of a cube. World up is always up on screen,
# also when the camera looks from below.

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


func _process(delta: float) -> void:
	if not is_instance_valid(target):
		return
	_yaw_t = move_toward(_yaw_t, float(yaw), delta / switch_time)
	_height_t = move_toward(_height_t, float(height), delta / switch_time)
	var k := 1.0 - exp(-smoothing * delta)
	_focus = _focus.lerp(target.global_position, k)
	global_transform = _transform_at(_focus, _eased(_yaw_t, yaw), _eased(_height_t, height))


# Jumps straight to the target, used when the level starts
func snap_to_target() -> void:
	if not is_instance_valid(target):
		return
	_yaw_t = float(yaw)
	_height_t = float(height)
	_focus = target.global_position
	global_transform = _transform_at(_focus, _yaw_t, _height_t)


# Moves the camera together with its target without any visible jump (used by respawn)
func shift(by: Vector3) -> void:
	_focus += by
	global_position += by


# step 1 moves the camera to its right around the piece, -1 to its left
func turn(step: int) -> void:
	yaw += step


# Grid direction along the surface (perpendicular to g) for an arrow key, key_dir uses
# x = right, y = forward. from_g is the gravity the piece had on the wall it came from,
# only used on a ceiling (ZERO if not known).
#   floor: forward goes the way the camera looks, right to the camera's right
#   wall: the floor directions turned onto the wall, the way a piece turns when it
#     rolls from the floor onto it (over an edge or by sticking to it). So the key that
#     takes the piece from the floor onto a wall keeps going the same way on the wall,
#     and the opposite key brings it back.
#   ceiling: the directions of the wall the piece came from, turned onto the ceiling the
#     same way. Two different walls would give two different turns, so the ceiling has
#     to remember the wall, then the opposite key always brings the piece back to it.
#     Without a wall (e.g. the level starts there) forward is toward the camera.
# Uses the view the camera is heading to, so input doesn't change mid flight.
func grid_dir(key_dir: Vector2, g: Vector3i, from_g := Vector3i.ZERO) -> Vector3i:
	var dirs := _surface_dirs(g, from_g)
	return dirs[0] * int(key_dir.y) + dirs[1] * int(key_dir.x)


# [forward, right] on the surface the piece with gravity g stands on
func _surface_dirs(g: Vector3i, from_g: Vector3i) -> Array[Vector3i]:
	if g.y < 0:
		return _floor_dirs()
	if g.y == 0:
		return _turned(_floor_dirs(), Vector3.UP, Vector3(-g))
	if from_g != Vector3i.ZERO and from_g.y == 0:
		var wall := _turned(_floor_dirs(), Vector3.UP, Vector3(-from_g))
		return _turned(wall, Vector3(-from_g), Vector3.DOWN)
	var f := _floor_dirs()
	var forward := -f[0]
	return [forward, Vector3i(Vector3(forward).cross(Vector3.DOWN).round())]


func _floor_dirs() -> Array[Vector3i]:
	var b := _transform_at(Vector3.ZERO, yaw, height).basis
	var look := Vector3(-b.z.x, 0.0, -b.z.z)
	var forward := Vector3i(int(signf(look.x)), 0, 0) if absf(look.x) > absf(look.z) else Vector3i(0, 0, int(signf(look.z)))
	return [forward, Vector3i(Vector3(forward).cross(Vector3.UP).round())]


# Directions turned by the quarter turn that takes surface normal from_n to to_n
func _turned(dirs: Array[Vector3i], from_n: Vector3, to_n: Vector3) -> Array[Vector3i]:
	var r := Basis(from_n.cross(to_n).normalized(), PI / 2)
	var out: Array[Vector3i] = []
	for d in dirs:
		out.append(Vector3i((r * Vector3(d)).round()))
	return out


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
