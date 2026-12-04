class_name FollowCamera
extends Camera3D

# Follows the target piece without turning with it. The camera has two views:
# view 0 looks from offset, view 1 from the opposite side (-offset), so each view
# sees three faces of a cube and together they see all six. World up is always
# up on screen, also when the camera looks from below.
# When the piece moves onto a face the current view can't see, the camera flies
# to the other view. Q / E switch views by hand.

# Camera position relative to the piece in view 0. All three components must be
# non zero to see three faces, and slightly uneven so it is clear on screen which
# way is up, down, left and right.
@export var offset := Vector3(-7.0, 6.0, 3.0)
@export var smoothing := 6.0
@export var switch_time := 0.6

var target: Piece

var view := 0 # 0 or 1, the view being shown or flown to
var _t := 0.0 # 0 = view 0, 1 = view 1, in between while flying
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
		view = view_for(target.gravity)
	_t = move_toward(_t, float(view), delta / switch_time)
	var k := 1.0 - exp(-smoothing * delta)
	_focus = _focus.lerp(target.global_position, k)
	global_transform = _transform_at(_focus, _ease(_t))


# Jumps straight to the target, used when the level starts
func snap_to_target() -> void:
	if not is_instance_valid(target):
		return
	_last_target = target
	_last_gravity = target.gravity
	view = view_for(target.gravity)
	_t = float(view)
	_focus = target.global_position
	global_transform = _transform_at(_focus, _t)


# Moves the camera together with its target without any visible jump (used by respawn)
func shift(by: Vector3) -> void:
	_focus += by
	global_position += by


func toggle_view() -> void:
	view = 1 - view


# The view that sees the face a piece with gravity g stands on
func view_for(g: Vector3i) -> int:
	return 0 if Vector3(-g).dot(offset) > 0.0 else 1


# Grid direction along the surface (perpendicular to g) that looks most like
# screen_dir on screen, screen_dir uses x = right, y = up.
# Uses the view the camera is heading to, so input doesn't change mid flight.
func grid_dir(screen_dir: Vector2, g: Vector3i) -> Vector3i:
	var b := _transform_at(Vector3.ZERO, float(view)).basis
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


# t = 0 is view 0, t = 1 is view 1. On the way the camera turns half a circle
# around world up while going from above to below, so it never passes straight
# over or under the piece and the picture never turns upside down
func _transform_at(focus: Vector3, t: float) -> Transform3D:
	var flat := Vector3(offset.x, 0.0, offset.z)
	var o := Basis(Vector3.UP, PI * t) * flat + Vector3.UP * offset.y * cos(PI * t)
	var pos := focus + o.normalized() * offset.length()
	return Transform3D(Basis.looking_at(focus - pos, Vector3.UP), pos)


func _ease(t: float) -> float:
	return t * t * (3.0 - 2.0 * t)
