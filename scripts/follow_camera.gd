class_name FollowCamera
extends Camera3D

# Follows the target piece without turning with it. The camera has eight views,
# made of two independent choices:
#   yaw:    four horizontal directions, 90 degrees apart (A / D turn left / right)
#   height: 0 looks from above (offset.y, W), 1 from below (-offset.y, S)
# Each view sees three faces of a cube. World up is always up on screen,
# also when the camera looks from below.
# When the piece moves onto a face the current view can't see, the camera turns
# as little as it can: a floor or ceiling flips the height, a wall turns the yaw
# by 90 degrees if that is enough, otherwise by 180.
# When the piece comes to rest with any of its corners hidden behind something,
# the camera moves to the view that sees the most corners (see _fit_visibility).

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

# The view being shown or flown to. yaw is not wrapped to 0..3, so turning
# always animates the short way (3 -> 4 is one step, not three back)
var yaw := 0
var height := 0
var _yaw_t := 0.0
var _height_t := 0.0
var _focus := Vector3.ZERO
var _last_target: Piece
var _last_gravity := Vector3i.ZERO
var _checked_target: Piece
var _checked_cells: Array[Vector3i] = []


func _process(delta: float) -> void:
	if not is_instance_valid(target):
		return
	# Pick the view again only when the piece lands on a new face or another piece
	# becomes active, so a view chosen by hand stays until then
	if target != _last_target or target.gravity != _last_gravity:
		_last_target = target
		_last_gravity = target.gravity
		_fit_face(target.gravity)
	# Once the piece rests in a new place, make sure nothing hides it
	if not target.is_animating() and (target != _checked_target or target.cells != _checked_cells):
		_fit_visibility()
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
	_fit_visibility()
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


# If any corner of the target is hidden in the current view, picks among the eight
# views the one that sees the most corners. On a tie the view that also sees the face
# the piece stands on wins, then the closest one (fewer changes: a 90 degree turn or a
# height flip is one change). The current view is only left for a strictly better one.
func _fit_visibility() -> void:
	_checked_target = target
	_checked_cells = target.cells.duplicate()
	if world == null:
		return
	var corners := _corners()
	var boxes := _obstacles()
	var current := _seen_count(corners, boxes, yaw, height)
	if current == corners.size():
		return

	# Views from closest to farthest
	var views: Array[Vector2i] = []
	for dh in [0, 1]:
		for dy in [0, 1, -1, 2]:
			if dy == 0 and dh == 0:
				continue
			views.append(Vector2i(yaw + dy, height if dh == 0 else 1 - height))
	views.sort_custom(func(a: Vector2i, b: Vector2i) -> bool: return _cost(a) < _cost(b))

	# Closer views come first, so on a tie the closer one stays
	var best := Vector2i(yaw, height)
	var best_score := _score(current, yaw, height)
	for v in views:
		var score := _score(_seen_count(corners, boxes, v.x, v.y), v.x, v.y)
		if score > best_score:
			best = v
			best_score = score
	yaw = best.x
	height = best.y


# Seen corners first, seeing the face the piece stands on breaks ties
func _score(seen: int, y: int, h: int) -> int:
	return seen * 2 + (1 if _sees(target.gravity, y, h) else 0)


func _cost(v: Vector2i) -> int:
	return absi(v.x - yaw) + absi(v.y - height)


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


# How many of the points have a free line to the camera in view (y, h)
func _seen_count(points: Array[Vector3], boxes: Array[AABB], y: int, h: int) -> int:
	var o := _offset_at(y, h)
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
