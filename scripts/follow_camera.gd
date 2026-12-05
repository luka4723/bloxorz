class_name FollowCamera
extends Camera3D

# Follows the target piece without turning with it. The camera has eight views,
# made of two independent choices:
#   yaw:    four horizontal directions, 90 degrees apart (A / D turn left / right)
#   height: 0 looks from above (offset.y, W), 1 from below (-offset.y, S)
# After a move onto another surface the yaw may turn by itself, see turn_to_keep_going,
# and once the piece rests the height may change, see _fit_height.
# Each view sees three faces of a cube. World up is always up on screen,
# also when the camera looks from below.

# Camera position relative to the piece in view (yaw 0, height 0). All three
# components must be non zero to see three faces, and slightly uneven so it is
# clear on screen which way is up, down, left and right.
@export var offset := Vector3(-7.0, 6.0, 3.0)
@export var smoothing := 6.0
@export var switch_time := 0.6

var target: Piece
# Set by the game, used to find what hides the piece
var world: World
var pieces: Array[Piece] = []
# Turns together with the camera, so the faces in view are always the lit ones
var sun: DirectionalLight3D
var _sun_dir := Vector3.UP # toward the sun as the scene places it, for view (0, 0)
var _sun_ready := false

# The view being shown or flown to. yaw is not wrapped to 0..3, so turning
# always animates the short way (3 -> 4 is one step, not three back)
var yaw := 0
var height := 0
var _yaw := _Glide.new()
var _height := _Glide.new()
var _focus := Vector3.ZERO
var _checked_target: Piece
var _checked_cells: Array[Vector3i] = []
var _checked_gravity := Vector3i.ZERO
# A view picked by the player (A / D, W / S) stays until the piece has gone onto
# another surface: until then the camera does not turn by itself
var _hold := false
var _hold_gravity := Vector3i.ZERO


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
	# Once the piece rests in a new place, look from where it is seen better
	if not target.is_animating() and (target != _checked_target or target.cells != _checked_cells \
			or target.gravity != _checked_gravity):
		_fit_height()
	var y := _yaw.update(float(yaw), delta, switch_time)
	var h := _height.update(float(height), delta, switch_time)
	var k := 1.0 - exp(-smoothing * delta)
	_focus = _focus.lerp(target.global_position, k)
	global_transform = _transform_at(_focus, y, h)
	_turn_sun(y, h)


# Jumps straight to the target, used when the level starts
func snap_to_target() -> void:
	if not is_instance_valid(target):
		return
	_fit_height()
	_yaw.snap(float(yaw))
	_height.snap(float(height))
	_focus = target.global_position
	global_transform = _transform_at(_focus, float(yaw), float(height))
	_turn_sun(float(yaw), float(height))


# Looks from above or from below, whichever sees more of the 8 corners of the target
# (from the same horizontal turn). On a tie the one that sees the face the piece is
# stuck to wins, if that is a tie too the camera stays. Called once each time the
# piece comes to rest somewhere new, not while the player's own view holds (see _hold).
func _fit_height() -> void:
	_checked_target = target
	_checked_cells = target.cells.duplicate()
	_checked_gravity = target.gravity
	if _hold:
		# The surface change that ends the hold is still part of it
		if target.gravity != _hold_gravity:
			_hold = false
		return
	if world == null:
		return
	var corners := _corners()
	var boxes := _obstacles()
	var other := 1 - height
	if _score(corners, boxes, other) > _score(corners, boxes, height):
		height = other


func _score(corners: Array[Vector3], boxes: Array[AABB], h: int) -> int:
	var seen := _seen_count(corners, boxes, _offset_at(yaw, h))
	return seen * 2 + (1 if Vector3(-target.gravity).dot(_offset_at(yaw, h)) > 0.0 else 0)


# The eight corners of the target's box (the full block or a small cube), pulled in
# a little so a plate the piece rests on or touches does not count as hiding them
func _corners() -> Array[Vector3]:
	var lo := Vector3(target.cells[0])
	var hi := lo
	for c in target.cells:
		lo = lo.min(Vector3(c))
		hi = hi.max(Vector3(c))
	var r := 0.45 # the piece mesh ends at 0.48 from the cell center
	var pts: Array[Vector3] = []
	for x in [lo.x - r, hi.x + r]:
		for y in [lo.y - r, hi.y + r]:
			for z in [lo.z - r, hi.z + r]:
				pts.append(Vector3(x, y, z))
	return pts


