class_name FollowCamera
extends Camera3D

# Follows the target piece without turning with it. The camera has four views,
# made of two independent choices:
#   side:   0 looks from offset's horizontal direction, 1 from the opposite one
#   height: 0 looks from above (offset.y), 1 from below (-offset.y)
# Each view sees three faces of a cube. World up is always up on screen,
# also when the camera looks from below.
# When the piece moves onto a face the current view can't see, the camera changes
# only what it has to: a floor or ceiling flips the height, a wall flips the side.
# Q turns the camera to the other side, E flips it between above and below.

# Camera position relative to the piece in view (side 0, height 0). All three
# components must be non zero to see three faces, and slightly uneven so it is
# clear on screen which way is up, down, left and right.
@export var offset := Vector3(-7.0, 6.0, 3.0)
@export var smoothing := 6.0
@export var switch_time := 0.6

var target: Piece

var side := 0 # the view being shown or flown to
var height := 0
var _side_t := 0.0 # 0..1, in between while flying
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
		_fit_view(target.gravity)
	_side_t = move_toward(_side_t, float(side), delta / switch_time)
	_height_t = move_toward(_height_t, float(height), delta / switch_time)
	var k := 1.0 - exp(-smoothing * delta)
	_focus = _focus.lerp(target.global_position, k)
	global_transform = _transform_at(_focus, _ease(_side_t), _ease(_height_t))


# Jumps straight to the target, used when the level starts
func snap_to_target() -> void:
	if not is_instance_valid(target):
		return
	_last_target = target
	_last_gravity = target.gravity
	_fit_view(target.gravity)
	_side_t = float(side)
	_height_t = float(height)
	_focus = target.global_position
	global_transform = _transform_at(_focus, _side_t, _height_t)


# Moves the camera together with its target without any visible jump (used by respawn)
func shift(by: Vector3) -> void:
	_focus += by
	global_position += by


func toggle_side() -> void:
	side = 1 - side


func toggle_height() -> void:
	height = 1 - height


# Makes the view see the face a piece with gravity g stands on, changing as little as possible
func _fit_view(g: Vector3i) -> void:
	if _sees(g, side, height):
		return
	if g.y != 0:
		height = 1 - height
	else:
		side = 1 - side


func _sees(g: Vector3i, s: int, h: int) -> bool:
	return Vector3(-g).dot(_transform_at(Vector3.ZERO, s, h).origin) > 0.0


# Grid direction along the surface (perpendicular to g) that looks most like
# screen_dir on screen, screen_dir uses x = right, y = up.
# Uses the view the camera is heading to, so input doesn't change mid flight.
func grid_dir(screen_dir: Vector2, g: Vector3i) -> Vector3i:
	var b := _transform_at(Vector3.ZERO, side, height).basis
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


# s and h go from 0 to 1 while flying between views. Changing side turns the camera
# half a circle around world up, changing height moves it from above to below.
# Its horizontal distance never shrinks to zero, so it never passes straight over
# or under the piece and the picture never turns upside down.
func _transform_at(focus: Vector3, s: float, h: float) -> Transform3D:
	var flat := Vector3(offset.x, 0.0, offset.z)
	var o := Basis(Vector3.UP, PI * s) * flat + Vector3.UP * offset.y * cos(PI * h)
	var pos := focus + o.normalized() * offset.length()
	return Transform3D(Basis.looking_at(focus - pos, Vector3.UP), pos)


func _ease(t: float) -> float:
	return t * t * (3.0 - 2.0 * t)
