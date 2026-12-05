class_name FollowCamera
extends Camera3D

# Follows the target piece without turning with it. The camera has eight views,
# made of two independent choices:
#   yaw:    four horizontal directions, 90 degrees apart (A / D turn left / right)
#   height: 0 looks from above (offset.y, W), 1 from below (-offset.y, S)
# After a move onto another surface the yaw may turn by itself, see turn_to_keep_going.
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
var _yaw := _Glide.new()
var _height := _Glide.new()
var _focus := Vector3.ZERO


# Moves a shown value to its goal in one smooth motion (slow start, slow stop), however
# far it is. A new goal on the way starts a new motion from where the value is.
class _Glide:
	var shown := 0.0
	var _from := 0.0
	var _goal := 0.0
	var _p := 1.0

	func update(goal: float, delta: float, step_time: float) -> float:
		if goal != _goal:
			_from = shown
			_goal = goal
			_p = 0.0
		# A 90 degree turn takes step_time, a 180 degree one half again as long
		var dur := step_time * (0.5 + 0.5 * absf(_goal - _from))
		_p = minf(_p + delta / maxf(dur, 0.001), 1.0)
		shown = lerpf(_from, _goal, _p * _p * (3.0 - 2.0 * _p))
		return shown

	func snap(v: float) -> void:
		shown = v
		_from = v
		_goal = v
		_p = 1.0


func _process(delta: float) -> void:
	if not is_instance_valid(target):
		return
	var y := _yaw.update(float(yaw), delta, switch_time)
	var h := _height.update(float(height), delta, switch_time)
	var k := 1.0 - exp(-smoothing * delta)
	_focus = _focus.lerp(target.global_position, k)
	global_transform = _transform_at(_focus, y, h)


# Jumps straight to the target, used when the level starts
func snap_to_target() -> void:
	if not is_instance_valid(target):
		return
	_yaw.snap(float(yaw))
	_height.snap(float(height))
	_focus = target.global_position
	global_transform = _transform_at(_focus, float(yaw), float(height))


# Moves the camera together with its target without any visible jump (used by respawn)
func shift(by: Vector3) -> void:
	_focus += by
	global_position += by


# step 1 moves the camera to its right around the piece, -1 to its left
func turn(step: int) -> void:
	yaw += step


# Grid direction along the surface (perpendicular to g) for an arrow key, key_dir uses
# x = right, y = forward. It depends only on the surface and the horizontal turn of
# the view (not on above or below), never on earlier moves, so in one place and one
# view a key always goes the same way.
#   floor and ceiling: forward goes the way the camera looks, right to its right
#   wall: the floor directions turned onto the wall, the way a piece turns when it
#     rolls from the floor onto it (over an edge or by sticking to it). So the key that
#     takes the piece from the floor onto a wall keeps going the same way on the wall,
#     and the opposite key brings it back.
# Where this would not let a key keep going around a wall, see turn_to_keep_going.
# Uses the view the camera is heading to, so input doesn't change mid flight.
func grid_dir(key_dir: Vector2, g: Vector3i) -> Vector3i:
	return _grid_dir_at(key_dir, g, yaw)


func _grid_dir_at(key_dir: Vector2, g: Vector3i, y: int) -> Vector3i:
	var dirs := _floor_dirs(y)
	if g.y == 0:
		dirs = _turned(dirs, Vector3.UP, Vector3(-g))
	return dirs[0] * int(key_dir.y) + dirs[1] * int(key_dir.x)


# Called after the key key_dir took the piece onto a surface with gravity g, where it
# keeps going in direction ahead (on around the wall). If the key would go some other
# way now, the camera turns (as little as it can, the height stays) so that it goes
# ahead, then holding one key rolls the piece all the way around a wall.
func turn_to_keep_going(key_dir: Vector2, g: Vector3i, ahead: Vector3i) -> void:
	if _grid_dir_at(key_dir, g, yaw) == ahead:
		return
	for step in [1, -1, 2]:
		if _grid_dir_at(key_dir, g, yaw + step) == ahead:
			yaw += step
			return


func _floor_dirs(y: int) -> Array[Vector3i]:
	var b := _transform_at(Vector3.ZERO, y, 0).basis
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