# Plates, cubes and the other pieces that can be between the camera and the target
func _obstacles() -> Array[AABB]:
	var center := GridMath.cells_center(target.cells)
	var boxes := world.obstacle_boxes(center, offset.length() + 2.0)
	for o in pieces:
		if o == target or not is_instance_valid(o):
			continue
		for c in o.cells:
			boxes.append(AABB(Vector3(c) - Vector3(0.48, 0.48, 0.48), Vector3(0.96, 0.96, 0.96)))
	return boxes


# How many of the points have a free line to a camera at offset o from them
func _seen_count(points: Array[Vector3], boxes: Array[AABB], o: Vector3) -> int:
	var seen := 0
	for p in points:
		var free := true
		for b in boxes:
			if b.intersects_segment(p, p + o) != null:
				free = false
				break
		if free:
			seen += 1
	return seen


# Moves the camera together with its target without any visible jump (used by respawn)
func shift(by: Vector3) -> void:
	_focus += by
	global_position += by


# step 1 moves the camera to its right around the piece, -1 to its left (player)
func turn(step: int) -> void:
	yaw += step
	_hold_view()


# 0 above, 1 below (player)
func set_height(h: int) -> void:
	height = h
	_hold_view()


func _hold_view() -> void:
	_hold = true
	_hold_gravity = target.gravity if is_instance_valid(target) else Vector3i.ZERO


# Grid direction along the surface (perpendicular to g) for an arrow key, key_dir uses
# x = right, y = forward. It depends only on the surface and the view, never on earlier
# moves, so in one place and one view a key always goes the same way.
#   floor and ceiling: forward goes the way the camera looks, right to its right
#   wall: the floor directions turned onto the wall, the way a piece turns when it
#     rolls from the floor onto it (over an edge or by sticking to it). So the key that
#     takes the piece from the floor onto a wall keeps going the same way on the wall,
#     and the opposite key brings it back.
# From below, whatever goes along the way the camera looks is turned around: away from
# the camera is lower on screen then, so this keeps every key going the same way on
# screen as from above.
# Where this would not let a key keep going around a wall, see turn_to_keep_going.
# Uses the view the camera is heading to, so input doesn't change mid flight.
func grid_dir(key_dir: Vector2, g: Vector3i) -> Vector3i:
	return _grid_dir_at(key_dir, g, yaw, height)


func _grid_dir_at(key_dir: Vector2, g: Vector3i, y: int, h: int) -> Vector3i:
	var f := _floor_dirs(y)
	var dirs := f
	if g.y == 0:
		dirs = _turned(f, Vector3.UP, Vector3(-g))
	var d := dirs[0] * int(key_dir.y) + dirs[1] * int(key_dir.x)
	if h == 1 and (d == f[0] or d == -f[0]):
		d = -d
	return d


# Called after the key key_dir took the piece onto a surface with gravity g, where it
# keeps going in direction ahead (on around the wall). If the key would go some other
# way now, the camera turns (as little as it can, the height stays) so that it goes
# ahead, then holding one key rolls the piece all the way around a wall.
func turn_to_keep_going(key_dir: Vector2, g: Vector3i, ahead: Vector3i) -> void:
	if _hold:
		return # the player picked this view
	if _grid_dir_at(key_dir, g, yaw, height) == ahead:
		return
	for step in [1, -1, 2]:
		if _grid_dir_at(key_dir, g, yaw + step, height) == ahead:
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


# Moves the sun around the piece the same way the camera moves: it turns with the yaw,
# and goes below when the camera does. In view (0, 0) it is where the scene puts it, so
# the light always falls on the faces the camera looks at.
func _turn_sun(y: float, h: float) -> void:
	if sun == null:
		return
	if not _sun_ready:
		_sun_dir = sun.global_transform.basis.z # toward the sun
		_sun_ready = true
	var d := Basis(Vector3.UP, PI / 2 * y) * Vector3(_sun_dir.x, _sun_dir.y * cos(PI * h), _sun_dir.z)
	var t := sun.global_transform
	t.basis = Basis.looking_at(-d.normalized(), Vector3.UP)
	sun.global_transform = t
